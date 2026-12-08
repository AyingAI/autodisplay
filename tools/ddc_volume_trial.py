#!/usr/bin/env python3
"""Temporarily set hardware volume/mute and restore exact original values.

Only VCP 0x62 (audio speaker volume) and VCP 0x8D (audio mute) can be written.
"""

import argparse
import ctypes as C
import datetime
import json
from pathlib import Path
import signal
import time

from ddc_probe import DDC, xor


STOP = False
READ_CODES = [0x10, 0x12, 0x14, 0xDC, 0x62, 0x8D]


def request_stop(signum, frame):
    global STOP
    STOP = True


def snapshot(ddc, service):
    return {f'0x{code:02X}': ddc.get_vcp(service, code) for code in READ_CODES}


def set_vcp(ddc, service, code, value, label):
    packet = [0x84, 0x03, code, (value >> 8) & 0xff, value & 0xff]
    packet.append(xor(packet, 0x6e ^ 0x51))
    data = (C.c_ubyte * len(packet))(*packet)
    for _ in range(2):
        time.sleep(0.05)
        error = ddc.io.IOAVServiceWriteI2C(service, 0x37, 0x51, data, len(data))
        if error:
            raise RuntimeError(f'{label} write failed: 0x{error & 0xffffffff:08x}')
    time.sleep(0.3)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--volume', type=int, required=True)
    parser.add_argument('--hold-seconds', type=float, default=1.0)
    parser.add_argument('--test-mute', action='store_true')
    parser.add_argument('--report', type=Path, required=True)
    args = parser.parse_args()
    if not 0 <= args.volume <= 100 or not 0 <= args.hold_seconds <= 60:
        parser.error('Use volume 0..100 and duration 0..60 seconds')
    for signum in (signal.SIGINT, signal.SIGTERM):
        signal.signal(signum, request_stop)

    ddc = DDC()
    iterator = C.c_uint32()
    error = ddc.io.IOServiceGetMatchingServices(0, ddc.io.IOServiceMatching(b'DCPAVServiceProxy'), C.byref(iterator))
    if error:
        raise RuntimeError(f'Cannot enumerate display services: {error}')
    entries = []
    service = None
    try:
        while entry := ddc.io.IOIteratorNext(iterator):
            if ddc.string_property(entry, 'Location') == 'External':
                entries.append(entry)
            else:
                ddc.io.IOObjectRelease(entry)
        if len(entries) != 1:
            raise RuntimeError('Exactly one external display service is required')
        service = ddc.io.IOAVServiceCreateWithService(None, entries[0])
        if not service:
            raise RuntimeError('Cannot open display service; no settings changed')

        baseline = snapshot(ddc, service)
        orig_vol = baseline['0x62']
        orig_mute = baseline['0x8D']
        if orig_vol['status'] != 'ok' or args.volume > orig_vol['maximum']:
            raise RuntimeError('Cannot establish original volume or requested value is out of range')
        if orig_mute['status'] != 'ok' or orig_mute['current'] not in (1, 2):
            raise RuntimeError('Cannot establish original mute state')

        report = {
            'timestamp': datetime.datetime.now().astimezone().isoformat(),
            'written_vcp': ['0x62', '0x8D'] if args.test_mute else ['0x62'],
            'trial_volume': args.volume,
            'baseline': baseline,
        }
        args.report.parent.mkdir(parents=True, exist_ok=True)

        def save():
            args.report.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')

        save()
        try:
            set_vcp(ddc, service, 0x62, args.volume, 'Volume (0x62)')
            report['trial'] = snapshot(ddc, service)
            save()
            confirmed = report['trial']['0x62']
            if confirmed['status'] != 'ok' or confirmed['current'] != args.volume:
                raise RuntimeError('Trial volume was not confirmed by readback')
            print(json.dumps({
                'phase': 'trial_volume',
                'volume': confirmed['current'],
                'mute': report['trial']['0x8D'].get('current'),
            }), flush=True)

            deadline = time.monotonic() + args.hold_seconds
            while not STOP and time.monotonic() < deadline:
                time.sleep(0.05)

            if args.test_mute and not STOP:
                set_vcp(ddc, service, 0x8D, 1, 'Mute (0x8D)')
                mute_check = {
                    '0x8D': ddc.get_vcp(service, 0x8D),
                    '0x62': ddc.get_vcp(service, 0x62),
                }
                report['mute_trial'] = mute_check
                save()
                if mute_check['0x8D'].get('status') != 'ok' or mute_check['0x8D'].get('current') != 1:
                    raise RuntimeError('Trial mute (0x8D=1) was not confirmed by readback')
                print(json.dumps({
                    'phase': 'trial_mute',
                    'mute': mute_check['0x8D'].get('current'),
                    'volume': mute_check['0x62'].get('current'),
                }), flush=True)

                set_vcp(ddc, service, 0x62, 55, 'Volume while muted (0x62)')
                after_vol_while_muted = {
                    '0x62': ddc.get_vcp(service, 0x62),
                    '0x8D': ddc.get_vcp(service, 0x8D),
                }
                report['volume_while_muted'] = after_vol_while_muted
                report['volume_write_auto_unmutes'] = (after_vol_while_muted['0x8D'].get('current') == 2)
                save()
                print(json.dumps({
                    'phase': 'volume_while_muted',
                    'volume': after_vol_while_muted['0x62'].get('current'),
                    'mute': after_vol_while_muted['0x8D'].get('current'),
                    'auto_unmutes': report['volume_write_auto_unmutes'],
                }), flush=True)
        finally:
            for attempt in range(3):
                try:
                    set_vcp(ddc, service, 0x8D, orig_mute['current'], 'Restore mute (0x8D)')
                    set_vcp(ddc, service, 0x62, orig_vol['current'], 'Restore volume (0x62)')
                except RuntimeError as err:
                    report['last_restore_error'] = str(err)
                    continue
                r_mute = ddc.get_vcp(service, 0x8D)
                r_vol = ddc.get_vcp(service, 0x62)
                if (r_mute.get('status') == 'ok' and r_mute.get('current') == orig_mute['current'] and
                        r_vol.get('status') == 'ok' and r_vol.get('current') == orig_vol['current']):
                    break
            report['restored'] = snapshot(ddc, service)
            report['volume_restored'] = report['restored']['0x62'].get('current') == orig_vol['current']
            report['mute_restored'] = report['restored']['0x8D'].get('current') == orig_mute['current']
            report['differences_after_restore'] = {
                code: {'before': before.get('current'), 'after': report['restored'][code].get('current')}
                for code, before in baseline.items()
                if before['status'] == 'ok' and
                (report['restored'][code]['status'] != 'ok' or before.get('current') != report['restored'][code].get('current'))
            }
            save()
            print(json.dumps({
                'phase': 'restored',
                'volume_restored': report['volume_restored'],
                'mute_restored': report['mute_restored'],
                'differences': report['differences_after_restore'],
            }), flush=True)
    finally:
        if service:
            ddc.cf.CFRelease(service)
        for entry in entries:
            ddc.io.IOObjectRelease(entry)
        ddc.io.IOObjectRelease(iterator)


if __name__ == '__main__':
    main()
