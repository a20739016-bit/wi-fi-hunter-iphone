#if canImport(CryptoKit)
import Foundation
import CryptoKit

extension RememberPeer {
    // Sent in private CARD only. Distinct from the user's name or real-world identity.
    static func make(storage: ChatArchive, mine: Int64, theirs: Int64, name: String = "") throws -> RememberPeer {
        let path = storage.directory.appendingPathComponent("profile.key")
        let key: P256.Signing.PrivateKey
        if FileManager.default.fileExists(atPath: path.path) {
            key = try P256.Signing.PrivateKey(rawRepresentation: Data(contentsOf: path))
        } else {
            key = P256.Signing.PrivateKey()
            try storage.write(key.rawRepresentation, to: path)
        }
        func message(_ sender: Int64, _ receiver: Int64) -> Data {
            Data("Hunter/contact/v1/\(sender)/\(receiver)".utf8)
        }
        let agreement = storage.directory.appendingPathComponent("book-agreement.v1")
        let local: P256.KeyAgreement.PrivateKey
        if FileManager.default.fileExists(atPath: agreement.path) {
            local = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(contentsOf: agreement))
        } else {
            local = P256.KeyAgreement.PrivateKey()
            try storage.write(local.rawRepresentation, to: agreement)
        }
        func fingerprint(_ der: Data) -> String {
            SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        }
        func proof(_ sender: Int64, _ receiver: Int64, _ publicKey: String, _ alias: String) -> Data {
            Data("Hunter/book/offer/v1/\(sender)/\(receiver)/\(publicKey)/\(Data(alias.utf8).base64EncodedString())".utf8)
        }
        let alias = try bookName(name)
        let selfId = fingerprint(key.publicKey.derRepresentation)
        let encoded = local.publicKey.derRepresentation.base64EncodedString()
        let signed = try key.signature(for: proof(mine,theirs,encoded,alias))
        let signature = try key.signature(for: message(mine, theirs))
        let offer = PeerOffer(key: key.publicKey.derRepresentation.base64EncodedString(),
                              signature: signature.derRepresentation.base64EncodedString(), bookName: alias,
                              bookKey: encoded, bookProof: signed.derRepresentation.base64EncodedString())
        var result = RememberPeer(storage: storage, offer: offer, identify: { peer in
            guard let der = Data(base64Encoded: peer.key), der.count == 91,
                  let publicKey = try? P256.Signing.PublicKey(derRepresentation: der),
                  publicKey.derRepresentation == der,
                  let raw = Data(base64Encoded: peer.signature),
                  let proof = try? P256.Signing.ECDSASignature(derRepresentation: raw),
                  publicKey.isValidSignature(proof, for: message(theirs, mine)) else { return nil }
            return fingerprint(der)
        })
        result.bookLink = { peer, peerId in
            guard peerId != selfId, let remoteName = peer.bookName, try bookName(remoteName) == remoteName,
                  let publicKey = peer.bookKey, publicKey.utf8.count == 124,
                  let raw = Data(base64Encoded: publicKey), raw.count == 91, raw != local.publicKey.derRepresentation,
                  let stamp = peer.bookProof, let bytes = Data(base64Encoded: stamp),
                  let der = Data(base64Encoded: peer.key), fingerprint(der) == peerId,
                  let identity = try? P256.Signing.PublicKey(derRepresentation: der),
                  let signature = try? P256.Signing.ECDSASignature(derRepresentation: bytes),
                  identity.isValidSignature(signature, for: proof(theirs,mine,publicKey,remoteName))
            else { throw BookFailure.invalid }
            let remote = try P256.KeyAgreement.PublicKey(derRepresentation: raw)
            let shared = try local.sharedSecretFromKeyAgreement(with: remote)
            let info = min(selfId,peerId) + "/" + max(selfId,peerId)
            let secret = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("Hunter/book/key/v1".utf8),
                                                        sharedInfo: Data(info.utf8), outputByteCount: 32)
            return BookLink(selfId: selfId, name: remoteName, secret: secret.withUnsafeBytes { Data($0).base64EncodedString() })
        }
        return result
    }
}
#endif
