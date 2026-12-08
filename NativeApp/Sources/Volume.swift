import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio
import Foundation

struct VolumeState: Equatable {
    var level: Int
    var muted: Bool
}

enum VolumeCommand: Equatable {
    case stepUp(Int)
    case stepDown(Int)
    case toggleMute
    case setLevel(Int)
    case setMuted(Bool)
}

protocol VolumeHardware {
    func volumeState() throws -> VolumeState
    func applyVolume(level: Int?, muted: Bool?) throws -> VolumeState
}

extension DisplayDDC: VolumeHardware {}

enum VolumeLogic {
    static let defaultStep = 5
    static let fineStep = 1

    static func nextState(from current: VolumeState, command: VolumeCommand,
                          lastNonZeroLevel: Int) -> (state: VolumeState, lastNonZeroLevel: Int) {
        let clampedLast = max(1, min(100, lastNonZeroLevel))
        let remembered = current.level > 0 ? min(100, current.level) : clampedLast
        switch command {
        case .stepUp(let step):
            let nextLevel = min(100, max(0, current.level + max(0, step)))
            return (VolumeState(level: nextLevel, muted: false), nextLevel > 0 ? nextLevel : remembered)
        case .stepDown(let step):
            let nextLevel = max(0, min(100, current.level - max(0, step)))
            let nextMuted = nextLevel == 0 ? current.muted : false
            return (VolumeState(level: nextLevel, muted: nextMuted), nextLevel > 0 ? nextLevel : remembered)
        case .toggleMute:
            if current.muted {
                let nextLevel = current.level == 0 ? remembered : min(100, current.level)
                return (VolumeState(level: nextLevel, muted: false), nextLevel)
            } else {
                return (VolumeState(level: min(100, max(0, current.level)), muted: true), remembered)
            }
        case .setLevel(let raw):
            let clamped = max(0, min(100, raw))
            if clamped > 0 {
                return (VolumeState(level: clamped, muted: false), clamped)
            } else {
                return (VolumeState(level: 0, muted: current.muted), remembered)
            }
        case .setMuted(let muted):
            if !muted && current.level == 0 {
                return (VolumeState(level: remembered, muted: false), remembered)
            }
            return (VolumeState(level: min(100, max(0, current.level)), muted: muted), remembered)
        }
    }

    static func hardwareDiff(from previous: VolumeState?, to target: VolumeState) -> (level: Int?, muted: Bool?) {
        guard let previous else { return (target.level, target.muted) }
        return (
            level: previous.level == target.level ? nil : target.level,
            muted: previous.muted == target.muted ? nil : target.muted
        )
    }
}

final class VolumeController {
    private let display: VolumeHardware
    private(set) var lastConfirmed: VolumeState?
    private(set) var lastNonZeroLevel = 30

    init(display: VolumeHardware) {
        self.display = display
    }

    func readCurrent() throws -> VolumeState {
        let state = try display.volumeState()
        recordConfirmed(state)
        return state
    }

    func apply(target: VolumeState) throws -> VolumeState {
        let diff = VolumeLogic.hardwareDiff(from: lastConfirmed, to: target)
        if diff.level == nil && diff.muted == nil, let lastConfirmed {
            return lastConfirmed
        }
        let confirmed = try display.applyVolume(level: diff.level, muted: diff.muted)
        recordConfirmed(confirmed)
        return confirmed
    }

    func readAndApply(commands: [VolumeCommand]) throws -> VolumeState {
        let current = try display.volumeState()
        recordConfirmed(current)
        var target = current
        var remembered = lastNonZeroLevel
        for cmd in commands {
            let next = VolumeLogic.nextState(from: target, command: cmd, lastNonZeroLevel: remembered)
            target = next.state
            remembered = next.lastNonZeroLevel
        }
        lastNonZeroLevel = remembered
        let diff = VolumeLogic.hardwareDiff(from: current, to: target)
        if diff.level == nil && diff.muted == nil {
            return current
        }
        let confirmed = try display.applyVolume(level: diff.level, muted: diff.muted)
        recordConfirmed(confirmed)
        return confirmed
    }

