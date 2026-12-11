import AppKit
import ScreenCaptureKit

/// Takes pictures of the screen for the preview on the phone.
@MainActor
final class Screen {
    /// When true, a made-up screen is drawn instead of capturing the real one (used for testing).
    nonisolated let fake: Bool

    private var displays: [SCDisplay] = []
    private var displaysFetched = Date.distantPast
    private var askedPermission = false

    /// How many Mac screen points the zoomed view is wide.
    private static let zoomWidth: CGFloat = 520

    private nonisolated(unsafe) let position: () -> CGPoint

    nonisolated init(fake: Bool, position: @escaping () -> CGPoint) {
        self.fake = fake
        self.position = position
    }

    /// The zoomed picture covers more than the phone shows, so the phone can
    /// slide around inside it smoothly while waiting for the next one.
    private static let margin: CGFloat = 1.5

    struct Picture {
        let jpeg: Data
        let rect: CGRect      // the part of the screen in the picture
        let visible: CGSize   // how much of it the phone should show
    }

    struct NotAllowed: Error {}

    /// The pointer and the monitor it is on.
    private func pointer() -> (point: CGPoint, display: CGDirectDisplayID, bounds: CGRect) {
        let point = position()
        if fake { return (point, 0, CGRect(x: 0, y: 0, width: 1470, height: 956)) }
        var id = CGMainDisplayID()
        var found: UInt32 = 0
        var matching = CGDirectDisplayID()
        if CGGetDisplaysWithPoint(point, 1, &matching, &found) == .success, found > 0 { id = matching }
        return (point, id, CGDisplayBounds(id))
    }

    /// Takes one picture: the whole monitor, or the area around the pointer.
    func capture(full: Bool, ratio: CGFloat) async throws -> Picture {
        let now = pointer()
        var visible = now.bounds.size
        var rect = now.bounds
        if !full {
            let wanted = min(max(ratio, 0.3), 1.5)
            visible.width = min(Screen.zoomWidth, now.bounds.width)
            visible.height = min(visible.width * wanted, now.bounds.height)
            rect.size.width = min(visible.width * Screen.margin, now.bounds.width)
            rect.size.height = min(visible.height * Screen.margin, now.bounds.height)
            rect.origin.x = min(max(now.point.x - rect.width / 2, now.bounds.minX), now.bounds.maxX - rect.width)
            rect.origin.y = min(max(now.point.y - rect.height / 2, now.bounds.minY), now.bounds.maxY - rect.height)
        }
        let width = full ? 1100 : Int(rect.width * 1.4)
        let height = max(1, Int(CGFloat(width) * rect.height / rect.width))

        let image: CGImage
        if fake {
            image = drawFake(rect: rect, width: width, height: height)
        } else {
            guard CGPreflightScreenCaptureAccess() else {
                // Shows the system prompt, once.
                if !askedPermission { askedPermission = true; CGRequestScreenCaptureAccess() }
                throw NotAllowed()
            }
            if Date().timeIntervalSince(displaysFetched) > 5 || !displays.contains(where: { $0.displayID == now.display }) {
                displays = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).displays
                displaysFetched = Date()
            }
            guard let display = displays.first(where: { $0.displayID == now.display }) else { throw NotAllowed() }
            let configuration = SCStreamConfiguration()
            configuration.sourceRect = rect.offsetBy(dx: -now.bounds.minX, dy: -now.bounds.minY)
            configuration.width = width
            configuration.height = height
            configuration.showsCursor = false   // the phone draws it
            image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(display: display, excludingWindows: []),
                configuration: configuration)
        }

        // Compressing happens in the background so it never holds up the pointer.
        let compressed = await Task.detached {
            NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.5])
        }.value
        guard let jpeg = compressed else { throw NotAllowed() }
        return Picture(jpeg: jpeg, rect: rect, visible: visible)
    }

    private func drawFake(rect: CGRect, width: Int, height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(width) / rect.width, y: -CGFloat(height) / rect.height)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        for column in 0..<15 {
            for row in 0..<10 {
                context.setFillColor(CGColor(red: CGFloat(column) / 15, green: CGFloat(row) / 10, blue: 0.6, alpha: 1))
                context.fill(CGRect(x: column * 100 + 4, y: row * 100 + 4, width: 92, height: 92))
            }
        }
        return context.makeImage()!
    }
}
