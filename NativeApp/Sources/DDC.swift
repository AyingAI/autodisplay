import Foundation
import CoreGraphics
import IOKit

// Private IOAVService signatures checked against waydabber/AppleSiliconDDC.
@_silgen_name("IOAVServiceCreateWithService")
private func createAVService(_ allocator: CFAllocator?, _ service: io_service_t) -> Unmanaged<CFTypeRef>?
@_silgen_name("IOAVServiceWriteI2C")
private func avWrite(_ service: CFTypeRef, _ chip: UInt32, _ address: UInt32,
                     _ bytes: UnsafeMutableRawPointer, _ count: UInt32) -> IOReturn
@_silgen_name("IOAVServiceReadI2C")
private func avRead(_ service: CFTypeRef, _ chip: UInt32, _ address: UInt32,
                    _ bytes: UnsafeMutableRawPointer, _ count: UInt32) -> IOReturn

enum DisplayError: LocalizedError {
    case unavailable(String)
    var errorDescription: String? {
        switch self { case .unavailable(let text): return text }
    }
}

/// Monitor-specific hardware profile.
/// AutoDisplay is NOT plug-and-play for unverified monitors. Before changing
/// these values, follow `docs/adapting-with-codex.md` to probe and test your
/// own monitor's DDC/CI and CoreAudio behavior.
enum TargetDisplayProfile {
    static let displayName = "LS27A600U"
    static let fullDisplayName = "三星 LS27A600U"
    static let vendorNumber: UInt32 = 19501
    static let modelNumber: UInt32 = 29044
    static let audioDeviceNameKeyword = "LS27A600U"
    static let audioDeviceUIDPrefix = "4C2D7471"
    static let brightnessMax = 100
    static let volumeMax = 100
    static let muteRawValue = 1
    static let unmuteRawValue = 2
}

struct TargetDisplay {
    let id: CGDirectDisplayID
    let bounds: CGRect

    static func connected() -> TargetDisplay? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(32, &ids, &count) == .success else { return nil }
        let matches = ids.prefix(Int(count)).filter {
            CGDisplayVendorNumber($0) == TargetDisplayProfile.vendorNumber &&
            CGDisplayModelNumber($0) == TargetDisplayProfile.modelNumber
        }
        guard matches.count == 1, let id = matches.first else { return nil }
        return TargetDisplay(id: id, bounds: CGDisplayBounds(id))
    }
}

