import Foundation
import Security

/// Palmpad's own certificates, for the HTTPS page. iPhones only give motion data to HTTPS pages.
///
/// The Mac makes a small certificate authority once. You install it on the iPhone (a profile
/// served by the plain page), and it vouches for this Mac's .local name. Its rules let it vouch
/// only for .local names and never for an IP address, so even if its key were taken it could not
/// stand in for a real website. Everything is made with the openssl that comes with macOS.
enum Certificates {
    struct Ready {
        let identity: sec_identity_t
        let profile: Data      // the authority, as a profile for the iPhone to install
    }

    /// Makes what is missing, renews what is old, and returns the server's identity.
    static func prepare(host: String, folder: URL) -> Ready? {
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let ca = folder.appendingPathComponent("authority.pem"), caKey = folder.appendingPathComponent("authority.key")
        let leaf = folder.appendingPathComponent("server.pem"), leafKey = folder.appendingPathComponent("server.key")
        let leafHost = folder.appendingPathComponent("server.host")

        if !files.fileExists(atPath: ca.path) || !files.fileExists(atPath: caKey.path) {
            guard makeAuthority(ca: ca, key: caKey, folder: folder) else { return nil }
            try? files.removeItem(at: leaf)   // a new authority needs a new server certificate
        }
        let sameHost = (try? String(contentsOf: leafHost, encoding: .utf8)) == host
        if !sameHost || !files.fileExists(atPath: leaf.path) || expiresSoon(leaf) {
            guard makeServer(host: host, ca: ca, caKey: caKey, cert: leaf, key: leafKey, folder: folder) else { return nil }
            try? host.write(to: leafHost, atomically: true, encoding: .utf8)
        }
        guard let identity = identity(cert: leaf, key: leafKey, ca: ca, folder: folder),
              let der = der(ca) else { return nil }
        return Ready(identity: identity, profile: profile(der))
    }

    // MARK: Making them