    private func recordConfirmed(_ state: VolumeState) {
        lastConfirmed = state
        if state.level > 0 {
            lastNonZeroLevel = min(100, state.level)
        }
    }
}

struct VolumeSessionState {
    enum FlushWork: Equatable {
        case target(VolumeState)
        case commands([VolumeCommand])
    }

    private(set) var confirmed: VolumeState?
    private(set) var inFlight: VolumeState?
    private(set) var pending: VolumeState?
    private(set) var pendingCommands: [VolumeCommand] = []
    private(set) var isApplying = false
    private(set) var lastNonZeroLevel = 30

    var effective: VolumeState? { pending ?? inFlight ?? confirmed }
    var hasPendingWork: Bool { pending != nil || !pendingCommands.isEmpty }

    mutating func enqueue(_ command: VolumeCommand) -> VolumeState? {
        if let base = effective {
            let next = VolumeLogic.nextState(from: base, command: command, lastNonZeroLevel: lastNonZeroLevel)
            pending = next.state
            lastNonZeroLevel = next.lastNonZeroLevel
            pendingCommands.removeAll()
            return next.state
        } else {
            pendingCommands.append(command)
            return nil
        }
    }

    mutating func takeNextWork() -> FlushWork? {
        guard !isApplying else { return nil }
        if let target = pending {
            pending = nil
            pendingCommands.removeAll()
            inFlight = target
            isApplying = true
            return .target(target)
        } else if !pendingCommands.isEmpty {
            let cmds = pendingCommands
            pendingCommands.removeAll()
            isApplying = true
            return .commands(cmds)
        }
        return nil
    }

    mutating func completeWork(confirmed state: VolumeState?) {
        isApplying = false
        inFlight = nil
        if let state {
            confirmed = state
            if state.level > 0 {
                lastNonZeroLevel = min(100, state.level)
            }
        }
    }

    mutating func recordExternalRead(_ state: VolumeState) {
        guard !isApplying, !hasPendingWork else { return }
        confirmed = state
        if state.level > 0 {
            lastNonZeroLevel = min(100, state.level)
        }
    }
}

struct AudioDeviceInfo: Equatable {
    let name: String
    let uid: String
    let transport: UInt32
    let hasSettableVolume: Bool
}

final class AudioOutputMonitor {
    var onChange: ((AudioDeviceInfo?, Bool) -> Void)?
    private var listenerBlock: AudioObjectPropertyListenerBlock?

    static func isTargetMonitorAudio(_ info: AudioDeviceInfo) -> Bool {
        let validTransport = info.transport == kAudioDeviceTransportTypeDisplayPort ||
                             info.transport == kAudioDeviceTransportTypeHDMI
        let matchesName = !TargetDisplayProfile.audioDeviceNameKeyword.isEmpty &&
                          info.name.localizedCaseInsensitiveContains(TargetDisplayProfile.audioDeviceNameKeyword)
        let matchesUID = !TargetDisplayProfile.audioDeviceUIDPrefix.isEmpty &&
                         info.uid.uppercased().hasPrefix(TargetDisplayProfile.audioDeviceUIDPrefix.uppercased())
        return validTransport && !info.hasSettableVolume && (matchesName || matchesUID)
    }

    func start() {
        stop()
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            let info = self.currentDefaultOutput()
            let isTarget = info.map(Self.isTargetMonitorAudio) ?? false
            self.onChange?(info, isTarget)
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
        if status == noErr {
            listenerBlock = block
        }
    }

    func stop() {
        guard let block = listenerBlock else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
        listenerBlock = nil
    }

    deinit {
        stop()
    }

