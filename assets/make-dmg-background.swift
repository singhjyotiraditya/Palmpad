// Draws the picture behind the installer window: assets/dmg-background.tiff (normal and Retina).
// Run from the repository folder:
//   swiftc Sources/Brand.swift assets/make-dmg-background.swift -parse-as-library -o /tmp/make-bg && /tmp/make-bg
// The icon centres here (x 170 and 490, y 205) must match dmg.sh.
import AppKit

@main enum MakeBackground {
    static let size = NSSize(width: 660, height: 420)

    static func main() throws {
        Brand.fontFile = URL(fileURLWithPath: "docs/figtree.woff2", relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/"))
        let folder = URL(fileURLWithPath: NSTemporaryDirectory())
        var files: [String] = []
        for scale in [1, 2] {
            let file = folder.appendingPathComponent("dmg-\(scale)x.png")
            try png(scale: scale).write(to: file)
            files.append(file.path)
        }
        let tiffutil = Process()
        tiffutil.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
        tiffutil.arguments = ["-cathidpicheck"] + files + ["-out", "assets/dmg-background.tiff"]
        try tiffutil.run()
        tiffutil.waitUntilExit()
    }

    static func png(scale: Int) -> Data {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        // y points down, like the Finder's icon positions.
        let flip = NSAffineTransform()
        flip.translateX(by: 0, yBy: size.height)
        flip.scaleX(by: 1, yBy: -1)
        flip.concat()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: NSGraphicsContext.current!.cgContext, flipped: true)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])!
    }

    static func draw() {
        Brand.background.setFill()
        NSRect(origin: .zero, size: size).fill()
        centred("drag to install.", y: 30, Brand.font(30, .heavy), Brand.ink)
        centred("Drop Palmpad on your Applications folder.", y: 70, Brand.font(14, .medium), Brand.muted)
        Brand.card.setFill()
        for x in [CGFloat(170), 490] {
            NSBezierPath(roundedRect: NSRect(x: x - 92, y: 115, width: 184, height: 196), xRadius: 32, yRadius: 32).fill()
        }
        // A black pill with an arrow, between the two.
        Brand.ink.setFill()
        NSBezierPath(roundedRect: NSRect(x: 298, y: 184, width: 64, height: 42), xRadius: 21, yRadius: 21).fill()
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: 318, y: 205))
        arrow.line(to: NSPoint(x: 341, y: 205))
        arrow.move(to: NSPoint(x: 333, y: 197))
        arrow.line(to: NSPoint(x: 341, y: 205))
        arrow.line(to: NSPoint(x: 333, y: 213))
        arrow.lineWidth = 2.5
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        NSColor.white.setStroke()
        arrow.stroke()
        centred("First time? macOS will block it once.", y: 336, Brand.font(13, .bold), Brand.text)
        centred("System Settings → Privacy & Security → Open Anyway", y: 356, Brand.font(13, .medium), Brand.muted)
    }

    static func centred(_ text: String, y: CGFloat, _ font: NSFont, _ color: NSColor) {
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        string.draw(at: NSPoint(x: (size.width - string.size().width) / 2, y: y))
    }
}
