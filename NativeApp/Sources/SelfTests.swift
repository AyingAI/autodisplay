import AppKit
import CoreAudio
import CoreGraphics
import Foundation

func runSelfTests() {
    var count = 0
    func check(_ condition: @autoclosure () -> Bool, _ name: String) {
        guard condition() else { fputs("FAIL: \(name)\n", stderr); exit(1) }
        count += 1
    }
    let now = Date()
    let chrome = BrowserPulse(browser: VideoApps.chrome, fullscreenVideo: true, viewportVideo: false, receivedAt: now)
    check(VideoActivity.isMovie(frontmost: VideoApps.iina, fullscreenOnTarget: true, pulses: [], now: now), "IINA fullscreen")
    check(!VideoActivity.isMovie(frontmost: VideoApps.iina, fullscreenOnTarget: false, pulses: [], now: now), "IINA windowed")
    check(!VideoActivity.isMovie(frontmost: VideoApps.chrome, fullscreenOnTarget: true, pulses: [], now: now), "browser fullscreen alone")
    check(VideoActivity.isMovie(frontmost: VideoApps.chrome, fullscreenOnTarget: true, pulses: [chrome], now: now), "browser fullscreen video")
    check(!VideoActivity.isMovie(frontmost: VideoApps.chrome, fullscreenOnTarget: false, pulses: [chrome], now: now), "video on another display")
    check(!VideoActivity.isMovie(frontmost: VideoApps.dia, fullscreenOnTarget: true, pulses: [chrome], now: now), "browser identity separation")
    check(!VideoActivity.isMovie(frontmost: VideoApps.chrome, fullscreenOnTarget: true, pulses: [chrome], now: now.addingTimeInterval(7)), "stale signal restores daily")
    check(!VideoActivity.isMovie(frontmost: "com.apple.finder", fullscreenOnTarget: true, pulses: [chrome], now: now), "leaving video app")
    let request = Data("GET /pair?browser=chrome HTTP/1.1\r\nHost: 127.0.0.1:48741\r\n\r\n".utf8)
    if case .request(let parsed) = HTTPParser.parse(request) { check(parsed.path == "/pair", "HTTP path") }
    else { check(false, "valid request rejected") }
    if case .incomplete = HTTPParser.parse(Data("POST /state HTTP/1.1\r\nHost: 127.0.0.1:48741\r\nContent-Length: 10\r\n\r\n{}".utf8)) { count += 1 }
    else { check(false, "partial request") }
    for bad in [
        "POST /state HTTP/1.1\r\nHost: attacker.example\r\n\r\n",
        "POST /state HTTP/1.1\r\nHost: 127.0.0.1:48741\r\nContent-Length: 100000\r\n\r\n",
        "POST /state HTTP/1.1\r\nHost: 127.0.0.1:48741\r\nContent-Length: 0\r\nContent-Length: 0\r\n\r\n",
        "POST /state HTTP/1.1\r\nHost: 127.0.0.1:48741\r\nTransfer-Encoding: chunked\r\n\r\n"
    ] {
        if case .invalid = HTTPParser.parse(Data(bad.utf8)) { count += 1 }
        else { check(false, "malformed HTTP must be rejected") }
    }
    let bridge = BrowserBridge(extensionID: "test-extension")
    check(!bridge.isExtensionRequest(HTTPRequest(method: "POST", path: "/pair", headers: ["x-autodisplay-extension": "test-extension", "origin": "https://attacker.example"], body: Data())), "web origin cannot pair")
    check(bridge.isExtensionRequest(HTTPRequest(method: "POST", path: "/pair", headers: ["x-autodisplay-extension": "test-extension", "origin": "chrome-extension://test-extension"], body: Data())), "extension origin")
    runBrightnessSelfTests { check($0, $1) }
    runVolumeSelfTests { check($0, $1) }
    runPopoverSelfTests { check($0, $1) }
    print("PASS: \(count) native activity/protocol/brightness/volume/popover checks")
}

private final class MemoryBrightnessDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
}

private final class TestBrightnessHardware: BrightnessHardware {
    var value = 30
    var readFailures = 0
    var writeFailures = 0
    var writes: [Int] = []

