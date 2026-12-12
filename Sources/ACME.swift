import CryptoKit
import Foundation

/// Just enough of ACME (RFC 8555) to get a certificate from Let's Encrypt with a DNS check, and to
/// ask it when to renew (ACME Renewal Info, RFC 9773). Use one at a time, from one task.
final class ACME {
    struct Failure: Error, CustomStringConvertible {
        let type: String
        let detail: String
        var retryAfter: TimeInterval? = nil

        var isRateLimit: Bool { type.hasSuffix(":rateLimited") }
        var description: String { "\(detail) [\(type.split(separator: ":").last ?? "")]" }
    }

    struct Order {
        let url: URL
        let authorizations: [URL]
        let finalize: URL
        let status: String
        let certificate: URL?
    }

    struct Challenge {
        let type: String
        let url: URL
        let token: String
    }

    private let directoryURL: URL
    private let key: P256.Signing.PrivateKey
    private(set) var account: String?
    private var directory: [String: Any] = [:]
    private var nonce: String?
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["User-Agent": "Palmpad"]
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()

    init(directory: URL, key: P256.Signing.PrivateKey, account: String?) {
        self.directoryURL = directory
        self.key = key
        self.account = account
    }

    /// Reads the directory and makes the account if there isn't one yet. Making it agrees to
    /// Let's Encrypt's subscriber agreement, the same as every ACME client does.
    func start() async throws {
        try await loadDirectory()
        if account == nil { try await makeAccount() }
    }

    func newOrder(host: String, replaces: String?) async throws -> Order {
        var payload: [String: Any] = ["identifiers": [["type": "dns", "value": host]]]
        if let replaces { payload["replaces"] = replaces }
        do {
            return try await placeOrder(payload)
        } catch let failure as Failure where failure.type.hasSuffix(":accountDoesNotExist") {
            // Accounts can vanish (the test server is wiped now and then): make a new one.
            account = nil
            try await makeAccount()
            return try await placeOrder(payload)
        }
    }

    func authorization(_ url: URL) async throws -> (status: String, challenges: [Challenge]) {
        let json = try object(try await post(url, nil).0)
        let challenges = (json["challenges"] as? [[String: Any]] ?? []).compactMap { item -> Challenge? in
            guard let type = item["type"] as? String, let link = (item["url"] as? String).flatMap(URL.init(string:)),
                  let token = item["token"] as? String else { return nil }
            return Challenge(type: type, url: link, token: token)
        }
        return (json["status"] as? String ?? "", challenges)
    }

    /// What goes in the _acme-challenge TXT record for this token.
    func dnsValue(token: String) -> String {
        base64url(Data(SHA256.hash(data: Data((token + "." + thumbprint).utf8))))
    }

    /// Tells Let's Encrypt the record is up.
    func respond(_ challenge: URL) async throws {
        _ = try await post(challenge, [String: Any]())
    }

    func waitUntilValid(authorization url: URL) async throws {
        for _ in 0..<60 {
            let (data, response) = try await post(url, nil)
            let json = try object(data)
            switch json["status"] as? String {
            case "valid":
                return
            case "pending", "processing":
                try await pause(response)
            default:
                let errors = (json["challenges"] as? [[String: Any]] ?? []).compactMap { $0["error"] as? [String: Any] }
                throw Failure(type: errors.first?["type"] as? String ?? "invalid",
                              detail: errors.first?["detail"] as? String ?? "The check failed (\(json["status"] ?? "no status"))")
            }
        }
        throw Failure(type: "timeout", detail: "Let's Encrypt took too long to check the record")
    }

    /// Sends the certificate request and returns the certificate chain, as PEM.
    func finish(_ order: Order, csr: Data) async throws -> String {
        var (data, response) = try await post(order.finalize, ["csr": base64url(csr)])
        for _ in 0..<60 {
            let current = try self.order(order.url, data)
            if current.status == "valid", let link = current.certificate {
                let (pem, _) = try await post(link, nil, accept: "application/pem-certificate-chain")
                return String(decoding: pem, as: UTF8.self)
            }
            if current.status == "invalid" { throw Failure(type: "invalid", detail: "Let's Encrypt refused the order") }
            try await pause(response)
            (data, response) = try await post(order.url, nil)
        }
        throw Failure(type: "timeout", detail: "Let's Encrypt took too long to issue the certificate")
    }

    /// The window Let's Encrypt suggests for renewing a certificate, or nil when it doesn't say.
    func renewalWindow(certID: String) async throws -> (start: Date, end: Date)? {
        if directory.isEmpty { try await loadDirectory() }
        guard let base = directory["renewalInfo"] as? String,
              let url = URL(string: base.hasSuffix("/") ? base + certID : base + "/" + certID) else { return nil }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let window = (try? object(data))?["suggestedWindow"] as? [String: Any],
              let start = (window["start"] as? String).flatMap(Self.date), let end = (window["end"] as? String).flatMap(Self.date),
              start <= end else { return nil }
        return (start, end)
    }

    // MARK: The protocol

    private func loadDirectory() async throws {
        let (data, response) = try await session.data(from: directoryURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure(type: "directory", detail: "Could not read Let's Encrypt's directory")
        }
        directory = try object(data)
    }

