import AppKit
import Foundation

struct PopoverSnapshot: Equatable {
    enum BadgeStyle: Equatable {
        case normal
        case movie
        case manual
        case warning
        case muted
    }

    var displayConnected: Bool
    var suspended: Bool
    var enabled: Bool
    var movie: Bool
    var applying: Bool
    var manualOverride: Bool
    var brightness: Int?
    var dailyBrightness: Int
    var volume: Int?
    var muted: Bool
    var volumeKeysEnabled: Bool
    var volumeKeysActive: Bool
    var accessibilityGranted: Bool
    var isTargetAudioOutput: Bool
    var targetAudioDeviceName: String?
    var hardwareError: String?
    var volumeError: String?
    var bridgeError: String?

    var effectiveBrightness: Int {
        brightness ?? dailyBrightness
    }

    var statusBadge: (text: String, style: BadgeStyle) {
        if !displayConnected { return ("未连接", .warning) }
        if suspended { return ("已休眠", .muted) }
        if let err = hardwareError, !err.isEmpty { return ("连接异常", .warning) }
        if applying { return ("调整中…", .normal) }
        if movie { return ("观影中", .movie) }
        if manualOverride { return ("手动优先", .manual) }
        return ("日常", .normal)
    }

    var showRestoreBrightnessChip: Bool {
        !suspended && displayConnected && (movie || manualOverride || (brightness != nil && brightness != dailyBrightness))
    }

    var alertMessage: String? {
        for candidate in [hardwareError, volumeError, bridgeError] {
            if let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text
            }
        }
        return nil
    }

    var showAccessibilityBanner: Bool {
        volumeKeysEnabled && !accessibilityGranted
    }

    var autoBrightnessSubtitle: String {
        if !enabled { return "已关闭" }
        if movie { return "观影中 · 100%" }
        if manualOverride { return "本次手动优先" }
        return "日常 \(dailyBrightness)% → 100%"
    }

    var volumeKeysSubtitle: String {
        if !volumeKeysEnabled { return "已关闭" }
        if !accessibilityGranted { return "需开启权限" }
        if suspended { return "休眠暂停" }
        if isTargetAudioOutput && volumeKeysActive { return "已接管" }
        if !isTargetAudioOutput { return "当前非显示器" }
        return "监听未启动"
    }
}

private enum GlassSurfaceStyle {
    case regular
    case clear
}

private func makeGlassContainer(
    cornerRadius: CGFloat,
    style: GlassSurfaceStyle,
    interactive: Bool,
    content: NSView
) -> NSView {
    content.translatesAutoresizingMaskIntoConstraints = false
    if #available(macOS 26.0, *) {
        let glass = NSGlassEffectView()
        glass.style = (style == .regular) ? .regular : .clear
        glass.cornerRadius = cornerRadius
        if #available(macOS 27.0, *) {
            glass.effectIsInteractive = interactive
        }
        glass.contentView = content
        return glass
    } else {
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = cornerRadius
        effect.layer?.masksToBounds = true
        effect.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: effect.topAnchor),
            content.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        return effect
    }
}

private final class AppearanceObservingView: NSView {
    var onAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}

