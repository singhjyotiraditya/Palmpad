import CryptoKit
import Foundation
import Network
import Security
import SystemConfiguration

/// A public name for this Mac, like k7x2m9qa4d.palmpad.examleet.com, with a certificate from
/// Let's Encrypt. iPhones trust it with no setup, so the air mouse works right after scanning.
///
/// The name points at the Mac's address on your own network, so only phones on that network can
/// reach it. Palmpad's name service (broker/ in the repository) holds the DNS login and lets each
/// Mac change only its own name. The certificate's key is made here and never leaves the Mac.
/// If any of this fails, Palmpad keeps using its own certificate (Certificates.swift).
final class PublicName: @unchecked Sendable {   // one update() at a time; PublicPage sees to that
    static let service = "https://palmpad-names.adsi123qwe.workers.dev"
    static let letsEncrypt = "https://acme-v02.api.letsencrypt.org/directory"
    static let nameServers: [(String, UInt16)] = [("ns1.desec.io", 53), ("ns2.desec.org", 53)]
    private static let dnsSettle: TimeInterval = 120

    struct Settings {
        var service: URL
        var directory: URL                 // Let's Encrypt, or its test server
        var nameServers: [(String, UInt16)] // asked directly, to see when a record is live
        var folder: URL
        var address: String? = nil         // a fixed address, for tests
        var settle: TimeInterval = PublicName.dnsSettle
        var recheck: TimeInterval = 86400  // how often to ask Let's Encrypt when to renew
    }

    struct Ready {
        let identity: sec_identity_t
        let host: String
        let serial: String
    }

    /// The settings for this run, or nil when the public name is off.
    static func settings(dryRun: Bool, environment: [String: String]) -> Settings? {
        if dryRun {
            // Tests say where everything is, and never touch the real files.
            guard let service = environment["PHONEREMOTE_NAMES"].flatMap(URL.init(string:)),
                  let directory = environment["PHONEREMOTE_ACME"].flatMap(URL.init(string:)),
                  let folder = environment["PHONEREMOTE_NAMEDIR"] else { return nil }
            let servers = (environment["PHONEREMOTE_DNS"] ?? "").split(separator: ",").compactMap { entry -> (String, UInt16)? in
                let parts = entry.split(separator: ":")
                guard parts.count == 2, let port = UInt16(parts[1]) else { return nil }
                return (String(parts[0]), port)
            }
            return Settings(service: service, directory: directory, nameServers: servers,
                            folder: URL(fileURLWithPath: folder), address: environment["PHONEREMOTE_ADDRESS"],
                            settle: environment["PHONEREMOTE_DNS_SETTLE"] == "1" ? Self.dnsSettle : 0,
                            recheck: TimeInterval(environment["PHONEREMOTE_RECHECK"] ?? "") ?? 86400)
        }
        // `defaults write local.phoneremote nameService/acmeDirectory <url>` points at test servers.
        let defaults = UserDefaults.standard
        guard let service = URL(string: defaults.string(forKey: "nameService") ?? Self.service), service.scheme == "https",
              let directory = URL(string: defaults.string(forKey: "acmeDirectory") ?? Self.letsEncrypt) else { return nil }
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Palmpad/Name", isDirectory: true)
        return Settings(service: service, directory: directory, nameServers: Self.nameServers, folder: folder)
    }

    private struct State: Codable {
        var service: String?      // the service that gave the name; another one means a new name
        var name: String?
        var host: String?
        var address: String?      // the address the name points at
        var directory: String?    // where the account lives
        var account: String?
        var renewAfter: Date?
        var checked: Date?        // when Let's Encrypt was last asked about renewing
        var retryAfter: Date?     // no new certificate before this
        var failures = 0
        var problem: String?      // the last thing that went wrong, for anyone looking
    }

    private let settings: Settings
    private var state: State
    private var certFile: URL { settings.folder.appendingPathComponent("certificate.pem") }
    private var keyFile: URL { settings.folder.appendingPathComponent("certificate.key") }
    private var stateFile: URL { settings.folder.appendingPathComponent("state.json") }

