import AppKit

/// What you can do in Chrome, Slack, Claude and ChatGPT by holding their card on the phone.
/// VS Code has a page too, but its projects and terminals are in Projects.swift.
///
/// The phone only ever names an action from the fixed lists here. Where it can, an action presses
/// the app's own menu item, so we know whether it worked. Nothing is typed unless the right app
/// is in front and a text field is ready for it.
enum Actions {
    /// The apps that have a page of their own. Holding any other app does nothing.
    static func kind(_ app: NSRunningApplication) -> String {
        switch app.bundleIdentifier {
        case "com.google.Chrome": return "chrome"
        case "com.tinyspeck.slackmacgap": return "slack"
        case "com.anthropic.claudefordesktop": return "claude"
        case "com.openai.codex": return "chatgpt"
        case "com.microsoft.VSCode": return "vscode"
        default: return ""
        }
    }

    /// Waiting for apps happens here, one action at a time, so the pointer never stops.
    private static let queue = DispatchQueue(label: "app actions", qos: .userInitiated)
    /// Chrome's tabs are read here. The first time, this waits for you to answer macOS's question.
    private static let scripts = DispatchQueue(label: "chrome tabs", qos: .userInitiated)

    /// The question last typed into each app, so Send can check it is still there. Only used on `queue`.
    private static var asked: [pid_t: String] = [:]

    // MARK: Doing things

    /// Does one action, then reports on the main queue whether it worked.
    static func run(pid: pid_t, action: String, text: String, dryRun: Bool, done: @escaping (Bool) -> Void) {
        guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
              !kind(app).isEmpty else { return done(false) }
        let text = String(text.prefix(4000)).trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = kind(app)
        if dryRun {
            print("event: do \(kind) \(action)\(text.isEmpty ? "" : " " + text.debugDescription)")
            fflush(stdout)
            return done(true)
        }
        queue.async {
            let worked = perform(action, text, on: app, kind: kind)
            DispatchQueue.main.async { done(worked) }
        }
    }

    private static func perform(_ action: String, _ text: String, on app: NSRunningApplication, kind: String) -> Bool {
        switch action {
        case "hide":
            AXUIElementSetAttributeValue(element(app), kAXHiddenAttribute as CFString, kCFBooleanTrue)
            return wait(2) { DispatchQueue.main.sync { app.isHidden } }
        case "quit":
            // An app with unsaved work asks about it on the Mac first.
            return DispatchQueue.main.sync { app.terminate() } || wait(2) { DispatchQueue.main.sync { app.isTerminated } }
        case "front": return bringForward(app)
        default: break
        }

        switch (kind, action) {
        case ("chrome", "search"):
            guard !text.isEmpty, let url = address(for: text) else { return false }
            return open(url, with: app)
        case ("chrome", "back"): return bringForward(app) && pressMenu(app, "[")
        case ("chrome", "forward"): return bringForward(app) && pressMenu(app, "]")
        case ("chrome", "reload"): return bringForward(app) && pressMenu(app, "R")
        case ("chrome", "reopen"): return bringForward(app) && pressMenu(app, "T", .shift)
        case ("chrome", "incognito"): return bringForward(app) && pressMenu(app, "N", .shift)
        case ("chrome", "new"): return bringForward(app) && pressMenu(app, "N")
        case ("chrome", "newTab"): return bringForward(app) && pressMenu(app, "T")

        // Slack ignores presses on its menu, so these use its shortcuts.
        case ("slack", "jump"): return jump(to: text, app)
        case ("slack", "unreads"): return shortcut(0, [.maskCommand, .maskShift], app)
        case ("slack", "activity"): return shortcut(46, [.maskCommand, .maskShift], app)
        case ("slack", "threads"): return shortcut(17, [.maskCommand, .maskShift], app)
        case ("slack", "messages"): return shortcut(40, [.maskCommand, .maskShift], app)
        case ("slack", "mute"): return shortcut(49, [.maskCommand, .maskShift], app)

        case ("claude", "chat"): return ask(text, "claude://claude.ai/new", app)
        case ("claude", "code"): return ask(text, "claude://code/new", app)
        case ("claude", "waiting"): return open(URL(string: "claude://code/needs-input")!, with: app)
        case ("claude", "continue"): return open(URL(string: "claude://code/continue?session=last")!, with: app)
        case ("chatgpt", "chat"), ("chatgpt", "code"): return askChatGPT(text, project: action == "code", app)
        case ("chatgpt", "find"): return shortcut(40, .maskCommand, app) && wait(2) { focusedField(app)?.role == kAXComboBoxRole }
        case ("chatgpt", "stop"): return pressStop(app)
        case ("claude", "send"), ("chatgpt", "send"): return sendQuestion(app)

        default: return false
        }
    }