final class ControlSlider: NSView {
    var value: Int = 50 {
        didSet {
            let clamped = max(0, min(100, value))
            if value != clamped { value = clamped }
            needsDisplay = true
        }
    }
    var isEnabled: Bool = true { didSet { needsDisplay = true } }
    var isDimmed: Bool = false { didSet { needsDisplay = true } }
    var customAccessibilityLabel: String = ""
    private(set) var isDragging: Bool = false { didSet { needsDisplay = true } }
    var onPreview: ((Int) -> Void)?
    var onCommit: ((Int) -> Void)?

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 26)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { customAccessibilityLabel }
    override func accessibilityValue() -> Any? { "\(value)%" }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let bounds = self.bounds
        guard bounds.width > 12, bounds.height > 8 else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let radius = bounds.height / 2
        let pill = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)

        NSGraphicsContext.saveGraphicsState()
        pill.addClip()

        // High-contrast recessed translucent trough.
        let trackColor = isDark
            ? NSColor.white.withAlphaComponent(0.16)
            : NSColor.black.withAlphaComponent(0.13)
        trackColor.setFill()
        bounds.fill()

        let thumbDiameter = max(14, bounds.height - 4)
        let inset: CGFloat = 2
        let travel = max(1, bounds.width - thumbDiameter - inset * 2)
        let ratio = CGFloat(max(0, min(100, value))) / 100.0
        let thumbX = inset + travel * ratio

        if value > 0 {
            let fillWidth = min(bounds.width, thumbX + thumbDiameter + inset)
            let fillRect = NSRect(x: 0, y: 0, width: fillWidth, height: bounds.height)
            let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius)
            let fillColor: NSColor
            if !isEnabled {
                fillColor = NSColor.labelColor.withAlphaComponent(0.15)
            } else if isDimmed {
                fillColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.24 : 0.22)
            } else {
                fillColor = NSColor.controlAccentColor.withAlphaComponent(isDragging ? 0.98 : 0.90)
            }
            fillColor.setFill()
            fillPath.fill()
        }

        NSGraphicsContext.restoreGraphicsState()

        // Track hairline border.
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: radius, yRadius: radius)
        (isDark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.10)).setStroke()
        border.lineWidth = 0.5
        border.stroke()

        // Floating Liquid Glass thumb knob.
        let thumbRect = NSRect(x: thumbX, y: (bounds.height - thumbDiameter) / 2, width: thumbDiameter, height: thumbDiameter)
        let thumbPath = NSBezierPath(ovalIn: thumbRect)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 3
        shadow.shadowColor = NSColor.black.withAlphaComponent(isEnabled ? 0.22 : 0.10)
        shadow.set()
        (isEnabled ? NSColor.white : NSColor.white.withAlphaComponent(0.65)).setFill()
        thumbPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        if !isDark {
            NSColor.black.withAlphaComponent(0.14).setStroke()
            thumbPath.lineWidth = 0.5
            thumbPath.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isDragging = true
        updateValue(from: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, isDragging else { return }
        updateValue(from: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled, isDragging else { return }
        updateValue(from: event)
        isDragging = false
        onCommit?(value)
    }

    private func updateValue(from event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let thumbDiameter = max(14, bounds.height - 4)
        let halfThumb = thumbDiameter / 2 + 2
        let usable = max(1, bounds.width - halfThumb * 2)
        let fraction = max(0, min(1, (pt.x - halfThumb) / usable))
        let next = Int(round(fraction * 100))
        if next != value {
            value = next
        }
        onPreview?(value)
    }
}

final class IconCircleButton: NSView {
    var symbolName: String = "speaker.wave.3.fill" { didSet { updateAppearance() } }
    var variableValue: Double? = nil { didSet { updateAppearance() } }
    var isActive: Bool = false { didSet { updateAppearance() } }
    var isEnabled: Bool = true { didSet { updateAppearance() } }
    var isInteractiveButton: Bool = true
    var onTap: (() -> Void)?
    var customAccessibilityLabel: String = ""

    private let iconView = NSImageView()
    private let surfaceHolder = NSView()
    private var glassHost: NSView?
    private var hovered = false { didSet { updateAppearance() } }
    private var pressed = false { didSet { updateAppearance() } }
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 28) }
    override func isAccessibilityElement() -> Bool { isInteractiveButton }
    override func accessibilityRole() -> NSAccessibility.Role? { isInteractiveButton ? .button : .image }
    override func accessibilityLabel() -> String? { customAccessibilityLabel }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isInteractiveButton }

    private func setup() {
        surfaceHolder.wantsLayer = true
        surfaceHolder.layer?.cornerRadius = 14
        surfaceHolder.layer?.borderWidth = 0.5
        surfaceHolder.translatesAutoresizingMaskIntoConstraints = false

        iconView.imageScaling = .scaleNone
        iconView.imageAlignment = .alignCenter
        iconView.translatesAutoresizingMaskIntoConstraints = false
        surfaceHolder.addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: surfaceHolder.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: surfaceHolder.centerYAnchor),
        ])

        if #available(macOS 26.0, *) {
            let glass = makeGlassContainer(cornerRadius: 14, style: .clear, interactive: true, content: surfaceHolder)
            glass.translatesAutoresizingMaskIntoConstraints = false
            addSubview(glass)
            NSLayoutConstraint.activate([
                glass.topAnchor.constraint(equalTo: topAnchor),
                glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: trailingAnchor),
                glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            glassHost = glass
        } else {
            addSubview(surfaceHolder)
            NSLayoutConstraint.activate([
                surfaceHolder.topAnchor.constraint(equalTo: topAnchor),
                surfaceHolder.leadingAnchor.constraint(equalTo: leadingAnchor),
                surfaceHolder.trailingAnchor.constraint(equalTo: trailingAnchor),
                surfaceHolder.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let cfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
        if let variableValue {
            iconView.image = NSImage(systemSymbolName: symbolName, variableValue: variableValue, accessibilityDescription: nil)?
                .withSymbolConfiguration(cfg)
        } else {
            iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(cfg)
        }

        if !isEnabled {
            iconView.contentTintColor = NSColor.secondaryLabelColor.withAlphaComponent(0.45)
        } else if isActive {
            iconView.contentTintColor = .white
        } else {
            iconView.contentTintColor = isDark
                ? NSColor.white.withAlphaComponent(0.92)
                : NSColor(white: 0.22, alpha: 0.90)
        }

        if #available(macOS 26.0, *) {
            if let glass = glassHost as? NSGlassEffectView {
                if #available(macOS 27.0, *) {
                    glass.effectIsInteractive = isInteractiveButton
                }
                glass.tintColor = isActive ? NSColor.controlAccentColor.withAlphaComponent(pressed ? 0.72 : 0.88) : nil
            }
        }

        if isActive {
            surfaceHolder.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(pressed ? 0.85 : 0.95).cgColor
            surfaceHolder.layer?.borderColor = NSColor.clear.cgColor
        } else if isDark {
            let alpha: CGFloat = pressed ? 0.20 : (hovered && isInteractiveButton ? 0.15 : 0.10)
            surfaceHolder.layer?.backgroundColor = NSColor.white.withAlphaComponent(alpha).cgColor
            surfaceHolder.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        } else {
            let alpha: CGFloat = pressed ? 0.12 : (hovered && isInteractiveButton ? 0.08 : 0.05)
            surfaceHolder.layer?.backgroundColor = NSColor.black.withAlphaComponent(alpha).cgColor
            surfaceHolder.layer?.borderColor = NSColor.black.withAlphaComponent(0.10).cgColor
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        guard isInteractiveButton else { return }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { if isInteractiveButton { hovered = true } }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false }
    override func mouseDown(with event: NSEvent) {
        guard isInteractiveButton, isEnabled else { return }
        pressed = true
    }
    override func mouseUp(with event: NSEvent) {
        let wasPressed = pressed
        pressed = false
        guard isInteractiveButton, isEnabled, wasPressed else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onTap?()
        }
    }
}