    init(_ settings: Settings) {
        self.settings = settings
        try? FileManager.default.createDirectory(at: settings.folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let file = settings.folder.appendingPathComponent("state.json")
        state = (try? Data(contentsOf: file)).flatMap { try? Self.decoder.decode(State.self, from: $0) } ?? State()
    }

    /// Whether `update()` has anything to do. Cheap, so it can be asked often.
    func needsUpdate() -> Bool {
        let now = Date()
        if (settings.address ?? Self.lanAddress()) != state.address { return true }
        if (state.checked ?? .distantPast) < now.addingTimeInterval(-settings.recheck) { return true }
        let mayIssue = state.retryAfter.map { $0 <= now } ?? true
        if let renew = state.renewAfter, renew <= now { return mayIssue }
        return !FileManager.default.fileExists(atPath: certFile.path) && mayIssue
    }

    /// Brings the name and certificate up to date. Returns what to serve, or nil to keep using the
    /// Mac's own certificate. Slow (network, openssl), so never call it on the main queue.
    func update() async -> Ready? {
        do {
            let ready = try await work()
            state.problem = nil
            save()
            return ready
        } catch {
            let text = (error as? Problem)?.description ?? (error as? ACME.Failure)?.description
                ?? (error as? NameService.Failure)?.description ?? error.localizedDescription
            state.problem = "\(Self.stamp()) \(text)"
            save()
            print("public name: \(text)")
            fflush(stdout)
            // A certificate that is due for renewal still works until it runs out.
            return try? current(evenIfDue: true)
        }
    }

    private func work() async throws -> Ready {
        let names = NameService(base: settings.service, key: try loadKey("name.key"))
        if state.name == nil || state.service != settings.service.absoluteString {
            let named = try await names.register()
            state = State(service: settings.service.absoluteString, name: named.name, host: named.host)
            save()
        }
        guard let name = state.name, let host = state.host else { throw Problem("No name") }

        guard let address = settings.address ?? Self.lanAddress() else {
            throw Problem("This Mac has no address on a private network")
        }
        if address != state.address {
            do {
                try await names.call("/v1/address", ["name": name, "ip": address])
            } catch let failure as NameService.Failure where failure.status == 401 {
                state.name = nil   // the service no longer knows this name: get a new one next time
                throw failure
            }
            state.address = address
            save()
        }

        if (state.checked ?? .distantPast) < Date().addingTimeInterval(-settings.recheck) {
            if let info = try? Certificate(certFile), let id = info.renewalID,
               let window = try? await ACME(directory: settings.directory, key: try loadKey("account.key"), account: nil)
                   .renewalWindow(certID: id) {
                state.renewAfter = Self.pick(window)
            }
            state.checked = Date()
            save()
        }

        if let ready = try? current(evenIfDue: false) { return ready }
        if let wait = state.retryAfter, wait > Date() { throw Problem("Waiting until \(Self.stamp(wait)) to try again") }
        do {
            try await issue(name: name, host: host, names: names)
            state.failures = 0
            state.retryAfter = nil
        } catch {
            // Back off: 5 minutes, then 10, 20 and so on, up to 6 hours. Let's Encrypt may say longer.
            state.failures += 1
            var wait = min(300 * pow(2, Double(state.failures - 1)), 6 * 3600)
            if let failure = error as? ACME.Failure, failure.isRateLimit { wait = max(wait, failure.retryAfter ?? 6 * 3600) }
            state.retryAfter = Date().addingTimeInterval(wait)
            throw error
        }
        return try current(evenIfDue: true)
    }

    /// Gets a new certificate from Let's Encrypt.
    private func issue(name: String, host: String, names: NameService) async throws {
        let acme = ACME(directory: settings.directory, key: try loadKey("account.key"),
                        account: state.directory == settings.directory.absoluteString ? state.account : nil)
        try await acme.start()
        state.directory = settings.directory.absoluteString
        state.account = acme.account
        save()

        // Naming the certificate this one replaces means a renewal, which no rate limit counts.
        let replaces = (try? Certificate(certFile)).flatMap { $0.names.contains(host) ? $0.renewalID : nil }
        let order: ACME.Order
        do {
            order = try await acme.newOrder(host: host, replaces: replaces)
        } catch let failure as ACME.Failure where replaces != nil && !failure.isRateLimit {
            order = try await acme.newOrder(host: host, replaces: nil)   // it may be replaced already
        }
        for link in order.authorizations {
            try await prove(link, acme: acme, name: name, host: host, names: names)
        }

        let newKey = settings.folder.appendingPathComponent("certificate.key.new")
        let newCert = settings.folder.appendingPathComponent("certificate.pem.new")
        defer { [newKey, newCert].forEach { try? FileManager.default.removeItem(at: $0) } }
        let chain = try await acme.finish(order, csr: try makeRequest(host: host, key: newKey))
        try chain.write(to: newCert, atomically: true, encoding: .utf8)
        let info = try Certificate(newCert)
        guard info.names.contains(host) else { throw Problem("The certificate is for another name") }
        _ = try FileManager.default.replaceItemAt(keyFile, withItemAt: newKey)
        _ = try FileManager.default.replaceItemAt(certFile, withItemAt: newCert)
        Certificates.lockDown(keyFile)

        var window: (start: Date, end: Date)?
        if let id = info.renewalID { window = try? await acme.renewalWindow(certID: id) }
        // Never sooner than 10 minutes from now, so an odd answer can't make it renew over and over.
        state.renewAfter = max(window.map(Self.pick) ?? info.notAfter.addingTimeInterval(-info.lifetime / 3), Date().addingTimeInterval(600))
        state.checked = Date()
        save()
    }

    /// Shows Let's Encrypt this Mac controls the name, with a TXT record.
    private func prove(_ link: URL, acme: ACME, name: String, host: String, names: NameService) async throws {
        let authorization = try await acme.authorization(link)
        if authorization.status == "valid" { return }
        guard let challenge = authorization.challenges.first(where: { $0.type == "dns-01" }) else {
            throw Problem("Let's Encrypt offered no DNS check")
        }
        let value = acme.dnsValue(token: challenge.token)
        try await names.call("/v1/challenge", ["name": name, "value": value])
        do {
            try await waitForRecord("_acme-challenge." + host, value)
            try await acme.respond(challenge.url)
            try await acme.waitUntilValid(authorization: link)
        } catch {
            _ = try? await names.call("/v1/challenge/clear", ["name": name])
            throw error
        }
        _ = try? await names.call("/v1/challenge/clear", ["name": name])
    }

    /// Waits for both nameservers, then gives their replicas time to catch up before asking
    /// Let's Encrypt to check the record from its own locations.
    private func waitForRecord(_ name: String, _ value: String) async throws {
        var live = Set<Int>()
        let deadline = Date().addingTimeInterval(300)
        while Date() < deadline {
            for (index, server) in settings.nameServers.enumerated() where !live.contains(index) {
                if await DNS.text(name, server: server.0, port: server.1).contains(value) { live.insert(index) }
            }
            if live.count == settings.nameServers.count {
                try await Task.sleep(nanoseconds: UInt64(settings.settle * 1_000_000_000))
                return
            }
            try await Task.sleep(nanoseconds: 3_000_000_000)
        }
        throw Problem("The DNS record did not appear in time")
    }

    /// The certificate to serve, if there is a good one.
    private func current(evenIfDue: Bool) throws -> Ready {
        guard let host = state.host else { throw Problem("No name") }
        let info = try Certificate(certFile)
        guard info.names.contains(host), info.notAfter > Date().addingTimeInterval(3600) else { throw Problem("No good certificate") }
        if !evenIfDue, let renew = state.renewAfter, renew <= Date() { throw Problem("Due for renewal") }
        guard let identity = Certificates.identity(cert: certFile, key: keyFile, ca: nil, folder: settings.folder) else {
            throw Problem("The certificate could not be loaded")
        }
        return Ready(identity: identity, host: host, serial: info.serial)
    }

    // MARK: Files

    private func makeRequest(host: String, key: URL) throws -> Data {
        let config = settings.folder.appendingPathComponent("request.cnf")
        let output = settings.folder.appendingPathComponent("request.der")
        defer { [config, output].forEach { try? FileManager.default.removeItem(at: $0) } }
        let text = """
        [req]
        distinguished_name = name
        req_extensions = extensions
        prompt = no
        [name]
        CN = \(host)
        [extensions]
        subjectAltName = DNS:\(host)
        """
        try text.write(to: config, atomically: true, encoding: .utf8)
        guard Certificates.openssl(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", key.path]) else {
            throw Problem("Could not make a key")
        }
        Certificates.lockDown(key)
        guard Certificates.openssl(["req", "-new", "-sha256", "-key", key.path, "-config", config.path,
                                    "-outform", "DER", "-out", output.path]),
              let der = FileManager.default.contents(atPath: output.path) else { throw Problem("Could not make a request") }
        return der
    }

    private func loadKey(_ file: String) throws -> P256.Signing.PrivateKey {
        let url = settings.folder.appendingPathComponent(file)
        if let data = try? Data(contentsOf: url), let key = try? P256.Signing.PrivateKey(rawRepresentation: data) { return key }
        let key = P256.Signing.PrivateKey()
        try key.rawRepresentation.write(to: url, options: .atomic)
        Certificates.lockDown(url)
        return key
    }

    private func save() {
        guard let data = try? Self.encoder.encode(state) else { return }
        try? data.write(to: stateFile, options: .atomic)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// A random moment in Let's Encrypt's suggested window, so Macs don't all renew at once.
    private static func pick(_ window: (start: Date, end: Date)) -> Date {
        window.start.addingTimeInterval(.random(in: 0...max(window.end.timeIntervalSince(window.start), 0)))
    }

    private static func stamp(_ date: Date = Date()) -> String { ISO8601DateFormatter().string(from: date) }

    // MARK: The Mac's address

    /// The Mac's IPv4 address on its local network: the main connection's, else the first Wi-Fi
    /// or Ethernet one. Only private addresses count.
    static func lanAddress() -> String? {
        let global = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        let primary = global?["PrimaryInterface"] as? String
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var found: [(interface: String, address: String)] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: text)
            if isPrivate(ip) { found.append((String(cString: entry.ifa_name), ip)) }
        }
        return found.first { $0.interface == primary }?.address ?? found.first { $0.interface.hasPrefix("en") }?.address
    }