    /// Turns what you typed into a web address: the site itself if it looks like one, or else a search.
    static func address(for text: String) -> URL? {
        let hasSpace = text.contains { $0.isWhitespace }
        if !hasSpace {
            if let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil { return url }
            let host = text.prefix { !"/:?#".contains($0) }
            if host == "localhost" { return URL(string: "http://" + text) }
            let parts = host.split(separator: ".", omittingEmptySubsequences: false)
            let ending = parts.last ?? ""
            if parts.count > 1, parts.allSatisfy({ !$0.isEmpty }), !host.contains("@"),
               ending.count > 1, ending.allSatisfy(\.isLetter), let url = URL(string: "https://" + text) { return url }
        }
        var search = URLComponents(string: "https://www.google.com/search")!
        search.queryItems = [URLQueryItem(name: "q", value: text)]
        // A plus sign would otherwise be read as a space.
        search.percentEncodedQuery = search.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return search.url
    }

    private static func open(_ url: URL, with app: NSRunningApplication) -> Bool {
        guard let place = app.bundleURL else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let finished = DispatchSemaphore(value: 0)
        var worked = false
        NSWorkspace.shared.open([url], withApplicationAt: place, configuration: configuration) { opened, _ in
            worked = opened != nil
            finished.signal()
        }
        return finished.wait(timeout: .now() + 5) == .success && worked
    }

    private static func bringForward(_ app: NSRunningApplication) -> Bool {
        DispatchQueue.main.sync { if app.isHidden { _ = app.unhide() } }
        if !isFront(app) { Apps.activate(pid: app.processIdentifier) }
        return wait(2) { isFront(app) }
    }