final class ControlToggleTile: NSView {
    var onTap: (() -> Void)?

    private let iconBadge = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let contentHolder = NSView()
    private var glassHost: NSView?

    private var active = false
    private var attention = false
    private var hovered = false { didSet { updateAppearance() } }
    private var pressed = false { didSet { updateAppearance() } }
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 56) }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "\(titleLabel.stringValue)，\(subtitleLabel.stringValue)" }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func setup() {
        contentHolder.wantsLayer = true
        contentHolder.layer?.cornerRadius = 16
        contentHolder.layer?.borderWidth = 0.5
        contentHolder.translatesAutoresizingMaskIntoConstraints = false

        iconBadge.wantsLayer = true
        iconBadge.layer?.cornerRadius = 14
        iconBadge.translatesAutoresizingMaskIntoConstraints = false
        contentHolder.addSubview(iconBadge)

        iconView.imageScaling = .scaleNone
        iconView.imageAlignment = .alignCenter
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBadge.addSubview(iconView)

        titleLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView(views: [titleLabel, subtitleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1
        textStack.translatesAutoresizingMaskIntoConstraints = false
        contentHolder.addSubview(textStack)

        NSLayoutConstraint.activate([
            iconBadge.leadingAnchor.constraint(equalTo: contentHolder.leadingAnchor, constant: 10),
            iconBadge.centerYAnchor.constraint(equalTo: contentHolder.centerYAnchor),
            iconBadge.widthAnchor.constraint(equalToConstant: 28),
            iconBadge.heightAnchor.constraint(equalToConstant: 28),

            iconView.centerXAnchor.constraint(equalTo: iconBadge.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor),

            textStack.leadingAnchor.constraint(equalTo: iconBadge.trailingAnchor, constant: 8),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: contentHolder.trailingAnchor, constant: -8),
            textStack.centerYAnchor.constraint(equalTo: contentHolder.centerYAnchor),
        ])

        if #available(macOS 26.0, *) {
            let glass = makeGlassContainer(cornerRadius: 16, style: .clear, interactive: true, content: contentHolder)
            glass.translatesAutoresizingMaskIntoConstraints = false
            addSubview(glass)
            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: 56),
                glass.topAnchor.constraint(equalTo: topAnchor),
                glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: trailingAnchor),
                glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            glassHost = glass
        } else {
            addSubview(contentHolder)
            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: 56),
                contentHolder.topAnchor.constraint(equalTo: topAnchor),
                contentHolder.leadingAnchor.constraint(equalTo: leadingAnchor),
                contentHolder.trailingAnchor.constraint(equalTo: trailingAnchor),
                contentHolder.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
    }

    func configure(title: String, subtitle: String, symbol: String, isActive: Bool, needsAttention: Bool = false) {
        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle
        active = isActive
        attention = needsAttention
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        subtitleLabel.textColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.65 : 0.62)

        if #available(macOS 26.0, *) {
            if let glass = glassHost as? NSGlassEffectView {
                // Keep glass neutral per macOS 27 Control Center; use subtle tint only for attention/press.
                if attention {
                    glass.tintColor = NSColor.systemOrange.withAlphaComponent(pressed ? 0.16 : 0.08)
                } else if pressed {
                    glass.tintColor = NSColor.labelColor.withAlphaComponent(0.06)
                } else {
                    glass.tintColor = nil
                }
            }
            if isDark {
                contentHolder.layer?.backgroundColor = NSColor.white.withAlphaComponent(hovered ? 0.06 : 0.03).cgColor
                contentHolder.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
            } else {
                contentHolder.layer?.backgroundColor = NSColor.black.withAlphaComponent(hovered ? 0.05 : 0.025).cgColor
                contentHolder.layer?.borderColor = NSColor.black.withAlphaComponent(0.09).cgColor
            }
        } else {
            let bgAlpha: CGFloat = pressed ? 0.14 : (hovered ? 0.09 : (isDark ? 0.08 : 0.05))
            contentHolder.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(bgAlpha).cgColor
            contentHolder.layer?.borderColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.14 : 0.09).cgColor
        }

        if attention {
            iconBadge.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.92).cgColor
            iconView.contentTintColor = .white
        } else if active {
            iconBadge.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            iconView.contentTintColor = .white
        } else {
            iconBadge.layer?.backgroundColor = (isDark
                ? NSColor.white.withAlphaComponent(0.14)
                : NSColor.black.withAlphaComponent(0.08)).cgColor
            iconView.contentTintColor = NSColor.labelColor.withAlphaComponent(0.65)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseUp(with event: NSEvent) {
        let wasPressed = pressed
        pressed = false
        guard wasPressed else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onTap?()
        }
    }
}

