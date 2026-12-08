import AppKit
import Foundation

final class DraggableAppIconView: NSView, NSDraggingSource {
    var appURL: URL = Bundle.main.bundleURL { didSet { refreshIcon() } }

    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "按住拖入右侧「辅助功能」列表")
    private let dragGlyph = NSImageView()

    private var hovered = false { didSet { updateAppearance() } }
    private var pressed = false { didSet { updateAppearance(); window?.invalidateCursorRects(for: self) } }
    private var tracking: NSTrackingArea?
    private var mouseDownEvent: NSEvent?
    private var dragStarted = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 84) }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "拖动 \(nameLabel.stringValue) 到系统设置辅助功能列表" }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.borderWidth = 1

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingMiddle

        hintLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        hintLabel.lineBreakMode = .byTruncatingTail

        let textStack = NSStackView(views: [nameLabel, hintLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3
        textStack.translatesAutoresizingMaskIntoConstraints = false

        let glyphCfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        dragGlyph.image = NSImage(systemSymbolName: "hand.draw.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(glyphCfg)
        dragGlyph.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(textStack)
        addSubview(dragGlyph)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 84),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 56),
            iconView.heightAnchor.constraint(equalToConstant: 56),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: dragGlyph.leadingAnchor, constant: -10),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            dragGlyph.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            dragGlyph.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        refreshIcon()
        updateAppearance()
    }

    private func refreshIcon() {
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        icon.size = NSSize(width: 56, height: 56)
        iconView.image = icon
        let displayName = appURL.lastPathComponent.isEmpty ? "AutoDisplay.app" : appURL.lastPathComponent
        nameLabel.stringValue = displayName
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        hintLabel.textColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.68 : 0.64)
        dragGlyph.contentTintColor = hovered || pressed
            ? NSColor.controlAccentColor
            : NSColor.labelColor.withAlphaComponent(isDark ? 0.45 : 0.40)

        if pressed {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.16 : 0.10).cgColor
            layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
        } else if hovered {
            layer?.backgroundColor = (isDark
                ? NSColor.white.withAlphaComponent(0.11)
                : NSColor.black.withAlphaComponent(0.06)).cgColor
            layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.42).cgColor
        } else {
            layer?.backgroundColor = (isDark
                ? NSColor.white.withAlphaComponent(0.07)
                : NSColor.black.withAlphaComponent(0.04)).cgColor
            layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.18)
                : NSColor.black.withAlphaComponent(0.13)).cgColor
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: pressed ? .closedHand : .openHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        dragStarted = false
        pressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragStarted, let down = mouseDownEvent else { return }
        let start = convert(down.locationInWindow, from: nil)
        let now = convert(event.locationInWindow, from: nil)
        guard hypot(now.x - start.x, now.y - start.y) >= 3 else { return }

        dragStarted = true
        let dragIcon = NSWorkspace.shared.icon(forFile: appURL.path)
        dragIcon.size = NSSize(width: 64, height: 64)
        let item = NSDraggingItem(pasteboardWriter: appURL as NSURL)
        item.setDraggingFrame(NSRect(x: start.x - 32, y: start.y - 32, width: 64, height: 64), contents: dragIcon)
        beginDraggingSession(with: [item], event: down, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        pressed = false
        dragStarted = false
        mouseDownEvent = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : .generic
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        pressed = false
        dragStarted = false
        mouseDownEvent = nil
    }
}

final class AccessibilityGuideController: NSViewController {
    static let guideWidth: CGFloat = 340

    var onOpenSettings: (() -> Void)?
    var onRevealInFinder: (() -> Void)?
    var onClose: (() -> Void)?

    private let contentHost = AppearanceObservingView()
    private let stackView = NSStackView()
    private let closeButton = IconCircleButton()
    private let dragCard = DraggableAppIconView()
    private let statusContainer = NSView()
    private let statusIcon = NSImageView()
    private let statusDot = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let openSettingsButton = ActionPillButton()
    private let revealButton = ActionPillButton()
    private var trusted = false

