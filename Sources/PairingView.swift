import AppKit

/// What the Palmpad window shows: the QR code, who is connected and what the Mac allows.
/// Drawn like the website: a grey page, white rounded cards and black pill buttons.
final class PairingView: NSView {
    struct State {
        var qr: NSImage?
        var link = ""
        var phones = 0
        var trusted = false
        var screenAllowed = false
        var problem: String?
    }

    var onAccessibility: () -> Void = {}
    var onScreen: () -> Void = {}
    var onNewCode: () -> Void = {}

    static let width: CGFloat = 372

    private let status = StatusPill()
    private let qr = QRView()
    private let link = label("", 11, .medium, Brand.muted)
    private let problem = label("", 13, .semibold, Brand.bad)
    private let access = PermissionRow(title: "Accessibility", detail: "So your phone can point and type", done: "Allowed")
    private let screen = PermissionRow(title: "Screen preview", detail: "Optional: see your Mac on the phone", done: "On")

    override init(frame: NSRect) {
        super.init(frame: frame)
        let mark = NSImageView(image: Brand.tile(34))
        let name = Self.label("palmpad.", 25, .heavy, Brand.ink)
        let header = NSStackView(views: [mark, name, NSView(), status])
        header.spacing = 10

        let title = Self.label("scan to connect.", 21, .heavy, Brand.ink)
        let hint = Self.label("Point your iPhone camera at this.\nSame Wi-Fi as your Mac.", 13, .medium, Brand.muted)
        hint.maximumNumberOfLines = 2
        link.isSelectable = true
        link.maximumNumberOfLines = 1
        link.lineBreakMode = .byTruncatingMiddle
        for text in [title, hint, link, problem] { text.alignment = .center }
        problem.isHidden = true
        problem.maximumNumberOfLines = 3
        problem.lineBreakMode = .byWordWrapping
        let code = Card(views: [title, qr, hint, link], spacing: 12, padding: 20)

        let line = Line()
        let permissions = Card(views: [access, line, screen], spacing: 0, padding: 0, radius: 24)

        let fresh = PillButton("New code  ·  disconnects phones", filled: false, height: 44) { [weak self] in self?.onNewCode() }
        access.action = { [weak self] in self?.onAccessibility() }
        screen.action = { [weak self] in self?.onScreen() }

        let stack = NSStackView(views: [header, problem, code, permissions, fresh])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(16, after: header)
        // The top leaves room for the window's close button.
        stack.edgeInsets = NSEdgeInsets(top: 40, left: 18, bottom: 18, right: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let inner = Self.width - 36
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: Self.width),
            header.widthAnchor.constraint(equalToConstant: inner - 8),
            problem.widthAnchor.constraint(equalToConstant: inner),
            code.widthAnchor.constraint(equalToConstant: inner),
            permissions.widthAnchor.constraint(equalToConstant: inner),
            fresh.widthAnchor.constraint(equalToConstant: inner),
            qr.widthAnchor.constraint(equalToConstant: 232), qr.heightAnchor.constraint(equalToConstant: 232),
            link.widthAnchor.constraint(equalToConstant: inner - 40),
            line.widthAnchor.constraint(equalToConstant: inner - 36),
            access.widthAnchor.constraint(equalToConstant: inner), screen.widthAnchor.constraint(equalToConstant: inner),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        Brand.background.setFill()
        bounds.fill()
    }

    func show(_ state: State) {
        qr.image = state.qr
        link.stringValue = state.link
        link.toolTip = state.link
        status.show(state.phones)
        access.show(done: state.trusted)
        screen.show(done: state.screenAllowed)
        problem.stringValue = state.problem ?? ""
        problem.isHidden = state.problem == nil
    }

    static func label(_ text: String, _ size: CGFloat, _ weight: Brand.Weight, _ color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = Brand.font(size, weight)
        label.textColor = color
        return label
    }
}

/// A white rounded card holding a column of views.
private final class Card: NSStackView {
    convenience init(views: [NSView], spacing: CGFloat, padding: CGFloat, radius: CGFloat = 28) {
        self.init(views: views)
        orientation = .vertical
        self.spacing = spacing
        edgeInsets = NSEdgeInsets(top: padding, left: padding, bottom: padding, right: padding)
        wantsLayer = true
        layer?.backgroundColor = Brand.card.cgColor
        layer?.cornerRadius = radius
    }
}

private final class Line: NSView {
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 1) }
    override func draw(_ dirtyRect: NSRect) {
        Brand.line.setFill()
        bounds.fill(using: .sourceOver)
    }
}

/// The QR code with the mark in its middle; the code's error correction covers the gap.
private final class QRView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.imageInterpolation = .none
        image?.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.current?.imageInterpolation = .high
        let size = bounds.width * 0.18
        let middle = NSRect(x: bounds.midX - size / 2, y: bounds.midY - size / 2, width: size, height: size)
        Brand.card.setFill()
        NSBezierPath(roundedRect: middle.insetBy(dx: -4, dy: -4), xRadius: 12, yRadius: 12).fill()
        Brand.tile(size).draw(in: middle, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// "No phone" or "1 phone", with a dot that turns green.
private final class StatusPill: NSView {
    private let text = PairingView.label("", 13, .semibold, Brand.text)
    private let dot = NSView()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Brand.card.cgColor
        layer?.cornerRadius = 16
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        for view in [dot, text] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),
            dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8),
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13), dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 7), text.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -13),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ phones: Int) {
        text.stringValue = phones == 0 ? "No phone yet" : phones == 1 ? "1 phone" : "\(phones) phones"
        dot.layer?.backgroundColor = (phones == 0 ? NSColor(white: 0.78, alpha: 1) : Brand.good).cgColor
    }
}

/// One permission: what it is for, and either a button to allow it or a tick.
private final class PermissionRow: NSView {
    var action: () -> Void = {}
    private var button: PillButton!
    private let tick: NSTextField

    init(title: String, detail: String, done: String) {
        tick = PairingView.label("✓  " + done, 13, .bold, Brand.good)
        super.init(frame: .zero)
        button = PillButton("Allow", filled: true, height: 34) { [weak self] in self?.action() }
        button.setAccessibilityLabel("Allow \(title)")
        let name = PairingView.label(title, 15, .bold, Brand.text)
        let about = PairingView.label(detail, 12, .medium, Brand.muted)
        let words = NSStackView(views: [name, about])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 1
        for view in [words, button!, tick] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 62),
            words.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18), words.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14), button.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 72),
            tick.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18), tick.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(done: Bool) {
        button.isHidden = done
        tick.isHidden = !done
    }
}

/// The website's pill button.
private final class PillButton: NSButton {
    private var onPress: () -> Void = {}
    private var height: CGFloat = 34

    convenience init(_ title: String, filled: Bool, height: CGFloat, onPress: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        self.onPress = onPress
        self.height = height
        isBordered = false
        wantsLayer = true
        layer?.backgroundColor = (filled ? Brand.ink : Brand.card).cgColor
        layer?.cornerRadius = height / 2
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: Brand.font(13, .bold), .foregroundColor: filled ? NSColor.white : Brand.text, .paragraphStyle: style,
        ])
        target = self
        action = #selector(pressed)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: super.intrinsicContentSize.width + 28, height: height) }
    override var isHighlighted: Bool { didSet { alphaValue = isHighlighted ? 0.7 : 1 } }
    @objc private func pressed() { onPress() }
}
