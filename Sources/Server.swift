import AppKit
import CryptoKit
import Network

/// A small web server: serves the remote page and talks to it over a WebSocket.
/// Everything runs on the main queue.
final class Server {
    let input: Input
    let screen: Screen
    let projects: Projects
    let controls: Controls
    var token: String
    var onChange: () -> Void = {}
    var onFailure: (String) -> Void = { _ in }

    private let page: Data
    private let files: [String: (type: String, body: Data)]
    private var listeners: [NWListener] = []
    /// Set once the HTTPS page is ready: its port, and the profile that makes the iPhone trust it.
    private(set) var securePort: UInt16?
    var profile: Data?
    /// Set once the page is also served on this Mac's public name (PublicName.swift).
    private(set) var publicAddress: String?
    private var publicListener: NWListener?
    private var pointerTimer: Timer?
    private var cleanupTimer: Timer?
    private var clients: [ObjectIdentifier: Client] = [:]

    var connectedPhones: Int { clients.values.filter { $0.authed }.count }

    init(input: Input, token: String, page: Data, files: [String: (type: String, body: Data)]) {
        self.input = input
        self.screen = Screen(fake: input.dryRun, position: { input.pointer })
        self.projects = Projects(dryRun: input.dryRun)
        self.controls = Controls(dryRun: input.dryRun)
        self.token = token
        self.page = page
        self.files = files
        projects.onChange = { [weak self] in self?.shareProjects() }
    }