    private static func isFront(_ app: NSRunningApplication) -> Bool {
        DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication?.processIdentifier } == app.processIdentifier
    }

    private static func wait(_ seconds: Double, until ready: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !ready() {
            if Date() > end { return false }
            usleep(50_000)
        }
        return true
    }

    // MARK: Slack

    /// Opens Slack's "Switch to Channel" box, types the name and goes to the first match.
    /// Nothing is typed unless that box has just appeared: it must be a list you pick from, which
    /// the place you write messages is not, and it must be new, so a name can't end up in a chat.
    private static func jump(to name: String, _ app: NSRunningApplication) -> Bool {
        let name = name.filter { !$0.isNewline }
        guard !name.isEmpty, bringForward(app) else { return false }
        let before = focusedField(app)?.label
        let typed = { () -> String? in
            guard let field = focusedField(app), field.role == kAXComboBoxRole, field.label != before else { return nil }
            return visible(field.value)
        }
        key(40, .maskCommand, to: app)
        guard wait(4, until: { typed() == "" }) else { return false }
        type(name, to: app)
        if wait(2, until: { typed() == visible(name) }) {
            usleep(600_000)   // gives Slack time to find it
            if isFront(app), typed() == visible(name) {
                key(36, to: app)
                if wait(2, until: { typed() == nil }) { return true }
            }
        }
        // No match, or something got in the way: close the box again.
        if typed() != nil { key(53, to: app) }
        return false
    }

    /// Text without spaces or the invisible characters some apps keep in their fields.
    private static func visible(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            !$0.properties.isWhitespace && $0.properties.generalCategory != .format && $0.properties.generalCategory != .control
        }))
    }

    // MARK: Questions for Claude and ChatGPT

    private static func ask(_ text: String, _ link: String, _ app: NSRunningApplication) -> Bool {
        var parts = URLComponents(string: link)!
        if !text.isEmpty {
            parts.queryItems = [URLQueryItem(name: "q", value: text)]
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        // Claude adds to a question that is still waiting, so after an edit clear the old one first.
        if holdsQuestion(app) {
            key(0, .maskCommand, to: app)
            usleep(100_000)
            key(51, to: app)
            guard wait(1, until: { !holdsQuestion(app) }) else { return false }
        }
        asked[app.processIdentifier] = text
        guard let url = parts.url, open(url, with: app) else { return false }
        return text.isEmpty || wait(5) { holdsQuestion(app) }
    }

    /// ChatGPT's links can't carry a question, so this opens a new chat and types it there.
    private static func askChatGPT(_ text: String, project: Bool, _ app: NSRunningApplication) -> Bool {
        // A line break would send the question before you've checked it.
        let text = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard open(URL(string: "codex://new")!, with: app), wait(3, until: { isFront(app) }) else { return false }
        if !project { usleep(400_000); key(31, [.maskCommand, .maskAlternate], to: app); usleep(400_000) }   // New standalone chat
        let box = { () -> String? in
            guard isFront(app), let field = focusedField(app), field.role == kAXTextAreaRole else { return nil }
            return visible(field.value)
        }
        // Anything already in the box is yours and stays, unless it is the last question from the phone.
        let last = visible(asked[app.processIdentifier] ?? "")
        guard wait(4, until: { box().map { $0.isEmpty || $0 == last } ?? false }) else { return false }
        if text.isEmpty { return true }
        if box() != "" { key(0, .maskCommand, to: app); usleep(100_000) }
        asked[app.processIdentifier] = text
        type(text, to: app)
        return wait(3) { holdsQuestion(app) }
    }

    /// Presses the Stop button, if an answer is being written.
    private static func pressStop(_ app: NSRunningApplication) -> Bool {
        var seen = 0
        func search(_ part: AXUIElement) -> AXUIElement? {
            seen += 1
            if seen > 4000 { return nil }
            if get(part, kAXRoleAttribute) as? String == kAXButtonRole,
               [kAXTitleAttribute, kAXDescriptionAttribute].contains(where: { ["Stop", "Stop generation"].contains(get(part, $0) as? String) }) { return part }
            for next in get(part, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                if let found = search(next) { return found }
            }
            return nil
        }
        guard let window = child(element(app), kAXFocusedWindowAttribute) ?? child(element(app), kAXMainWindowAttribute),
              let button = search(window) else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    /// Presses Return, but only while your question is the thing waiting to be sent.
    private static func sendQuestion(_ app: NSRunningApplication) -> Bool {
        guard bringForward(app), wait(1, until: { holdsQuestion(app) }) else { return false }
        key(36, to: app)
        asked[app.processIdentifier] = nil
        return true
    }

    private static func holdsQuestion(_ app: NSRunningApplication) -> Bool {
        guard let question = asked[app.processIdentifier], !question.isEmpty, isFront(app),
              let field = focusedField(app) else { return false }
        return visible(field.value) == visible(question)
    }

    // MARK: Reading and pressing parts of an app

    private static func get(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func element(_ app: NSRunningApplication) -> AXUIElement {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 1)
        return element
    }

    private static func child(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = get(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    struct Field { let role: String; let label: String; let value: String }

    private static func fieldRole(_ element: AXUIElement) -> String? {
        guard let role = get(element, kAXRoleAttribute) as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) else { return nil }
        return role
    }

    /// The text field you would be typing into, if there is one.
    static func focusedField(_ app: NSRunningApplication) -> Field? {
        let target = element(app)
        // Apps built on web pages only describe themselves when asked to.
        AXUIElementSetAttributeValue(target, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var seen = 0
        // ChatGPT doesn't say which field has focus, but each field knows whether it does.
        func search(_ part: AXUIElement) -> AXUIElement? {
            seen += 1
            if seen > 4000 { return nil }
            if fieldRole(part) != nil, get(part, kAXFocusedAttribute) as? Bool == true { return part }
            for next in get(part, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                if let found = search(next) { return found }
            }
            return nil
        }
        guard let focused = child(target, kAXFocusedUIElementAttribute) ?? child(target, kAXFocusedWindowAttribute).flatMap(search),
              let role = fieldRole(focused) else { return nil }
        let label = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute]
            .compactMap { get(focused, $0) as? String }.joined(separator: " ")
        return Field(role: role, label: label, value: get(focused, kAXValueAttribute) as? String ?? "")
    }

    /// Keys held along with ⌘, numbered the way menus report them.
    private struct Extra: OptionSet {
        let rawValue: Int
        static let shift = Extra(rawValue: 1)
    }

    /// Finds a menu item by its shortcut, which is the same in every language.
    private static func menuItem(_ app: NSRunningApplication, _ letter: String, _ extra: Extra = []) -> AXUIElement? {
        guard let bar = child(element(app), kAXMenuBarAttribute) else { return nil }
        func search(_ parent: AXUIElement, _ depth: Int) -> AXUIElement? {
            for item in get(parent, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                if (get(item, kAXMenuItemCmdCharAttribute) as? String)?.uppercased() == letter,
                   (get(item, kAXMenuItemCmdModifiersAttribute) as? Int ?? 0) == extra.rawValue { return item }
                if depth > 0, let found = search(item, depth - 1) { return found }
            }
            return nil
        }
        // The first menu is Apple's own.
        for menu in (get(bar, kAXChildrenAttribute) as? [AXUIElement] ?? []).dropFirst() {
            if let found = search(menu, 3) { return found }
        }
        return nil
    }

    private static func pressMenu(_ app: NSRunningApplication, _ letter: String, _ extra: Extra = []) -> Bool {
        guard let item = menuItem(app, letter, extra),
              get(item, kAXEnabledAttribute) as? Bool ?? true else { return false }
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }

    /// Called when an app's page opens. Apps take a moment to start describing their fields, so ask early.
    static func prepare(pid: pid_t) {
        queue.async {
            if let app = NSRunningApplication(processIdentifier: pid), ["slack", "claude", "chatgpt"].contains(kind(app)) { _ = focusedField(app) }
        }
    }

    /// Sends a key to one app only, so it can't land in another.
    private static func key(_ code: CGKeyCode, _ flags: CGEventFlags = [], to app: NSRunningApplication) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            event?.flags = flags
            event?.postToPid(app.processIdentifier)
        }
    }

    private static func shortcut(_ code: CGKeyCode, _ flags: CGEventFlags, _ app: NSRunningApplication) -> Bool {
        guard bringForward(app) else { return false }
        key(code, flags, to: app)
        return true
    }

    /// Types in chunks of a few letters, because Slack loses some when they come one by one.
    private static func type(_ text: String, to app: NSRunningApplication) {
        var chunk: [UInt16] = []
        func post() {
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                event?.flags = []
                event?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                event?.postToPid(app.processIdentifier)
            }
            chunk = []
            usleep(20_000)
        }
        for character in text {
            let units = Array(String(character).utf16)
            if !chunk.isEmpty, chunk.count + units.count > 16 { post() }
            chunk += units
        }
        if !chunk.isEmpty { post() }
    }

    // MARK: Chrome's tabs

    enum TabsResult { case list([[String: Any]]), notAllowed, failed }

    /// Every open tab, leaving out Incognito windows. Only the site's name is sent, never the full address.
    private static let listScript = """
    function run() {
      const chrome = Application('Google Chrome'), list = [];
      chrome.windows().forEach((w, n) => {
        if (w.mode() !== 'normal') return;
        const ids = w.tabs.id(), titles = w.tabs.title(), urls = w.tabs.url(), now = w.activeTabIndex() - 1;
        ids.forEach((id, i) => {
          const site = /^https?:\\/\\/(?:[^\\/?#]*@)?(?:www\\.)?([^\\/?#:]+)/.exec(urls[i] || '');
          list.push({ id: String(id), title: String(titles[i] || ''), site: site ? site[1] : '', now: n === 0 && i === now });
        });
      });
      return JSON.stringify(list);
    }
    """

    private static let tabScript = """
    function run([action, id]) {
      const chrome = Application('Google Chrome');
      for (const w of chrome.windows()) {
        if (w.mode() !== 'normal') continue;
        const i = w.tabs.id().findIndex(t => String(t) === id);
        if (i < 0) continue;
        if (action === 'close') w.tabs[i].close();
        else { w.activeTabIndex = i + 1; w.index = 1; chrome.activate(); }
        return 'ok';
      }
      return 'gone';
    }
    """

    static func tabs(pid: pid_t, dryRun: Bool, done: @escaping (TabsResult) -> Void) {
        if dryRun {
            return done(.list([["id": "1", "title": "Test page one", "site": "example.com", "now": false],
                               ["id": "2", "title": "Test page two", "site": "example.org", "now": true]]))
        }
        guard let app = NSRunningApplication(processIdentifier: pid), kind(app) == "chrome" else { return done(.failed) }
        scripts.async {
            let (output, error) = script(listScript, [])
            var result = TabsResult.failed
            if let list = (try? JSONSerialization.jsonObject(with: output)) as? [[String: Any]] { result = .list(list) }
            else if error.contains("-1743") { result = .notAllowed }
            DispatchQueue.main.async { done(result) }
        }
    }

    static func tab(_ action: String, id: String, dryRun: Bool, done: @escaping (Bool) -> Void) {
        guard ["show", "close"].contains(action), !id.isEmpty, id.allSatisfy(\.isNumber) else { return done(false) }
        if dryRun { print("event: tab \(action) \(id)"); fflush(stdout); return done(true) }
        scripts.async {
            let (output, _) = script(tabScript, [action, id])
            DispatchQueue.main.async { done(String(decoding: output, as: UTF8.self).hasPrefix("ok")) }
        }
    }

    private static func script(_ source: String, _ arguments: [String]) -> (output: Data, error: String) {
        let process = Process(), output = Pipe(), error = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", source] + arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = error
        guard (try? process.run()) != nil else { return (Data(), "") }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let problem = error.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (data, String(decoding: problem, as: UTF8.self))
    }
}
