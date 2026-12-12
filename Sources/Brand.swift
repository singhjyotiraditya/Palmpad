import AppKit

/// The website's colours, font and mark, for the Mac side.
enum Brand {
    static let background = color(0xf1f2f3), card = color(0xffffff), ink = color(0x000000)
    static let text = color(0x2a2a2a), muted = color(0x6a6a6e), good = color(0x2f9e62), bad = color(0xd64545)
    static let line = NSColor(white: 0, alpha: 0.08)

    enum Weight: String { case medium = "Medium", semibold = "SemiBold", bold = "Bold", heavy = "ExtraBold" }

    /// Figtree, the website's font; the system font if it can't be loaded.
    static func font(_ size: CGFloat, _ weight: Weight = .medium) -> NSFont {
        _ = registered
        if let font = NSFont(name: "Figtree-\(weight.rawValue)", size: size) { return font }
        let system: [Weight: NSFont.Weight] = [.medium: .medium, .semibold: .semibold, .bold: .bold, .heavy: .heavy]
        return .systemFont(ofSize: size, weight: system[weight]!)
    }

    /// Where the font is: inside the app, or wherever a design script points.
    static var fontFile = Bundle.main.url(forResource: "figtree", withExtension: "woff2")

    private static let registered: Bool = {
        guard let fontFile else { return false }
        return CTFontManagerRegisterFontsForURL(fontFile as CFURL, .process, nil)
    }()

    private static func color(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }

    /// The "P" of docs/logo-light.svg, in white, inside `rect`. The mark is designed on a
    /// 128-point square with y pointing down, so draw it in a flipped view or image.
    static func drawMark(in rect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let transform = NSAffineTransform()
        transform.translateX(by: rect.minX, yBy: rect.minY)
        transform.scale(by: rect.width / 128)
        transform.concat()
        NSColor.white.set()
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 38, y: 101))
        p.appendArc(from: NSPoint(x: 38, y: 31), to: NSPoint(x: 56, y: 31), radius: 18)
        p.appendArc(from: NSPoint(x: 92, y: 31), to: NSPoint(x: 92, y: 49), radius: 18)
        p.appendArc(from: NSPoint(x: 92, y: 85), to: NSPoint(x: 74, y: 85), radius: 18)
        p.line(to: NSPoint(x: 38, y: 85))
        p.lineWidth = 12
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        p.stroke()
        NSBezierPath(ovalIn: NSRect(x: 56, y: 49, width: 18, height: 18)).fill()
    }

    /// The black rounded tile with the mark, like the website's header.
    static func tile(_ size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            ink.setFill()
            NSBezierPath(roundedRect: rect, xRadius: size * 30 / 128, yRadius: size * 30 / 128).fill()
            drawMark(in: rect)
            return true
        }
    }
}