final class DisplayDDC {
    private func withService<T>(_ action: (CFTypeRef) throws -> T) throws -> T {
        guard TargetDisplay.connected() != nil else {
            throw DisplayError.unavailable("未找到\(TargetDisplayProfile.fullDisplayName)")
        }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
                IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS else {
            throw DisplayError.unavailable("无法读取显示器控制服务")
        }
        defer { IOObjectRelease(iterator) }
        var external: [io_service_t] = []
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString,
                kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            if location == "External" { external.append(entry) }
            else { IOObjectRelease(entry) }
        }
        defer { external.forEach { IOObjectRelease($0) } }
        guard external.count == 1 else {
            throw DisplayError.unavailable("当前需只有一块可控制的外接屏，以免调整错屏幕")
        }
        guard let service = createAVService(kCFAllocatorDefault, external[0])?.takeRetainedValue() else {
            throw DisplayError.unavailable("无法连接显示器的 DDC 服务")
        }
        return try action(service)
    }

    private func checksum(_ bytes: [UInt8], seed: UInt8) -> UInt8 {
        bytes.reduce(seed, ^)
    }

    private func queryVCP(_ service: CFTypeRef, code: UInt8, expectedMax: Int,
                          validRange: ClosedRange<Int>, errorMessage: String) throws -> Int {
        for _ in 0..<3 {
            var request: [UInt8] = [0x82, 0x01, code]
            request.append(checksum(request, seed: 0x3f))
            var writeOK = true
            for _ in 0..<2 {
                usleep(20_000)
                let result = request.withUnsafeMutableBytes {
                    avWrite(service, 0x37, 0x51, $0.baseAddress!, UInt32($0.count))
                }
                if result != 0 { writeOK = false; break }
            }
            if !writeOK { continue }
            usleep(60_000)
            var reply = [UInt8](repeating: 0, count: 11)
            let result = reply.withUnsafeMutableBytes {
                avRead(service, 0x37, 0x51, $0.baseAddress!, UInt32($0.count))
            }
            guard result == 0, reply[0] == 0x6e, reply[1] == 0x88,
                  reply[2] == 0x02, reply[3] == 0, reply[4] == code,
                  checksum(reply, seed: 0x50) == 0 else { continue }
            let maximum = Int(reply[6]) * 256 + Int(reply[7])
            let value = Int(reply[8]) * 256 + Int(reply[9])
            guard maximum == expectedMax, validRange.contains(value) else { continue }
            return value
        }
        throw DisplayError.unavailable(errorMessage)
    }

    private func writeVCP(_ service: CFTypeRef, code: UInt8, value: Int, expectedMax: Int,
                          validRange: ClosedRange<Int>, writeError: String, confirmError: String) throws {
        var request: [UInt8] = [0x84, 0x03, code, UInt8((value >> 8) & 0xff), UInt8(value & 0xff)]
        request.append(checksum(request, seed: 0x3f))
        for _ in 0..<2 {
            usleep(30_000)
            let result = request.withUnsafeMutableBytes {
                avWrite(service, 0x37, 0x51, $0.baseAddress!, UInt32($0.count))
            }
            guard result == 0 else {
                throw DisplayError.unavailable(writeError)
            }
        }
        usleep(150_000)
        guard try queryVCP(service, code: code, expectedMax: expectedMax, validRange: validRange,
                           errorMessage: confirmError) == value else {
            throw DisplayError.unavailable(confirmError)
        }
    }

    func brightness() throws -> Int {
        let maxVal = TargetDisplayProfile.brightnessMax
        return try withService {
            try queryVCP($0, code: 0x10, expectedMax: maxVal, validRange: 0...maxVal,
                         errorMessage: "显示器没有返回有效的亮度值")
        }
    }

    // The only hardware-setting writes in the application are VCP 0x10 (brightness),
    // VCP 0x62 (audio speaker volume), and VCP 0x8D (audio mute).
    // There are no HDR, preset, timing, input, reset or power setters.
    func setBrightness(_ value: Int) throws {
        let maxVal = TargetDisplayProfile.brightnessMax
        guard (0...maxVal).contains(value) else {
            throw DisplayError.unavailable("亮度值超出范围")
        }
        try withService { service in
            try writeVCP(service, code: 0x10, value: value, expectedMax: maxVal, validRange: 0...maxVal,
                         writeError: "亮度指令发送失败", confirmError: "亮度指令尚未得到显示器确认")
        }
    }

    private func queryVolume(_ service: CFTypeRef) throws -> Int {
        let maxVal = TargetDisplayProfile.volumeMax
        return try queryVCP(service, code: 0x62, expectedMax: maxVal, validRange: 0...maxVal,
                            errorMessage: "显示器没有返回有效的音量值")
    }

    private func queryMuteRaw(_ service: CFTypeRef) throws -> Int {
        let low = min(TargetDisplayProfile.muteRawValue, TargetDisplayProfile.unmuteRawValue)
        let high = max(TargetDisplayProfile.muteRawValue, TargetDisplayProfile.unmuteRawValue)
        return try queryVCP(service, code: 0x8D, expectedMax: high, validRange: low...high,
                            errorMessage: "显示器没有返回有效的静音状态")
    }

    func volumeState() throws -> VolumeState {
        try withService { service in
            let level = try queryVolume(service)
            let muted = try queryMuteRaw(service) == TargetDisplayProfile.muteRawValue
            return VolumeState(level: level, muted: muted)
        }
    }

    func setVolume(_ value: Int) throws {
        let maxVal = TargetDisplayProfile.volumeMax
        guard (0...maxVal).contains(value) else {
            throw DisplayError.unavailable("音量值超出范围")
        }
        try withService { service in
            try writeVCP(service, code: 0x62, value: value, expectedMax: maxVal, validRange: 0...maxVal,
                         writeError: "音量指令发送失败", confirmError: "音量指令尚未得到显示器确认")
        }
    }

    func setMuted(_ muted: Bool) throws {
        let raw = muted ? TargetDisplayProfile.muteRawValue : TargetDisplayProfile.unmuteRawValue
        let low = min(TargetDisplayProfile.muteRawValue, TargetDisplayProfile.unmuteRawValue)
        let high = max(TargetDisplayProfile.muteRawValue, TargetDisplayProfile.unmuteRawValue)
        try withService { service in
            try writeVCP(service, code: 0x8D, value: raw, expectedMax: high, validRange: low...high,
                         writeError: "静音指令发送失败", confirmError: "静音指令尚未得到显示器确认")
        }
    }

    func applyVolume(level: Int?, muted: Bool?) throws -> VolumeState {
        let volMax = TargetDisplayProfile.volumeMax
        let low = min(TargetDisplayProfile.muteRawValue, TargetDisplayProfile.unmuteRawValue)
        let high = max(TargetDisplayProfile.muteRawValue, TargetDisplayProfile.unmuteRawValue)
        if let level, !(0...volMax).contains(level) {
            throw DisplayError.unavailable("音量值超出范围")
        }
        return try withService { service in
            // Write volume before mute=true because LS27A600U auto-unmutes (0x8D -> 2)
            // whenever VCP 0x62 is written.
            if let level {
                try writeVCP(service, code: 0x62, value: level, expectedMax: volMax, validRange: 0...volMax,
                             writeError: "音量指令发送失败", confirmError: "音量指令尚未得到显示器确认")
            }
            let confirmedMuted: Bool
            if let muted {
                let targetRaw = muted ? TargetDisplayProfile.muteRawValue : TargetDisplayProfile.unmuteRawValue
                if !muted, level != nil, (try? queryMuteRaw(service)) == TargetDisplayProfile.unmuteRawValue {
                    confirmedMuted = false
                } else {
                    try writeVCP(service, code: 0x8D, value: targetRaw, expectedMax: high, validRange: low...high,
                                 writeError: "静音指令发送失败", confirmError: "静音指令尚未得到显示器确认")
                    confirmedMuted = muted
                }
            } else {
                confirmedMuted = try queryMuteRaw(service) == TargetDisplayProfile.muteRawValue
            }
            let confirmedLevel: Int
            if let level {
                confirmedLevel = level
            } else {
                confirmedLevel = try queryVolume(service)
            }
            return VolumeState(level: confirmedLevel, muted: confirmedMuted)
        }
    }
}
