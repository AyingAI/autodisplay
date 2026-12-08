// Read-only default audio output inspection for display adaptation.
// Omits full device serials or complete UIDs; prints only the 8-char prefix.
import AudioToolbox
import CoreAudio
import Foundation

func stringProperty(_ deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
    var address = AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    let status = withUnsafeMutablePointer(to: &value) { ptr in
        AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, ptr)
    }
    guard status == noErr, let retained = value?.takeRetainedValue() else { return nil }
    return retained as String
}

func hasSettableVolume(_ deviceID: AudioDeviceID) -> Bool {
    var virtualAddr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )
    if AudioObjectHasProperty(deviceID, &virtualAddr) {
        var settable: DarwinBoolean = false
        if AudioObjectIsPropertySettable(deviceID, &virtualAddr, &settable) == noErr, settable.boolValue {
            return true
        }
    }
    for channel: UInt32 in [0, 1, 2] {
        var chAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: channel
        )
        if AudioObjectHasProperty(deviceID, &chAddr) {
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(deviceID, &chAddr, &settable) == noErr, settable.boolValue {
                return true
            }
        }
    }
    return false
}

var deviceID = AudioDeviceID(0)
var size = UInt32(MemoryLayout<AudioDeviceID>.size)
var addr = AudioObjectPropertyAddress(
    mSelector: kAudioHardwarePropertyDefaultOutputDevice,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
)
guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID) == noErr,
      deviceID != kAudioObjectUnknown else {
    fputs("Cannot query default audio output device\n", stderr)
    exit(1)
}

var transport: UInt32 = 0
var tSize = UInt32(MemoryLayout<UInt32>.size)
var tAddr = AudioObjectPropertyAddress(
    mSelector: kAudioDevicePropertyTransportType,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
)
AudioObjectGetPropertyData(deviceID, &tAddr, 0, nil, &tSize, &transport)
let fourCCBytes: [UInt8] = [
    UInt8((transport >> 24) & 0xff),
    UInt8((transport >> 16) & 0xff),
    UInt8((transport >> 8) & 0xff),
    UInt8(transport & 0xff),
]
let fourCC = String(bytes: fourCCBytes, encoding: .ascii) ?? "?"
let uid = stringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID) ?? ""
let uidPrefix8 = String(uid.uppercased().prefix(8))

let report: [String: Any] = [
    "name": stringProperty(deviceID, selector: kAudioObjectPropertyName) ?? "",
    "transport": fourCC,
    "uidPrefix8": uidPrefix8,
    "hasSettableVolume": hasSettableVolume(deviceID),
]
let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
print(String(decoding: data, as: UTF8.self))