    static func isPrivate(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.count <= 3 && $0.allSatisfy(\.isASCII) && !($0.count > 1 && $0.first == "0") }) else { return false }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 4, numbers.allSatisfy({ (0...255).contains($0) }) else { return false }
        return numbers[0] == 10 || (numbers[0] == 172 && (16...31).contains(numbers[1])) || (numbers[0] == 192 && numbers[1] == 168)
    }
}

struct Problem: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// Palmpad's name service (broker/worker.js). Every request is signed with this Mac's key.
struct NameService {
    struct Failure: Error, CustomStringConvertible {
        let status: Int
        let message: String
        var description: String { "Name service: \(message) (\(status))" }
    }

    let base: URL
    let key: P256.Signing.PrivateKey
    private static let session = URLSession(configuration: .ephemeral)

    func register() async throws -> (name: String, host: String) {
        let reply = try await call("/v1/register", ["key": base64url(key.publicKey.x963Representation)])
        guard let name = reply["name"] as? String, let host = reply["host"] as? String else {
            throw Failure(status: 0, message: "No name in the reply")
        }
        return (name, host)
    }

    @discardableResult
    func call(_ path: String, _ fields: [String: Any]) async throws -> [String: Any] {
        var fields = fields
        fields["ts"] = Int(Date().timeIntervalSince1970)
        let body = try JSONSerialization.data(withJSONObject: fields)
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(base64url(try key.signature(for: body).rawRepresentation), forHTTPHeaderField: "X-Palmpad-Signature")
        let (data, response) = try await Self.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(status) else {
            throw Failure(status: status, message: reply["error"] as? String ?? "HTTP \(status)")
        }
        return reply
    }
}

