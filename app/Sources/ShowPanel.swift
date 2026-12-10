// Everything in the window under the title bar: one large picture and, beside it, what goes
// with it. In a narrow window the text moves under the picture.
//
// Until Claude shows something the large picture is the live camera and the three steps that get
// a new user going sit beside it. What Claude shows is a card: its marked photo, a title, and a
// line for every numbered point on the photo, with a warning when there is one. Cards of one
// guide form a row of steps the user pages through. The live camera stays small in the corner;
// a click on it swaps the two pictures.

import AppKit

/// One card from Claude.
struct Shown {
    struct Point {
        let text: String
        let color: NSColor
        let onPhoto: Bool
    }

    let file: URL
    let title, caption, warning, guide: String
    let points: [Point]
    let step, total: Int        // 0 when the card is not a step of a guide
    let time: Date
}

final class ShowPanel: NSView {
    var onConnect: (() -> Void)?
    /// Called when the live picture moves between the large place and the small one.
    var onLiveSize: ((_ large: Bool) -> Void)?

    private var cards: [Shown] = []         // the cards of the guide on screen, in step order
    private var current = 0
    private var lastArrival = Date.distantPast
    private weak var live: NSView?
    private var liveIsLarge = true
    private var isWide = false
    private var aspect: CGFloat = 16.0 / 9      // width over height of the photo on screen
    private var placement: [NSLayoutConstraint] = []
    private var arrangement: [NSLayoutConstraint] = []
    private var keys: Any?

    private let main = NSStackView()        // the large place with the step buttons under it
    private let stage = NSView()            // the large place
    private let side = NSView()             // the text, right of the picture or under it
    private let content = NSStackView()     // in `side`: the first-run guide or the card
    private let slot = NSView()             // the small place
    private let cover = SwapCover()         // lies over the small picture and takes its clicks
    private let imageBox = NSView()
    private let imageView = NSImageView()
    private let chip = Chip(fill: Theme.scrim)

    private let guide = NSStackView()
    private let cameraRow = GuideRow(1, "Point a camera at your bench")
    private let claudeRow = GuideRow(2, "Connect Claude Code")
    private let askRow = GuideRow(3, "Ask out loud")

    private let card = NSStackView()
    private let kicker = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let captionLabel = NSTextField(wrappingLabelWithString: "")
    private let lines = NSStackView()

    private let nav = NSView()
    private let back = NSButton(title: "‹  Back", target: nil, action: nil)
    private let next = NSButton(title: "Next  ›", target: nil, action: nil)
    private let dots = StepDots()

    private let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    /// Steps that arrive this soon after each other are one answer: the user stays on their step.
    private static let batchGap: TimeInterval = 45
    private static let wideFrom: CGFloat = 820