final class ActionPillButton: NSView {
    var onTap: (() -> Void)?
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let stack = NSStackView()
    private var hovered = false { didSet { updateBackground() } }
    private var pressed = false { didSet { updateBackground() } }
    private var tracking: NSTrackingArea?
    private var baseTint: NSColor = .labelColor
    private var baseFillAlpha: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 7

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        iconView.imageScaling = .scaleProportionallyDown
        iconView.isHidden = true
        label.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        label.lineBreakMode = .byTruncatingTail

        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(label)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
    }

    required init?(coder: NSCoder) { nil }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { label.stringValue }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func configure(title: String, symbol: String? = nil, font: NSFont? = nil,
                   tint: NSColor = .labelColor.withAlphaComponent(0.68),
                   fillAlpha: CGFloat = 0, cornerRadius: CGFloat = 7) {
        label.stringValue = title
        if let font { label.font = font }
        baseTint = tint
        baseFillAlpha = fillAlpha
        layer?.cornerRadius = cornerRadius
        label.textColor = tint
        if let symbol {
            iconView.isHidden = false
            let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
            iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
            iconView.contentTintColor = tint
        } else {
            iconView.isHidden = true
        }
        updateBackground()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        let alpha: CGFloat
        if pressed { alpha = max(baseFillAlpha, 0.14) }
        else if hovered { alpha = max(baseFillAlpha, 0.08) }
        else { alpha = baseFillAlpha }
        if baseFillAlpha > 0 && baseTint == .controlAccentColor {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(pressed ? 0.24 : (hovered ? 0.18 : 0.12)).cgColor
        } else {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseUp(with event: NSEvent) {
        let wasPressed = pressed
        pressed = false
        guard wasPressed else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onTap?()
        }
    }
}

final class DisplayPopoverController: NSViewController {
    static let popoverWidth: CGFloat = 300

    var onBrightnessPreview: ((Int) -> Void)?
    var onBrightnessCommit: ((Int) -> Void)?
    var onRestoreBrightness: (() -> Void)?
    var onVolumePreview: ((Int) -> Void)?
    var onVolumeCommit: ((Int) -> Void)?
    var onToggleMute: (() -> Void)?
    var onToggleAutoBrightness: (() -> Void)?
    var onToggleVolumeKeys: (() -> Void)?
    var onRequestAccessibility: (() -> Void)?
    var onShowMoreMenu: ((NSView) -> Void)?
    var onQuit: (() -> Void)?
    var onPreferredSizeChange: ((NSSize) -> Void)?

    private var lastSnapshot: PopoverSnapshot?

    private let contentHost = AppearanceObservingView()
    private let stackView = NSStackView()
    private let titleLabel = NSTextField(labelWithString: TargetDisplayProfile.displayName)
    private let badgeContainer = NSView()
    private let badgeDot = NSView()
    private let badgeLabel = NSTextField(labelWithString: "")

    private let alertBanner = NSView()
    private let alertLabel = NSTextField(wrappingLabelWithString: "")

    private let accessibilityBanner = NSView()
    private let accessibilityActionButton = ActionPillButton()

    private let slidersCard = NSView()
    private let brightnessIconBadge = IconCircleButton()
    private let brightnessValueLabel = NSTextField(labelWithString: "")
    private let restoreChip = ActionPillButton()
    private let brightnessSlider = ControlSlider()

    private let volumeValueLabel = NSTextField(labelWithString: "")
    private let muteButton = IconCircleButton()
    private let volumeSlider = ControlSlider()

    private let autoBrightnessTile = ControlToggleTile()
    private let volumeKeysTile = ControlToggleTile()

    private let dividerLine = NSView()
    private let moreButton = ActionPillButton()
    private let quitButton = ActionPillButton()

    override func loadView() {
        contentHost.translatesAutoresizingMaskIntoConstraints = false
        contentHost.onAppearanceChange = { [weak self] in
            guard let self, let snapshot = self.lastSnapshot else { return }
            self.apply(snapshot)
        }

        stackView.orientation = .vertical
        stackView.alignment = .leading
        stackView.spacing = 10
        stackView.detachesHiddenViews = true
        stackView.edgeInsets = NSEdgeInsets(top: 13, left: 14, bottom: 11, right: 14)
        stackView.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(stackView)

        NSLayoutConstraint.activate([
            contentHost.widthAnchor.constraint(equalToConstant: Self.popoverWidth),
            stackView.topAnchor.constraint(equalTo: contentHost.topAnchor),
            stackView.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            stackView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
        ])

        buildHeaderRow()
        buildAlertBanner()
        buildAccessibilityBanner()
        buildSlidersCard()
        buildTilesRow()
        buildFooterRow()

        self.view = makeGlassContainer(cornerRadius: 22, style: .regular, interactive: false, content: contentHost)
    }