    func brightness() throws -> Int {
        if readFailures > 0 {
            readFailures -= 1
            throw DisplayError.unavailable("display waking")
        }
        return value
    }

    func setBrightness(_ value: Int) throws {
        writes.append(value)
        self.value = value
        // Model an applied write whose readback could not be confirmed.
        if writeFailures > 0 {
            writeFailures -= 1
            throw DisplayError.unavailable("readback unavailable")
        }
    }
}

private func runBrightnessSelfTests(check: (Bool, String) -> Void) {
    let defaults = MemoryBrightnessDefaults(suiteName: "local.autodisplay.self-test")!
    let display = TestBrightnessHardware()
    let brightness = BrightnessController(display: display, defaults: defaults)
    var automation = BrightnessAutomation()

    check((try? brightness.prepare()) == 30 && display.writes.isEmpty, "startup reads idle brightness without writing")
    automation.recovered(generation: automation.generation)
    check((try? brightness.applyMovie(true)) == 100 && brightness.dailyBrightness == 30 && brightness.restorePending,
          "movie saves daily brightness and arms recovery")

    automation.sleep()
    check(automation.nextAction(desiredMovie: false, movie: true, restorePending: true) == nil,
          "display sleep suspends automatic hardware writes")
    automation.wake()
    check(automation.nextAction(desiredMovie: true, movie: true, restorePending: true) == .recover,
          "display-only wake recovers even with unchanged fullscreen state")
    display.writeFailures = 1
    check((try? brightness.prepare(forceRestore: automation.restoringAfterWake)) == nil && brightness.restorePending,
          "failed wake restore retains recovery marker")
    check(automation.nextAction(desiredMovie: true, movie: true, restorePending: brightness.restorePending) == .recover,
          "failed wake restore retries while video remains fullscreen")
    check((try? brightness.prepare(forceRestore: automation.restoringAfterWake)) == 30 && !brightness.restorePending,
          "successful wake restore confirms daily value before clearing marker")
    automation.recovered(generation: automation.generation)
    check(automation.nextAction(desiredMovie: true, movie: false, restorePending: false) == .movie(true),
          "fullscreen is reapplied after baseline recovery")
    check((try? brightness.applyMovie(true)) == 100 && brightness.dailyBrightness == 30,
          "post-wake fullscreen preserves original daily value")
    check((try? brightness.applyMovie(false)) == 30 && display.value == 30 && !brightness.restorePending,
          "leaving fullscreen after sleep restores daily brightness")

    // A completed write from before sleep must not consume the new recovery.
    let oldGeneration = automation.generation
    automation.sleep()
    automation.wake()
    automation.recovered(generation: oldGeneration)
    check(automation.needsRecovery, "wake during an in-flight operation is retained")
    // A monitor may wake at 100 even after an earlier restoration succeeded.
    display.value = 100
    display.writeFailures = 1
    check((try? brightness.prepare(forceRestore: automation.restoringAfterWake)) == nil && brightness.restorePending,
          "failed forced wake restore re-arms recovery even after an old write cleared it")
    check((try? brightness.prepare(forceRestore: automation.restoringAfterWake)) == 30 && brightness.dailyBrightness == 30,
          "wake reapplies daily brightness even if an old write cleared the marker")
    automation.recovered(generation: automation.generation)

    _ = try? brightness.applyMovie(true)
    automation.takeManualControl()
    check((try? brightness.setManualBrightness(42)) == 42 && brightness.dailyBrightness == 42 && !brightness.restorePending,
          "manual adjustment during fullscreen becomes the daily value")
    check(automation.nextAction(desiredMovie: true, movie: false, restorePending: false) == nil,
          "manual brightness is not immediately overridden by fullscreen")
    automation.updateCandidate(false)
    check(automation.nextAction(desiredMovie: true, movie: false, restorePending: false) == .movie(true),
          "automatic brightness resumes for the next fullscreen session")

    automation.takeManualControl()
    display.writeFailures = 1
    check((try? brightness.setManualBrightness(25)) == nil && brightness.dailyBrightness == 25 && brightness.restorePending,
          "failed manual write retains chosen brightness for retry")
    check(automation.nextAction(desiredMovie: true, movie: false, restorePending: true) == .movie(false),
          "failed manual adjustment retries the chosen value instead of movie brightness")
    check((try? brightness.applyMovie(false)) == 25 && display.value == 25 && !brightness.restorePending,
          "manual adjustment recovers after temporary DDC failure")
    check((try? brightness.setManualBrightness(-1)) == nil && brightness.dailyBrightness == 25,
          "invalid manual brightness cannot overwrite recovery value")
    check((try? brightness.setManualBrightness(0)) == 0 && (try? brightness.setManualBrightness(100)) == 100,
          "manual brightness supports both endpoints")

    _ = try? brightness.setManualBrightness(30)
    display.writeFailures = 2
    check((try? brightness.applyMovie(true)) == nil && brightness.restorePending && brightness.dailyBrightness == 30,
          "failed movie write and rollback retain daily recovery")
    display.value = 100
    check((try? brightness.rememberDaily()) == nil && brightness.dailyBrightness == 30,
          "outstanding movie brightness cannot be remembered as daily")
    check((try? brightness.applyMovie(true)) == 100 && brightness.dailyBrightness == 30,
          "movie retry does not capture outstanding 100 as daily")
    let restarted = BrightnessController(display: display, defaults: defaults)
    check((try? restarted.prepare()) == 30 && display.value == 30 && !restarted.restorePending,
          "restart restores brightness from saved recovery marker")

    display.readFailures = 1
    automation.wake()
    check((try? restarted.prepare(forceRestore: automation.restoringAfterWake)) == 30,
          "wake restores directly without depending on an initial brightness read")

    // Physical monitor power-off/on (display hotplug disconnect/reconnect):
    // 1. Steady daily state (30%, restorePending == false) -> disconnect -> reconnect -> forced restore
    automation.recovered(generation: automation.generation)
    check(automation.nextAction(desiredMovie: false, movie: false, restorePending: restarted.restorePending) == nil,
          "steady daily state requires no action before power-off")
    automation.displayDisconnected()
    check(!automation.displayConnected &&
          automation.nextAction(desiredMovie: true, movie: false, restorePending: false) == nil,
          "disconnected monitor suspends brightness writes")
    display.value = 100
    display.writes.removeAll()
    automation.displayReconnected()
    check(automation.displayConnected &&
          automation.nextAction(desiredMovie: false, movie: false, restorePending: restarted.restorePending) == .recover,
          "reconnected monitor schedules recovery even when restorePending is false")
    check((try? restarted.prepare(forceRestore: automation.restoringAfterWake)) == 30 &&
          display.value == 30 && !restarted.restorePending && display.writes == [30],
          "reconnected monitor restores daily brightness from 100 back to 30")
    automation.recovered(generation: automation.generation)

    // 2. Stale in-flight generation does not consume displayReconnected() recovery
    let staleDisconnectGen = automation.generation
    automation.displayDisconnected()
    automation.displayReconnected()
    automation.recovered(generation: staleDisconnectGen)
    check(automation.needsRecovery && automation.restoringAfterWake,
          "stale generation cannot consume reconnect recovery")
    automation.recovered(generation: automation.generation)

    // 3. sleep() + displayDisconnected() + wake() waits until displayReconnected()
    automation.sleep()
    automation.displayDisconnected()
    automation.wake()
    check(!automation.suspended && !automation.displayConnected &&
          automation.nextAction(desiredMovie: false, movie: false, restorePending: false) == nil,
          "wake with disconnected display waits for reconnect")
    automation.displayReconnected()
    check(automation.nextAction(desiredMovie: false, movie: false, restorePending: false) == .recover,
          "reconnect after wake triggers recovery")
    automation.recovered(generation: automation.generation)

    // 4. sleep() + displayReconnected() while suspended waits until wake()
    automation.sleep()
    automation.displayReconnected()
    check(automation.suspended &&
          automation.nextAction(desiredMovie: false, movie: false, restorePending: false) == nil,
          "reconnect during system sleep stays suspended until wake")
    automation.wake()
    check(automation.nextAction(desiredMovie: false, movie: false, restorePending: false) == .recover,
          "wake after reconnect while sleeping triggers recovery")
    automation.recovered(generation: automation.generation)

    // 5. manualOverride cleared on displayDisconnected() / displayReconnected()
    automation.takeManualControl()
    check(automation.manualOverride, "manualOverride active before disconnect")
    automation.displayDisconnected()
    check(!automation.manualOverride, "displayDisconnected clears manualOverride")
    automation.takeManualControl()
    automation.displayReconnected()
    check(!automation.manualOverride, "displayReconnected clears manualOverride")
    automation.recovered(generation: automation.generation)

    // 6. verifyDaily() checks
    display.readFailures = 0
    display.value = 30
    display.writes.removeAll()
    check((try? restarted.verifyDaily()) == 30 && display.writes.isEmpty && !restarted.restorePending,
          "verifyDaily is a no-op read when brightness already matches daily")
    display.value = 100
    display.writes.removeAll()
    check((try? restarted.verifyDaily()) == 30 && display.value == 30 && display.writes == [30] && !restarted.restorePending,
          "verifyDaily restores daily brightness when monitor drifts back to 100")
    display.value = 100
    display.writeFailures = 1
    check((try? restarted.verifyDaily()) == nil && restarted.restorePending,
          "failed verifyDaily write retains restorePending marker")
    check((try? restarted.verifyDaily()) == 30 && !restarted.restorePending,
          "subsequent verifyDaily clears restorePending after successful write")

    // 7. DisplayReconfigPolicy.evaluate(...) checks
    let targetID: CGDirectDisplayID = 3
    let otherID: CGDirectDisplayID = 34
    check(DisplayReconfigPolicy.evaluate(
        eventDisplay: targetID, flags: [.removeFlag],
        previousTargetID: targetID, currentTargetID: nil, recoveringAfterWakeOrReconnect: false
    ) == .disconnected, "target remove triggers disconnected")
    check(DisplayReconfigPolicy.evaluate(
        eventDisplay: otherID, flags: [.addFlag],
        previousTargetID: nil, currentTargetID: nil, recoveringAfterWakeOrReconnect: false
    ) == .none, "unrelated display event while disconnected is ignored")
    check(DisplayReconfigPolicy.evaluate(
        eventDisplay: targetID, flags: [.addFlag, .enabledFlag],
        previousTargetID: nil, currentTargetID: targetID, recoveringAfterWakeOrReconnect: false
    ) == .reconnected(targetID), "target add/enable after disconnect triggers reconnected")
    check(DisplayReconfigPolicy.evaluate(
        eventDisplay: otherID, flags: [.disabledFlag],
        previousTargetID: nil, currentTargetID: targetID, recoveringAfterWakeOrReconnect: false
    ) == .reconnected(targetID), "virtual display disable coinciding with target appearance triggers reconnected")
    check(DisplayReconfigPolicy.evaluate(
        eventDisplay: targetID, flags: [.setModeFlag],
        previousTargetID: targetID, currentTargetID: targetID, recoveringAfterWakeOrReconnect: true
    ) == .delayRecovery, "target setModeFlag during active recovery delays recovery")
    check(DisplayReconfigPolicy.evaluate(
        eventDisplay: otherID, flags: [.setModeFlag],
        previousTargetID: targetID, currentTargetID: targetID, recoveringAfterWakeOrReconnect: false
    ) == .none, "unrelated display event while steady is ignored")
    check(DisplayReconfigPolicy.evaluate(
        eventDisplay: targetID, flags: [.removeFlag, .addFlag],
        previousTargetID: targetID, currentTargetID: targetID, recoveringAfterWakeOrReconnect: false
    ) == .reconnected(targetID), "fast remove+reconnect while target stays online triggers reconnected")
}

