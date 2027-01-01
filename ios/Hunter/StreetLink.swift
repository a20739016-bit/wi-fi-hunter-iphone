#if canImport(CryptoKit)
import CryptoKit
import Foundation

/// One short-lived application link per GATT subscription. Only a public preview
/// and key material are exchanged in the clear. Both people must compare the
/// displayed code and approve before either side can pass a Session payload.
final class StreetLink {
    /// Ephemeral continuity credential. The advertised locator is public and
    /// is never sufficient to resume a conversation on its own.
    final class Resume {
        let service: UUID
        private var secret: SymmetricKey?

        fileprivate init(locator: SymmetricKey, secret: SymmetricKey) {
            // Same first 16 network-order bytes as UUID(locator.long, locator.long)
            // on Android. Do not normalize the UUID version or variant bits.
            service = locator.withUnsafeBytes { b in
                UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                            b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
            }
            self.secret = secret
        }

        func clear() { secret = nil }

        fileprivate func proof(peripheral: Bool, transcript: Data) throws -> Data {
            guard let secret else { throw Failure.invalid }
            let input = Data([peripheral ? 1 : 0]) + transcript
            return Data(HMAC<SHA256>.authenticationCode(for: input, using: secret))
        }

        fileprivate func accepts(_ proof: Data, peripheral: Bool, transcript: Data) -> Bool {
            guard let secret else { return false }
            let input = Data([peripheral ? 1 : 0]) + transcript
            return HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: input, using: secret)
        }
    }

    // The original owner keeps the credential across failed reconnect attempts.
    private let resume: Resume?
    private var ticket: Resume?
    private var resumeTranscript = Data()

    func takeResume() -> Resume? {
        guard phase == .connected else { return nil }
        defer { ticket = nil }
        return ticket
    }

    // Bind recognition to both fresh keys and the sender's role. Nothing
    // identifying a saved contact appears in the BLE advertisement.
    var onKnown: (String) -> Void = { _ in }
    private var known: [Data: String] = [:]
    private var recognitionSent = false
    private var recognitionReceived = false
    func recognize(_ secrets: [(String, String)]) {
        guard phase == .preview, !recognitionSent, resumeTranscript.count == 32 else { return }
        recognitionSent = true
        var tags: [Data] = []
        for (peer, encoded) in secrets.prefix(64) {
            guard let raw = Data(base64Encoded: encoded), raw.count == 32 else { continue }
            let key = SymmetricKey(data: raw)
            func tag(_ peripheral: Bool) -> Data {
                let input = Data("Hunter/contacts/v1/".utf8) + Data([peripheral ? 1 : 0]) + resumeTranscript
                return Data(HMAC<SHA256>.authenticationCode(for: input, using: key).prefix(12))
            }
            known[tag(!isPeripheral)] = peer
            tags.append(tag(isPeripheral))
        }
        while tags.count < 16 || tags.count % 16 != 0 {
            tags.append(Data((0..<12).map { _ in UInt8.random(in: 0...255) }))
        }
        tags.shuffle()
        perform { try seal(11, tags.reduce(Data(), +)) }
    }
    var onPreview: (Data) -> Void = { _ in }
    var onProposal: () -> Void = {}
    var onEstablished: () -> Void = {}
    var onData: (Data) -> Void = { _ in }
    var onClosed: (String) -> Void = { _ in }
    var onSignal: (Int) -> Void = { _ in }
    var onChoice: () -> Void = {}
    private(set) var supportsSelection: Bool
    private(set) var code = ""

    private enum Phase { case idle, commitment, hello, confirmation, verifying, preview, proposed, connected, closed }
    private enum Failure: Error { case invalid, queue }
    private var phase = Phase.idle
    private let isPeripheral: Bool
    private let write: (Data) -> Bool
    private var key: P256.KeyAgreement.PrivateKey? = P256.KeyAgreement.PrivateKey()
    private let preview: Data
    private var hello = Data()
    private var commitment = Data()
    private var remote = Data()
    private var frames = StreetFrames()
    private var inbox: [Data] = []
    private var dispatching = false
    private var tx: SymmetricKey?
    private var rx: SymmetricKey?
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    private var approved = false
    private var otherApproved = false
    private var gotProposal = false
    private var sentChoice = false
    private var receivedChoice = false
    private var now: TimeInterval {
        #if STREET_CHECK
        if let testTime { return testTime }
        #endif
        return ProcessInfo.processInfo.systemUptime
    }
    private var began = 0.0
    private var openingLimit: TimeInterval = 25
    private var lastReceive = 0.0
    private var discoveryBackground = false
    private var lastHeartbeat = 0.0
    private var lastSignal = -Double.infinity
    private var active: Bool { phase == .preview || phase == .proposed || phase == .connected }
    var pendingProposalIsLive: Bool {
        phase == .proposed && gotProposal && !approved && !code.isEmpty && now - lastReceive < 60
    }

    // Both iPhones can suspend at the same time. Only an authenticated,
    // unselected preview is eligible for a short response window on return.
    // The owner enforces the original publication and consent deadlines.
    func setDiscoveryBackground(_ value: Bool) {
        guard discoveryBackground != value else { return }
        discoveryBackground = value
        // Locking either side can delay the first ATT fragments. Keep a
        // single bounded window measured from start, never per callback.
        if value, phase == .idle || (!active && now - began < 25) {
            openingLimit = 60
        }
        if !value, phase == .preview {
            lastReceive = max(lastReceive, now - 45)
        }
    }

    init(publicData: Data, isPeripheral: Bool = true, supportsSelection: Bool = false,
         resume: Resume? = nil, write: @escaping (Data) -> Bool) {
        self.preview = publicData
        self.resume = resume
        self.isPeripheral = isPeripheral
        self.supportsSelection = !isPeripheral && supportsSelection
        self.write = write
    }

    #if STREET_CHECK
    // Compiled exclusively into the command-line interoperability check.
    var testTime: TimeInterval?
    func setTestKey(_ input: Data) throws {
        guard phase == .idle else { throw Failure.invalid }
        key = try P256.KeyAgreement.PrivateKey(rawRepresentation: input)
    }
    #endif

    func start() {
        guard phase == .idle else { return }
        guard (1...131).contains(preview.count) else { close("Некорректная карточка поиска."); return }
        perform {
            guard let key else { throw Failure.invalid }
            began = now
            lastReceive = began
            hello = Data([2]) + key.publicKey.x963Representation + preview
            phase = isPeripheral ? .commitment : .hello
            if !isPeripheral {
                let kind: UInt8 = supportsSelection ? 9 : 1
                try writePacket(Data([kind]) + Data(SHA256.hash(data: hello)))
            }
        }
    }

    private(set) var canRetry = false
    private func close(_ reason: String, transient: Bool = false) {
        guard phase != .closed else { return }
        canRetry = transient
        phase = .closed
        ticket?.clear()
        ticket = nil
        key = nil
        tx = nil
        rx = nil
        inbox.removeAll()
        frames = StreetFrames()
        code = ""
        onClosed(reason)
    }

    func dispose() {
        onClosed = { _ in }
        close("Связь закрыта.")
    }

    // Transport callbacks can synchronously queue a reply while the local side
    // is still emitting HELLO + READY, or while it is approving a connection.
    // Process a reply only after that operation and its callbacks have finished.
    private func perform(_ action: () throws -> Void) {
        guard phase != .closed else { return }
        let outermost = !dispatching
        dispatching = true
        defer { if outermost { dispatching = false } }
        let suspendedPreview = discoveryBackground && phase == .preview
        if phase != .idle, !suspendedPreview, (active ? now - lastReceive >= 60 : now - began >= openingLimit) {
            close("Нет ответа по Bluetooth. Поднесите телефоны ближе и повторите поиск.", transient: true)
            return
        }
        do {
            try action()
            if outermost && phase != .idle {
                while !inbox.isEmpty && phase != .closed {
                    let packet = inbox.removeFirst()
                    try consume(packet)
                }
            }
        } catch Failure.queue {
            close("Связь Bluetooth прервана. Повторите поиск.", transient: true)
        } catch {
            close("Не удалось проверить данные Bluetooth. Повторите поиск.")
        }
    }

    private func writePacket(_ packet: Data) throws {
        let chunks = StreetFrames.split(packet)
        guard !chunks.isEmpty else { throw Failure.invalid }
        for frame in chunks {
            guard phase != .closed, write(frame) else { throw Failure.queue }
        }
    }

    private func agree(_ packet: Data) throws {
        guard let key, (67...197).contains(packet.count), packet.first == 2,
              packet.dropFirst().first == 4 else { throw Failure.invalid }
        if isPeripheral, Data(SHA256.hash(data: packet)) != commitment { throw Failure.invalid }
        let representation = Data(packet.dropFirst().prefix(65))
        guard representation != key.publicKey.x963Representation else { throw Failure.invalid }
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: representation)
        let secret = try key.sharedSecretFromKeyAgreement(with: peer)
        self.key = nil
        let transcript = isPeripheral ? packet + hello : hello + packet
        let salt = Data(SHA256.hash(data: transcript))
        func derive(_ label: String) -> SymmetricKey {
            secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
                                          sharedInfo: Data(("Hunter-BLE/1/" + label).utf8),
                                          outputByteCount: 32)
        }
        resumeTranscript = salt
        if resume == nil {
            ticket = Resume(locator: derive("resume-locator-v1"), secret: derive("resume-proof-v1"))
        }
        // These labels are wire constants, independent of the actual device OS.
        // Android = central -> peripheral, iPhone = peripheral -> central.
        tx = derive(isPeripheral ? "iPhone" : "Android")
        rx = derive(isPeripheral ? "Android" : "iPhone")
        let number = derive("code").withUnsafeBytes { bytes in
            bytes.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
        code = String(format: "%06u", number % 1_000_000)
        remote = Data(packet.dropFirst(66))
        phase = .confirmation
        if !isPeripheral { try writePacket(hello) }
        try seal(1)
    }

    // Direction-specific keys and strictly ordered counters for this link only.
    private func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce {
        var big = counter.bigEndian
        let iv = Data(repeating: 0, count: 4) + withUnsafeBytes(of: &big) { Data($0) }
        return try AES.GCM.Nonce(data: iv)
    }

    private func seal(_ kind: UInt8, _ body: Data = Data()) throws {
        guard let tx, sent < UInt64.max else { throw Failure.invalid }
        sent += 1
        let sealed = try AES.GCM.seal(Data([kind]) + body, using: tx, nonce: nonce(sent))
        try writePacket(Data([3]) + sealed.ciphertext + sealed.tag)
    }

    private func open(_ packet: Data) throws {
        guard packet.first == 3, (18...16_402).contains(packet.count),
              let rx, received < UInt64.max else { throw Failure.invalid }
        received += 1
        let box = try AES.GCM.SealedBox(nonce: nonce(received),
                                        ciphertext: Data(packet.dropFirst().dropLast(16)),
                                        tag: Data(packet.suffix(16)))
        let plain = try AES.GCM.open(box, using: rx)
        guard let kind = plain.first else { throw Failure.invalid }
        if phase == .confirmation {
            guard kind == 1, plain.count == 1 else { throw Failure.invalid }
            lastHeartbeat = now
            if let resume {
                phase = .verifying
                let proof = try resume.proof(peripheral: isPeripheral, transcript: resumeTranscript)
                try seal(10, proof)
                return
            }
            phase = .preview
            onPreview(remote)
            return
        }
        if phase == .verifying {
            guard kind == 10, plain.count == 33, let resume,
                  resume.accepts(Data(plain.dropFirst()), peripheral: !isPeripheral,
                                 transcript: resumeTranscript) else { throw Failure.invalid }
            phase = .connected
            onEstablished()
            return
        }
        guard kind == 5 || kind == 8 || kind == 11 || plain.count == 1 else { throw Failure.invalid }
        switch kind {
        case 2:
            guard !gotProposal, phase == .preview || phase == .proposed else { throw Failure.invalid }
            gotProposal = true
            if phase == .preview {
                phase = .proposed
                onProposal()
            }
        case 3:
            guard phase == .proposed, !otherApproved else { throw Failure.invalid }
            otherApproved = true
            establishIfReady()
        case 4:
            close(phase == .connected ? "Собеседник завершил связь." : "Собеседник отклонил подключение.")
        case 5:
            guard phase == .connected, plain.count > 1 else { throw Failure.invalid }
            onData(Data(plain.dropFirst()))
        case 11:
            guard recognitionSent, !recognitionReceived, (193...769).contains(plain.count),
                  (plain.count - 1) % 192 == 0 else { return }
            recognitionReceived = true
            for offset in stride(from: 1, to: plain.count, by: 12) {
                if let peer = known[plain.subdata(in: offset..<(offset + 12))] {
                    onKnown(peer)
                    break
                }
            }
            known.removeAll()
        case 7:
            // An Android peer can keep sending heartbeats while the iPhone's
            // timer is suspended. Reply on this authenticated callback only,
            // at most once per heartbeat interval to avoid an echo loop.
            if discoveryBackground, phase == .preview || (phase == .proposed && !approved),
               now - lastHeartbeat >= 10 {
                lastHeartbeat = now
                try seal(7)
            }
        case 8:
            guard isPeripheral, plain.count == 2, let value = plain.last,
                  (1...127).contains(value) else { throw Failure.invalid }
            onSignal(-Int(value))
        case 9:
            guard supportsSelection, phase == .preview, !receivedChoice else { throw Failure.invalid }
            receivedChoice = true
            onChoice()
        default: throw Failure.invalid
        }
    }

    func receive(_ frame: Data) {
        perform {
            // A warm subscription may deliver the central's commitment while
            // the owner is still wiring callbacks. Buffer at most that packet.
            if phase == .idle {
                guard isPeripheral, inbox.isEmpty, (5...20).contains(frame.count),
                      frame.dropFirst(2).prefix(2) == Data([0, 33]) else { throw Failure.invalid }
            }
            let packet = try frames.accept(frame)
            lastReceive = now
            guard let packet else { return }
            guard inbox.count < 8 else { throw Failure.queue }
            inbox.append(packet)
        }
    }

    private func consume(_ packet: Data) throws {
        switch phase {
        case .commitment:
            guard packet.count == 33, packet.first == 1 || packet.first == 9 else { throw Failure.invalid }
            supportsSelection = packet.first == 9
            commitment = Data(packet.dropFirst())
            phase = .hello
            try writePacket(hello)
        case .hello: try agree(packet)
        case .confirmation, .verifying, .preview, .proposed, .connected: try open(packet)
        default: throw Failure.invalid
        }
    }

    @discardableResult
    func choose() -> Bool {
        guard supportsSelection, phase == .preview, !sentChoice else { return false }
        perform {
            sentChoice = true
            try seal(9)
        }
        return phase != .closed
    }

    func propose() {
        guard !discoveryBackground else { return }
        perform {
            guard phase == .preview else { return }
            phase = .proposed
            try seal(2)
        }
    }

    func approve() {
        guard !discoveryBackground else { return }
        perform {
            guard phase == .proposed, !approved else { return }
            approved = true
            try seal(3)
            establishIfReady()
        }
    }

    private func establishIfReady() {
        guard phase == .proposed, approved, otherApproved else { return }
        phase = .connected
        onEstablished()
    }

    func decline() {
        perform {
            if active { try seal(4) }
            close("Подключение отменено.")
        }
    }

    func signal(_ db: Int) {
        perform {
            guard !isPeripheral, active, (-127 ... -1).contains(db), now - lastSignal >= 0.45 else { return }
            lastSignal = now
            try seal(8, Data([UInt8(-db)]))
        }
    }

    @discardableResult
    func sendData(_ data: Data) -> Bool {
        guard phase == .connected, (1...16_384).contains(data.count) else { return false }
        perform { try seal(5, data) }
        return phase == .connected
    }

    func tick() {
        perform {
            guard active, !(discoveryBackground && phase == .preview), now - lastHeartbeat >= 10 else { return }
            lastHeartbeat = now
            try seal(7)
        }
    }
}
#endif