    private static func makeAuthority(ca: URL, key: URL, folder: URL) -> Bool {
        let config = folder.appendingPathComponent("authority.cnf")
        let text = """
        [req]
        distinguished_name = name
        x509_extensions = authority
        prompt = no
        [name]
        CN = Palmpad on \(Host.current().localizedName ?? "this Mac")
        O = Palmpad
        [authority]
        basicConstraints = critical, CA:TRUE, pathlen:0
        keyUsage = critical, keyCertSign, cRLSign
        subjectKeyIdentifier = hash
        nameConstraints = critical, permitted;DNS:local, excluded;IP:0.0.0.0/0.0.0.0, excluded;IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0
        """
        defer { try? FileManager.default.removeItem(at: config) }
        guard (try? text.write(to: config, atomically: true, encoding: .utf8)) != nil,
              openssl(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", key.path]) else { return false }
        lockDown(key)
        return openssl(["req", "-new", "-x509", "-sha256", "-days", "3650", "-key", key.path, "-config", config.path, "-out", ca.path])
    }

    private static func makeServer(host: String, ca: URL, caKey: URL, cert: URL, key: URL, folder: URL) -> Bool {
        let request = folder.appendingPathComponent("server.csr"), extras = folder.appendingPathComponent("server.ext")
        let text = """
        basicConstraints = critical, CA:FALSE
        keyUsage = critical, digitalSignature
        extendedKeyUsage = serverAuth
        subjectAltName = DNS:\(host)
        authorityKeyIdentifier = keyid
        """
        defer { [request, extras].forEach { try? FileManager.default.removeItem(at: $0) } }
        guard (try? text.write(to: extras, atomically: true, encoding: .utf8)) != nil,
              openssl(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", key.path]) else { return false }
        lockDown(key)
        // Apple refuses server certificates that last longer than this.
        return openssl(["req", "-new", "-sha256", "-key", key.path, "-subj", "/CN=\(host)", "-out", request.path])
            && openssl(["x509", "-req", "-sha256", "-days", "397", "-in", request.path, "-CA", ca.path, "-CAkey", caKey.path,
                        "-set_serial", "0x" + randomSerial(), "-extfile", extras.path, "-out", cert.path])
    }

    /// A month before it runs out, the server certificate is made again.
    private static func expiresSoon(_ cert: URL) -> Bool {
        !openssl(["x509", "-checkend", String(30 * 24 * 3600), "-noout", "-in", cert.path])
    }

    // MARK: Using them

    /// A certificate and its key, ready for the TLS listener. `ca` adds a certificate the file lacks.
    static func identity(cert: URL, key: URL, ca: URL?, folder: URL) -> sec_identity_t? {
        let bundle = folder.appendingPathComponent("server.p12")
        let password = Server.randomHex(16)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let extra = ca.map { ["-certfile", $0.path] } ?? []
        guard openssl(["pkcs12", "-export", "-inkey", key.path, "-in", cert.path] + extra
                      + ["-passout", "env:PALMPAD_PASS", "-out", bundle.path], environment: ["PALMPAD_PASS": password]),
              let data = FileManager.default.contents(atPath: bundle.path) else { return nil }
        var options: [String: Any] = [kSecImportExportPassphrase as String: password]
        // Kept in memory only, so nothing is added to your keychain.
        if #available(macOS 15.0, *) { options[kSecImportToMemoryOnly as String] = true }
        var items: CFArray?
        guard SecPKCS12Import(data as CFData, options as CFDictionary, &items) == errSecSuccess,
              let first = (items as? [[String: Any]])?.first,
              let identity = first[kSecImportItemIdentity as String] else { return nil }
        let leaf = identity as! SecIdentity
        // Network.framework sends the leaf from the identity. Include the public chain's
        // intermediates so the phone can verify it without fetching them separately.
        if ca == nil, let chain = first[kSecImportItemCertChain as String] as? [SecCertificate], chain.count > 1 {
            return sec_identity_create_with_certificates(leaf, Array(chain.dropFirst()) as CFArray)
        }
        return sec_identity_create(leaf)
    }

    private static func der(_ pem: URL) -> Data? {
        guard let text = try? String(contentsOf: pem, encoding: .utf8) else { return nil }
        let body = text.components(separatedBy: "\n").filter { !$0.hasPrefix("-----") }.joined()
        return Data(base64Encoded: body)
    }

    /// An unsigned configuration profile holding the authority. The iPhone calls it "Not Verified",
    /// because no one but this Mac vouches for it.
    private static func profile(_ der: Data) -> Data {
        let id = "local.phoneremote.authority." + der.prefix(64).base64EncodedString().filter(\.isLetter).prefix(12)
        let root: [String: Any] = [
            "PayloadType": "com.apple.security.root", "PayloadVersion": 1,
            "PayloadIdentifier": id + ".certificate", "PayloadUUID": uuid(der, 1),
            "PayloadDisplayName": "Palmpad on this Mac", "PayloadCertificateFileName": "Palmpad.cer",
            "PayloadContent": der,
        ]
        let profile: [String: Any] = [
            "PayloadType": "Configuration", "PayloadVersion": 1,
            "PayloadIdentifier": id, "PayloadUUID": uuid(der, 2),
            "PayloadDisplayName": "Palmpad on \(Host.current().localizedName ?? "your Mac")",
            "PayloadDescription": "Lets this iPhone open Palmpad's secure page, which the air mouse needs. It only covers names ending in .local on your own network.",
            "PayloadOrganization": "Palmpad",
            "PayloadContent": [root],
        ]
        return (try? PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)) ?? Data()
    }

    /// The same certificate always gives the same IDs, so installing it again replaces the old profile.
    private static func uuid(_ der: Data, _ salt: UInt8) -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for (index, byte) in der.enumerated() { bytes[index % 16] = bytes[index % 16] &* 31 &+ byte &+ salt }
        bytes[6] = bytes[6] & 0x0F | 0x40; bytes[8] = bytes[8] & 0x3F | 0x80
        return NSUUID(uuidBytes: bytes).uuidString
    }

    // MARK: Helpers

    private static func randomSerial() -> String { Server.randomHex(15) }

    static func lockDown(_ file: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func openssl(_ arguments: [String], environment: [String: String] = [:]) -> Bool {
        run(arguments, environment: environment) != nil
    }

    /// What openssl printed, or nil if it failed.
    static func run(_ arguments: [String], environment: [String: String] = [:]) -> String? {
        let output = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let printed = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: printed, as: UTF8.self) : nil
    }
}
