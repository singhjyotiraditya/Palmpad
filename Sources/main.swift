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

func loadPage() -> Data {
    let path = environment["PHONEREMOTE_PAGE"] ?? Bundle.main.path(forResource: "index", ofType: "html") ?? ""
    guard let data = FileManager.default.contents(atPath: path) else {
        fatalError("The remote page (index.html) is missing from the app.")
    }
    return data
}

func makeIcon() -> Data {
    let image = NSImage(size: NSSize(width: 180, height: 180), flipped: false) { rect in
        NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.13, alpha: 1).setFill()
        rect.fill()
        let style = NSImage.SymbolConfiguration(pointSize: 80, weight: .medium)
            .applying(.init(paletteColors: [.white]))
        if let symbol = NSImage(systemSymbolName: "cursorarrow.motionlines", accessibilityDescription: nil)?
            .withSymbolConfiguration(style) {
            let size = symbol.size
            symbol.draw(in: NSRect(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2,
                                   width: size.width, height: size.height))
        }
        return true
    }
    return Apps.png(image, size: 180) ?? Data()
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let server = Server(input: Input(dryRun: false), token: loadToken(), page: loadPage(), icon: makeIcon())
    var window: NSWindow!
    var statusItem: NSStatusItem!
    var activity: NSObjectProtocol?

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
        do { try server.start(port: port, loopbackOnly: false); server.projects.start() }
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

    var link: String {
        let name = SCDynamicStoreCopyLocalHostName(nil) as String? ?? "localhost"
        return "http://\(name).local:\(port)/#\(server.token)"
    }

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
    let server = Server(input: Input(dryRun: true), token: loadToken(), page: loadPage(), icon: makeIcon())
    server.onFailure = { print("failed: \($0)"); exit(1) }
    try server.start(port: port, loopbackOnly: true)
    // Reaches only a VS Code started for testing with the same private socket.
    if let socket = environment["PHONEREMOTE_SOCKET"] { server.projects.start(socket: socket) }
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