/// What openssl says about a certificate.
struct Certificate {
    let names: [String]
    let notBefore: Date
    let notAfter: Date
    let serial: String          // hex
    let renewalID: String?      // its ACME Renewal Info ID: authority key ID, then serial number

    var lifetime: TimeInterval { notAfter.timeIntervalSince(notBefore) }

    init(_ file: URL) throws {
        guard let dates = Certificates.run(["x509", "-noout", "-serial", "-startdate", "-enddate", "-in", file.path]),
              let text = Certificates.run(["x509", "-noout", "-text", "-in", file.path]) else { throw Problem("Not a certificate") }
        func field(_ name: String) -> String? {
            dates.components(separatedBy: "\n").first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) }
        }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "GMT")
        format.dateFormat = "MMM d HH:mm:ss yyyy zzz"
        func date(_ name: String) -> Date? {
            field(name).flatMap { format.date(from: $0.split(separator: " ").joined(separator: " ")) }
        }
        guard let serial = field("serial"), let notBefore = date("notBefore"), let notAfter = date("notAfter") else {
            throw Problem("Could not read the certificate")
        }
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        func after(_ heading: String) -> String? {
            lines.firstIndex { $0.hasPrefix(heading) }.flatMap { $0 + 1 < lines.count ? lines[$0 + 1] : nil }
        }
        self.serial = serial
        self.notBefore = notBefore
        self.notAfter = notAfter
        names = (after("X509v3 Subject Alternative Name") ?? "").components(separatedBy: ",").compactMap {
            let entry = $0.trimmingCharacters(in: .whitespaces)
            return entry.hasPrefix("DNS:") ? String(entry.dropFirst(4)) : nil
        }
        if let authority = after("X509v3 Authority Key Identifier").map({ $0.replacingOccurrences(of: "keyid:", with: "") }),
           let keyID = Self.bytes(authority.replacingOccurrences(of: ":", with: "")), !keyID.isEmpty,
           var number = Self.bytes(serial.count % 2 == 1 ? "0" + serial : serial), !number.isEmpty {
            if number[0] & 0x80 != 0 { number.insert(0, at: 0) }   // as DER writes a positive number
            renewalID = base64url(Data(keyID)) + "." + base64url(Data(number))
        } else {
            renewalID = nil
        }
    }

    private static func bytes(_ hex: String) -> [UInt8]? {
        guard hex.count % 2 == 0 else { return nil }
        var result: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            result.append(byte)
            index = next
        }
        return result
    }
}

