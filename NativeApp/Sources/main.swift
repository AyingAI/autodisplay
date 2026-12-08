import AppKit
import Foundation

if CommandLine.arguments.contains("--self-test") {
    runSelfTests()
    exit(0)
}
if CommandLine.arguments.contains("--probe-ddc") || CommandLine.arguments.contains("--verify-current") {
    do {
        let verifyCurrent = CommandLine.arguments.contains("--verify-current")
        let ddc = DisplayDDC()
        let before = try ddc.brightness()
        let volBefore = try ddc.volumeState()
        if verifyCurrent {
            try ddc.setBrightness(before)
            _ = try ddc.applyVolume(level: volBefore.level, muted: volBefore.muted)
        }
        let after = try ddc.brightness()
        let volAfter = try ddc.volumeState()
        let report: [String: Any] = [
            "brightnessBefore": before,
            "brightnessAfter": after,
            "volumeBefore": volBefore.level,
            "mutedBefore": volBefore.muted,
            "volumeAfter": volAfter.level,
            "mutedAfter": volAfter.muted,
            "nativeWriteVerified": verifyCurrent && before == after && volBefore == volAfter
        ]
        print(String(data: try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), encoding: .utf8)!)
        exit(0)
    } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
}

let application = NSApplication.shared
let delegate = AutoDisplayApp()
application.delegate = delegate
// NSApplication.delegate is weak: keep the owner of timers and menu actions alive.
withExtendedLifetime(delegate) { application.run() }