    override func loadView() {
        contentHost.translatesAutoresizingMaskIntoConstraints = false
        contentHost.onAppearanceChange = { [weak self] in
            self?.refreshAppearance()
        }

        stackView.orientation = .vertical
        stackView.alignment = .leading
        stackView.spacing = 12
        stackView.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 14, right: 18)
        stackView.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(stackView)

        NSLayoutConstraint.activate([
            contentHost.widthAnchor.constraint(equalToConstant: Self.guideWidth),
            stackView.topAnchor.constraint(equalTo: contentHost.topAnchor),
            stackView.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            stackView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
        ])

        buildHeader()
        buildDescription()
        pinFullWidth(dragCard)
        buildStatusRow()
        buildFooter()
        buildFootnote()

        self.view = makeGlassContainer(cornerRadius: 22, style: .regular, interactive: false, content: contentHost)
        refreshAppearance()
    }

    private func pinFullWidth(_ child: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(child)
        child.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -36).isActive = true
    }

    private func buildHeader() {
        let row = NSView()
        let badge = NSView()
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 12
        badge.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        badge.translatesAutoresizingMaskIntoConstraints = false

        let shield = NSImageView()
        let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        shield.image = NSImage(systemSymbolName: "lock.shield.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
        shield.contentTintColor = .white
        shield.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(shield)

        let title = NSTextField(labelWithString: "启用键盘音量键")
        title.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        title.textColor = .labelColor
        title.translatesAutoresizingMaskIntoConstraints = false

        closeButton.symbolName = "xmark"
        closeButton.customAccessibilityLabel = "关闭引导"
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.onTap = { [weak self] in self?.onClose?() }

        row.addSubview(badge)
        row.addSubview(title)
        row.addSubview(closeButton)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 26),
            badge.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            badge.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 24),
            badge.heightAnchor.constraint(equalToConstant: 24),
            shield.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            shield.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            title.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 8),
            title.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            closeButton.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 24),
            closeButton.heightAnchor.constraint(equalToConstant: 24),
        ])
        pinFullWidth(row)
    }

    private func buildDescription() {
        let desc = NSTextField(wrappingLabelWithString: "将下方图标直接拖入「系统设置 → 辅助功能」列表中，即可用 F10 / F11 / F12 调节显示器音量。")
        desc.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        desc.textColor = .labelColor
        desc.preferredMaxLayoutWidth = Self.guideWidth - 36
        pinFullWidth(desc)
    }

    private func buildStatusRow() {
        statusContainer.wantsLayer = true
        statusContainer.layer?.cornerRadius = 10
        statusContainer.layer?.borderWidth = 0.5

        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 3.5
        statusDot.translatesAutoresizingMaskIntoConstraints = false

        let checkCfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        statusIcon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(checkCfg)
        statusIcon.contentTintColor = .systemGreen
        statusIcon.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        statusContainer.addSubview(statusDot)
        statusContainer.addSubview(statusIcon)
        statusContainer.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            statusContainer.heightAnchor.constraint(equalToConstant: 30),
            statusDot.leadingAnchor.constraint(equalTo: statusContainer.leadingAnchor, constant: 10),
            statusDot.centerYAnchor.constraint(equalTo: statusContainer.centerYAnchor),
            statusDot.widthAnchor.constraint(equalToConstant: 7),
            statusDot.heightAnchor.constraint(equalToConstant: 7),
            statusIcon.leadingAnchor.constraint(equalTo: statusContainer.leadingAnchor, constant: 9),
            statusIcon.centerYAnchor.constraint(equalTo: statusContainer.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: statusIcon.trailingAnchor, constant: 6),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: statusContainer.trailingAnchor, constant: -10),
            statusLabel.centerYAnchor.constraint(equalTo: statusContainer.centerYAnchor),
        ])
        pinFullWidth(statusContainer)
    }

    private func buildFooter() {
        let row = NSView()
        openSettingsButton.translatesAutoresizingMaskIntoConstraints = false
        openSettingsButton.onTap = { [weak self] in self?.onOpenSettings?() }

        revealButton.translatesAutoresizingMaskIntoConstraints = false
        revealButton.onTap = { [weak self] in self?.onRevealInFinder?() }

        row.addSubview(openSettingsButton)
        row.addSubview(revealButton)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 26),
            openSettingsButton.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            openSettingsButton.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            revealButton.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            revealButton.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        pinFullWidth(row)
    }

    private func buildFootnote() {
        let note = NSTextField(labelWithString: "若列表中已有旧版条目未生效，可先点「−」移除后再拖入。")
        note.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        note.textColor = .tertiaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        pinFullWidth(note)
    }

    func setTrusted(_ granted: Bool) {
        trusted = granted
        if !isViewLoaded { _ = view }
        refreshAppearance()
    }

    private func refreshAppearance() {
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let secondaryInk = NSColor.labelColor.withAlphaComponent(isDark ? 0.72 : 0.68)

        openSettingsButton.configure(
            title: "打开系统设置",
            symbol: "gearshape",
            tint: .controlAccentColor,
            fillAlpha: 0.12
        )
        revealButton.configure(
            title: "在访达中显示",
            symbol: "folder",
            tint: secondaryInk
        )

        if trusted {
            statusDot.isHidden = true
            statusIcon.isHidden = false
            statusLabel.stringValue = "已获得辅助功能权限，键盘音量键已就绪"
            statusLabel.textColor = .systemGreen
            statusContainer.layer?.backgroundColor = NSColor.systemGreen.withAlphaComponent(isDark ? 0.16 : 0.11).cgColor
            statusContainer.layer?.borderColor = NSColor.systemGreen.withAlphaComponent(0.28).cgColor
        } else {
            statusDot.isHidden = false
            statusDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            statusIcon.isHidden = true
            statusLabel.stringValue = "等待授权中…拖入后将自动生效"
            statusLabel.textColor = .labelColor
            statusContainer.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(isDark ? 0.14 : 0.10).cgColor
            statusContainer.layer?.borderColor = NSColor.systemOrange.withAlphaComponent(0.24).cgColor
        }
    }
}

