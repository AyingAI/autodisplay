import AppKit
import CoreGraphics
import Foundation
import Security

struct BrowserPairing: Codable {
    let browser: String
    let token: String
}

final class AutoDisplayApp: NSObject, NSApplicationDelegate {
    private let defaults = UserDefaults.standard
    private let brightness = BrightnessController(display: DisplayDDC(), defaults: .standard)
    private let volume = VolumeController(display: DisplayDDC())
    private let audioMonitor = AudioOutputMonitor()
    private let mediaKeyTap = MediaKeyTap()
    private let volumeHUD = VolumeHUD()
    private let accessibilityGuide = AccessibilityGuideWindow()
    private let controlPanel = DisplayControlPanel()
    private var popoverController: DisplayPopoverController { controlPanel.controller }
    private let hardwareQueue = DispatchQueue(label: "local.autodisplay.hardware")
    private var statusItem: NSStatusItem!
    private var timer: Timer?
    private var bridge: BrowserBridge!
    private var pairings: [String: BrowserPairing] = [:]
    private var pulses: [String: BrowserPulse] = [:]
    private var pendingPair: (browser: String, expires: Date)?
    private var enabled = true
    private var dailyBrightness = 30
    private var currentBrightness: Int?
    private var movie = false
    private var applying = false
    private var automation = BrightnessAutomation()
    private var pendingManualBrightness: Int?
    private var volumeSession = VolumeSessionState()
    private var volumeDebounceTimer: Timer?
    private var volumeKeysEnabled = true
    private var isTargetAudioOutput = false
    private var targetAudioDeviceName: String?
    private var accessibilityGranted = false
    private var volumeError: String?
    private var terminating = false
    private var desiredMovie = false
    private var lastCandidate = false
    private var candidateSince = Date()
    private var retryAfter = Date.distantPast
    private var hardwareError: String?
    private var bridgeError: String?
    private var signalSources: [DispatchSourceSignal] = []
    private var tickCount = 0
    private var outsideClickMonitor: Any?
    private var escapeKeyMonitor: Any?
    private var isShowingMoreMenu = false
    private var lastConnectedDisplayID: CGDirectDisplayID?
    private var displayReconfigRegistered = false
    private var recoveryFailureCount = 0
    private var postRecoveryCheckTimer: Timer?