private final class TestVolumeHardware: VolumeHardware {
    var state = VolumeState(level: 60, muted: false)
    var failNextRead = false
    var failNextWrite = false
    var calls: [(level: Int?, muted: Bool?)] = []

    func volumeState() throws -> VolumeState {
        if failNextRead {
            failNextRead = false
            throw DisplayError.unavailable("volume read failed")
        }
        return state
    }

    func applyVolume(level: Int?, muted: Bool?) throws -> VolumeState {
        calls.append((level, muted))
        if failNextWrite {
            failNextWrite = false
            throw DisplayError.unavailable("volume write failed")
        }
        if let level { state.level = level }
        if let muted { state.muted = muted }
        return state
    }
}

private func runVolumeSelfTests(check: (Bool, String) -> Void) {
    // VolumeLogic.nextState
    let s1 = VolumeLogic.nextState(from: VolumeState(level: 98, muted: false), command: .stepUp(5), lastNonZeroLevel: 30)
    check(s1.state == VolumeState(level: 100, muted: false) && s1.lastNonZeroLevel == 100, "stepUp clamps to 100")

    let s2 = VolumeLogic.nextState(from: VolumeState(level: 3, muted: false), command: .stepDown(5), lastNonZeroLevel: 30)
    check(s2.state == VolumeState(level: 0, muted: false) && s2.lastNonZeroLevel == 3, "stepDown clamps to 0 without muting")

    let s3 = VolumeLogic.nextState(from: VolumeState(level: 50, muted: false), command: .stepUp(1), lastNonZeroLevel: 30)
    check(s3.state == VolumeState(level: 51, muted: false), "fine stepUp adds 1")

    let s4 = VolumeLogic.nextState(from: VolumeState(level: 40, muted: true), command: .stepUp(5), lastNonZeroLevel: 40)
    check(s4.state == VolumeState(level: 45, muted: false), "stepUp unmutes")

    let s5 = VolumeLogic.nextState(from: VolumeState(level: 40, muted: true), command: .stepDown(5), lastNonZeroLevel: 40)
    check(s5.state == VolumeState(level: 35, muted: false), "stepDown to non-zero unmutes")

    let s6 = VolumeLogic.nextState(from: VolumeState(level: 40, muted: false), command: .toggleMute, lastNonZeroLevel: 30)
    check(s6.state == VolumeState(level: 40, muted: true) && s6.lastNonZeroLevel == 40, "toggleMute preserves level")

    let s7 = VolumeLogic.nextState(from: VolumeState(level: 0, muted: true), command: .toggleMute, lastNonZeroLevel: 42)
    check(s7.state == VolumeState(level: 42, muted: false), "unmuting from level 0 restores lastNonZeroLevel")

    let s8 = VolumeLogic.nextState(from: VolumeState(level: 40, muted: true), command: .setLevel(0), lastNonZeroLevel: 40)
    check(s8.state == VolumeState(level: 0, muted: true), "setLevel(0) preserves mute flag")

    let s9 = VolumeLogic.nextState(from: VolumeState(level: 40, muted: true), command: .setLevel(25), lastNonZeroLevel: 40)
    check(s9.state == VolumeState(level: 25, muted: false) && s9.lastNonZeroLevel == 25, "setLevel(>0) unmutes")

    let s10 = VolumeLogic.nextState(from: VolumeState(level: 0, muted: true), command: .setMuted(false), lastNonZeroLevel: 35)
    check(s10.state == VolumeState(level: 35, muted: false), "setMuted(false) from 0 restores lastNonZeroLevel")

    // VolumeLogic.hardwareDiff and VolumeController
    let diffNone = VolumeLogic.hardwareDiff(from: VolumeState(level: 50, muted: false), to: VolumeState(level: 50, muted: false))
    check(diffNone.level == nil && diffNone.muted == nil, "hardwareDiff skips unchanged fields")
    let diffLevel = VolumeLogic.hardwareDiff(from: VolumeState(level: 50, muted: false), to: VolumeState(level: 55, muted: false))
    check(diffLevel.level == 55 && diffLevel.muted == nil, "hardwareDiff isolates level change")

    let hw = TestVolumeHardware()
    let ctrl = VolumeController(display: hw)
    check((try? ctrl.readAndApply(commands: [.stepDown(5), .stepDown(5)])) == VolumeState(level: 50, muted: false),
          "cold-start readAndApply folds queued commands")
    check(hw.calls.count == 1 && hw.calls[0].level == 50 && hw.calls[0].muted == nil,
          "cold-start readAndApply writes only changed level")

    hw.calls.removeAll()
    check((try? ctrl.apply(target: VolumeState(level: 50, muted: false))) == VolumeState(level: 50, muted: false) && hw.calls.isEmpty,
          "no-op apply skips hardware write")

    hw.failNextWrite = true
    check((try? ctrl.apply(target: VolumeState(level: 50, muted: true))) == nil && ctrl.lastConfirmed == VolumeState(level: 50, muted: false),
          "failed write preserves previous lastConfirmed state")

    // AudioOutputMonitor.isTargetMonitorAudio
    let targetDP = AudioDeviceInfo(name: "LS27A600U", uid: "4C2D7471-0000-0000-0000-000000000000",
                                   transport: kAudioDeviceTransportTypeDisplayPort, hasSettableVolume: false)
    let targetHDMI = AudioDeviceInfo(name: "Samsung Monitor", uid: "4C2D7471-1234",
                                     transport: kAudioDeviceTransportTypeHDMI, hasSettableVolume: false)
    let builtIn = AudioDeviceInfo(name: "Mac mini扬声器", uid: "BuiltInSpeakerDevice",
                                  transport: kAudioDeviceTransportTypeBuiltIn, hasSettableVolume: true)
    let settableDP = AudioDeviceInfo(name: "LS27A600U", uid: "4C2D7471-0000",
                                     transport: kAudioDeviceTransportTypeDisplayPort, hasSettableVolume: true)
    let otherDP = AudioDeviceInfo(name: "Dell U2723QE", uid: "10AC41A8-0000",
                                  transport: kAudioDeviceTransportTypeDisplayPort, hasSettableVolume: false)
    check(AudioOutputMonitor.isTargetMonitorAudio(targetDP), "matches LS27A600U DisplayPort without native volume")
    check(AudioOutputMonitor.isTargetMonitorAudio(targetHDMI), "matches LS27A600U HDMI by UID prefix")
    check(!AudioOutputMonitor.isTargetMonitorAudio(builtIn), "ignores built-in speaker")
    check(!AudioOutputMonitor.isTargetMonitorAudio(settableDP), "ignores display audio that macOS can already control")
    check(!AudioOutputMonitor.isTargetMonitorAudio(otherDP), "ignores other monitors")

    // MediaKeyTap.decodeMediaKey
    func mediaData1(_ keyCode: Int, isDown: Bool, isRepeat: Bool = false) -> Int {
        let state = isDown ? 0x0A : 0x0B
        let flags = (state << 8) | (isRepeat ? 0x01 : 0x00)
        return (keyCode << 16) | flags
    }
    let upDown = MediaKeyTap.decodeMediaKey(subtype: 8, data1: mediaData1(0, isDown: true), modifierFlags: [])
    check(upDown?.key == .volumeUp && upDown?.isDown == true && upDown?.isRepeat == false && upDown?.fine == false,
          "decodes SOUND_UP keyDown")
    let downUp = MediaKeyTap.decodeMediaKey(subtype: 8, data1: mediaData1(1, isDown: false, isRepeat: true), modifierFlags: [])
    check(downUp?.key == .volumeDown && downUp?.isDown == false && downUp?.isRepeat == true,
          "decodes SOUND_DOWN keyUp")
    let muteFine = MediaKeyTap.decodeMediaKey(subtype: 8, data1: mediaData1(7, isDown: true), modifierFlags: [.option, .shift])
    check(muteFine?.key == .mute && muteFine?.isDown == true && muteFine?.fine == true,
          "decodes MUTE with Option+Shift fine modifier")
    check(MediaKeyTap.decodeMediaKey(subtype: 8, data1: mediaData1(0, isDown: true), modifierFlags: [.option]) == nil,
          "ignores Option+Volume to preserve Sound Settings shortcut")
    check(MediaKeyTap.decodeMediaKey(subtype: 8, data1: mediaData1(0, isDown: true), modifierFlags: [.command]) == nil,
          "ignores Command+Volume")
    check(MediaKeyTap.decodeMediaKey(subtype: 8, data1: mediaData1(0, isDown: true), modifierFlags: [.control]) == nil,
          "ignores Control+Volume")
    check(MediaKeyTap.decodeMediaKey(subtype: 8, data1: mediaData1(16, isDown: true), modifierFlags: []) == nil,
          "ignores Play/Pause media key")
    check(MediaKeyTap.decodeMediaKey(subtype: 7, data1: mediaData1(0, isDown: true), modifierFlags: []) == nil,
          "ignores non-aux subtype")

    // VolumeSessionState rapid keypress regression tests
    var session = VolumeSessionState()
    session.recordExternalRead(VolumeState(level: 50, muted: false))
    check(session.enqueue(.stepUp(5)) == VolumeState(level: 55, muted: false), "first F12 raises 50->55")
    check(session.takeNextWork() == .target(VolumeState(level: 55, muted: false)), "flush takes 55 in-flight")
    check(session.takeNextWork() == nil, "does not double-flush while applying")
    // Rapid presses while 55 is still in flight on hardwareQueue:
    check(session.enqueue(.stepUp(5)) == VolumeState(level: 60, muted: false), "in-flight press 2 advances to 60, not 55")
    check(session.enqueue(.stepUp(5)) == VolumeState(level: 65, muted: false), "in-flight press 3 advances to 65")
    session.completeWork(confirmed: VolumeState(level: 55, muted: false))
    check(session.effective == VolumeState(level: 65, muted: false), "completion of 55 never reverts HUD to 55")
    check(session.takeNextWork() == .target(VolumeState(level: 65, muted: false)), "next flush targets 65")
    check(session.enqueue(.stepUp(5)) == VolumeState(level: 70, muted: false), "next in-flight press advances 65->70")
    session.completeWork(confirmed: VolumeState(level: 65, muted: false))
    check(session.takeNextWork() == .target(VolumeState(level: 70, muted: false)), "final flush targets 70")
    session.completeWork(confirmed: VolumeState(level: 70, muted: false))
    check(session.effective == VolumeState(level: 70, muted: false) && !session.hasPendingWork, "settles at 70")

    // Rapid F11 downward presses while in flight:
    check(session.enqueue(.stepDown(5)) == VolumeState(level: 65, muted: false), "first F11 lowers 70->65")
    _ = session.takeNextWork()
    check(session.enqueue(.stepDown(5)) == VolumeState(level: 60, muted: false), "in-flight F11 lowers 65->60")
    check(session.enqueue(.stepDown(5)) == VolumeState(level: 55, muted: false), "in-flight F11 lowers 60->55")
    // External read ignored while applying/pending:
    session.recordExternalRead(VolumeState(level: 99, muted: false))
    check(session.effective == VolumeState(level: 55, muted: false), "external read ignored while work pending")
    // Failed write preserves queued pending target:
    session.completeWork(confirmed: nil)
    check(session.effective == VolumeState(level: 55, muted: false), "failed in-flight write keeps queued pending 55")
    check(session.takeNextWork() == .target(VolumeState(level: 55, muted: false)), "retries queued 55")
    session.completeWork(confirmed: VolumeState(level: 55, muted: false))
    session.recordExternalRead(VolumeState(level: 58, muted: false))
    check(session.effective == VolumeState(level: 58, muted: false), "external read applies once idle")
}