    func start(port: UInt16, loopbackOnly: Bool) throws {
        try listen(port: port, tls: nil, loopbackOnly: loopbackOnly)
        let cleanup = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.dropSilentPhones() }
        RunLoop.main.add(cleanup, forMode: .common)
        cleanupTimer = cleanup
    }

    /// The same page and remote over HTTPS, which iPhones need before they share motion data.
    func startSecure(port: UInt16, identity: SecIdentity, profile: Data, loopbackOnly: Bool) throws {
        guard let tls = tlsOptions(identity) else { return }
        try listen(port: port, tls: tls, loopbackOnly: loopbackOnly)
        securePort = port
        self.profile = profile
    }

    /// The page on this Mac's public name, with its Let's Encrypt certificate. Called again with
    /// each new certificate; phones already connected stay connected.
    func startPublic(port: UInt16, identity: SecIdentity, host: String, loopbackOnly: Bool, attempt: Int = 0) {
        guard let tls = tlsOptions(identity) else { return }
        if let old = publicListener {
            old.cancel()
            listeners.removeAll { $0 === old }
            publicListener = nil
            // The port frees up once the old listener has closed.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.startPublic(port: port, identity: identity, host: host, loopbackOnly: loopbackOnly)
            }
            return
        }
        do {
            publicListener = try listen(port: port, tls: tls, loopbackOnly: loopbackOnly) { [weak self] _ in
                guard let self, let broken = self.publicListener, attempt < 3 else { return }
                broken.cancel()
                self.listeners.removeAll { $0 === broken }
                self.publicListener = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    self.startPublic(port: port, identity: identity, host: host, loopbackOnly: loopbackOnly, attempt: attempt + 1)
                }
            }
        } catch {
            print("public page: \(error.localizedDescription)")
            return
        }
        let address = "https://\(host):\(port)"
        if address != publicAddress {
            publicAddress = address
            // Phones already open can move to it now.
            for client in clients.values where client.authed { send(client, ["t": "public", "url": address]) }
        }
    }

    private func tlsOptions(_ identity: SecIdentity) -> NWProtocolTLS.Options? {
        let tls = NWProtocolTLS.Options()
        guard let local = sec_identity_create(identity) else { return nil }
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, local)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        return tls
    }

    @discardableResult
    private func listen(port: UInt16, tls: NWProtocolTLS.Options?, loopbackOnly: Bool,
                        failed: ((NWError) -> Void)? = nil) throws -> NWListener {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.allowLocalEndpointReuse = true
        let endpointPort = NWEndpoint.Port(rawValue: port)!
        if loopbackOnly {
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: endpointPort)
        }
        let listener = loopbackOnly
            ? try NWListener(using: parameters)
            : try NWListener(using: parameters, on: endpointPort)
        listener.stateUpdateHandler = { [weak self] state in
            guard case .failed(let error) = state else { return }
            if let failed { failed(error) } else { self?.onFailure(error.localizedDescription) }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: .main)
        listeners.append(listener)
        return listener
    }

    /// A phone that locks or leaves the Wi-Fi often vanishes without closing its connection.
    /// The page says hello every 3 seconds while open, so a long silence means it is gone.
    private func dropSilentPhones() {
        let limit = Date().addingTimeInterval(-12)
        for client in clients.values where client.authed && client.lastHeard < limit {
            client.connection.cancel()
        }
    }

    /// Used after making a new pairing code.
    func disconnectAll() {
        clients.values.forEach { $0.connection.cancel() }
    }

    private final class Client {
        let connection: NWConnection
        var buffer = Data()
        var isSocket = false
        var authed = false
        var lastHeard = Date()
        let nonce = Server.randomHex(16)
        // Screen preview
        var capturing = false
        var frameCount: UInt32 = 0
        var secretCount: UInt32 = 0
        var heardCount: UInt32 = 0         // the last scrambled message from the phone
        var lastProjects = Date.distantPast
        var lastWatched = Date.distantPast
        var sentPointer: CGPoint?
        var shown: [UInt32: CGRect] = [:]   // which part of the screen each recent picture showed
        init(_ connection: NWConnection) { self.connection = connection }
    }

    static func randomHex(_ count: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
    }

    private func accept(_ connection: NWConnection) {
        guard clients.count < 32 else { return connection.cancel() }
        let client = Client(connection)
        let id = ObjectIdentifier(client)
        clients[id] = client
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed: connection.cancel()
            case .cancelled:
                guard let self, let gone = self.clients.removeValue(forKey: id) else { return }
                if gone.authed { self.input.release(); self.onChange() }
            default: break
            }
        }
        connection.start(queue: .main)
        receive(client)
        // Anything that has not proved it knows the code is dropped quickly.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak client] in
            if let client, !client.authed { client.connection.cancel() }
        }
    }

    private func receive(_ client: Client) {
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data {
                client.buffer.append(data)
                client.lastHeard = Date()
            }
            if client.buffer.count > 262_144 { return client.connection.cancel() }
            if client.isSocket { self.readFrames(client) } else { self.readRequest(client) }
            if done || error != nil { return client.connection.cancel() }
            self.receive(client)
        }
    }

    // MARK: HTTP

    private func readRequest(_ client: Client) {
        guard let end = client.buffer.range(of: Data("\r\n\r\n".utf8)) else {
            if client.buffer.count > 16384 { client.connection.cancel() }
            return
        }
        let head = String(decoding: client.buffer[client.buffer.startIndex..<end.lowerBound], as: UTF8.self)
        client.buffer = Data(client.buffer[end.upperBound...])
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" else { return client.connection.cancel() }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let path = String(parts[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0])

        if path == "/ws", let key = headers["sec-websocket-key"] {
            let magic = key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
            let accept = Data(Insecure.SHA1.hash(data: Data(magic.utf8))).base64EncodedString()
            let reply = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
            client.isSocket = true
            client.connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in })
            send(client, ["t": "hello", "nonce": client.nonce])
            readFrames(client)
        } else if path == "/" {
            respond(client, "200 OK", "text/html; charset=utf-8", page)
        } else if path == "/palmpad.mobileconfig", let profile {
            // The iPhone offers to install this; it holds no secrets.
            respond(client, "200 OK", "application/x-apple-aspen-config", profile)
        } else if path == "/ping" {
            // Lets the plain page check whether the iPhone trusts the HTTPS one yet.
            respond(client, "200 OK", "text/plain", Data("ok".utf8), extra: "Access-Control-Allow-Origin: *\r\n")
        } else if let file = files[path] {
            respond(client, "200 OK", file.type, file.body)
        } else {
            respond(client, "404 Not Found", "text/plain", Data("Not found".utf8))
        }
    }

    private func respond(_ client: Client, _ status: String, _ type: String, _ body: Data, extra: String = "") {
        var reply = Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Frame-Options: DENY\r\n\(extra)Connection: close\r\n\r\n".utf8)
        reply.append(body)
        client.connection.send(content: reply, completion: .contentProcessed { _ in client.connection.cancel() })
    }

    // MARK: WebSocket

    private func readFrames(_ client: Client) {
        while true {
            let bytes = [UInt8](client.buffer.prefix(14))
            if bytes.count < 2 { return }
            let final = bytes[0] & 0x80 != 0
            let opcode = bytes[0] & 0x0F
            let masked = bytes[1] & 0x80 != 0
            var length = Int(bytes[1] & 0x7F)
            var header = 2
            if length == 126 {
                if bytes.count < 4 { return }
                length = Int(bytes[2]) << 8 | Int(bytes[3])
                header = 4
            } else if length == 127 {
                return client.connection.cancel() // far bigger than anything the page sends
            }
            // Browsers always mask, and these small messages are never split.
            guard masked, final else { return client.connection.cancel() }
            if client.buffer.count < header + 4 + length { return }
            let frame = [UInt8](client.buffer.prefix(header + 4 + length))
            client.buffer = Data(client.buffer.dropFirst(header + 4 + length))
            let mask = Array(frame[header..<header + 4])
            let payload = Data(frame[(header + 4)...].enumerated().map { $1 ^ mask[$0 % 4] })

            switch opcode {
            case 1: handle(client, payload)
            case 9: sendFrame(client, opcode: 10, payload)
            case 10: break
            default: return client.connection.cancel()
            }
        }
    }

    private func handle(_ client: Client, _ payload: Data) {
        guard let message = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
              let type = message["t"] as? String else { return }

        if !client.authed {
            // The phone proves it knows the code without ever sending it.
            guard type == "auth", let proof = message["mac"] as? String, proof == expectedProof(client.nonce) else {
                send(client, ["t": "denied"])
                return client.connection.send(content: nil, isComplete: true, completion: .contentProcessed { _ in client.connection.cancel() })
            }
            client.authed = true
            var ready: [String: Any] = ["t": "ready", "name": Host.current().localizedName ?? "Mac", "trusted": input.dryRun || AXIsProcessTrusted()]
            if let securePort { ready["secure"] = Int(securePort) }
            if let publicAddress { ready["public"] = publicAddress }
            send(client, ready)
            onChange()
            return
        }

        switch type {
        case "ping": send(client, ["t": "pong", "trusted": input.dryRun || AXIsProcessTrusted()])
        case "apps": send(client, ["t": "apps", "list": Apps.list()])
        case "activate":
            guard let pid = (message["pid"] as? NSNumber)?.int32Value else { return }
            if input.dryRun { print("event: activate \(pid)"); fflush(stdout) } else { Apps.activate(pid: pid) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.send(client, ["t": "apps", "list": Apps.list()])
            }
        case "installed":
            Apps.library.async { [weak self, weak client] in
                let list = Apps.installed()
                DispatchQueue.main.async { if let client { self?.send(client, ["t": "installed", "list": list]) } }
            }
        case "icons":
            let ids = (message["ids"] as? [String] ?? []).prefix(40)
            Apps.library.async { [weak self, weak client] in
                let icons = Apps.icons(for: Array(ids))
                DispatchQueue.main.async { if let client { self?.send(client, ["t": "icons", "icons": icons]) } }
            }
        case "open":
            guard let id = message["id"] as? String else { return }
            Apps.open(id: id, dryRun: input.dryRun) { [weak self, weak client] worked in
                guard let self, let client else { return }
                self.send(client, ["t": "opened", "id": id, "ok": worked])
                self.send(client, ["t": "apps", "list": Apps.list()])
            }
        case "do":
            guard let pid = (message["pid"] as? NSNumber)?.int32Value, let action = message["a"] as? String else { return }
            Actions.run(pid: pid, action: action, text: message["s"] as? String ?? "", dryRun: input.dryRun) { [weak self, weak client] worked in
                guard let self, let client else { return }
                self.send(client, ["t": "did", "a": action, "ok": worked])
                self.send(client, ["t": "apps", "list": Apps.list()])
            }
        case "page":
            // The phone opened this app's page.
            guard let pid = (message["pid"] as? NSNumber)?.int32Value else { return }
            if !input.dryRun { Actions.prepare(pid: pid) }
        case "tabs":
            guard let pid = (message["pid"] as? NSNumber)?.int32Value else { return }
            Actions.tabs(pid: pid, dryRun: input.dryRun) { [weak self, weak client] result in
                guard let self, let client else { return }
                switch result {
                case .list(let list): self.sendSecret(client, ["t": "tabs", "list": list])
                case .notAllowed: self.send(client, ["t": "notabs", "allowed": false])
                case .failed: self.send(client, ["t": "notabs", "allowed": true])
                }
            }
        case "tab":
            guard let action = message["a"] as? String, let id = message["id"] as? String else { return }
            Actions.tab(action, id: id, dryRun: input.dryRun) { [weak self, weak client] worked in
                if let client { self?.send(client, ["t": "did", "a": "tab", "ok": worked]) }
            }
        case "controls": send(client, controls.state(wifiInUse: phoneUsesWiFi))
        case "set":
            guard let key = message["k"] as? String else { return }
            controls.set(key, message["v"], id: message["id"], wifiInUse: phoneUsesWiFi) { [weak self, weak client] worked in
                guard let self, let client else { return }
                if !worked { self.send(client, ["t": "unset", "k": key]) }
                // Volume and brightness come in a stream while you slide, so their answers wait for the next look.
                guard key != "volume", key != "bright" else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + (key == "wifi" || key == "bluetooth" ? 1.5 : 0.4)) { [weak self, weak client] in
                    guard let self, let client else { return }
                    self.send(client, self.controls.state(wifiInUse: self.phoneUsesWiFi))
                }
            }
        case "sys":
            guard let action = message["a"] as? String else { return }
            controls.system(action)
        case "secret":
            guard let text = message["d"] as? String, let hidden = openSecret(client, text), hidden["t"] as? String == "projects" else { return }
            handleProjects(client, hidden)
        case "frame":
            sendPicture(client, full: message["full"] as? Bool ?? false,
                        ratio: CGFloat((message["ratio"] as? NSNumber)?.doubleValue ?? 0.75))
        case "tapAt":
            // A tap on the preview: click the matching spot on the screen.
            guard let id = (message["id"] as? NSNumber)?.uint32Value, let rect = client.shown[id],
                  let x = (message["x"] as? NSNumber)?.doubleValue, let y = (message["y"] as? NSNumber)?.doubleValue,
                  (0...1).contains(x), (0...1).contains(y) else { return }
            let point = CGPoint(x: rect.minX + min(CGFloat(x) * rect.width, rect.width - 1),
                                y: rect.minY + min(CGFloat(y) * rect.height, rect.height - 1))
            input.click(right: message["b"] as? String == "right", at: point)
        default: input.handle(message)
        }
    }

    /// Whether any phone reaches this Mac through its Wi-Fi.
    private var phoneUsesWiFi: Bool {
        clients.values.contains { $0.authed && $0.connection.currentPath?.usesInterfaceType(.wifi) == true }
    }

    private func sign(_ text: String) -> HMAC<SHA256>.MAC {
        HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: Data(token.utf8)))
    }

    /// Sends a message scrambled, so others on the Wi-Fi can't read it. Used for your tabs and projects.
    private func sendSecret(_ client: Client, _ object: [String: Any]) {
        client.secretCount += 1
        let number = withUnsafeBytes(of: client.secretCount.bigEndian) { Data($0) }
        let key = SymmetricKey(data: Data(sign("secret:" + client.nonce)))
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let nonce = try? ChaChaPoly.Nonce(data: Data(count: 8) + number),
              let box = try? ChaChaPoly.seal(data, using: key, nonce: nonce) else { return }
        send(client, ["t": "secret", "d": (number + box.ciphertext + box.tag).base64EncodedString()])
    }

    /// Opens a scrambled message from the phone. Each one counts up, so a copy of an old one is refused.
    private func openSecret(_ client: Client, _ text: String) -> [String: Any]? {
        guard let data = Data(base64Encoded: text), data.count > 20 else { return nil }
        let number = data.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let key = SymmetricKey(data: Data(sign("command:" + client.nonce)))
        guard number > client.heardCount,
              let box = try? ChaChaPoly.SealedBox(combined: Data(count: 8) + data),
              let opened = try? ChaChaPoly.open(box, using: key) else { return nil }
        client.heardCount = number
        return (try? JSONSerialization.jsonObject(with: opened)) as? [String: Any]
    }

    // MARK: VS Code

    /// Commands can contain private things, so these messages are scrambled both ways.
    private func handleProjects(_ client: Client, _ message: [String: Any]) {
        guard let action = message["a"] as? String else { return }
        if action == "watch" {
            client.lastProjects = Date()
            projects.watch()
            return sendSecret(client, projects.status())
        }
        projects.handle(message) { [weak self, weak client] worked, reply in
            guard let self, let client else { return }
            var answer: [String: Any] = ["t": "projectDid", "a": action, "ok": worked]
            for name in ["id", "why", "list"] { answer[name] = reply[name] }
            if let window = message["w"] { answer["w"] = window }
            self.sendSecret(client, answer)
            self.sendSecret(client, self.projects.status())
        }
    }

    private func shareProjects() {
        let watching = clients.values.filter { $0.authed && Date().timeIntervalSince($0.lastProjects) < 8 }
        if watching.isEmpty { return }
        let status = projects.status()
        watching.forEach { sendSecret($0, status) }
    }

    /// Takes a picture and sends it scrambled, so others on the Wi-Fi can't see the screen.
    /// The key comes from the pairing code, which never travels over the network.
    private func sendPicture(_ client: Client, full: Bool, ratio: CGFloat) {
        client.lastWatched = Date()
        followPointer()
        if client.capturing || !ratio.isFinite { return }
        client.capturing = true
        Task { @MainActor [weak self, weak client] in
            guard let self, let client else { return }
            defer { client.capturing = false }
            do {
                let picture = try await self.screen.capture(full: full, ratio: ratio)
                client.frameCount += 1
                let id = client.frameCount
                client.shown[id] = picture.rect
                client.shown[id &- 8] = nil
                let number = withUnsafeBytes(of: id.bigEndian) { Data($0) }
                let key = SymmetricKey(data: Data(self.sign("screen:" + client.nonce)))
                let nonce = try ChaChaPoly.Nonce(data: Data(count: 8) + number)
                var contents = Data()
                for value in [picture.rect.minX, picture.rect.minY, picture.rect.width, picture.rect.height,
                              picture.visible.width, picture.visible.height] {
                    withUnsafeBytes(of: Float32(value).bitPattern.bigEndian) { contents.append(contentsOf: $0) }
                }
                contents.append(picture.jpeg)
                let box = try ChaChaPoly.seal(contents, using: key, nonce: nonce)
                self.sendFrame(client, opcode: 2, number + box.ciphertext + box.tag)
            } catch {
                self.send(client, ["t": "noscreen"])
            }
        }
    }

    /// While a phone shows the preview, tell it where the pointer is 60 times a second.
    /// These messages are tiny, so the pointer stays smooth between pictures.
    private func followPointer() {
        if pointerTimer != nil { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            let watching = self.clients.values.filter { $0.authed && Date().timeIntervalSince($0.lastWatched) < 2 }
            if watching.isEmpty {
                timer.invalidate()
                self.pointerTimer = nil
                return
            }
            let point = self.input.pointer
            for client in watching where client.sentPointer != point {
                client.sentPointer = point
                self.send(client, ["t": "ptr", "x": Double(point.x), "y": Double(point.y)])
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
    }

    private func expectedProof(_ nonce: String) -> String {
        let code = sign(nonce)
        return code.map { String(format: "%02x", $0) }.joined()
    }

    private func send(_ client: Client, _ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        sendFrame(client, opcode: 1, data)
    }

    private func sendFrame(_ client: Client, opcode: UInt8, _ payload: Data) {
        var frame = Data([0x80 | opcode])
        if payload.count < 126 {
            frame.append(UInt8(payload.count))
        } else if payload.count < 65536 {
            frame.append(contentsOf: [126, UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)])
        } else {
            frame.append(127)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((payload.count >> shift) & 0xFF))
            }
        }
        frame.append(payload)
        client.connection.send(content: frame, completion: .contentProcessed { _ in })
    }
}
