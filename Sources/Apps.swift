import AppKit

/// Lists the open apps and brings one to the front.
enum Apps {
    static func list() -> [[String: Any]] {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let me = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != me }
            .sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
            .map { app in
                [
                    "pid": app.processIdentifier,
                    "name": app.localizedName ?? "App",
                    "icon": app.icon.flatMap { png($0, size: 96) }?.base64EncodedString() ?? "",
                    "active": app.processIdentifier == front,
                ]
            }
    }

    static func activate(pid: pid_t) {
        guard let app = NSRunningApplication(processIdentifier: pid), let url = app.bundleURL else { return }
        app.unhide()
        // Opening a running app works like clicking its Dock icon.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    static func png(_ image: NSImage, size: Int) -> Data? {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }
}