private func runPopoverSelfTests(check: (Bool, String) -> Void) {
    _ = NSApplication.shared

    let base = PopoverSnapshot(
        displayConnected: true, suspended: false, enabled: true, movie: false,
        applying: false, manualOverride: false, brightness: 30, dailyBrightness: 30,
        volume: 60, muted: false, volumeKeysEnabled: true, volumeKeysActive: true,
        accessibilityGranted: true, isTargetAudioOutput: true, targetAudioDeviceName: "LS27A600U",
        hardwareError: nil, volumeError: nil, bridgeError: nil
    )

    // Status badge derivations
    check(base.statusBadge.text == "日常" && base.statusBadge.style == .normal, "normal badge")
    var s = base; s.movie = true
    check(s.statusBadge.text == "观影中" && s.statusBadge.style == .movie, "movie badge")
    s = base; s.manualOverride = true
    check(s.statusBadge.text == "手动优先" && s.statusBadge.style == .manual, "manualOverride badge")
    s = base; s.applying = true
    check(s.statusBadge.text == "调整中…" && s.statusBadge.style == .normal, "applying badge")
    s = base; s.hardwareError = "DDC failed"
    check(s.statusBadge.text == "连接异常" && s.statusBadge.style == .warning, "hardwareError badge")
    s = base; s.suspended = true
    check(s.statusBadge.text == "已休眠" && s.statusBadge.style == .muted, "suspended badge")
    s = base; s.displayConnected = false
    check(s.statusBadge.text == "未连接" && s.statusBadge.style == .warning, "disconnected badge")

    // Restore brightness chip visibility
    check(!base.showRestoreBrightnessChip, "restore chip hidden when daily matches")
    s = base; s.brightness = 50
    check(s.showRestoreBrightnessChip, "restore chip shown when brightness differs from daily")
    s = base; s.movie = true
    check(s.showRestoreBrightnessChip, "restore chip shown during movie")
    s = base; s.manualOverride = true
    check(s.showRestoreBrightnessChip, "restore chip shown during manualOverride")
    s = base; s.manualOverride = true; s.suspended = true
    check(!s.showRestoreBrightnessChip, "restore chip hidden when suspended")

    // Accessibility banner and volume keys subtitle
    check(!base.showAccessibilityBanner && base.volumeKeysSubtitle == "已接管", "active volume keys state")
    s = base; s.isTargetAudioOutput = false; s.volumeKeysActive = false
    check(s.volumeKeysSubtitle == "当前非显示器", "non-monitor audio output subtitle")
    s = base; s.accessibilityGranted = false; s.volumeKeysActive = false
    check(s.showAccessibilityBanner && s.volumeKeysSubtitle == "需开启权限", "missing accessibility state")
    s = base; s.volumeKeysEnabled = false; s.accessibilityGranted = false
    check(!s.showAccessibilityBanner && s.volumeKeysSubtitle == "已关闭", "disabled volume keys hides banner")

    // DisplayPopoverController layout sizing
    let controller = DisplayPopoverController()
    var lastSize: NSSize = .zero
    controller.onPreferredSizeChange = { lastSize = $0 }
    _ = controller.view
    controller.apply(base)
    let normalHeight = lastSize.height
    check(lastSize.width == 300 && (180...310).contains(normalHeight),
          "compact normal popover size (\(lastSize.width)x\(normalHeight))")

    var withBanners = base
    withBanners.accessibilityGranted = false
    withBanners.volumeKeysActive = false
    withBanners.hardwareError = "显示器暂时无响应，将自动重试"
    controller.apply(withBanners)
    let expandedHeight = lastSize.height
    check(expandedHeight > normalHeight && expandedHeight < 440,
          "banners expand popover cleanly (\(expandedHeight))")

    controller.apply(base)
    check(lastSize.height == normalHeight, "clearing banners collapses height back to normal")

    // AccessibilityGuideController & DraggableAppIconView
    let dragView = DraggableAppIconView()
    check(!dragView.mouseDownCanMoveWindow, "draggable app icon must not drag the window")
    let guideController = AccessibilityGuideController()
    _ = guideController.view
    guideController.setTrusted(false)
    guideController.view.layoutSubtreeIfNeeded()
    let guideSize = guideController.view.fittingSize
    check(guideSize.width == AccessibilityGuideController.guideWidth && (240...380).contains(guideSize.height),
          "accessibility guide fits cleanly (\(guideSize.width)x\(guideSize.height))")
    guideController.setTrusted(true)
    guideController.view.layoutSubtreeIfNeeded()
    check(guideController.view.fittingSize.width == AccessibilityGuideController.guideWidth,
          "accessibility guide preserves width when granted")
}