/// One TXT question, sent straight to a name server over UDP, so no cache can answer for it.
enum DNS {
    static func text(_ name: String, server: String, port: UInt16) async -> [String] {
        await withCheckedContinuation { continuation in
            let id = UInt16.random(in: 0...UInt16.max)
            var query = Data([UInt8(id >> 8), UInt8(id & 0xFF), 0, 0, 0, 1, 0, 0, 0, 0, 0, 0])
            for label in name.split(separator: ".") {
                query.append(UInt8(label.utf8.count))
                query.append(contentsOf: label.utf8)
            }
            query.append(contentsOf: [0, 0, 16, 0, 1])   // end of name, type TXT, class IN

            let queue = DispatchQueue(label: "dns")
            // IPv4 only: a Mac whose IPv6 doesn't reach the internet would otherwise wait for nothing.
            let parameters = NWParameters.udp
            (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
            let connection = NWConnection(host: NWEndpoint.Host(server), port: NWEndpoint.Port(rawValue: port)!, using: parameters)
            let answer = Answer(connection, continuation)
            connection.stateUpdateHandler = { state in if case .failed = state { answer.finish([]) } }
            connection.start(queue: queue)
            connection.send(content: query, completion: .contentProcessed { _ in })
            connection.receiveMessage { data, _, _, _ in answer.finish(data.map { parse($0, id: id) } ?? []) }
            queue.asyncAfter(deadline: .now() + 3) { answer.finish([]) }
        }
    }

    /// Answers once, whichever comes first: the reply, a failure or the timeout. Used on one queue.
    private final class Answer: @unchecked Sendable {
        private let connection: NWConnection
        private var continuation: CheckedContinuation<[String], Never>?

        init(_ connection: NWConnection, _ continuation: CheckedContinuation<[String], Never>) {
            self.connection = connection
            self.continuation = continuation
        }

        func finish(_ answers: [String]) {
            guard let waiting = continuation else { return }
            continuation = nil
            connection.cancel()
            waiting.resume(returning: answers)
        }
    }

    static func parse(_ data: Data, id: UInt16) -> [String] {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, UInt16(bytes[0]) << 8 | UInt16(bytes[1]) == id, bytes[3] & 0x0F == 0 else { return [] }
        let questions = Int(bytes[4]) << 8 | Int(bytes[5]), answers = Int(bytes[6]) << 8 | Int(bytes[7])
        var index = 12
        func skipName() -> Bool {
            while index < bytes.count {
                let length = Int(bytes[index])
                if length == 0 { index += 1; return true }
                if length & 0xC0 == 0xC0 { index += 2; return true }
                index += length + 1
            }
            return false
        }
        for _ in 0..<questions {
            guard skipName() else { return [] }
            index += 4
        }
        var found: [String] = []
        for _ in 0..<answers {
            guard skipName(), index + 10 <= bytes.count else { break }
            let type = Int(bytes[index]) << 8 | Int(bytes[index + 1])
            let length = Int(bytes[index + 8]) << 8 | Int(bytes[index + 9])
            index += 10
            guard index + length <= bytes.count else { break }
            if type == 16 {
                var cursor = index, text = ""
                while cursor < index + length {
                    let size = Int(bytes[cursor])
                    cursor += 1
                    text += String(decoding: bytes[cursor..<min(cursor + size, index + length)], as: UTF8.self)
                    cursor += size
                }
                found.append(text)
            }
            index += length
        }
        return found
    }
}