    override init(frame: NSRect) {
        super.init(frame: frame)

        imageBox.wantsLayer = true
        imageBox.layer?.backgroundColor = NSColor.black.cgColor
        imageBox.layer?.masksToBounds = true
        imageView.imageScaling = .scaleProportionallyUpOrDown
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            imageView.setContentHuggingPriority(.init(1), for: axis)
            imageView.setContentCompressionResistancePriority(.init(1), for: axis)
            stage.setContentHuggingPriority(.init(1), for: axis)
            stage.setContentCompressionResistancePriority(.init(1), for: axis)
        }
        imageView.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(openImage)))
        imageView.toolTip = "Open the picture"
        for v in [imageView, chip] {
            v.translatesAutoresizingMaskIntoConstraints = false
            imageBox.addSubview(v)
        }

        buildGuide()
        buildCard()
        buildNav()

        main.orientation = .vertical
        main.alignment = .leading
        main.spacing = 12
        main.addArrangedSubview(stage)
        main.addArrangedSubview(nav)
        content.orientation = .vertical
        content.alignment = .leading
        content.addArrangedSubview(guide)
        content.addArrangedSubview(card)
        for v in [content, slot] {
            v.translatesAutoresizingMaskIntoConstraints = false
            side.addSubview(v)
        }
        for v in [main, side, imageBox, cover] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        imageBox.isHidden = true
        cover.isHidden = true
        cover.target = self
        cover.action = #selector(swap)
        let short = side.heightAnchor.constraint(equalToConstant: 0)    // under the picture: as short as the text
        short.priority = .init(200)

        NSLayoutConstraint.activate([
            main.topAnchor.constraint(equalTo: topAnchor),
            main.leadingAnchor.constraint(equalTo: leadingAnchor),
            stage.widthAnchor.constraint(equalTo: main.widthAnchor),
            stage.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
            nav.widthAnchor.constraint(equalTo: main.widthAnchor),
            side.trailingAnchor.constraint(equalTo: trailingAnchor),
            side.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.topAnchor.constraint(equalTo: side.topAnchor),
            content.leadingAnchor.constraint(equalTo: side.leadingAnchor, constant: 4),
            content.bottomAnchor.constraint(lessThanOrEqualTo: side.bottomAnchor),
            guide.widthAnchor.constraint(equalTo: content.widthAnchor),
            card.widthAnchor.constraint(equalTo: content.widthAnchor),
            short,

            imageView.topAnchor.constraint(equalTo: imageBox.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: imageBox.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: imageBox.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: imageBox.trailingAnchor),
            chip.topAnchor.constraint(equalTo: imageBox.topAnchor, constant: 14),
            chip.leadingAnchor.constraint(equalTo: imageBox.leadingAnchor, constant: 14),

            cover.topAnchor.constraint(equalTo: slot.topAnchor),
            cover.bottomAnchor.constraint(equalTo: slot.bottomAnchor),
            cover.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
        ])
        arrange()
        show()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { if let keys { NSEvent.removeMonitor(keys) } }

    private func buildGuide() {
        let heading = NSTextField(wrappingLabelWithString: "Claude can see your workbench")
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        heading.textColor = Theme.text
        let intro = NSTextField(wrappingLabelWithString:
            "Rasat photographs your bench while you talk to Claude Code. Claude answers from the photos "
            + "and shows you here what it means, marked on the photo.")
        intro.font = .systemFont(ofSize: 13)
        intro.textColor = Theme.secondary
        askRow.set(done: false, "In Claude Code, start Dictation, point at a part and ask: \"Is this the right pin?\"")
        claudeRow.button.target = self
        claudeRow.button.action = #selector(connectClicked)

        guide.orientation = .vertical
        guide.alignment = .leading
        guide.spacing = 14
        for v in [heading, intro, cameraRow, claudeRow, askRow] {
            guide.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: guide.widthAnchor).isActive = true
        }
        guide.setCustomSpacing(6, after: heading)
        guide.setCustomSpacing(18, after: intro)
    }

    private func buildCard() {
        kicker.font = .systemFont(ofSize: 12, weight: .semibold)
        kicker.textColor = Theme.secondary
        kicker.lineBreakMode = .byTruncatingTail
        titleLabel.font = .systemFont(ofSize: 18, weight: .semibold)
        titleLabel.textColor = Theme.text
        titleLabel.maximumNumberOfLines = 3
        captionLabel.font = .systemFont(ofSize: 13)
        captionLabel.textColor = Theme.text.withAlphaComponent(0.78)
        captionLabel.maximumNumberOfLines = 6
        captionLabel.isSelectable = true
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 10

        card.orientation = .vertical
        card.alignment = .leading
        card.spacing = 8
        for v in [kicker, titleLabel, captionLabel, lines] {
            card.addArrangedSubview(v)
            v.setContentCompressionResistancePriority(.required, for: .vertical)
            v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            v.widthAnchor.constraint(equalTo: card.widthAnchor).isActive = true
        }
        card.setCustomSpacing(4, after: kicker)
        card.setCustomSpacing(14, after: captionLabel)
    }

    private func buildNav() {
        back.target = self
        back.action = #selector(goBack)
        next.target = self
        next.action = #selector(goNext)
        for button in [back, next] {
            button.bezelStyle = .rounded
            button.controlSize = .large
        }
        back.toolTip = "Previous step (left arrow)"
        for v in [back, dots, next] {
            v.translatesAutoresizingMaskIntoConstraints = false
            nav.addSubview(v)
        }
        NSLayoutConstraint.activate([
            nav.heightAnchor.constraint(equalToConstant: 32),
            back.leadingAnchor.constraint(equalTo: nav.leadingAnchor),
            back.centerYAnchor.constraint(equalTo: nav.centerYAnchor),
            back.widthAnchor.constraint(greaterThanOrEqualToConstant: 92),
            next.trailingAnchor.constraint(equalTo: nav.trailingAnchor),
            next.centerYAnchor.constraint(equalTo: nav.centerYAnchor),
            next.widthAnchor.constraint(greaterThanOrEqualToConstant: 92),
            dots.centerXAnchor.constraint(equalTo: nav.centerXAnchor),
            dots.centerYAnchor.constraint(equalTo: nav.centerYAnchor),
        ])
    }

    /// The live camera view. It is laid out here because it moves between the two places.
    func attach(live view: NSView) {
        live = view
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view, positioned: .below, relativeTo: cover)
        place()
    }

    /// Where the user stands in the three steps. `claude` is nil while the plugin is installing.
    func setGuide(camera: String?, claude: ClaudeLink.State?) {
        guard !guide.isHidden else { return }
        cameraRow.set(done: camera != nil, camera.map { "\($0) is showing." }
                      ?? "Any webcam works. Pick it at the top of the picture.")
        switch claude {
        case .connected: claudeRow.set(done: true, "A Claude Code session is open and can see your bench.")
        case .idle: claudeRow.set(done: true, "The plugin is installed. Open Claude Code in your terminal.")
        case .notInstalled: claudeRow.set(done: false, "Install the Rasat plugin with one click.", button: "Connect")
        case nil: claudeRow.set(done: false, "Installing the plugin…")
        }
    }

    @objc private func connectClicked() { onConnect?() }

    // MARK: cards

    /// A new card from Claude. A step of the guide on screen joins it; anything else starts over.
    func add(_ new: Shown) {
        let joins = new.step > 0 && !new.guide.isEmpty && new.guide == cards.first?.guide
        // Steps sent in one answer arrive seconds apart: the user stays on the step they read.
        let stays = joins && -lastArrival.timeIntervalSinceNow < Self.batchGap
        lastArrival = Date()
        if joins {
            let reading = cards[current].step
            cards.removeAll { $0.step == new.step }
            cards.append(new)
            cards.sort { $0.step < $1.step }
            let target = stays && reading != new.step ? reading : new.step
            current = cards.firstIndex { $0.step == target } ?? cards.count - 1
        } else {
            cards = [new]
            current = 0
        }
        liveIsLarge = false
        arrange()
        show()
        place()
    }

    @objc private func goBack() { move(-1) }
    @objc private func goNext() { move(1) }

    private func move(_ by: Int) {
        guard cards.indices.contains(current + by) else { return }
        current += by
        show()
        liveIsLarge = false
        place()
    }

    /// Fills the text and the step buttons for the card on screen.
    private func show() {
        guide.isHidden = !cards.isEmpty
        card.isHidden = cards.isEmpty
        guard cards.indices.contains(current) else {
            nav.isHidden = true
            return
        }
        let shown = cards[current]
        let total = max(cards.map(\.total).max() ?? 0, cards.last?.step ?? 0)
        let stepped = shown.step > 0 && total > 1
        let image = NSImage(contentsOf: shown.file)
        imageView.image = image
        if let size = image?.representations.first.map({ CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) }),
           size.width > 0, size.height > 0 {
            aspect = size.width / size.height
        }
        chip.set("From Claude  ·  \(clock.string(from: shown.time))", Theme.text)
        kicker.stringValue = stepped ? "\(shown.guide.uppercased())   \(shown.step) / \(total)" : shown.guide.uppercased()
        kicker.isHidden = shown.guide.isEmpty
        titleLabel.stringValue = shown.title
        titleLabel.isHidden = shown.title.isEmpty
        captionLabel.stringValue = shown.caption
        captionLabel.isHidden = shown.caption.isEmpty

        lines.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var rows: [NSView] = []
        var number = 0
        for point in shown.points {
            if point.onPhoto { number += 1 }
            rows.append(point.onPhoto ? LineRow(badge: "\(number)", color: point.color, text: point.text)
                                      : LineRow(badge: "", color: Theme.tertiary, text: point.text))
        }
        if !shown.warning.isEmpty { rows.append(LineRow(badge: "!", color: Theme.red, text: shown.warning, boxed: true)) }
        for row in rows {
            lines.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: lines.widthAnchor).isActive = true
        }
        if !shown.warning.isEmpty, rows.count > 1 { lines.setCustomSpacing(16, after: rows[rows.count - 2]) }
        lines.isHidden = rows.isEmpty

        nav.isHidden = !stepped
        guard stepped else { return }
        let have = Set(cards.map(\.step))
        dots.states = (1...total).map { n in
            n == shown.step ? .current : n < shown.step ? .done : have.contains(n) ? .ready : .waiting
        }
        back.isEnabled = current > 0
        next.isEnabled = current < cards.count - 1
        next.toolTip = next.isEnabled ? "Next step (right arrow)"
            : shown.step < total ? "Claude has not sent this step yet" : "This is the last step"
    }

    @objc private func swap() {
        liveIsLarge.toggle()
        place()
    }

    @objc private func openImage() {
        if cards.indices.contains(current) { NSWorkspace.shared.open(cards[current].file) }
    }

    // MARK: layout

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if (newSize.width >= Self.wideFrom) != isWide {
            isWide.toggle()
            arrange()
        }
    }

    /// Text beside the picture in a wide window, under it in a narrow one.
    private func arrange() {
        NSLayoutConstraint.deactivate(arrangement)
        let small = !cards.isEmpty      // the small picture exists once Claude has shown something
        slot.isHidden = !small
        if isWide {
            arrangement = [
                main.bottomAnchor.constraint(equalTo: bottomAnchor),
                side.topAnchor.constraint(equalTo: topAnchor),
                side.leadingAnchor.constraint(equalTo: main.trailingAnchor, constant: 22),
                side.widthAnchor.constraint(equalToConstant: 340),
                content.trailingAnchor.constraint(equalTo: side.trailingAnchor),
            ]
            if small {
                arrangement += [
                    slot.leadingAnchor.constraint(equalTo: side.leadingAnchor, constant: 4),
                    slot.bottomAnchor.constraint(equalTo: side.bottomAnchor),
                    slot.widthAnchor.constraint(equalToConstant: 208),
                    slot.heightAnchor.constraint(equalToConstant: 117),
                    content.bottomAnchor.constraint(lessThanOrEqualTo: slot.topAnchor, constant: -16),
                ]
            }
        } else {
            arrangement = [
                main.trailingAnchor.constraint(equalTo: trailingAnchor),
                side.topAnchor.constraint(equalTo: main.bottomAnchor, constant: 14),
                side.leadingAnchor.constraint(equalTo: leadingAnchor),
            ]
            if small {
                arrangement += [
                    slot.trailingAnchor.constraint(equalTo: side.trailingAnchor),
                    slot.topAnchor.constraint(equalTo: side.topAnchor),
                    slot.widthAnchor.constraint(equalToConstant: 168),
                    slot.heightAnchor.constraint(equalToConstant: 95),
                    slot.bottomAnchor.constraint(lessThanOrEqualTo: side.bottomAnchor),
                    content.trailingAnchor.constraint(equalTo: slot.leadingAnchor, constant: -16),
                ]
            } else {
                arrangement.append(content.trailingAnchor.constraint(equalTo: side.trailingAnchor))
            }
        }
        NSLayoutConstraint.activate(arrangement)
    }

    /// Puts the live picture and Claude's picture in the large place and the small one.
    private func place() {
        NSLayoutConstraint.deactivate(placement)
        placement = []
        func pin(_ view: NSView, large: Bool) {
            let target = large ? stage : slot
            view.layer?.cornerRadius = large ? 14 : 9
            placement += [view.topAnchor.constraint(equalTo: target.topAnchor),
                          view.bottomAnchor.constraint(equalTo: target.bottomAnchor),
                          view.leadingAnchor.constraint(equalTo: target.leadingAnchor),
                          view.trailingAnchor.constraint(equalTo: target.trailingAnchor)]
        }
        if let live { pin(live, large: liveIsLarge) }
        // Claude's picture keeps the shape of the photo, so no black bands appear around it.
        let target = liveIsLarge ? slot : stage
        imageBox.layer?.cornerRadius = liveIsLarge ? 9 : 14
        let fill = [imageBox.widthAnchor.constraint(equalTo: target.widthAnchor),
                    imageBox.heightAnchor.constraint(equalTo: target.heightAnchor)]
        fill.forEach { $0.priority = .init(700) }
        placement += fill + [
            imageBox.widthAnchor.constraint(equalTo: imageBox.heightAnchor, multiplier: aspect),
            imageBox.widthAnchor.constraint(lessThanOrEqualTo: target.widthAnchor),
            imageBox.heightAnchor.constraint(lessThanOrEqualTo: target.heightAnchor),
            imageBox.centerXAnchor.constraint(equalTo: target.centerXAnchor),
            liveIsLarge ? imageBox.centerYAnchor.constraint(equalTo: target.centerYAnchor)
                        : imageBox.topAnchor.constraint(equalTo: target.topAnchor),
        ]
        NSLayoutConstraint.activate(placement)
        imageBox.isHidden = cards.isEmpty
        chip.isHidden = liveIsLarge
        cover.isHidden = cards.isEmpty
        cover.set(liveIsLarge ? "From Claude" : "Live", dot: liveIsLarge ? Theme.text : Theme.green,
                  tip: liveIsLarge ? "Back to what Claude showed" : "Show the live picture large")
        onLiveSize?(liveIsLarge)
    }

    // MARK: arrow keys

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, keys == nil else { return }
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, !self.nav.isHidden,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  event.keyCode == 123 || event.keyCode == 124
            else { return event }
            self.move(event.keyCode == 123 ? -1 : 1)
            return nil
        }
    }
}

