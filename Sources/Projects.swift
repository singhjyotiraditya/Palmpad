import AppKit
import Network

/// VS Code's open projects and their terminals.
///
/// A small helper extension runs in every VS Code window and connects to a private socket here,
/// in a folder only your own account can open. Nothing about it is reachable from the network.
/// Everything runs on the main queue.
final class Projects {
    /// Called when something changed in a project.
    var onChange: () -> Void = {}

    private final class Window {
        let id: Int
        let connection: NWConnection
        var buffer = Data()
        var state: [String: Any]?
        init(id: Int, connection: NWConnection) { self.id = id; self.connection = connection }
    }
    typealias Answer = (Bool, [String: Any]) -> Void

    private let dryRun: Bool
    private var listener: NWListener?
    private var windows: [Int: Window] = [:]
    private var answers: [Int: Answer] = [:]
    private var nextWindow = 1, nextQuestion = 1
    /// Only folders from the list last sent to the phone can be opened.
    private var recent: [String] = []
    private var installing = false

    init(dryRun: Bool) { self.dryRun = dryRun }

    // MARK: Talking to the helper

    func start(socket: String? = nil) {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Palmpad")
        let path = socket ?? folder.appendingPathComponent("vscode.sock").path
        if socket == nil {
            let onlyYou: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: onlyYou)
            // If the folder can't be made private, go without rather than let other accounts in.
            guard (try? FileManager.default.setAttributes(onlyYou, ofItemAtPath: folder.path)) != nil else { return }
        }
        unlink(path)   // left over from last time
        let parameters = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        parameters.requiredLocalEndpoint = .unix(path: path)
        guard let listener = try? NWListener(using: parameters) else { return }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: .main)
        self.listener = listener
    }

    private func accept(_ connection: NWConnection) {
        guard windows.count < 64 else { return connection.cancel() }
        let window = Window(id: nextWindow, connection: connection)
        nextWindow += 1
        windows[window.id] = window
        connection.stateUpdateHandler = { [weak self, weak window] state in
            switch state {
            case .failed: connection.cancel()
            case .cancelled:
                if let window { self?.windows[window.id] = nil; self?.onChange() }
            default: break
            }
        }
        connection.start(queue: .main)
        receive(window)
    }

    private func receive(_ window: Window) {
        window.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data { window.buffer.append(data) }
            while let end = window.buffer.firstIndex(of: 10) {
                let line = Data(window.buffer[window.buffer.startIndex..<end])
                window.buffer = Data(window.buffer[window.buffer.index(after: end)...])
                if let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { self.heard(message, from: window) }
            }
            if done || error != nil || window.buffer.count > 1_048_576 { return window.connection.cancel() }
            self.receive(window)
        }
    }

    private func heard(_ message: [String: Any], from window: Window) {
        switch message["t"] as? String {
        case "hello": onChange()
        case "state": window.state = message; onChange()
        case "done":
            guard let number = message["n"] as? Int, let answer = answers.removeValue(forKey: number) else { return }
            answer(message["ok"] as? Bool ?? false, message)
        default: break
        }
    }

    private func ask(_ window: Window, _ question: [String: Any], _ answer: @escaping Answer) {
        let number = nextQuestion
        nextQuestion += 1
        answers[number] = answer
        tell(window, question.merging(["n": number]) { $1 })
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            self?.answers.removeValue(forKey: number)?(false, ["why": "silent"])
        }
    }

    private func tell(_ window: Window, _ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(10)
        window.connection.send(content: data, completion: .contentProcessed { _ in })
    }

    // MARK: What the phone sees and asks for

    /// The phone's VS Code page is open, so ask each window to keep us up to date for a few seconds.
    func watch() { windows.values.forEach { tell($0, ["a": "watch"]) } }

    func status() -> [String: Any] {
        let known = windows.values.filter { $0.state != nil }.sorted { $0.id < $1.id }
        let front = known.max { focused($0) < focused($1) }
        let list = known.map { window -> [String: Any] in
            var state = window.state!
            state["t"] = nil; state["pid"] = nil; state["focused"] = nil
            state["path"] = short(state["path"] as? String ?? "")
            state["w"] = window.id
            state["now"] = window === front
            return state
        }
        let helper = !windows.isEmpty ? "on" : installing ? "installing" : helperInstalled ? "quiet" : "missing"
        return ["t": "projects", "list": list, "helper": helper]
    }

    func handle(_ message: [String: Any], done: @escaping Answer) {
        let window = (message["w"] as? Int).flatMap { windows[$0] }
        let text = message["s"] as? String ?? ""
        switch message["a"] as? String {
        case "recent": findRecent { done(true, ["list": $0]) }
        case "open":
            guard let path = recent.first(where: { short($0) == text }) else { return done(false, [:]) }
            guard FileManager.default.fileExists(atPath: path) else { return done(false, ["why": "missing"]) }
            if let window = windows.values.first {
                ask(window, ["a": "open", "s": path]) { [weak self] worked, reply in
                    if worked { self?.bringForward(window) }
                    done(worked, reply)
                }
            } else if let app = vscode, !dryRun, let place = app.bundleURL {
                NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: place, configuration: .init()) { _, error in
                    DispatchQueue.main.async { done(error == nil, [:]) }
                }
            } else { done(false, [:]) }
        case "show":
            guard let window else { return done(false, ["why": "gone"]) }
            ask(window, ["a": "show"]) { [weak self] worked, reply in
                if worked { self?.bringForward(window) }
                done(worked, reply)
            }
        case "close":
            guard let window else { return done(false, ["why": "gone"]) }
            ask(window, ["a": "close"]) { [weak self] worked, reply in
                guard worked else { return done(false, reply) }
                self?.waitForClose(window, tries: 30, done)
            }
        case "run":
            // One command per tap: a line break in the middle would run the first half by itself.
            guard let window, !text.isEmpty, text.count <= 2000,
                  !text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { return done(false, [:]) }
            ask(window, ["a": "run", "s": text, "id": message["id"] as? Int ?? 0], done)
        case "new", "stop", "closeTerminal":
            guard let window else { return done(false, ["why": "gone"]) }
            ask(window, ["a": message["a"]!, "id": message["id"] as? Int ?? 0], done)
        case "helper": installHelper(done)
        default: done(false, [:])
        }
    }

    private func focused(_ window: Window) -> Double { (window.state?["focused"] as? NSNumber)?.doubleValue ?? 0 }

    private func short(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    private func bringForward(_ window: Window) {
        if dryRun { return }
        guard let pid = (window.state?["pid"] as? NSNumber)?.int32Value,
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.microsoft.VSCode" else { return }
        Apps.activate(pid: pid)
    }

    /// The helper leaves with its window. If it stays, VS Code is asking about unsaved files on the Mac.
    private func waitForClose(_ window: Window, tries: Int, _ done: @escaping Answer) {
        if windows[window.id] == nil { return done(true, [:]) }
        if tries == 0 { return done(false, ["why": "asking"]) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.waitForClose(window, tries: tries - 1, done) }
    }

    // MARK: Recent projects

    private func findRecent(_ done: @escaping ([[String: Any]]) -> Void) {
        let finish = { [weak self] (paths: [String]) in
            guard let self else { return }
            let open = Set(self.windows.values.compactMap { $0.state?["path"] as? String })
            self.recent = paths.filter { !open.contains($0) && FileManager.default.fileExists(atPath: $0) }
            done(self.recent.map { path in
                let url = URL(fileURLWithPath: path)
                return ["name": url.deletingPathExtension().lastPathComponent, "path": self.short(path),
                        "folder": self.short(url.deletingLastPathComponent().path)]
            })
        }
        guard let window = windows.values.first else { return finish(dryRun ? [] : savedRecent()) }
        ask(window, ["a": "recent"]) { [weak self] worked, reply in
            finish(worked ? reply["list"] as? [String] ?? [] : self?.savedRecent() ?? [])
        }
    }

    /// The shorter list from VS Code's own menu, for when none of its windows can answer.
    private func savedRecent() -> [String] {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Code/User/globalStorage/storage.json")
        guard let data = try? Data(contentsOf: file), let saved = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var paths: [String] = []
        func look(_ value: Any) {
            if let item = value as? [String: Any] {
                if ["openRecentFolder", "openRecentWorkspace"].contains(item["id"] as? String),
                   let uri = item["uri"] as? [String: Any], uri["scheme"] as? String == "file", let path = uri["path"] as? String {
                    paths.append(path)
                }
                item.values.forEach(look)
            } else if let list = value as? [Any] { list.forEach(look) }
        }
        look((saved as? [String: Any])?["lastKnownMenubarData"] ?? [])
        return paths
    }

    // MARK: Installing the helper

    private var vscode: NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: "com.microsoft.VSCode").first }
    private var package: URL? { Bundle.main.urls(forResourcesWithExtension: "vsix", subdirectory: nil)?.first }

    /// Whether VS Code lists this version of the helper. Its folder can stay behind for a while after removal.
    private var helperInstalled: Bool {
        guard let name = package?.deletingPathExtension().lastPathComponent else { return false }
        let list = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".vscode/extensions/extensions.json")
        guard let data = try? Data(contentsOf: list), let entries = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return false }
        return entries.contains { entry in
            (entry["identifier"] as? [String: Any])?["id"] as? String == "palmpad.palmpad"
                && "palmpad-" + (entry["version"] as? String ?? "") == name
        }
    }

    /// Adds the helper with VS Code's own installer, when you tap the button for it on the phone.
    private func installHelper(_ done: @escaping Answer) {
        if dryRun { print("event: install helper"); fflush(stdout); return done(true, [:]) }
        guard !installing, let package, let app = vscode?.bundleURL else { return done(false, [:]) }
        installing = true
        let process = Process()
        process.executableURL = app.appendingPathComponent("Contents/Resources/app/bin/code")
        process.arguments = ["--install-extension", package.path, "--force"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] process in
            DispatchQueue.main.async { self?.installing = false; done(process.terminationStatus == 0, [:]) }
        }
        do { try process.run() } catch { installing = false; done(false, [:]) }
    }
}
