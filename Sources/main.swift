import AppKit
import CoreImage.CIFilterBuiltins
import SystemConfiguration

let environment = ProcessInfo.processInfo.environment
let dryRun = environment["PHONEREMOTE_DRYRUN"] == "1"
let port: UInt16 = dryRun ? UInt16(environment["PHONEREMOTE_PORT"] ?? "") ?? 8765 : 8765

/// The pairing code. Saved so a phone only has to scan once.
func loadToken() -> String {
    if dryRun, let test = environment["PHONEREMOTE_TOKEN"] { return test }
    if let saved = UserDefaults.standard.string(forKey: "token") { return saved }
    let token = Server.randomHex(16)
    UserDefaults.standard.set(token, forKey: "token")
    return token
}

/// Starts the HTTPS page once its certificates are ready; making them takes a moment the first time.
func startSecure(_ server: Server, host: String, folder: URL, loopbackOnly: Bool) {
    DispatchQueue.global(qos: .utility).async {
        guard let ready = Certificates.prepare(host: host, folder: folder) else {
            print("secure page: certificates could not be made"); fflush(stdout); return
        }
        DispatchQueue.main.async {
            do { try server.startSecure(port: port + 1, identity: ready.identity, profile: ready.profile, loopbackOnly: loopbackOnly) }
            catch { print("secure page: \(error.localizedDescription)"); fflush(stdout) }
            if dryRun { print("secure server on port \(port + 1) for \(host)"); fflush(stdout) }
        }
    }
}

/// Keeps the page on this Mac's public name going: the first certificate, a new address when the
/// Mac moves to another network, and renewals. Checked every few minutes; the checks are cheap.
final class PublicPage: @unchecked Sendable {   // used on the main queue only
    private let name: PublicName
    private let server: Server
    private let loopbackOnly: Bool
    private var busy = false
    private var serving: String?   // the serial number of the certificate being served
    private var timer: Timer?

    init(_ settings: PublicName.Settings, server: Server, loopbackOnly: Bool) {
        name = PublicName(settings)
        self.server = server
        self.loopbackOnly = loopbackOnly
    }

    func start() {
        update()
        let every = dryRun ? TimeInterval(environment["PHONEREMOTE_NAMECHECK"] ?? "") ?? 300 : 300
        timer = Timer.scheduledTimer(withTimeInterval: every, repeats: true) { [weak self] _ in
            guard let self, !self.busy, self.name.needsUpdate() else { return }
            self.update()
        }
    }

    private func update() {
        guard !busy else { return }
        busy = true
        let name = self.name
        Task.detached {
            let ready = await name.update()
            DispatchQueue.main.async {
                self.busy = false
                guard let ready, ready.serial != self.serving else { return }
                self.serving = ready.serial
                self.server.startPublic(port: port + 2, identity: ready.identity, host: ready.host, loopbackOnly: self.loopbackOnly)
                if dryRun { print("public server on port \(port + 2) for \(ready.host)"); fflush(stdout) }
            }
        }
    }
}

func loadPage() -> Data {
    let path = environment["PHONEREMOTE_PAGE"] ?? Bundle.main.path(forResource: "index", ofType: "html") ?? ""
    guard let data = FileManager.default.contents(atPath: path) else {
        fatalError("The remote page (index.html) is missing from the app.")
    }
    return data
}

/// The Palmpad mark (the "P" in docs/logo-light.svg) on a full black square, drawn at any size.
/// iOS rounds the corners of home screen icons itself, so the square is left square.
func makeIcon(size: Int) -> Data {
    let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
        NSColor.black.setFill()
        rect.fill()
        // The mark is designed on a 128-point square, in the same y-down coordinates as the SVG.
        let transform = NSAffineTransform()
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
        return true
    }
    return Apps.png(image, size: size) ?? Data()
}