    private static let displayReconfigurationCallback: CGDisplayReconfigurationCallBack = { display, flags, userInfo in
        guard !flags.contains(.beginConfigurationFlag), let userInfo else { return }
        let app = Unmanaged<AutoDisplayApp>.fromOpaque(userInfo).takeUnretainedValue()
        DispatchQueue.main.async { [weak app] in
            app?.handleDisplayReconfiguration(display: display, flags: flags)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSLog("AutoDisplay menu bar starting")
        NSApp.setActivationPolicy(.accessory)
        enabled = defaults.object(forKey: "enabled") as? Bool ?? true
        volumeKeysEnabled = defaults.object(forKey: "volumeKeysEnabled") as? Bool ?? true
        dailyBrightness = brightness.dailyBrightness
        if let data = defaults.data(forKey: "browserPairings"),
           let saved = try? JSONDecoder().decode([String: BrowserPairing].self, from: data) { pairings = saved }
        refreshAudioOutput(notify: false)
        audioMonitor.onChange = { [weak self] info, isTarget in
            self?.updateAudioOutput(info: info, isTarget: isTarget)
        }
        audioMonitor.start()
        mediaKeyTap.shouldIntercept = { [weak self] in
            guard let self else { return false }
            return self.volumeKeysEnabled && self.isTargetAudioOutput &&
                !self.automation.suspended && !self.terminating && TargetDisplay.connected() != nil
        }
        mediaKeyTap.onVolumeKey = { [weak self] key, fine in
            self?.handleMediaKey(key, fine: fine)
        }
        syncMediaKeyTap()
        setupPopover()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "sun.max", accessibilityDescription: "AutoDisplay")
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked(_:))
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        let extensionID = ((try? String(contentsOf: Bundle.main.url(forResource: "extension-id", withExtension: "txt")!)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        bridge = BrowserBridge(extensionID: extensionID)
        bridge.onRequest = { [weak self] request in self?.handle(request) ?? .json(["error": "正在退出"], status: 503) }
        bridge.onStatus = { [weak self] error in self?.bridgeError = error; self?.refreshUI() }
        bridge.start()
        for signum in [SIGTERM, SIGINT] {
            signal(signum, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signum, queue: .main)
            source.setEventHandler {
                // AppKit waits in a nested run loop while terminating. Leave the
                // dispatch callback before starting that wait so main-queue work can finish.
                RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) }
            }
            source.resume()
            signalSources.append(source)
        }
        let pollingTimer = Timer(timeInterval: 0.75, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(pollingTimer, forMode: .common)
        timer = pollingTimer
        let initialTarget = TargetDisplay.connected()
        lastConnectedDisplayID = initialTarget?.id
        automation.setDisplayConnected(initialTarget != nil)
        let reconfigStatus = CGDisplayRegisterReconfigurationCallback(
            AutoDisplayApp.displayReconfigurationCallback,
            Unmanaged.passUnretained(self).toOpaque()
        )
        if reconfigStatus == .success {
            displayReconfigRegistered = true
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersDidChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        let workspaceNotifications = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            workspaceNotifications.addObserver(self, selector: #selector(sleeping), name: name, object: nil)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            workspaceNotifications.addObserver(self, selector: #selector(woke), name: name, object: nil)
        }
        refreshUI()
        if initialTarget != nil {
            prepareHardware()
        }
    }

    private func prepareHardware() {
        applying = true
        let generation = automation.generation
        let forceRestore = automation.restoringAfterWake
        hardwareQueue.async {
            let result = Result { try self.brightness.prepare(forceRestore: forceRestore) }
            let volResult = Result { try self.volume.readCurrent() }
            DispatchQueue.main.async {
                self.applying = false
                switch result {
                case .success(let value):
                    self.automation.recovered(generation: generation)
                    if generation == self.automation.generation {
                        self.movie = false
                        self.currentBrightness = value
                        self.hardwareError = nil
                        self.retryAfter = .distantPast
                        self.recoveryFailureCount = 0
                        NSLog("AutoDisplay prepared hardware (brightness=%d, forceRestore=%@)", value, forceRestore ? "true" : "false")
                        if forceRestore {
                            self.schedulePostRecoveryCheck(expectedGeneration: generation)
                        }
                    }
                case .failure(let error):
                    if generation == self.automation.generation {
                        self.hardwareError = error.localizedDescription
                        NSLog("AutoDisplay prepareHardware failed: %@", error.localizedDescription)
                        if self.automation.needsRecovery && self.automation.displayConnected {
                            let delays: [TimeInterval] = [2, 3, 5, 10]
                            let delay = delays[min(self.recoveryFailureCount, delays.count - 1)]
                            self.recoveryFailureCount += 1
                            self.retryAfter = Date().addingTimeInterval(delay)
                        } else {
                            self.retryAfter = Date().addingTimeInterval(10)
                        }
                    }
                }
                switch volResult {
                case .success(let vol):
                    self.volumeSession.recordExternalRead(vol)
                    self.volumeError = nil
                case .failure(let error):
                    self.volumeError = error.localizedDescription
                }
                self.refreshUI()
                self.tick()
            }
        }
    }

    private func schedulePostRecoveryCheck(expectedGeneration: Int) {
        cancelPostRecoveryCheck()
        let checkTimer = Timer(timeInterval: 3.5, repeats: false) { [weak self] _ in
            self?.runPostRecoveryCheck(expectedGeneration: expectedGeneration)
        }
        RunLoop.main.add(checkTimer, forMode: .common)
        postRecoveryCheckTimer = checkTimer
    }

    private func cancelPostRecoveryCheck() {
        postRecoveryCheckTimer?.invalidate()
        postRecoveryCheckTimer = nil
    }

    private func runPostRecoveryCheck(expectedGeneration: Int) {
        postRecoveryCheckTimer = nil
        guard !terminating, !automation.suspended, automation.displayConnected,
              !automation.needsRecovery, automation.generation == expectedGeneration,
              !applying, !movie, !desiredMovie, !automation.manualOverride,
              pendingManualBrightness == nil, TargetDisplay.connected() != nil else { return }
        applying = true
        hardwareQueue.async {
            let result = Result { try self.brightness.verifyDaily() }
            DispatchQueue.main.async {
                self.applying = false
                if expectedGeneration == self.automation.generation {
                    switch result {
                    case .success(let value):
                        if self.currentBrightness != value {
                            NSLog("AutoDisplay post-recovery verify restored brightness=%d", value)
                        }
                        self.currentBrightness = value
                        self.hardwareError = nil
                        self.retryAfter = .distantPast
                    case .failure(let error):
                        NSLog("AutoDisplay post-recovery verify failed: %@", error.localizedDescription)
                        self.hardwareError = error.localizedDescription
                        self.retryAfter = Date().addingTimeInterval(3.0)
                    }
                }
                self.refreshUI()
                self.tick()
            }
        }
    }

    private func handleDisplayReconfiguration(display: CGDirectDisplayID, flags: CGDisplayChangeSummaryFlags) {
        guard !terminating else { return }
        let event = DisplayReconfigPolicy.evaluate(
            eventDisplay: display,
            flags: flags,
            previousTargetID: lastConnectedDisplayID,
            currentTargetID: TargetDisplay.connected()?.id,
            recoveringAfterWakeOrReconnect: automation.needsRecovery && automation.restoringAfterWake
        )
        switch event {
        case .disconnected:
            handleDisplayDisconnected()
        case .reconnected(let displayID):
            handleDisplayReconnected(displayID: displayID)
        case .delayRecovery:
            retryAfter = max(retryAfter, Date().addingTimeInterval(2.0))
        case .none:
            break
        }
    }

    @objc private func screenParametersDidChange() {
        guard !terminating else { return }
        syncDisplayConnectionState()
    }

    private func syncDisplayConnectionState() {
        if let target = TargetDisplay.connected() {
            if lastConnectedDisplayID == nil || lastConnectedDisplayID != target.id {
                handleDisplayReconnected(displayID: target.id)
            }
        } else if lastConnectedDisplayID != nil {
            handleDisplayDisconnected()
        }
    }

    private func handleDisplayDisconnected() {
        NSLog("AutoDisplay target display disconnected")
        lastConnectedDisplayID = nil
        automation.displayDisconnected()
        cancelPostRecoveryCheck()
        recoveryFailureCount = 0
        hardwareError = nil
        volumeError = nil
        volumeDebounceTimer?.invalidate()
        volumeDebounceTimer = nil
        volumeHUD.hide()
        resetVideoActivity()
        refreshUI()
    }

    private func handleDisplayReconnected(displayID: CGDirectDisplayID) {
        NSLog("AutoDisplay target display reconnected (id=%u)", displayID)
        lastConnectedDisplayID = displayID
        automation.displayReconnected()
        cancelPostRecoveryCheck()
        recoveryFailureCount = 0
        hardwareError = nil
        resetVideoActivity()
        retryAfter = Date().addingTimeInterval(2.0)
        _ = refreshAudioOutput(notify: false)
        _ = syncMediaKeyTap()
        refreshUI()
    }

    @objc private func sleeping() {
        NSLog("AutoDisplay sleeping")
        automation.sleep()
        cancelPostRecoveryCheck()
        recoveryFailureCount = 0
        controlPanel.close(animated: false)
        volumeDebounceTimer?.invalidate()
        volumeDebounceTimer = nil
        volumeHUD.hide()
        resetVideoActivity()
    }

    @objc private func woke() {
        guard !terminating else { return }
        NSLog("AutoDisplay woke")
        let target = TargetDisplay.connected()
        lastConnectedDisplayID = target?.id
        automation.wake()
        automation.setDisplayConnected(target != nil)
        cancelPostRecoveryCheck()
        recoveryFailureCount = 0
        resetVideoActivity()
        // Display-only wake also needs recovery. Give DDC time to come online;
        // tick() keeps retrying if this first attempt fails or a write is busy.
        retryAfter = Date().addingTimeInterval(2)
        refreshUI()
    }

    private func resetVideoActivity() {
        pulses.removeAll()
        desiredMovie = false
        lastCandidate = false
        candidateSince = Date()
    }

    private func tick() {
        guard !terminating, !automation.suspended else { return }
        syncDisplayConnectionState()
        let now = Date()
        var candidate = false
        if enabled, let target = TargetDisplay.connected(),
           let app = NSWorkspace.shared.frontmostApplication {
            if app.bundleIdentifier == Bundle.main.bundleIdentifier || controlPanel.isVisible {
                candidate = desiredMovie // Do not flash while the user opens this panel.
            } else {
                candidate = VideoActivity.isMovie(frontmost: app.bundleIdentifier ?? "",
                    fullscreenOnTarget: VideoActivity.fullscreenWindow(pid: app.processIdentifier, target: target.bounds),
                    pulses: Array(pulses.values), now: now)
            }
        }
        if candidate != lastCandidate { lastCandidate = candidate; candidateSince = now }
        if now.timeIntervalSince(candidateSince) >= 0.3 || !enabled {
            desiredMovie = candidate
            automation.updateCandidate(candidate)
        }
        if !applying, automation.displayConnected, now >= retryAfter {
            if let value = pendingManualBrightness {
                applyManualBrightness(value)
            } else {
                switch automation.nextAction(desiredMovie: desiredMovie, movie: movie,
                                             restorePending: defaults.bool(forKey: "restorePending")) {
                case .recover: prepareHardware()
                case .movie(let target): apply(movie: target)
                case nil: break
                }
            }
        }
        tickCount += 1
        if tickCount % 3 == 0 {
            let tapChanged = syncMediaKeyTap()
            let audioChanged = refreshAudioOutput(notify: false)
            if tapChanged || audioChanged { refreshUI() }
        }
        if tickCount % 4 == 0 { refreshUI() }
    }

    private func apply(movie targetMovie: Bool) {
        guard !applying, !terminating else { return }
        cancelPostRecoveryCheck()
        applying = true
        let generation = automation.generation
        refreshUI()
        hardwareQueue.async {
            let result = Result { try self.brightness.applyMovie(targetMovie) }
            let savedDaily = self.brightness.dailyBrightness
            DispatchQueue.main.async {
                self.dailyBrightness = savedDaily
                self.applying = false
                switch result {
                case .success(let value):
                    self.movie = targetMovie
                    self.currentBrightness = value
                    self.hardwareError = nil
                    if generation == self.automation.generation { self.retryAfter = .distantPast }
                case .failure(let error):
                    if generation == self.automation.generation {
                        self.hardwareError = error.localizedDescription
                        self.retryAfter = Date().addingTimeInterval(10)
                    }
                }
                self.refreshUI()
                self.tick()
            }
        }
    }

    private func applyManualBrightness(_ value: Int) {
        guard !applying, !terminating, !automation.suspended else { return }
        pendingManualBrightness = nil
        applying = true
        let generation = automation.generation
        refreshUI()
        hardwareQueue.async {
            let result = Result { try self.brightness.setManualBrightness(value) }
            let daily = self.brightness.dailyBrightness
            DispatchQueue.main.async {
                self.applying = false
                self.dailyBrightness = daily
                switch result {
                case .success(let actual):
                    self.automation.recovered(generation: generation)
                    self.movie = false
                    self.currentBrightness = actual
                    self.hardwareError = nil
                    if generation == self.automation.generation { self.retryAfter = .distantPast }
                case .failure(let error):
                    if generation == self.automation.generation {
                        self.hardwareError = error.localizedDescription
                        self.retryAfter = Date().addingTimeInterval(10)
                    }
                }
                self.refreshUI()
                self.tick()
            }
        }
    }

    private func setupPopover() {
        controlPanel.onClose = { [weak self] in
            self?.removePopoverMonitors()
        }

        popoverController.onBrightnessCommit = { [weak self] val in
            self?.requestManualBrightness(val)
        }
        popoverController.onRestoreBrightness = { [weak self] in
            self?.restoreDaily()
        }
        popoverController.onVolumeCommit = { [weak self] val in
            self?.applyVolumeCommand(.setLevel(val), showHUD: false, debounce: 0)
        }
        popoverController.onToggleMute = { [weak self] in
            self?.toggleMute()
        }
        popoverController.onToggleAutoBrightness = { [weak self] in
            self?.toggleEnabled()
        }
        popoverController.onToggleVolumeKeys = { [weak self] in
            self?.toggleVolumeKeys()
        }
        popoverController.onRequestAccessibility = { [weak self] in
            self?.controlPanel.close()
            self?.requestAccessibility()
        }
        popoverController.onShowMoreMenu = { [weak self] sourceView in
            guard let self else { return }
            self.isShowingMoreMenu = true
            let menu = self.buildMoreMenu(includeQuit: false)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: sourceView)
            self.isShowingMoreMenu = false
        }
        popoverController.onQuit = { [weak self] in
            self?.controlPanel.close(animated: false)
            self?.quit()
        }
    }

