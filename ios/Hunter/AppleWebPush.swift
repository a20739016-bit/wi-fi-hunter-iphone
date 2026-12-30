#if canImport(CryptoKit)
import CryptoKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Optional Web Push for an explicitly paired iPhone Home Screen app.
/// Only the outer RFC 8291 record terminates at the browser. The contents
/// remain a sealed BookRelay packet. A 2xx response is not a chat receipt.
enum AppleWebPush {
    private static let origin = "https://web.push.apple.com"
    private static let subject = "https://github.com/a20739016-bit/wi-fi-hunter-iphone"
    enum Failure: Error { case invalid, expired, throttled, unavailable }

    private struct Subscription {
        let endpoint: URL
        let browser: P256.KeyAgreement.PublicKey
        let auth: Data
    }

    private static func encode(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func decode(_ text: String, size: Int) throws -> Data {
        guard text.utf8.count == (size * 8 + 5) / 6 else { throw Failure.invalid }
        let padded = text.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/") + String(repeating: "=", count: (3 - size % 3) % 3)
        guard let data = Data(base64Encoded: padded), data.count == size, encode(data) == text
        else { throw Failure.invalid }
        return data
    }

    /// The caller stores this signing key locally, never in the subscription.
    static func makeKey() throws -> String {
        P256.Signing.PrivateKey().rawRepresentation.base64EncodedString()
    }

    private static func signingKey(_ secret: String) throws -> P256.Signing.PrivateKey {
        guard secret.utf8.count == 44, let bytes = Data(base64Encoded: secret),
              bytes.count == 32, bytes.base64EncodedString() == secret else { throw Failure.invalid }
        return try P256.Signing.PrivateKey(rawRepresentation: bytes)
    }

    static func publicKey(_ secret: String) throws -> String {
        encode(try signingKey(secret).publicKey.x963Representation)
    }

    private static func parse(_ value: String, expected: String) throws -> Subscription {
        guard value.utf8.count <= 4096,
              let fields = try? JSONDecoder().decode([String:String].self, from: Data(value.utf8)),
              fields.count == 4, fields["key"] == expected,
              let address = fields["endpoint"], address.utf8.count <= 2048,
              address.hasPrefix(origin + "/"),
              let endpoint = URL(string: address), endpoint.absoluteString == address,
              endpoint.host == "web.push.apple.com", endpoint.scheme == "https",
              endpoint.user == nil, endpoint.password == nil, endpoint.port == nil,
              endpoint.fragment == nil, endpoint.query == nil,
              let client = fields["p256dh"], let auth = fields["auth"], client != expected
        else { throw Failure.invalid }
        let path = address.dropFirst(origin.count + 1)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~+=/")
        guard !path.isEmpty, path.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              path.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw Failure.invalid }
        let signing = try decode(expected, size: 65)
        let agreement = try decode(client, size: 65)
        guard signing.first == 4, agreement.first == 4 else { throw Failure.invalid }
        _ = try P256.Signing.PublicKey(x963Representation: signing)
        return try Subscription(endpoint: endpoint,
                                browser: P256.KeyAgreement.PublicKey(x963Representation: agreement),
                                auth: decode(auth, size: 16))
    }

    static func valid(_ subscription: String, publicKey: String) -> Bool {
        (try? parse(subscription, expected: publicKey)) != nil
    }

    // RFC 8291 §§3–4, RFC 8188 §2. One fresh P-256 agreement key for each send,
    // independent of the VAPID signing key. Never reuse the salt or the key.
    private static func body(_ destination: Subscription, _ envelope: String) throws -> Data {
        guard envelope.utf8.count <= 3800, envelope.hasPrefix("wh1.") else { throw Failure.invalid }
        let encoded = String(envelope.dropFirst(4))
        guard let packet = Data(base64Encoded: encoded), packet.count > 28,
              packet.base64EncodedString() == encoded else { throw Failure.invalid }
        let sender = P256.KeyAgreement.PrivateKey()
        let server = sender.publicKey.x963Representation
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let shared = try sender.sharedSecretFromKeyAgreement(with: destination.browser)
        let info = Data("WebPush: info\0".utf8) + destination.browser.x963Representation + server
        let ikm = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: destination.auth,
                                               sharedInfo: info, outputByteCount: 32)
        let cek = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt,
                                         info: Data("Content-Encoding: aes128gcm\0".utf8), outputByteCount: 16)
        let iv = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt,
                                        info: Data("Content-Encoding: nonce\0".utf8), outputByteCount: 12)
        let nonce = try AES.GCM.Nonce(data: iv.withUnsafeBytes { Data($0) })
        let box = try AES.GCM.seal(Data(envelope.utf8) + Data([2]), using: cek, nonce: nonce)
        var record = salt
        record.append(contentsOf: [0,0,16,0,65]) // 4096 in network byte order, 65-byte key id
        record.append(server)
        record.append(box.ciphertext)
        record.append(box.tag)
        return record
    }

    /// Offline constructor. Tests can pass a disposable local browser public key,
    /// inspect the request, decrypt httpBody and check the ES256 signature without I/O.
    static func request(_ subscription: String, key: String, envelope: String) throws -> URLRequest {
        let signer = try signingKey(key)
        let identity = encode(signer.publicKey.x963Representation)
        let destination = try parse(subscription, expected: identity)
        let payload = try body(destination, envelope)
        let header = encode(Data(#"{"typ":"JWT","alg":"ES256"}"#.utf8))
        let claims: [String:Any] = ["aud":origin, "sub":subject,
                                    "exp":Int64(Date().timeIntervalSince1970) + 3600]
        let unsigned = header + "." + encode(try JSONSerialization.data(withJSONObject: claims))
        let signature = try signer.signature(for: Data(unsigned.utf8)).rawRepresentation
        let token = unsigned + "." + encode(signature)

        var req = URLRequest(url: destination.endpoint, cachePolicy: .reloadIgnoringLocalCacheData,
                             timeoutInterval: 12)
        req.httpMethod = "POST"
        req.httpBody = payload
        req.setValue("vapid t=\(token), k=\(identity)", forHTTPHeaderField: "Authorization")
        req.setValue("aes128gcm", forHTTPHeaderField: "Content-Encoding")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue("86400", forHTTPHeaderField: "TTL")
        req.setValue("high", forHTTPHeaderField: "Urgency")
        req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        return req
    }

    @available(macOS 12.0, *)
    static func send(_ subscription: String, key: String, envelope: String) async throws {
        try Task.checkCancellation()
        guard let req = try? request(subscription, key: key, envelope: envelope) else { throw Failure.invalid }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.waitsForConnectivity = false
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: BookRelay.NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            try Task.checkCancellation()
            let (_, response) = try await session.bytes(for: req)
            switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200...299: return
            case 404,410: throw Failure.expired
            case 429: throw Failure.throttled
            default: throw Failure.unavailable
            }
        } catch let failure as Failure { throw failure }
        catch {
            // URLSession error details can carry the private endpoint URL.
            try Task.checkCancellation()
            throw Failure.unavailable
        }
    }
}
#endif