/// One line beside the photo: a round badge and the words that go with it. The badge carries the
/// number of a point on the photo, or "!" for a warning, which also gets a red box.
final class LineRow: NSView {
    init(badge: String, color: NSColor, text: String, boxed: Bool = false) {
        super.init(frame: .zero)
        let disc = NSView()
        disc.wantsLayer = true
        disc.layer?.backgroundColor = color.cgColor
        let size: CGFloat = badge.isEmpty ? 6 : 22
        disc.layer?.cornerRadius = size / 2
        let mark = NSTextField(labelWithString: badge)
        mark.font = .systemFont(ofSize: 12, weight: .bold)
        mark.textColor = Mark.ink(on: color)
        mark.translatesAutoresizingMaskIntoConstraints = false
        disc.addSubview(mark)
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 13.5, weight: boxed ? .medium : .regular)
        label.textColor = Theme.text
        label.maximumNumberOfLines = 4
        label.isSelectable = true
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [disc, label] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        let pad: CGFloat = boxed ? 10 : 0
        if boxed {
            wantsLayer = true
            layer?.cornerRadius = 9
            layer?.backgroundColor = color.withAlphaComponent(0.16).cgColor
            layer?.borderWidth = 1
            layer?.borderColor = color.withAlphaComponent(0.5).cgColor
        }
        NSLayoutConstraint.activate([
            disc.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad + (22 - size) / 2),
            disc.centerYAnchor.constraint(equalTo: label.firstBaselineAnchor, constant: -4.5),
            disc.widthAnchor.constraint(equalToConstant: size),
            disc.heightAnchor.constraint(equalToConstant: size),
            mark.centerXAnchor.constraint(equalTo: disc.centerXAnchor),
            mark.centerYAnchor.constraint(equalTo: disc.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad + 22 + 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            label.topAnchor.constraint(equalTo: topAnchor, constant: pad + 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -pad - 2),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

/// The steps of a guide as a row of numbered discs: done, the one on screen, sent by Claude and
/// waiting to be read, not sent yet.
final class StepDots: NSView {
    enum State { case done, current, ready, waiting }

    var states: [State] = [] {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    private static let size: CGFloat = 24, gap: CGFloat = 10

    override var intrinsicContentSize: NSSize {
        NSSize(width: max(0, CGFloat(states.count) * (Self.size + Self.gap) - Self.gap), height: Self.size)
    }

    override func draw(_ dirtyRect: NSRect) {
        for (i, state) in states.enumerated() {
            let rect = NSRect(x: CGFloat(i) * (Self.size + Self.gap), y: 0, width: Self.size, height: Self.size).insetBy(dx: 1, dy: 1)
            let disc = NSBezierPath(ovalIn: rect)
            var ink = NSColor.black
            switch state {
            case .done: Theme.green.setFill(); disc.fill()
            case .current: NSColor.white.setFill(); disc.fill()
            case .ready, .waiting:
                ink = state == .ready ? Theme.text : Theme.tertiary
                ink.setStroke()
                disc.lineWidth = 1.5
                disc.stroke()
            }
            let text = NSAttributedString(string: state == .done ? "✓" : "\(i + 1)", attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .bold), .foregroundColor: ink])
            let size = text.size()
            text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
        }
    }

    override func accessibilityLabel() -> String? {
        guard let i = states.firstIndex(of: .current) else { return nil }
        return "Step \(i + 1) of \(states.count)"
    }
}

/// A clear button over the small picture: a thin border, a name in the corner, one click to swap.
final class SwapCover: NSControl {
    private let chip = Chip(fill: Theme.scrim)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.28).cgColor
        chip.translatesAutoresizingMaskIntoConstraints = false
        chip.onClick = { [weak self] in self?.fire() }
        addSubview(chip)
        NSLayoutConstraint.activate([
            chip.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            chip.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func set(_ name: String, dot: NSColor, tip: String) {
        chip.set(name, dot)
        toolTip = tip
        setAccessibilityLabel(tip)
    }

    private func fire() { if let action { NSApp.sendAction(action, to: target, from: self) } }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { fire() }
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
}

/// One step of the guide: a number that turns into a check mark, a title, a line of help and
/// sometimes a button.
final class GuideRow: NSView {
    let button = NSButton(title: "", target: nil, action: nil)
    private let badge = NSView()
    private let mark = NSTextField(labelWithString: "")
    private let help = NSTextField(wrappingLabelWithString: "")
    private let number: Int

    init(_ number: Int, _ title: String) {
        self.number = number
        super.init(frame: .zero)
        mark.font = .systemFont(ofSize: 12, weight: .bold)
        mark.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(mark)
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 12
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = Theme.text
        help.font = .systemFont(ofSize: 13)
        help.textColor = Theme.secondary
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.keyEquivalent = "\r"
        button.isHidden = true
        for v in [badge, titleLabel, help, button] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: leadingAnchor),
            badge.topAnchor.constraint(equalTo: topAnchor),
            badge.widthAnchor.constraint(equalToConstant: 24),
            badge.heightAnchor.constraint(equalToConstant: 24),
            mark.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            mark.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 12),
            titleLabel.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -12),
            help.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            help.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            help.trailingAnchor.constraint(equalTo: button.leadingAnchor, constant: -12),
            help.bottomAnchor.constraint(equalTo: bottomAnchor),
            button.trailingAnchor.constraint(equalTo: trailingAnchor),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        set(done: false, "")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func set(done: Bool, _ text: String, button title: String? = nil) {
        mark.stringValue = done ? "✓" : "\(number)"
        mark.textColor = done ? .black : Theme.text
        badge.layer?.backgroundColor = (done ? Theme.green : NSColor(white: 1, alpha: 0.14)).cgColor
        help.stringValue = text
        button.title = title ?? ""
        button.isHidden = title == nil
    }
}
