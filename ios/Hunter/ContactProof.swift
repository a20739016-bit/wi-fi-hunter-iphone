#if canImport(CryptoKit)
import Foundation
import CryptoKit

extension RememberPeer {
    // Sent in private CARD only. Distinct from the user's name or real-world identity.
    static func make(storage: ChatArchive, mine: Int64, theirs: Int64) throws -> RememberPeer {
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
        let signature = try key.signature(for: message(mine, theirs))
        let offer = PeerOffer(key: key.publicKey.derRepresentation.base64EncodedString(),
                              signature: signature.derRepresentation.base64EncodedString())
        return RememberPeer(storage: storage, offer: offer) { peer in
            guard let der = Data(base64Encoded: peer.key), der.count == 91,
                  let publicKey = try? P256.Signing.PublicKey(derRepresentation: der),
                  publicKey.derRepresentation == der,
                  let raw = Data(base64Encoded: peer.signature),
                  let proof = try? P256.Signing.ECDSASignature(derRepresentation: raw),
                  publicKey.isValidSignature(proof, for: message(theirs, mine)) else { return nil }
            return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        }
    }
}
#endif
