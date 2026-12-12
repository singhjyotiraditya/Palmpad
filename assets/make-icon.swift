// Draws the app icon: the Palmpad mark on a black rounded square, in every size macOS wants.
// Run from the repository folder:
//   swiftc Sources/Brand.swift assets/make-icon.swift -parse-as-library -o /tmp/make-icon && /tmp/make-icon
import AppKit

@main enum MakeIcon {
    static func main() throws {
        let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
        try? FileManager.default.removeItem(at: set)
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
                try png(points * scale).write(to: set.appendingPathComponent(name))
            }
        }
        let iconutil = Process()
        iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        iconutil.arguments = ["-c", "icns", set.path, "-o", "assets/AppIcon.icns"]
        try iconutil.run()
        iconutil.waitUntilExit()
        try FileManager.default.removeItem(at: set)
    }

    static func png(_ pixels: Int) -> Data {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        // macOS icons leave a margin around the rounded square: 824 of 1024.
        let side = CGFloat(pixels) * 824 / 1024
        let inset = (CGFloat(pixels) - side) / 2
        Brand.tile(side).draw(in: NSRect(x: inset, y: inset, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])!
    }
}