    func currentDefaultOutput() -> AudioDeviceInfo? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &address, 0, nil, &size, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown else {
            return nil
        }
        let name = stringProperty(deviceID, selector: kAudioObjectPropertyName) ?? ""
        let uid = stringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID) ?? ""
        var transport: UInt32 = 0
        var tSize = UInt32(MemoryLayout<UInt32>.size)
        var tAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyData(deviceID, &tAddr, 0, nil, &tSize, &transport)
        let settable = deviceHasSettableVolume(deviceID)
        return AudioDeviceInfo(name: name, uid: uid, transport: transport, hasSettableVolume: settable)
    }

    private func stringProperty(_ deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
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

    private func deviceHasSettableVolume(_ deviceID: AudioDeviceID) -> Bool {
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
}

enum MediaVolumeKey: Equatable {
    case volumeUp
    case volumeDown
    case mute
}

final class MediaKeyTap {
    var shouldIntercept: () -> Bool = { false }
    var onVolumeKey: ((MediaVolumeKey, Bool) -> Void)?

    private var machPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    var isRunning: Bool { machPort != nil }

    static var isAccessibilityTrusted: Bool { AXIsProcessTrusted() }

    static func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func decodeMediaKey(
        subtype: Int16,
        data1: Int,
        modifierFlags: NSEvent.ModifierFlags
    ) -> (key: MediaVolumeKey, isDown: Bool, isRepeat: Bool, fine: Bool)? {
        guard subtype == 8 else { return nil } // NX_SUBTYPE_AUX_CONTROL_BUTTONS
        let keyCode = (data1 & 0xFFFF0000) >> 16
        let keyFlags = data1 & 0x0000FFFF
        let keyState = (keyFlags & 0xFF00) >> 8
        let isRepeat = (keyFlags & 0x01) != 0

        guard keyState == 0x0A || keyState == 0x0B else { return nil }
        let isDown = (keyState == 0x0A)

        let key: MediaVolumeKey
        switch keyCode {
        case 0: key = .volumeUp    // NX_KEYTYPE_SOUND_UP
        case 1: key = .volumeDown  // NX_KEYTYPE_SOUND_DOWN
        case 7: key = .mute        // NX_KEYTYPE_MUTE
        default: return nil
        }

        if modifierFlags.contains(.command) || modifierFlags.contains(.control) {
            return nil
        }
        let hasOption = modifierFlags.contains(.option)
        let hasShift = modifierFlags.contains(.shift)
        if hasOption && !hasShift {
            return nil // Preserve Option+Volume opening Sound Settings.
        }
        let fine = hasOption && hasShift
        return (key, isDown, isRepeat, fine)
    }

    @discardableResult
    func start() -> Bool {
        if machPort != nil { return true }
        guard Self.isAccessibilityTrusted else { return false }
        let mask = CGEventMask(1 << 14) // NX_SYSDEFINED
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<MediaKeyTap>.fromOpaque(userInfo).takeUnretainedValue()
            return tap.handleEvent(type: type, event: event)
        }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        machPort = port
        runLoopSource = source
        return true
    }

    func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let port = machPort {
            CFMachPortInvalidate(port)
            machPort = nil
        }
    }

    deinit {
        stop()
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port = machPort { CGEvent.tapEnable(tap: port, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard shouldIntercept(),
              let nsEvent = NSEvent(cgEvent: event),
              let decoded = Self.decodeMediaKey(
                subtype: nsEvent.subtype.rawValue,
                data1: nsEvent.data1,
                modifierFlags: nsEvent.modifierFlags
              ) else {
            return Unmanaged.passUnretained(event)
        }
        if decoded.isDown {
            if !(decoded.key == .mute && decoded.isRepeat) {
                onVolumeKey?(decoded.key, decoded.fine)
            }
        }
        return nil // Consume both keyDown and keyUp so macOS does not show the disabled OSD.
    }
}

final class VolumeHUD {
    private var panel: NSPanel?
    private var iconView: NSImageView?
    private var valueLabel: NSTextField?
    private var segments: [NSView] = []
    private var hideTimer: Timer?

    func show(state: VolumeState, targetDisplayID: CGDirectDisplayID?) {
        let panel = ensurePanel()
        let wasVisible = panel.isVisible && panel.alphaValue > 0.05
        position(panel, targetDisplayID: targetDisplayID)
        updateContents(state, on: panel)
        hideTimer?.invalidate()
        if !wasVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.10
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
        hideTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in
            self?.fadeOut()
        }
    }

    func hide() {
        hideTimer?.invalidate()
        hideTimer = nil
        panel?.orderOut(nil)
    }

    private func fadeOut() {
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak panel] in
            if let panel, panel.alphaValue == 0 {
                panel.orderOut(nil)
            }
        })
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let width: CGFloat = 324
        let height: CGFloat = 62
        let created = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.isFloatingPanel = true
        created.ignoresMouseEvents = true
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) - 1)
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle, .stationary]

        let contentHolder = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))

        let icon = NSImageView(frame: NSRect(x: 18, y: 17, width: 34, height: 28))
        icon.imageScaling = .scaleNone
        icon.imageAlignment = .alignCenter
        contentHolder.addSubview(icon)
        iconView = icon

        let segmentCount = 16
        let segWidth: CGFloat = 10.5
        let segHeight: CGFloat = 5
        let gap: CGFloat = 2.5
        let startX: CGFloat = 58
        let segY = (height - segHeight) / 2
        var createdSegments: [NSView] = []
        for idx in 0..<segmentCount {
            let seg = NSView(frame: NSRect(x: startX + CGFloat(idx) * (segWidth + gap), y: segY, width: segWidth, height: segHeight))
            seg.wantsLayer = true
            seg.layer?.cornerRadius = segHeight / 2
            contentHolder.addSubview(seg)
            createdSegments.append(seg)
        }
        segments = createdSegments

        let label = NSTextField(labelWithString: "")
        label.frame = NSRect(x: 270, y: 22, width: 36, height: 18)
        label.alignment = .right
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        contentHolder.addSubview(label)
        valueLabel = label

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
            glass.style = .regular
            glass.cornerRadius = height / 2
            glass.contentView = contentHolder
            created.contentView = glass
        } else {
            let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
            effect.material = .hudWindow
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = height / 2
            effect.layer?.masksToBounds = true
            effect.addSubview(contentHolder)
            created.contentView = effect
        }

        panel = created
        return created
    }

    private func updateContents(_ state: VolumeState, on panel: NSPanel) {
        let isDark = panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let isMutedOrZero = state.muted || state.level == 0
        let config = NSImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
        if isMutedOrZero {
            iconView?.image = NSImage(systemSymbolName: "speaker.slash.fill", accessibilityDescription: "显示器静音")?
                .withSymbolConfiguration(config)
        } else {
            iconView?.image = NSImage(systemSymbolName: "speaker.wave.3.fill",
                                      variableValue: Double(state.level) / 100.0,
                                      accessibilityDescription: "显示器音量")?
                .withSymbolConfiguration(config)
        }
        if isDark {
            iconView?.contentTintColor = NSColor.white.withAlphaComponent(isMutedOrZero ? 0.55 : 0.95)
        } else {
            iconView?.contentTintColor = isMutedOrZero ? NSColor.secondaryLabelColor : NSColor(white: 0.24, alpha: 0.88)
        }

        valueLabel?.stringValue = state.muted ? "静音" : "\(state.level)%"
        valueLabel?.textColor = isDark
            ? NSColor.white.withAlphaComponent(0.75)
            : NSColor(white: 0.28, alpha: 0.80)

        let activeCount: Int
        if isMutedOrZero {
            activeCount = 0
        } else {
            activeCount = max(1, Int(ceil(Double(state.level) / 100.0 * Double(segments.count))))
        }
        let activeColor = (isDark
            ? NSColor.white.withAlphaComponent(0.95)
            : NSColor.controlAccentColor.withAlphaComponent(0.92)).cgColor
        let inactiveColor = (isDark
            ? NSColor.white.withAlphaComponent(0.24)
            : NSColor.black.withAlphaComponent(0.14)).cgColor

        for (idx, seg) in segments.enumerated() {
            seg.layer?.backgroundColor = (idx < activeCount) ? activeColor : inactiveColor
        }
    }

    private func position(_ panel: NSPanel, targetDisplayID: CGDirectDisplayID?) {
        let screen: NSScreen?
        if let targetDisplayID {
            screen = NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == targetDisplayID
            } ?? NSScreen.main ?? NSScreen.screens.first
        } else {
            screen = NSScreen.main ?? NSScreen.screens.first
        }
        guard let screen else { return }
        let frame = screen.visibleFrame
        let size = panel.frame.size
        let x = frame.maxX - size.width - 16
        let y = frame.maxY - size.height - 12
        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }
}
