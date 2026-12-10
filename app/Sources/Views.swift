// The window's own controls: colors, the status chip, the shutter button, the photo thumbnail
// and the labelled stepper. Everything is drawn for the dark window the app always uses.

import AppKit

enum Theme {
    static let window = NSColor(srgbRed: 0.09, green: 0.09, blue: 0.10, alpha: 1)
    static let card = NSColor(white: 1, alpha: 0.06)
    static let hairline = NSColor(white: 1, alpha: 0.09)
    static let text = NSColor(white: 1, alpha: 0.92)
    static let secondary = NSColor(white: 1, alpha: 0.55)
    static let tertiary = NSColor(white: 1, alpha: 0.30)
    static let scrim = NSColor(white: 0, alpha: 0.55)
    static let green = NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1)
    static let red = NSColor(srgbRed: 1.00, green: 0.27, blue: 0.23, alpha: 1)
    static let amber = NSColor(srgbRed: 1.00, green: 0.62, blue: 0.04, alpha: 1)
    static let gray = NSColor(white: 1, alpha: 0.35)
}

/// A capsule with a colored dot and a line of text. With `onClick` set it acts as a button.
final class Chip: NSView {
    var onClick: (() -> Void)?
    private let dot = NSView()
    private let label = NSTextField(labelWithString: "")
    private let fill: NSColor

    init(fill: NSColor, fontSize: CGFloat = 12) {
        self.fill = fill
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = fill.cgColor
        layer?.cornerRadius = 13
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        label.font = .systemFont(ofSize: fontSize, weight: .medium)
        label.textColor = Theme.text
        label.lineBreakMode = .byTruncatingTail
        for v in [dot, label] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(clicked)))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func set(_ text: String, _ color: NSColor) {
        label.stringValue = text
        dot.layer?.backgroundColor = color.cgColor
        setAccessibilityLabel(text)
    }

    @objc private func clicked() { onClick?() }

    // The chip sits in the title bar area: a click must press it, not drag the window.
    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        if onClick != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }
}

/// The round camera button on the picture.
final class ShutterButton: NSControl {
    private var pressed = false { didSet { needsDisplay = true } }

    override var intrinsicContentSize: NSSize { NSSize(width: 58, height: 58) }
    override var isEnabled: Bool { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = isEnabled ? 1 : 0.35
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 2.5, dy: 2.5))
        ring.lineWidth = 3
        NSColor(white: 1, alpha: 0.95 * alpha).setStroke()
        ring.stroke()
        NSColor(white: 1, alpha: (pressed ? 0.6 : 0.95) * alpha).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: pressed ? 9 : 7, dy: pressed ? 9 : 7)).fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressed = true
    }

    override func mouseUp(with event: NSEvent) {
        guard pressed else { return }
        pressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)), let action { NSApp.sendAction(action, to: target, from: self) }
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "Take Photo" }
}

/// The last photo, small, in the corner of the picture. A click shows the photos folder.
final class Thumbnail: NSControl {
    private var image: NSImage?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.masksToBounds = true
        layer?.borderWidth = 1.5
        layer?.borderColor = NSColor(white: 1, alpha: 0.85).cgColor
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resizeAspectFill
        isHidden = true
        toolTip = "Show photos"
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: 76, height: 48) }

    func show(_ url: URL?) {
        guard let url, let image = NSImage(contentsOf: url) else { return }
        self.image = image
        layer?.contents = image
        isHidden = false
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)), let action { NSApp.sendAction(action, to: target, from: self) }
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "Show photos" }
}

/// A small caption over a value with a stepper: one setting in the control strip.
final class StepperField: NSView {
    let stepper = NSStepper()
    private let caption = NSTextField(labelWithString: "")
    private let value = NSTextField(labelWithString: "")

    init(_ title: String, range: ClosedRange<Double>, step: Double, current: Double, target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        caption.stringValue = title.uppercased()
        caption.font = .systemFont(ofSize: 10, weight: .semibold)
        caption.textColor = Theme.secondary
        value.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        value.textColor = Theme.text
        stepper.minValue = range.lowerBound
        stepper.maxValue = range.upperBound
        stepper.increment = step
        stepper.doubleValue = current
        stepper.valueWraps = false
        stepper.autorepeat = true
        stepper.controlSize = .small
        stepper.target = target
        stepper.action = action
        stepper.setAccessibilityLabel(title)
        for v in [caption, value, stepper] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            caption.topAnchor.constraint(equalTo: topAnchor),
            caption.leadingAnchor.constraint(equalTo: leadingAnchor),
            caption.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            value.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 5),
            value.leadingAnchor.constraint(equalTo: leadingAnchor),
            value.bottomAnchor.constraint(equalTo: bottomAnchor),
            // Wide enough for the longest value, so the stepper does not move as it changes.
            value.widthAnchor.constraint(greaterThanOrEqualToConstant: 74),
            stepper.leadingAnchor.constraint(equalTo: value.trailingAnchor, constant: 6),
            stepper.centerYAnchor.constraint(equalTo: value.centerYAnchor),
            stepper.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ text: String, enabled: Bool) {
        value.stringValue = text
        value.textColor = enabled ? Theme.text : Theme.tertiary
        stepper.isEnabled = enabled
    }
}

func hairline(vertical: Bool) -> NSView {
    let v = NSView()
    v.wantsLayer = true
    v.layer?.backgroundColor = Theme.hairline.cgColor
    v.translatesAutoresizingMaskIntoConstraints = false
    (vertical ? v.widthAnchor : v.heightAnchor).constraint(equalToConstant: 1).isActive = true
    return v
}