/// Everything the phone needs to put Palmpad on its home screen, by path.
/// The page asks for these with a ?v= number; change it in index.html when the icon changes,
/// so iOS fetches the new picture instead of reusing the one it saved before.
func makeHomeScreenFiles() -> [String: (type: String, body: Data)] {
    let manifest = """
    {"name":"Palmpad","short_name":"Palmpad","display":"standalone","background_color":"#f1f2f3","theme_color":"#f1f2f3",
     "icons":[{"src":"/apple-touch-icon.png?v=2","sizes":"180x180","type":"image/png"},
              {"src":"/icon-192.png?v=2","sizes":"192x192","type":"image/png"},
              {"src":"/icon-512.png?v=2","sizes":"512x512","type":"image/png"}]}
    """
    let touch = makeIcon(size: 180)
    return [
        "/apple-touch-icon.png": ("image/png", touch),
        "/icon.png": ("image/png", touch),   // the old address, for pages saved before
        "/icon-192.png": ("image/png", makeIcon(size: 192)),
        "/icon-512.png": ("image/png", makeIcon(size: 512)),
        "/manifest.webmanifest": ("application/manifest+json", Data(manifest.utf8)),
    ]
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let server = Server(input: Input(dryRun: false), token: loadToken(), page: loadPage(), files: makeHomeScreenFiles())
    var window: NSWindow!
    var statusItem: NSStatusItem!
    var activity: NSObjectProtocol?
    var publicPage: PublicPage?

    let qrView = NSImageView()
    let addressLabel = NSTextField(wrappingLabelWithString: "")
    let permissionLabel = NSTextField(wrappingLabelWithString: "")
    let phonesLabel = NSTextField(labelWithString: "")
    var permissionButton: NSButton!
    var screenButton: NSButton!

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Stops macOS from slowing the app down in the background, which would make the pointer lag.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Phone remote")
        buildMenu()
        buildWindow()
        server.onChange = { [weak self] in self?.refresh() }
        server.onFailure = { [weak self] message in
            self?.phonesLabel.stringValue = "Could not start: \(message). Is Palmpad already running?"
        }
        do {
            try server.start(port: port, loopbackOnly: false)
            server.projects.start()
            let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Palmpad/Certificates", isDirectory: true)
            startSecure(server, host: localName + ".local", folder: folder, loopbackOnly: false)
            if let settings = PublicName.settings(dryRun: false, environment: environment) {
                publicPage = PublicPage(settings, server: server, loopbackOnly: false)
                publicPage?.start()
            }
        }
        catch { server.onFailure(error.localizedDescription) }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refreshPermission() }
        // Shows the system prompt that adds this app to the Accessibility list.
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        showWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "cursorarrow.motionlines", accessibilityDescription: "Palmpad")
        let menu = NSMenu()
        menu.addItem(withTitle: "Show QR Code", action: #selector(showWindow), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Palmpad", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 600),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Palmpad"
        window.isReleasedWhenClosed = false

        let heading = NSTextField(labelWithString: "Scan with your iPhone camera")
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        qrView.imageScaling = .scaleProportionallyUpOrDown
        for label in [addressLabel, permissionLabel] {
            label.alignment = .center
            label.preferredMaxLayoutWidth = 312
        }
        addressLabel.font = .systemFont(ofSize: 11)
        addressLabel.textColor = .secondaryLabelColor
        addressLabel.isSelectable = true
        permissionButton = NSButton(title: "Open Accessibility Settings", target: self, action: #selector(openSettings))
        screenButton = NSButton(title: "Allow Screen Preview (optional)", target: self, action: #selector(allowScreen))
        let reset = NSButton(title: "New Code (disconnects phones)", target: self, action: #selector(newCode))

        let stack = NSStackView(views: [heading, qrView, addressLabel, phonesLabel, permissionLabel, permissionButton, screenButton, reset])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        NSLayoutConstraint.activate([
            qrView.widthAnchor.constraint(equalToConstant: 260),
            qrView.heightAnchor.constraint(equalToConstant: 260),
            stack.widthAnchor.constraint(equalToConstant: 360),
        ])
        window.contentView = stack
        refresh()
        window.center()
    }

    var localName: String { SCDynamicStoreCopyLocalHostName(nil) as String? ?? "localhost" }

    var link: String { "http://\(localName).local:\(port)/#\(server.token)" }

    func qrImage(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: output.extent.width, height: output.extent.height))
    }

    func refresh() {
        qrView.image = qrImage(link)
        addressLabel.stringValue = "Both devices must be on the same Wi-Fi.\n\(link)"
        let count = server.connectedPhones
        phonesLabel.stringValue = count == 0 ? "No phone connected" : count == 1 ? "1 phone connected" : "\(count) phones connected"
        refreshPermission()
    }

    func refreshPermission() {
        let trusted = AXIsProcessTrusted()
        permissionLabel.stringValue = trusted
            ? "✅ Allowed to control this Mac"
            : "⚠️ Turn on Palmpad in Privacy & Security → Accessibility, or the phone can't control anything."
        permissionButton.isHidden = trusted
        screenButton.isHidden = CGPreflightScreenCaptureAccess()
    }

    @objc func showWindow() {
        refresh()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc func allowScreen() {
        CGRequestScreenCaptureAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    @objc func newCode() {
        server.token = Server.randomHex(16)
        UserDefaults.standard.set(server.token, forKey: "token")
        server.disconnectAll()
        refresh()
    }
}

let app = NSApplication.shared

if dryRun {
    // Test mode: this Mac only, no window, and nothing is clicked or typed.
    let server = Server(input: Input(dryRun: true), token: loadToken(), page: loadPage(), files: makeHomeScreenFiles())
    server.onFailure = { print("failed: \($0)"); exit(1) }
    try server.start(port: port, loopbackOnly: true)
    // Reaches only a VS Code started for testing with the same private socket.
    if let socket = environment["PHONEREMOTE_SOCKET"] { server.projects.start(socket: socket) }
    // Test certificates live wherever the test says, never with the real ones.
    if let folder = environment["PHONEREMOTE_CERTS"] {
        startSecure(server, host: "palmpad-test.local", folder: URL(fileURLWithPath: folder), loopbackOnly: true)
    }
    // A test public name, from test servers the test names.
    var publicPage: PublicPage?
    if let settings = PublicName.settings(dryRun: true, environment: environment) {
        publicPage = PublicPage(settings, server: server, loopbackOnly: true)
        publicPage?.start()
    }
    print("test server on http://127.0.0.1:\(port)")
    fflush(stdout)
    app.setActivationPolicy(.prohibited)
    app.run()
} else {
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