    private func pinFullWidth(_ child: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(child)
        child.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -28).isActive = true
    }

    private func buildHeaderRow() {
        let row = NSView()
        let icon = NSImageView()
        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        icon.image = NSImage(systemSymbolName: "display", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        icon.contentTintColor = NSColor.labelColor.withAlphaComponent(0.70)
        icon.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        badgeContainer.wantsLayer = true
        badgeContainer.layer?.cornerRadius = 10
        badgeContainer.layer?.borderWidth = 0.5
        badgeContainer.translatesAutoresizingMaskIntoConstraints = false

        badgeDot.wantsLayer = true
        badgeDot.layer?.cornerRadius = 3
        badgeDot.translatesAutoresizingMaskIntoConstraints = false

        badgeLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false

        badgeContainer.addSubview(badgeDot)
        badgeContainer.addSubview(badgeLabel)

        row.addSubview(icon)
        row.addSubview(titleLabel)
        row.addSubview(badgeContainer)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 22),
            icon.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            titleLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            badgeContainer.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            badgeContainer.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            badgeDot.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 7),
            badgeDot.centerYAnchor.constraint(equalTo: badgeContainer.centerYAnchor),
            badgeDot.widthAnchor.constraint(equalToConstant: 6),
            badgeDot.heightAnchor.constraint(equalToConstant: 6),
            badgeLabel.leadingAnchor.constraint(equalTo: badgeDot.trailingAnchor, constant: 5),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -8),
            badgeLabel.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 2.5),
            badgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -2.5),
        ])
        pinFullWidth(row)
    }

    private func buildAlertBanner() {
        alertBanner.wantsLayer = true
        alertBanner.layer?.cornerRadius = 12
        alertBanner.layer?.borderWidth = 0.5
        alertBanner.isHidden = true

        let icon = NSImageView()
        let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        icon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
        icon.contentTintColor = .systemOrange
        icon.translatesAutoresizingMaskIntoConstraints = false

        alertLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        alertLabel.textColor = .labelColor
        alertLabel.maximumNumberOfLines = 2
        alertLabel.lineBreakMode = .byTruncatingTail
        alertLabel.preferredMaxLayoutWidth = Self.popoverWidth - 68
        alertLabel.translatesAutoresizingMaskIntoConstraints = false

        alertBanner.addSubview(icon)
        alertBanner.addSubview(alertLabel)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: alertBanner.leadingAnchor, constant: 10),
            icon.topAnchor.constraint(equalTo: alertBanner.topAnchor, constant: 9),
            icon.widthAnchor.constraint(equalToConstant: 14),
            alertLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            alertLabel.trailingAnchor.constraint(equalTo: alertBanner.trailingAnchor, constant: -10),
            alertLabel.topAnchor.constraint(equalTo: alertBanner.topAnchor, constant: 8),
            alertLabel.bottomAnchor.constraint(equalTo: alertBanner.bottomAnchor, constant: -8),
        ])
        pinFullWidth(alertBanner)
    }

    private func buildAccessibilityBanner() {
        accessibilityBanner.wantsLayer = true
        accessibilityBanner.layer?.cornerRadius = 12
        accessibilityBanner.layer?.borderWidth = 0.5
        accessibilityBanner.isHidden = true

        let icon = NSImageView()
        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        icon.image = NSImage(systemSymbolName: "lock.shield.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
        icon.contentTintColor = .systemOrange
        icon.translatesAutoresizingMaskIntoConstraints = false

        let primary = NSTextField(labelWithString: "需授权辅助功能以启用键盘音量键")
        primary.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        primary.textColor = .labelColor
        primary.lineBreakMode = .byTruncatingTail

        let secondary = NSTextField(labelWithString: "更新后若已勾选，请先点“−”移除旧项再添加")
        secondary.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        secondary.textColor = .secondaryLabelColor
        secondary.lineBreakMode = .byTruncatingTail

        let textStack = NSStackView(views: [primary, secondary])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1
        textStack.translatesAutoresizingMaskIntoConstraints = false

        accessibilityActionButton.configure(
            title: "去开启 ›",
            font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
            tint: .controlAccentColor,
            fillAlpha: 0.12,
            cornerRadius: 7
        )
        accessibilityActionButton.translatesAutoresizingMaskIntoConstraints = false
        accessibilityActionButton.onTap = { [weak self] in self?.onRequestAccessibility?() }

        accessibilityBanner.addSubview(icon)
        accessibilityBanner.addSubview(textStack)
        accessibilityBanner.addSubview(accessibilityActionButton)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: accessibilityBanner.leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: accessibilityBanner.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 15),
            textStack.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: accessibilityActionButton.leadingAnchor, constant: -6),
            textStack.topAnchor.constraint(equalTo: accessibilityBanner.topAnchor, constant: 7),
            textStack.bottomAnchor.constraint(equalTo: accessibilityBanner.bottomAnchor, constant: -7),
            accessibilityActionButton.trailingAnchor.constraint(equalTo: accessibilityBanner.trailingAnchor, constant: -7),
            accessibilityActionButton.centerYAnchor.constraint(equalTo: accessibilityBanner.centerYAnchor),
        ])
        pinFullWidth(accessibilityBanner)
    }

    private func buildSlidersCard() {
        let bTitle = NSTextField(labelWithString: "亮度")
        bTitle.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        bTitle.textColor = .labelColor
        bTitle.translatesAutoresizingMaskIntoConstraints = false

        restoreChip.configure(
            title: "恢复 30%",
            font: NSFont.systemFont(ofSize: 11, weight: .medium),
            tint: .controlAccentColor,
            fillAlpha: 0.12,
            cornerRadius: 7
        )
        restoreChip.translatesAutoresizingMaskIntoConstraints = false
        restoreChip.onTap = { [weak self] in self?.onRestoreBrightness?() }

        brightnessValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        brightnessValueLabel.alignment = .right
        brightnessValueLabel.translatesAutoresizingMaskIntoConstraints = false

        brightnessIconBadge.isInteractiveButton = false
        brightnessIconBadge.symbolName = "sun.max.fill"
        brightnessIconBadge.customAccessibilityLabel = "亮度"
        brightnessIconBadge.translatesAutoresizingMaskIntoConstraints = false

        brightnessSlider.customAccessibilityLabel = "显示器亮度"
        brightnessSlider.translatesAutoresizingMaskIntoConstraints = false
        brightnessSlider.onPreview = { [weak self] val in
            self?.brightnessValueLabel.stringValue = "\(val)%"
            self?.onBrightnessPreview?(val)
        }
        brightnessSlider.onCommit = { [weak self] val in
            self?.onBrightnessCommit?(val)
        }

        let vTitle = NSTextField(labelWithString: "音量")
        vTitle.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        vTitle.textColor = .labelColor
        vTitle.translatesAutoresizingMaskIntoConstraints = false

        volumeValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        volumeValueLabel.alignment = .right
        volumeValueLabel.translatesAutoresizingMaskIntoConstraints = false

        muteButton.customAccessibilityLabel = "静音显示器"
        muteButton.translatesAutoresizingMaskIntoConstraints = false
        muteButton.onTap = { [weak self] in self?.onToggleMute?() }

        volumeSlider.customAccessibilityLabel = "显示器音量"
        volumeSlider.translatesAutoresizingMaskIntoConstraints = false
        volumeSlider.onPreview = { [weak self] val in
            self?.volumeValueLabel.stringValue = "\(val)%"
            self?.volumeSlider.isDimmed = false
            self?.onVolumePreview?(val)
        }
        volumeSlider.onCommit = { [weak self] val in
            self?.onVolumeCommit?(val)
        }

        for sub in [bTitle, restoreChip, brightnessValueLabel, brightnessIconBadge, brightnessSlider,
                    vTitle, volumeValueLabel, muteButton, volumeSlider] {
            slidersCard.addSubview(sub)
        }

        NSLayoutConstraint.activate([
            bTitle.leadingAnchor.constraint(equalTo: slidersCard.leadingAnchor),
            bTitle.topAnchor.constraint(equalTo: slidersCard.topAnchor, constant: 2),
            brightnessValueLabel.trailingAnchor.constraint(equalTo: slidersCard.trailingAnchor),
            brightnessValueLabel.centerYAnchor.constraint(equalTo: bTitle.centerYAnchor),
            restoreChip.trailingAnchor.constraint(equalTo: brightnessValueLabel.leadingAnchor, constant: -6),
            restoreChip.centerYAnchor.constraint(equalTo: bTitle.centerYAnchor),

            brightnessIconBadge.leadingAnchor.constraint(equalTo: slidersCard.leadingAnchor),
            brightnessIconBadge.topAnchor.constraint(equalTo: bTitle.bottomAnchor, constant: 7),
            brightnessIconBadge.widthAnchor.constraint(equalToConstant: 28),
            brightnessIconBadge.heightAnchor.constraint(equalToConstant: 28),

            brightnessSlider.leadingAnchor.constraint(equalTo: brightnessIconBadge.trailingAnchor, constant: 8),
            brightnessSlider.trailingAnchor.constraint(equalTo: slidersCard.trailingAnchor),
            brightnessSlider.centerYAnchor.constraint(equalTo: brightnessIconBadge.centerYAnchor),
            brightnessSlider.heightAnchor.constraint(equalToConstant: 26),

            vTitle.leadingAnchor.constraint(equalTo: slidersCard.leadingAnchor),
            vTitle.topAnchor.constraint(equalTo: brightnessIconBadge.bottomAnchor, constant: 12),
            volumeValueLabel.trailingAnchor.constraint(equalTo: slidersCard.trailingAnchor),
            volumeValueLabel.centerYAnchor.constraint(equalTo: vTitle.centerYAnchor),

            muteButton.leadingAnchor.constraint(equalTo: slidersCard.leadingAnchor),
            muteButton.topAnchor.constraint(equalTo: vTitle.bottomAnchor, constant: 7),
            muteButton.widthAnchor.constraint(equalToConstant: 28),
            muteButton.heightAnchor.constraint(equalToConstant: 28),
            muteButton.bottomAnchor.constraint(equalTo: slidersCard.bottomAnchor, constant: -2),

            volumeSlider.leadingAnchor.constraint(equalTo: muteButton.trailingAnchor, constant: 8),
            volumeSlider.trailingAnchor.constraint(equalTo: slidersCard.trailingAnchor),
            volumeSlider.centerYAnchor.constraint(equalTo: muteButton.centerYAnchor),
            volumeSlider.heightAnchor.constraint(equalToConstant: 26),
        ])
        pinFullWidth(slidersCard)
    }

    private func buildTilesRow() {
        let row = NSStackView(views: [autoBrightnessTile, volumeKeysTile])
        row.orientation = .horizontal
        row.distribution = .fillEqually
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false

        autoBrightnessTile.onTap = { [weak self] in self?.onToggleAutoBrightness?() }
        volumeKeysTile.onTap = { [weak self] in self?.onToggleVolumeKeys?() }

        if #available(macOS 26.0, *) {
            let container = NSGlassEffectContainerView()
            container.spacing = 8
            container.contentView = row
            pinFullWidth(container)
        } else {
            pinFullWidth(row)
        }
    }

    private func buildFooterRow() {
        dividerLine.wantsLayer = true
        dividerLine.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(dividerLine)
        NSLayoutConstraint.activate([
            dividerLine.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -28),
            dividerLine.heightAnchor.constraint(equalToConstant: 0.5),
        ])

        let footer = NSView()
        moreButton.configure(title: "更多设置 ▾", symbol: "gearshape")
        moreButton.translatesAutoresizingMaskIntoConstraints = false
        moreButton.onTap = { [weak self] in
            guard let self else { return }
            self.onShowMoreMenu?(self.moreButton)
        }

        quitButton.configure(title: "退出", symbol: "power")
        quitButton.toolTip = "退出并恢复日常亮度"
        quitButton.translatesAutoresizingMaskIntoConstraints = false
        quitButton.onTap = { [weak self] in self?.onQuit?() }

        footer.addSubview(moreButton)
        footer.addSubview(quitButton)

        NSLayoutConstraint.activate([
            footer.heightAnchor.constraint(equalToConstant: 24),
            moreButton.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            moreButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            quitButton.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            quitButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
        ])
        pinFullWidth(footer)
    }

    func apply(_ snapshot: PopoverSnapshot) {
        lastSnapshot = snapshot
        if !isViewLoaded { _ = view }

        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let secondaryInk = NSColor.labelColor.withAlphaComponent(isDark ? 0.72 : 0.68)

        dividerLine.layer?.backgroundColor = (isDark
            ? NSColor.white.withAlphaComponent(0.14)
            : NSColor.black.withAlphaComponent(0.10)).cgColor

        brightnessValueLabel.textColor = secondaryInk
        volumeValueLabel.textColor = secondaryInk
        moreButton.configure(title: "更多设置 ▾", symbol: "gearshape", tint: secondaryInk)
        quitButton.configure(title: "退出", symbol: "power", tint: secondaryInk)

        let badge = snapshot.statusBadge
        badgeLabel.stringValue = badge.text
        badgeContainer.layer?.borderColor = (isDark
            ? NSColor.white.withAlphaComponent(0.14)
            : NSColor.black.withAlphaComponent(0.08)).cgColor
        switch badge.style {
        case .normal:
            badgeContainer.layer?.backgroundColor = (isDark
                ? NSColor.white.withAlphaComponent(0.12)
                : NSColor.black.withAlphaComponent(0.06)).cgColor
            badgeDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            badgeLabel.textColor = secondaryInk
        case .movie:
            badgeContainer.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
            badgeDot.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            badgeLabel.textColor = .controlAccentColor
        case .manual:
            badgeContainer.layer?.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.15).cgColor
            badgeDot.layer?.backgroundColor = NSColor.systemBlue.cgColor
            badgeLabel.textColor = .systemBlue
        case .warning:
            badgeContainer.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.16).cgColor
            badgeDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            badgeLabel.textColor = .systemOrange
        case .muted:
            badgeContainer.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            badgeDot.layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor
            badgeLabel.textColor = .tertiaryLabelColor
        }

        if let alert = snapshot.alertMessage {
            alertBanner.isHidden = false
            alertBanner.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(isDark ? 0.16 : 0.12).cgColor
            alertBanner.layer?.borderColor = NSColor.systemOrange.withAlphaComponent(0.28).cgColor
            alertLabel.stringValue = alert
        } else {
            alertBanner.isHidden = true
        }

        if snapshot.showAccessibilityBanner {
            accessibilityBanner.isHidden = false
            accessibilityBanner.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(isDark ? 0.14 : 0.11).cgColor
            accessibilityBanner.layer?.borderColor = NSColor.systemOrange.withAlphaComponent(0.25).cgColor
        } else {
            accessibilityBanner.isHidden = true
        }

        let controlsEnabled = !snapshot.suspended && snapshot.displayConnected
        brightnessIconBadge.isEnabled = controlsEnabled
        brightnessSlider.isEnabled = controlsEnabled
        if !brightnessSlider.isDragging {
            brightnessSlider.value = snapshot.effectiveBrightness
            brightnessValueLabel.stringValue = "\(snapshot.effectiveBrightness)%"
        }
        restoreChip.isHidden = !snapshot.showRestoreBrightnessChip
        restoreChip.configure(
            title: "恢复 \(snapshot.dailyBrightness)%",
            font: NSFont.systemFont(ofSize: 11, weight: .medium),
            tint: .controlAccentColor,
            fillAlpha: 0.12,
            cornerRadius: 7
        )

        volumeSlider.isEnabled = controlsEnabled
        muteButton.isEnabled = controlsEnabled
        muteButton.isActive = snapshot.muted
        let volLevel = snapshot.volume ?? 50
        if snapshot.muted || volLevel == 0 {
            muteButton.symbolName = "speaker.slash.fill"
            muteButton.variableValue = nil
        } else {
            muteButton.symbolName = "speaker.wave.3.fill"
            muteButton.variableValue = Double(volLevel) / 100.0
        }
        if !volumeSlider.isDragging {
            volumeSlider.value = volLevel
            volumeSlider.isDimmed = snapshot.muted
            if let vol = snapshot.volume {
                volumeValueLabel.stringValue = snapshot.muted ? "静音 · \(vol)%" : "\(vol)%"
            } else {
                volumeValueLabel.stringValue = "…"
            }
        }

        autoBrightnessTile.configure(
            title: "自动增亮",
            subtitle: snapshot.autoBrightnessSubtitle,
            symbol: "play.rectangle.fill",
            isActive: snapshot.enabled
        )
        volumeKeysTile.configure(
            title: "键盘音量键",
            subtitle: snapshot.volumeKeysSubtitle,
            symbol: "speaker.wave.3.fill",
            isActive: snapshot.volumeKeysEnabled && snapshot.isTargetAudioOutput && snapshot.volumeKeysActive,
            needsAttention: snapshot.showAccessibilityBanner
        )

        contentHost.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        let fitting = view.fittingSize
        onPreferredSizeChange?(NSSize(width: Self.popoverWidth, height: ceil(fitting.height)))
    }
}

