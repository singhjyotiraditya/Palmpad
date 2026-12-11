import AppKit
import CryptoKit

/// Lists the open apps and brings one to the front, and opens any installed app.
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
                    "kind": Actions.kind(app),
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

    // MARK: Installed apps

    /// Finding apps and drawing their icons happens here, so the pointer never waits for it.
    static let library = DispatchQueue(label: "installed apps", qos: .userInitiated)
    private static var found: [String: URL] = [:]       // only used on `library`
    private static var icons: [String: String] = [:]    // only used on `library`

    /// Every installed app by name. Call on `library`.
    /// Phones get a made-up id instead of a file path, so they can only open apps from this list.
    static func installed() -> [[String: String]] {
        let files = FileManager.default
        var urls: [URL] = []
        func search(_ folder: URL, depth: Int) {
            let items = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: .skipsHiddenFiles)) ?? []
            for item in items {
                if item.pathExtension == "app" { urls.append(item) }
                else if depth > 0, (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    search(item, depth: depth - 1)
                }
            }
        }
        for folder in ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"] {
            search(URL(fileURLWithPath: folder), depth: 2)
        }
        // Finder lives away from the other apps, and macOS marks Safari as hidden among them.
        for path in ["/System/Library/CoreServices/Finder.app", "/Applications/Safari.app"] where files.fileExists(atPath: path) {
            urls.append(URL(fileURLWithPath: path).resolvingSymlinksInPath())   // the real app, so its icon has no shortcut arrow
        }

        found = [:]
        var list: [(id: String, name: String)] = []
        for url in urls where url.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL {
            let digest = SHA256.hash(data: Data(url.path.utf8))
            let id = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
            if found.updateValue(url, forKey: id) != nil { continue }
            var name = files.displayName(atPath: url.path)
            if name.hasSuffix(".app") { name.removeLast(4) }
            list.append((id, name))
        }
        return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { ["id": $0.id, "name": $0.name] }
    }

    /// Icons for some of the installed apps. Call on `library`.
    static func icons(for ids: [String]) -> [String: String] {
        var result: [String: String] = [:]
        for id in ids {
            guard let url = found[id] else { continue }
            if icons[id] == nil {
                icons[id] = autoreleasepool {
                    png(NSWorkspace.shared.icon(forFile: url.path), size: 120)?.base64EncodedString()
                }
            }
            result[id] = icons[id]
        }
        return result
    }

    /// Opens an installed app, then reports on the main queue whether it worked.
    static func open(id: String, dryRun: Bool, done: @escaping (Bool) -> Void) {
        library.async {
            let url = found[id]
            DispatchQueue.main.async {
                guard let url else { return done(false) }
                if dryRun { print("event: open \(url.lastPathComponent)"); fflush(stdout); return done(true) }
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, _ in
                    DispatchQueue.main.async { done(app != nil) }
                }
            }
        }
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