    private func makeAccount() async throws {
        let (_, response) = try await post(try endpoint("newAccount"), ["termsOfServiceAgreed": true], withKey: true)
        guard let location = response.value(forHTTPHeaderField: "Location") else {
            throw Failure(type: "account", detail: "Let's Encrypt did not return an account")
        }
        account = location
    }

    private func placeOrder(_ payload: [String: Any]) async throws -> Order {
        let (data, response) = try await post(try endpoint("newOrder"), payload)
        guard let url = response.value(forHTTPHeaderField: "Location").flatMap(URL.init(string:)) else {
            throw Failure(type: "order", detail: "Let's Encrypt did not return an order")
        }
        return try order(url, data)
    }

    private func order(_ url: URL, _ data: Data) throws -> Order {
        let json = try object(data)
        guard let finalize = (json["finalize"] as? String).flatMap(URL.init(string:)) else {
            throw Failure(type: "order", detail: "The order has no finalize link")
        }
        return Order(url: url,
                     authorizations: (json["authorizations"] as? [String] ?? []).compactMap(URL.init(string:)),
                     finalize: finalize,
                     status: json["status"] as? String ?? "",
                     certificate: (json["certificate"] as? String).flatMap(URL.init(string:)))
    }

    /// A signed request (JWS, ES256). A nil payload is a "POST-as-GET".
    private func post(_ url: URL, _ payload: Any?, withKey: Bool = false, accept: String? = nil, attempt: Int = 0) async throws -> (Data, HTTPURLResponse) {
        var header: [String: Any] = ["alg": "ES256", "nonce": try await takeNonce(), "url": url.absoluteString]
        if withKey || account == nil { header["jwk"] = jwk } else { header["kid"] = account }
        let protected = base64url(try JSONSerialization.data(withJSONObject: header, options: [.sortedKeys, .withoutEscapingSlashes]))
        let body = try payload.map { base64url(try JSONSerialization.data(withJSONObject: $0)) } ?? ""
        let signature = try key.signature(for: Data((protected + "." + body).utf8))

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/jose+json", forHTTPHeaderField: "Content-Type")
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "protected": protected, "payload": body, "signature": base64url(signature.rawRepresentation),
        ])
        let (data, reply) = try await session.data(for: request)
        guard let response = reply as? HTTPURLResponse else { throw Failure(type: "network", detail: "No reply") }
        if let fresh = response.value(forHTTPHeaderField: "Replay-Nonce") { nonce = fresh }
        if (200..<300).contains(response.statusCode) { return (data, response) }

        let problem = (try? object(data)) ?? [:]
        let failure = Failure(type: problem["type"] as? String ?? "http\(response.statusCode)",
                              detail: problem["detail"] as? String ?? "HTTP \(response.statusCode)",
                              retryAfter: Self.retryAfter(response))
        // A used-up nonce is normal now and then: try again with the fresh one.
        if failure.type.hasSuffix(":badNonce"), attempt < 3 {
            return try await post(url, payload, withKey: withKey, accept: accept, attempt: attempt + 1)
        }
        throw failure
    }

    private func takeNonce() async throws -> String {
        if let saved = nonce { nonce = nil; return saved }
        var request = URLRequest(url: try endpoint("newNonce"))
        request.httpMethod = "HEAD"
        let (_, response) = try await session.data(for: request)
        guard let fresh = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Replay-Nonce") else {
            throw Failure(type: "nonce", detail: "Let's Encrypt gave no nonce")
        }
        return fresh
    }

    private func endpoint(_ name: String) throws -> URL {
        guard let url = (directory[name] as? String).flatMap(URL.init(string:)) else {
            throw Failure(type: "directory", detail: "The directory has no \(name)")
        }
        return url
    }

    private func pause(_ response: HTTPURLResponse) async throws {
        let seconds = min(max(Self.retryAfter(response) ?? 2, 1), 10)
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    // MARK: The key

    private var coordinates: (x: String, y: String) {
        let point = key.publicKey.x963Representation   // 0x04, then x and y
        return (base64url(point[1..<33]), base64url(point[33..<65]))
    }

    private var jwk: [String: String] {
        ["crv": "P-256", "kty": "EC", "x": coordinates.x, "y": coordinates.y]
    }

    /// RFC 7638: the hash of the key's required members, in this exact order and spacing.
    private var thumbprint: String {
        let canonical = "{\"crv\":\"P-256\",\"kty\":\"EC\",\"x\":\"\(coordinates.x)\",\"y\":\"\(coordinates.y)\"}"
        return base64url(Data(SHA256.hash(data: Data(canonical.utf8))))
    }

    // MARK: Helpers

    private func object(_ data: Data) throws -> [String: Any] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure(type: "json", detail: "Let's Encrypt sent something unexpected")
        }
        return json
    }

    static func retryAfter(_ response: HTTPURLResponse) -> TimeInterval? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
        if let seconds = TimeInterval(value) { return seconds }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return format.date(from: value).map { max($0.timeIntervalSinceNow, 0) }
    }

    static func date(_ text: String) -> Date? {
        let format = ISO8601DateFormatter()
        if let date = format.date(from: text) { return date }
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format.date(from: text)
    }
}

func base64url(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}