    private func makePopoverSnapshot() -> PopoverSnapshot {
        let vol = effectiveVolumeState()
        let activeKeys = volumeKeysEnabled && accessibilityGranted && mediaKeyTap.isRunning &&
            isTargetAudioOutput && !automation.suspended
        return PopoverSnapshot(
            displayConnected: TargetDisplay.connected() != nil,
            suspended: automation.suspended,
            enabled: enabled,
            movie: movie,
            applying: applying,
            manualOverride: automation.manualOverride,
            brightness: pendingManualBrightness ?? currentBrightness,
            dailyBrightness: dailyBrightness,
            volume: vol?.level,
            muted: vol?.muted ?? false,
            volumeKeysEnabled: volumeKeysEnabled,
            volumeKeysActive: activeKeys,
            accessibilityGranted: accessibilityGranted,
            isTargetAudioOutput: isTargetAudioOutput,
            targetAudioDeviceName: targetAudioDeviceName,
            hardwareError: hardwareError,
            volumeError: volumeError,
            bridgeError: bridgeError
        )
    }

    private func refreshUI() {
        guard statusItem != nil else { return }
        if controlPanel.isVisible {
            controlPanel.update(snapshot: makePopoverSnapshot())
        }
        statusItem.button?.toolTip = "AutoDisplay · \(movie ? "观影亮度" : "日常亮度")"
        statusItem.button?.image = NSImage(
            systemSymbolName: hardwareError == nil ? (movie ? "sun.max.fill" : "sun.max") : "sun.max.trianglebadge.exclamationmark",
            accessibilityDescription: "AutoDisplay"
        )
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            if controlPanel.isVisible { controlPanel.close(animated: false) }
            let menu = buildMoreMenu(includeQuit: true)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: sender)
            return
        }
        if controlPanel.isVisible {
            controlPanel.close()
        } else {
            showPopover(from: sender)
        }
    }

    private func showPopover(from button: NSStatusBarButton) {
        _ = syncMediaKeyTap()
        _ = refreshAudioOutput(notify: false)
        controlPanel.show(below: button, snapshot: makePopoverSnapshot())

        removePopoverMonitors()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.controlPanel.isVisible, !self.isShowingMoreMenu else { return }
            self.controlPanel.close()
        }
        escapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.controlPanel.isVisible, event.keyCode == 53 else { return event }
            self.controlPanel.close()
            return nil
        }

        guard !automation.suspended, TargetDisplay.connected() != nil else { return }
        let readBrightness = !applying
        let readVolume = !volumeSession.isApplying && !volumeSession.hasPendingWork
        guard readBrightness || readVolume else { return }
        hardwareQueue.async {
            let bValue = readBrightness ? (try? self.brightness.currentBrightness()) : nil
            let vState = readVolume ? (try? self.volume.readCurrent()) : nil
            DispatchQueue.main.async {
                if let value = bValue, !self.applying, self.pendingManualBrightness == nil {
                    self.currentBrightness = value
                }
                if let vol = vState {
                    self.volumeSession.recordExternalRead(vol)
                    self.volumeError = nil
                }
                self.refreshUI()
            }
        }
    }

    private func removePopoverMonitors() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        if let monitor = escapeKeyMonitor {
            NSEvent.removeMonitor(monitor)
            escapeKeyMonitor = nil
        }
    }

    private func buildMoreMenu(includeQuit: Bool) -> NSMenu {
        let menu = NSMenu()
        func info(_ title: String) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }

        let restore = NSMenuItem(title: "恢复日常亮度（\(dailyBrightness)%）", action: #selector(restoreDaily), keyEquivalent: "")
        restore.target = self
        restore.isEnabled = !automation.suspended
        menu.addItem(restore)

        let remember = NSMenuItem(title: "记住当前日常亮度", action: #selector(rememberDaily), keyEquivalent: "")
        remember.target = self
        remember.isEnabled = !movie && !applying && !automation.suspended && !automation.needsRecovery &&
            !defaults.bool(forKey: "restorePending") && pendingManualBrightness == nil
        menu.addItem(remember)

        info("观影目标亮度：100%")
        menu.addItem(.separator())

        info("IINA：自动检测全屏窗口")
        for browser in [VideoApps.chrome, VideoApps.dia] {
            let active = pulses.values.contains { $0.browser == browser && Date().timeIntervalSince($0.receivedAt) < 6 }
            let paired = pairings.values.contains { $0.browser == browser }
            info("\(VideoApps.name(browser))：\(active ? "已连接" : paired ? "等待网页视频信号" : "未连接扩展")")
            let connect = NSMenuItem(title: "连接 \(VideoApps.name(browser))…", action: #selector(connectBrowser(_:)), keyEquivalent: "")
            connect.target = self
            connect.representedObject = browser
            menu.addItem(connect)
        }
        let folder = NSMenuItem(title: "浏览器扩展文件夹…", action: #selector(showExtension), keyEquivalent: "")
        folder.target = self
        menu.addItem(folder)

        menu.addItem(.separator())
        if accessibilityGranted {
            let guideItem = NSMenuItem(title: "辅助功能权限：已开启（拖拽引导…）", action: #selector(openAccessibilityGuidePreview), keyEquivalent: "")
            guideItem.target = self
            menu.addItem(guideItem)
        } else {
            let grant = NSMenuItem(title: "开启辅助功能权限…", action: #selector(requestAccessibility), keyEquivalent: "")
            grant.target = self
            menu.addItem(grant)
        }
        let help = NSMenuItem(title: "使用说明…", action: #selector(showHelp), keyEquivalent: "")
        help.target = self
        menu.addItem(help)

        if includeQuit {
            menu.addItem(.separator())
            let quitItem = NSMenuItem(title: "退出并恢复日常亮度", action: #selector(quit), keyEquivalent: "q")
            quitItem.target = self
            menu.addItem(quitItem)
        }
        return menu
    }

    @objc private func toggleEnabled() {
        enabled.toggle(); defaults.set(enabled, forKey: "enabled")
        automation.resumeAutomaticControl()
        retryAfter = .distantPast; tick(); refreshUI()
    }

    @objc private func restoreDaily() { requestManualBrightness(dailyBrightness) }

    private func requestManualBrightness(_ value: Int) {
        guard !terminating, !automation.suspended else { return }
        cancelPostRecoveryCheck()
        automation.takeManualControl()
        pendingManualBrightness = value
        retryAfter = .distantPast
        tick()
        refreshUI()
    }

    @objc private func rememberDaily() {
        guard !movie, !applying, !automation.suspended, !automation.needsRecovery,
              !defaults.bool(forKey: "restorePending"), pendingManualBrightness == nil else { return }
        cancelPostRecoveryCheck()
        applying = true
        refreshUI()
        hardwareQueue.async {
            let result = Result { try self.brightness.rememberDaily() }
            DispatchQueue.main.async {
                self.applying = false
                switch result {
                case .success(let value):
                    self.dailyBrightness = value; self.currentBrightness = value
                    self.hardwareError = nil
                case .failure(let error): self.hardwareError = error.localizedDescription
                }
                self.refreshUI()
                self.tick()
            }
        }
    }

    @objc private func connectBrowser(_ sender: NSMenuItem) {
        guard let browser = sender.representedObject as? String,
              let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser), bridgeError == nil else { return }
        if controlPanel.isVisible { controlPanel.close(animated: false) }
        pendingPair = (browser, Date().addingTimeInterval(90))
        let name = browser == VideoApps.chrome ? "chrome" : "dia"
        let url = URL(string: "http://127.0.0.1:\(BrowserBridge.port)/pair?browser=\(name)")!
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
    }

    @objc private func showExtension() {
        if controlPanel.isVisible { controlPanel.close(animated: false) }
        if let url = Bundle.main.resourceURL?.appendingPathComponent("BrowserExtension") {
            NSWorkspace.shared.open(url)
        }
    }
    @objc private func showHelp() {
        if controlPanel.isVisible { controlPanel.close(animated: false) }
        if let url = Bundle.main.url(forResource: "使用说明", withExtension: "html") { NSWorkspace.shared.open(url) }
    }
    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: - Volume Control

    private func effectiveVolumeState() -> VolumeState? {
        volumeSession.effective
    }

    @discardableResult
    private func refreshAudioOutput(notify: Bool) -> Bool {
        let info = audioMonitor.currentDefaultOutput()
        let isTarget = info.map(AudioOutputMonitor.isTargetMonitorAudio) ?? false
        return updateAudioOutput(info: info, isTarget: isTarget, notify: notify)
    }

    @discardableResult
    private func updateAudioOutput(info: AudioDeviceInfo?, isTarget: Bool, notify: Bool = true) -> Bool {
        let newName = info?.name
        let changed = isTarget != isTargetAudioOutput || newName != targetAudioDeviceName
        isTargetAudioOutput = isTarget
        targetAudioDeviceName = newName
        if notify && changed { refreshUI() }
        return changed
    }

    @discardableResult
    private func syncMediaKeyTap() -> Bool {
        let trusted = MediaKeyTap.isAccessibilityTrusted
        let wasRunning = mediaKeyTap.isRunning
        let trustChanged = trusted != accessibilityGranted
        accessibilityGranted = trusted
        if volumeKeysEnabled && trusted {
            _ = mediaKeyTap.start()
        } else {
            mediaKeyTap.stop()
        }
        return trustChanged || (wasRunning != mediaKeyTap.isRunning)
    }

    @objc private func toggleMute() {
        applyVolumeCommand(.toggleMute, showHUD: false, debounce: 0)
    }

    @objc private func toggleVolumeKeys() {
        volumeKeysEnabled.toggle()
        defaults.set(volumeKeysEnabled, forKey: "volumeKeysEnabled")
        _ = syncMediaKeyTap()
        refreshUI()
    }

    @objc private func requestAccessibility() {
        MediaKeyTap.openAccessibilitySettings()
        accessibilityGuide.show(alreadyTrusted: MediaKeyTap.isAccessibilityTrusted) { [weak self] in
            guard let self else { return }
            _ = self.syncMediaKeyTap()
            self.refreshUI()
        }
    }

    @objc private func openAccessibilityGuidePreview() {
        accessibilityGuide.show(alreadyTrusted: MediaKeyTap.isAccessibilityTrusted) { [weak self] in
            guard let self else { return }
            _ = self.syncMediaKeyTap()
            self.refreshUI()
        }
    }

    private func handleMediaKey(_ key: MediaVolumeKey, fine: Bool) {
        let step = fine ? VolumeLogic.fineStep : VolumeLogic.defaultStep
        let cmd: VolumeCommand
        switch key {
        case .volumeUp: cmd = .stepUp(step)
        case .volumeDown: cmd = .stepDown(step)
        case .mute: cmd = .toggleMute
        }
        applyVolumeCommand(cmd, showHUD: true, debounce: 0.06)
    }

    private func applyVolumeCommand(_ command: VolumeCommand, showHUD: Bool, debounce: TimeInterval) {
        guard !terminating, !automation.suspended else { return }
        if let nextState = volumeSession.enqueue(command) {
            refreshUI()
            if showHUD {
                volumeHUD.show(state: nextState, targetDisplayID: TargetDisplay.connected()?.id)
            }
            scheduleVolumeWrite(delay: debounce)
        } else {
            scheduleVolumeWrite(delay: debounce)
        }
    }

    private func scheduleVolumeWrite(delay: TimeInterval) {
        volumeDebounceTimer?.invalidate()
        volumeDebounceTimer = nil
        if delay <= 0 {
            flushPendingVolume()
        } else {
            volumeDebounceTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                self?.flushPendingVolume()
            }
        }
    }

    private func flushPendingVolume() {
        guard !terminating, !automation.suspended,
              let work = volumeSession.takeNextWork() else { return }
        hardwareQueue.async {
            let result: Result<VolumeState, Error>
            switch work {
            case .target(let target):
                result = Result { try self.volume.apply(target: target) }
            case .commands(let cmds):
                result = Result { try self.volume.readAndApply(commands: cmds) }
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let confirmed):
                    self.volumeSession.completeWork(confirmed: confirmed)
                    self.volumeError = nil
                    if case .commands = work, !self.volumeSession.hasPendingWork, !self.controlPanel.isVisible {
                        self.volumeHUD.show(state: confirmed, targetDisplayID: TargetDisplay.connected()?.id)
                    }
                case .failure(let error):
                    self.volumeSession.completeWork(confirmed: nil)
                    self.volumeError = error.localizedDescription
                }
                self.refreshUI()
                if self.volumeSession.hasPendingWork {
                    self.flushPendingVolume()
                }
            }
        }
    }

    private func handle(_ request: HTTPRequest) -> HTTPResponse {
        if request.method == "GET", request.path == "/health" {
            return .json(["app": "AutoDisplay", "enabled": enabled, "ready": !automation.needsRecovery,
                          "movie": movie, "applying": applying,
                          "suspended": automation.suspended, "manualOverride": automation.manualOverride,
                          "brightness": currentBrightness ?? -1, "dailyBrightness": dailyBrightness,
                          "volume": volumeSession.effective?.level ?? -1, "muted": volumeSession.effective?.muted ?? false,
                          "volumeKeysEnabled": volumeKeysEnabled,
                          "volumeKeysActive": volumeKeysEnabled && accessibilityGranted && mediaKeyTap.isRunning && isTargetAudioOutput && !automation.suspended,
                          "accessibilityGranted": accessibilityGranted,
                          "targetAudioOutput": isTargetAudioOutput,
                          "volumeError": volumeError ?? "",
                          "displayConnected": TargetDisplay.connected() != nil,
                          "hardwareError": hardwareError ?? "", "bridgeError": bridgeError ?? ""])
        }
        if request.method == "GET", request.path == "/pair" {
            return HTTPResponse(status: 200, body: Data(BrowserBridge.pairingHTML.utf8), contentType: "text/html; charset=utf-8")
        }
        guard request.method == "POST", bridge.isExtensionRequest(request),
              let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] else {
            return .json(["error": "请求未被授权"], status: 403)
        }
        if request.path == "/pair" {
            guard let pending = pendingPair, pending.expires > Date(),
                  let browser = body["browser"] as? String, browser == pending.browser,
                  let client = body["client"] as? String, UUID(uuidString: client) != nil else {
                return .json(["error": "请先从 AutoDisplay 菜单选择连接当前浏览器"], status: 409)
            }
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
                return .json(["error": "无法生成连接凭据"], status: 503)
            }
            let token = Data(bytes).base64EncodedString()
            pairings[client] = BrowserPairing(browser: browser, token: token)
            defaults.set(try? JSONEncoder().encode(pairings), forKey: "browserPairings")
            pendingPair = nil; refreshUI()
            return .json(["token": token, "browser": browser])
        }
        guard request.path == "/state",
              let client = request.headers["x-autodisplay-client"],
              let pairing = pairings[client], request.headers["x-autodisplay-token"] == pairing.token else {
            return .json(["error": "请重新连接此浏览器"], status: 401)
        }
        guard let fullscreen = body["fullscreenVideo"] as? Bool,
              let viewport = body["viewportVideo"] as? Bool else { return .json(["error": "状态格式错误"], status: 400) }
        pulses[client] = BrowserPulse(browser: pairing.browser, fullscreenVideo: fullscreen,
                                      viewportVideo: viewport, receivedAt: Date())
        tick()
        return .json(["ok": true])
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        terminating = true; timer?.invalidate(); cancelPostRecoveryCheck(); bridge.stop()
        if displayReconfigRegistered {
            CGDisplayRemoveReconfigurationCallback(
                AutoDisplayApp.displayReconfigurationCallback,
                Unmanaged.passUnretained(self).toOpaque()
            )
            displayReconfigRegistered = false
        }
        NotificationCenter.default.removeObserver(
            self,
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        removePopoverMonitors()
        if controlPanel.isVisible { controlPanel.close(animated: false) }
        accessibilityGuide.close()
        mediaKeyTap.stop(); audioMonitor.stop()
        volumeDebounceTimer?.invalidate(); volumeDebounceTimer = nil
        volumeHUD.hide()
        let manualValue = pendingManualBrightness
        // The serial queue also waits for an in-flight movie write before restoring.
        hardwareQueue.async {
            var failure: Error?
            if let value = manualValue {
                do { _ = try self.brightness.setManualBrightness(value) }
                catch { failure = error }
            } else if self.brightness.restorePending {
                do { _ = try self.brightness.applyMovie(false) }
                catch { failure = error }
            }
            // This must also run in AppKit's modal termination loop.
            RunLoop.main.perform(inModes: [.common, .modalPanel]) {
                if let failure = failure {
                    let alert = NSAlert()
                    alert.messageText = "显示器未确认恢复日常亮度"
                    alert.informativeText = failure.localizedDescription + "。原值已保留，重新打开 AutoDisplay 时会再尝试恢复。"
                    alert.addButton(withTitle: "退出")
                    alert.runModal()
                }
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }
}