final class AccessibilityGuideWindow {
    let controller = AccessibilityGuideController()
    private let panel: NSPanel
    private var pollTimer: Timer?
    private var autoCloseTimer: Timer?
    private var waitingForGrant = false
    private var onGrantedHandler: (() -> Void)?

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: AccessibilityGuideController.guideWidth, height: 300),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.contentViewController = controller

        controller.onOpenSettings = {
            MediaKeyTap.openAccessibilitySettings()
        }
        controller.onRevealInFinder = {
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        }
        controller.onClose = { [weak self] in
            self?.close()
        }
    }

    func show(alreadyTrusted: Bool, onGranted: @escaping () -> Void) {
        stopTimers()
        waitingForGrant = !alreadyTrusted
        onGrantedHandler = onGranted
        controller.setTrusted(alreadyTrusted)

        _ = controller.view
        controller.view.layoutSubtreeIfNeeded()
        let size = NSSize(width: AccessibilityGuideController.guideWidth, height: ceil(controller.view.fittingSize.height))
        if !panel.isVisible {
            positionLeftOfCenter(size: size)
        } else {
            let old = panel.frame
            panel.setFrame(NSRect(x: old.origin.x, y: old.maxY - size.height, width: size.width, height: size.height), display: true)
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        if waitingForGrant {
            pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                self?.checkTrust()
            }
        }
    }

    func close() {
        stopTimers()
        waitingForGrant = false
        panel.orderOut(nil)
    }

    private func checkTrust() {
        guard waitingForGrant, MediaKeyTap.isAccessibilityTrusted else { return }
        waitingForGrant = false
        pollTimer?.invalidate()
        pollTimer = nil
        controller.setTrusted(true)
        onGrantedHandler?()
        autoCloseTimer = Timer.scheduledTimer(withTimeInterval: 1.4, repeats: false) { [weak self] _ in
            self?.close()
        }
    }

    private func stopTimers() {
        pollTimer?.invalidate()
        pollTimer = nil
        autoCloseTimer?.invalidate()
        autoCloseTimer = nil
    }

    private func positionLeftOfCenter(size: NSSize) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = max(visible.minX + 24, round(visible.midX - 420))
        let y = round(visible.midY - size.height / 2 + 40)
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }
}