final class DisplayControlPanel {
    let controller = DisplayPopoverController()
    private let panel: NSPanel
    private weak var anchoredButton: NSStatusBarButton?
    private var currentSize = NSSize(width: DisplayPopoverController.popoverWidth, height: 260)
    private var isClosing = false

    var isVisible: Bool { panel.isVisible && !isClosing }
    var onClose: (() -> Void)?

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: DisplayPopoverController.popoverWidth, height: 260),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentViewController = controller

        controller.onPreferredSizeChange = { [weak self] size in
            self?.handleSizeChange(size)
        }
    }

    func show(below button: NSStatusBarButton, snapshot: PopoverSnapshot) {
        anchoredButton = button
        isClosing = false
        controller.apply(snapshot)
        let target = frameBelow(button: button, size: currentSize)
        panel.setFrame(target, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    func update(snapshot: PopoverSnapshot) {
        controller.apply(snapshot)
    }

    func close(animated: Bool = true) {
        guard panel.isVisible else { return }
        onClose?()
        if !animated {
            isClosing = false
            panel.orderOut(nil)
            return
        }
        isClosing = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.10
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.isClosing else { return }
            self.isClosing = false
            self.panel.orderOut(nil)
        })
    }

    private func handleSizeChange(_ size: NSSize) {
        currentSize = size
        guard panel.isVisible else { return }
        if let button = anchoredButton {
            let nextFrame = frameBelow(button: button, size: size)
            panel.setFrame(nextFrame, display: true)
        } else {
            let old = panel.frame
            let nextFrame = NSRect(x: old.origin.x, y: old.maxY - size.height, width: size.width, height: size.height)
            panel.setFrame(nextFrame, display: true)
        }
    }

    private func frameBelow(button: NSStatusBarButton, size: NSSize) -> NSRect {
        guard let buttonWindow = button.window else {
            return NSRect(origin: panel.frame.origin, size: size)
        }
        let rectInWindow = button.convert(button.bounds, to: nil)
        let screenRect = buttonWindow.convertToScreen(rectInWindow)
        let screen = buttonWindow.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = round(screenRect.midX - size.width / 2)
        let minX = visible.minX + 8
        let maxX = visible.maxX - size.width - 8
        x = max(minX, min(maxX, x))
        let y = round(screenRect.minY - size.height - 6)
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }
}
