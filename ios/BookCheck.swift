#if BOOK_CHECK
import Foundation
import CryptoKit

/// Runs without a network during the native device build, from the ios directory.
@main
struct BookCheck {
    static func radiusChecks(_ a: ChatArchive, _ b: ChatArchive) throws {
        let now = Int64(Date().timeIntervalSince1970 / 60)
        let request = ConfirmedRequest(topicId: "coffee", timeMode: "any", budgetMode: "unspecified")
        let card = Card(category: "social", action: "together", topic: request.summary("social", offset: 0),
                        createdAtMinutes: now, utcOffsetMinutes: 0, confirmed: request)
        let first = try PublicPreview.create(card, now: now, nonce: 71).encode(now: now)
        let second = try PublicPreview.create(card, now: now, nonce: 72).encode(now: now)
        let ids = [String(repeating:"a", count:32),String(repeating:"b", count:32)]
        let ads = [first,second]
        let dayLater = now + 24 * 60
        let live = RadiusExchange(publication:first, latE4:123, lonE4:456, radius:10000,
                                  watch:true, bell:RadiusTicket.random())
        let query = live.request()
        precondition(query["watch"] as? Bool == true && query["backgroundConsent"] as? Bool == true)
        guard let ticket = live.ticket else { throw BookFailure.invalid }
        let bytes = try JSONEncoder().encode(ticket)
        let savedTicket = try JSONDecoder().decode(RadiusTicket.self, from:bytes)
        let restored = RadiusExchange(resuming:savedTicket)
        precondition(restored.request().count == 1 && restored.request()["op"] as? String == "resume")
        precondition(savedTicket.card == first && savedTicket.token == ticket.token && !savedTicket.ending)
        let watched: [String:Any] = ["id":ids[1],"meters":10000,"watch":true,"card":second.base64EncodedString()]
        try restored.receive(["id":ids[0],"watch":true,"linked":true,"cards":[watched]])
        guard let hit = restored.cards.first else { throw BookFailure.invalid }
        precondition(hit.data == second && hit.watch && restored.selected == nil)
        precondition(PublicPreview.decode(second,now:dayLater) == nil)
        precondition(PublicPreview.decode(hit.display(dayLater),now:dayLater)?.nonce == 72)
        precondition(PublicPreview.decode(RadiusTicket.display(first,dayLater),now:dayLater)?.nonce == 71)
        precondition(RadiusCard(id:hit.id,data:second,meters:10000,wants:false).display(dayLater) == second)
        restored.choose(hit.id)
        precondition(restored.request()["op"] as? String == "select" && !restored.paired)
        restored.stop(parking:true)
        precondition(restored.selected == nil && restored.cards.isEmpty)
        print("PASS Radius watch opt-in, 24h card display, fixed point resume, consent reset")
        var binding = RadiusAlertLink()
        precondition(binding.observe(false, enrolled:false, now:10) == nil)
        guard let one = binding.observe(false, enrolled:true, now:11) else { throw BookFailure.invalid }
        precondition(binding.observe(false, enrolled:true, now:12) == nil)
        precondition(binding.complete(one, status:0, confirmed:false, now:13) == .retry)
        precondition(binding.observe(false, enrolled:true, now:24) == nil)
        guard let two = binding.observe(false, enrolled:true, now:25) else { throw BookFailure.invalid }
        precondition(binding.complete(two, status:200, confirmed:true, now:25) == .success && binding.linked)
        precondition(binding.observe(true, enrolled:true, now:28) == nil && binding.linked)
        guard let old = binding.observe(false, enrolled:true, now:32) else { throw BookFailure.invalid }
        binding = RadiusAlertLink()
        guard let fresh = binding.observe(false, enrolled:true, now:33) else { throw BookFailure.invalid }
        precondition(binding.complete(old, status:409, confirmed:false, now:34) == .stale)
        precondition(binding.complete(fresh, status:409, confirmed:false, now:35) == .expired)
        precondition(binding.observe(true, enrolled:false, now:36) == nil && !binding.linked)
        print("PASS Radius alert link after foreground, offline retry, no duplication, revoked and stale callbacks")
        let devices = ads.map { RadiusExchange(publication:$0, latE4:0, lonE4:0, radius:10000) }
        var chats = [Session?](repeating:nil, count:2)
        var channels = [StreetLink?](repeating:nil, count:2)
        var next = [Int](repeating:0, count:2)
        var inbox: [[Int:String]] = [[:],[:]]
        var time: TimeInterval = 10
        var paired = false
        for i in 0...1 {
            let client = devices[i]
            client.onPair = { row in
                guard let preview = PublicPreview.decode(row.data, now: now) else { return false }
                let consent = ConnectionConsent(local:card, preview:preview)
                return paired && row.id == ids[1-i] && consent.approve() && consent.canEstablish()
            }
            client.onConnected = { _, link in
                channels[i] = link
                let chat = Session(local:card, clock:{time}, wallClock:{now}, expectedRemote:card) { data in
                    precondition(link.sendData(data))
                }
                chats[i] = chat
                chat.start()
            }
            client.onData = { data in chats[i]?.receive(data) }
            client.onFailure = { reason in fatalError(reason) }
            let join = client.request()
            precondition(join["consent"] as? Bool == true && join["radius"] as? Int == 10000)
            let other: [String:Any] = ["id":ids[1-i],"card":ads[1-i].base64EncodedString(),"meters":10000,"wants":i == 1]
            try client.receive(["id":ids[i],"cards":[other],"selected":""])
            precondition(client.cards.count == 1 && client.cards[0].meters == 10000)
            client.choose(ids[1-i])
            precondition(client.request()["target"] as? String == ids[1-i] && chats[i] == nil)
        }
        paired = true
        var didRetry = false
        func pump() throws {
            for _ in 0..<18 {
                for i in 0...1 {
                    let body = devices[i].request()
                    if let batch = body["packet"] as? String, let seq = body["seq"] as? Int {
                        if !didRetry {
                            precondition(devices[i].request()["packet"] as? String == batch)
                            didRetry = true
                        }
                        precondition(seq == next[i] + 1)
                        next[i] = seq
                        inbox[1-i][seq] = batch
                    }
                    let n = (body["ack"] as? Int ?? 0) + 1
                    var reply: [String:Any] = ["id":ids[i],"sent":next[i],
                        "pair":["id":ids[1-i],"card":ads[1-i].base64EncodedString()]]
                    if let packet = inbox[i][n] { reply["packet"]=packet; reply["seq"]=n }
                    try devices[i].receive(reply)
                }
            }
        }
        try pump()
        guard let x = chats[0], let y = chats[1] else { throw BookFailure.invalid }
        precondition(x.canInvite && y.canInvite && x.chatId == nil)
        x.invite(); try pump(); precondition(y.incoming != nil && x.chatId == nil)
        y.respond(true); try pump(); precondition(x.chatId != nil && x.chatId == y.chatId)
        precondition(x.send("Привет с iPhone")); try pump()
        precondition(y.send("Вижу тебя")); try pump()
        precondition(x.lines.count == 2 && y.lines.count == 2 && x.lines[0].status == "Доставлено" && y.lines[1].status == "Доставлено")
        x.findEachOther(); try pump(); precondition(x.findIndex == nil && y.findAsked && y.findIndex == nil)
        y.findEachOther(); try pump(); precondition(x.findIndex != nil && x.findIndex == y.findIndex)
        time += 46; precondition(x.findIndex == nil && y.findIndex == nil)
        x.saveContact { try RememberPeer.make(storage:a, mine:71, theirs:72, name:"Ира") }
        try pump()
        precondition(!x.bookSaved && y.saveOffered && !y.bookSaved)
        y.saveContact { try RememberPeer.make(storage:b, mine:72, theirs:71, name:"Ян") }
        try pump()
        guard let xid = y.contact, let yid = x.contact, let left = try a.book.find(yid), let right = try b.book.find(xid)
        else { throw BookFailure.invalid }
        precondition(x.bookSaved && y.bookSaved && left.secret == right.secret)
        let saved = try a.load(yid)
        precondition(saved?.lines.count == 2)
        for client in devices { client.stop() }
        print("PASS Radius native mutual selection, encrypted handshake, retry, two-way chat, save and shared color")
        var frames: [[Data]] = [[],[]]
        var familiar: [String] = []
        let central = StreetLink(publicData: first, isPeripheral:false) { frames[1].append($0); return true }
        let peripheral = StreetLink(publicData:second, isPeripheral:true) { frames[0].append($0); return true }
        central.onPreview = { [weak central] _ in central?.recognize([(yid,left.secret)]) }
        peripheral.onPreview = { [weak peripheral] _ in peripheral?.recognize([(xid,right.secret)]) }
        central.onKnown = { familiar.append($0) }
        peripheral.onKnown = { familiar.append($0) }
        peripheral.start(); central.start()
        for _ in 0..<10 {
            while !frames[0].isEmpty { let frame = frames[0].removeFirst(); central.receive(frame) }
            while !frames[1].isEmpty { let frame = frames[1].removeFirst(); peripheral.receive(frame) }
        }
        precondition(familiar.sorted() == [xid,yid].sorted())
        central.dispose(); peripheral.dispose()
        print("PASS BLE recognition from ephemeral proofs before connection")
    }
    static func main() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = ChatArchive(directory: dir.appendingPathComponent("a"))
        let b = ChatArchive(directory: dir.appendingPathComponent("b"))
        // Synthetic keys for this temporary test directory only. Android checks
        // the same pair against the independently generated HKDF vector.
        for (index, store) in [a,b].enumerated() {
            try store.write(Data(repeating: UInt8(index+1),count: 32),
                            to: store.directory.appendingPathComponent("profile.key"))
            try store.write(Data(repeating: UInt8(index+3),count: 32),
                            to: store.directory.appendingPathComponent("book-agreement.v1"))
        }
        var original: String?
        for i: Int64 in [2, 4] {
            let x = try RememberPeer.make(storage: a, mine: i, theirs: i+1, name: "Ира")
            let y = try RememberPeer.make(storage: b, mine: i+1, theirs: i, name: "Ян")
            guard let xid = y.identify(x.offer), let yid = x.identify(y.offer),
                  let left = try x.bookLink?(y.offer,yid), let right = try y.bookLink?(x.offer,xid)
            else { throw BookFailure.invalid }
            precondition(left.secret == right.secret && left.selfId == xid && right.selfId == yid)
            precondition(left.secret == "EwkdYL27L71GpD4YQsDjKIuKMohgdOf2Gwq3RY5V4YQ=")
            if let original { precondition(original == left.secret) }
            original = left.secret
            var changed = x.offer
            changed.bookName = "Друг"
            let invalid = try? y.bookLink?(changed,xid)
            precondition(invalid == nil)
            try a.book.remember(yid, link: left, topic: "Кофе")
            let message = try BookEvent.create(kind: "place", text: "У музея")
            let sealed = try BookRelay.seal(secret: right.secret, sender: yid, event: message)
            guard let place = try BookRelay.open(secret: left.secret, peer: yid, envelope: sealed, now: bookNow())
            else { throw BookFailure.invalid }
            try a.book.merge(yid, events: [place,place])
            let saved = try a.book.find(yid)
            precondition(saved?.place(outgoing: false)?.text == message.text)
        }
        print("PASS Book native ECDSA identity, ECDH, HKDF, nickname binding, persistence and encrypted place")
        let input = try String(contentsOfFile: "BookFixture.txt", encoding: .utf8)
        let fields = Dictionary(uniqueKeysWithValues: input.split(whereSeparator: { $0.isNewline }).map {
            let pair = $0.split(separator: "=", maxSplits: 1)
            return (String(pair[0]), String(pair[1]))
        })
        let secret = fields["secret"]!, sender = fields["sender"]!, peer = fields["peer"]!
        let envelope = fields["envelope"]!, now = Int64(fields["at"]!)!
        let text = String(data: Data(base64Encoded: fields["text64"]!)!, encoding: .utf8)!
        let topic = try BookRelay.topic(secret: secret)
        precondition(topic == fields["topic"] && topic.utf8.count == 64)
        let received = try BookRelay.open(secret: secret, peer: sender, envelope: envelope, now: now)
        precondition(received?.text == text && received?.id == fields["id"] && received?.kind == fields["kind"])
        precondition(received?.at == now && received?.until == 0 && received?.outgoing == false)
        let own = try BookRelay.open(secret: secret, peer: peer, envelope: envelope, now: now)
        precondition(own == nil)
        print("PASS BookRelay independent Android/Swift fixture, topic and expected sender")

        let event = BookEvent(id: fields["id"]!, kind: "text", text: text, at: now, until: 0, outgoing: true)
        let first = try BookRelay.seal(secret: secret, sender: sender, event: event)
        let next = try BookRelay.seal(secret: secret, sender: sender, event: event)
        precondition(first.hasPrefix("wh1.") && first != next && !first.contains(text))
        let copy = try BookRelay.open(secret: secret, peer: sender, envelope: first, now: now)
        precondition(copy?.text == text && copy?.outgoing == false)
        var altered = Data(base64Encoded: String(first.dropFirst(4)))!
        altered[altered.count - 1] ^= 1
        let rejected = try BookRelay.open(secret: secret, peer: sender,
                                          envelope: "wh1." + altered.base64EncodedString(), now: now)
        precondition(rejected == nil)
        print("PASS BookRelay native CryptoKit, fresh nonces, UTF-8 round trip and altered tag rejection")
        try radiusChecks(a,b)
        try checkWire(fields)
        try checkLive(fields)
    }

    private static func checkWire(_ f: [String: String]) throws {
        let now = bookNow()
        func contact(_ me: String, _ other: String) -> BookContact {
            BookContact(peer: other, selfId: me, name: "Test", topic: "Test", at: now,
                        secret: f["secret"]!, events: [], since: now)
        }
        let a = contact(f["sender"]!, f["peer"]!)
        let b = contact(a.peer, a.selfId)
        let event = try BookEvent.create(kind: "text", text: "Привет")
        let message = try BookWire.publication(contact: a, event: event, now: now)
        let socket = try BookWire.endpoint(f["topic"]!, socket: true)
        guard socket.absoluteString == "wss://router.metapage.io/hunter-chat-v2-" + f["topic"]!,
              message.url?.absoluteString == "https://router.metapage.io/hunter-chat-v2-" + f["topic"]!,
              let data = message.httpBody, let wire = String(data: data, encoding: .utf8),
              BookWire.decode(wire, contact: a, now: now) == nil,
              let received = BookWire.decode(wire, contact: b, now: now),
              received.id == event.id, received.text == event.text, !received.outgoing
        else { throw BookFailure.invalid }
        let ack = BookWire.ack(received.id)
        let receipt = try BookWire.publication(contact: b, event: ack, now: now)
        guard let response = receipt.httpBody, let reply = String(data: response, encoding: .utf8),
              let confirmed = BookWire.decode(reply, contact: a, now: now),
              confirmed.kind == "ack", confirmed.id == event.id, !confirmed.outgoing,
              BookWire.decode(reply, contact: a, now: ack.at + 301) == nil
        else { throw BookFailure.invalid }
        print("PASS BookWire encrypted message, sender rejection, matching ACK and receipt expiry")
        try checkWebPush(wire)
    }

    private static func checkWebPush(_ wire: String) throws {
        func base64url(_ data: Data) -> String {
            data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        let key = try AppleWebPush.makeKey()
        let identity = try AppleWebPush.publicKey(key)
        let browser = P256.KeyAgreement.PrivateKey()
        let client = browser.publicKey.x963Representation
        let auth = Data(repeating: 7, count: 16)
        let endpoint = "https://web.push.apple.com/synthetic-offline"
        let fields = ["endpoint": endpoint, "key": identity, "p256dh": base64url(client), "auth": base64url(auth)]
        let subscription = String(decoding: try JSONEncoder().encode(fields), as: UTF8.self)
        let invalid = subscription.replacingOccurrences(of: "web.push.apple.com", with: "example.invalid")
        precondition(!AppleWebPush.valid(invalid, publicKey: identity))
        let req = try AppleWebPush.request(subscription, key: key, envelope: wire)
        guard req.url?.absoluteString == endpoint, req.httpMethod == "POST",
              req.value(forHTTPHeaderField: "Content-Encoding") == "aes128gcm",
              let token = req.value(forHTTPHeaderField: "Authorization"),
              token.hasPrefix("vapid t="), token.hasSuffix(", k=" + identity),
              let body = req.httpBody, body.count == 86 + wire.utf8.count + 17,
              body[16..<21] == Data([0,0,16,0,65])
        else { throw BookFailure.invalid }
        let salt = Data(body.prefix(16))
        let server = Data(body[21..<86])
        let publicKey = try P256.KeyAgreement.PublicKey(x963Representation: server)
        let shared = try browser.sharedSecretFromKeyAgreement(with: publicKey)
        let ikm = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: auth,
            sharedInfo: Data("WebPush: info\0".utf8) + client + server, outputByteCount: 32)
        let cek = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt,
            info: Data("Content-Encoding: aes128gcm\0".utf8), outputByteCount: 16)
        let iv = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt,
            info: Data("Content-Encoding: nonce\0".utf8), outputByteCount: 12)
        let combined = iv.withUnsafeBytes { Data($0) } + Data(body.dropFirst(86))
        let box = try AES.GCM.SealedBox(combined: combined)
        let clear = try AES.GCM.open(box, using: cek)
        precondition(clear == Data(wire.utf8) + Data([2]))
        print("PASS WebPush offline VAPID request, endpoint restriction and browser decryption")
    }

    private static func checkLive(_ f: [String: String]) throws {
        let now = Int64(f["at"]!)!
        let secret = try LiveRelay.liveSecret(f["secret"]!)
        let topic = try BookRelay.topic(secret: secret)
        precondition(secret == f["liveSecret"] && topic == f["liveTopic"] && topic != f["topic"])
        let contact = BookContact(peer: f["sender"]!, selfId: f["peer"]!, name: "Test", topic: "Test",
                                  at: now, secret: f["secret"]!, events: [], since: now)
        let inbox = try LiveRelay.Inbox([contact])
        let line = try JSONEncoder().encode(["event": "message", "topic": topic, "message": f["liveEnvelope"]!])
        let chat = try JSONEncoder().encode(["event": "message", "topic": topic, "message": f["envelope"]!])
        precondition(inbox.consume(chat, now: now) == nil)
        precondition(inbox.consume(line, now: now + 50) == nil)
        precondition(inbox.consume(line, now: now - 6) == nil)
        let result = inbox.consume(line, now: now)
        precondition(result?.0 == contact.peer && result?.1.text == f["liveText"])
        precondition(result?.1.outgoing == false && inbox.consume(line, now: now) == nil)
        var track = LiveTrack()
        guard let received = result?.1, track.accept(received, now*1000, 1000),
              let point = track.spot(now*1000, 1000), point.latitude == 12.345678,
              point.longitude == -65.4321, point.accuracy == 9,
              track.spot(now*1000, 51_000) == nil else { throw BookFailure.invalid }
        print("PASS LivePosition native authenticated synthetic marker, accuracy and monotonic expiry")
        let start = now*1000
        let grant = LiveLease(start:start,uptime:1000,continuous:true)
        let later = start + 86_400_000
        let fix = MapFix(latitude:1,longitude:2,accuracy:5,measured:later)
        guard let fresh = LivePosition.location(fix,later,grant,86_401_000) else { throw BookFailure.invalid }
        let wire = try BookRelay.seal(secret:secret,sender:contact.peer,event:fresh)
        guard let data = try BookRelay.open(secret:secret,peer:contact.peer,envelope:wire,now:later/1000),
              track.accept(data,later,86_401_000), track.spot(later,86_401_000) != nil,
              track.spot(later+50_000,86_451_000) == nil else { throw BookFailure.invalid }
        print("PASS background positioning model after 24 simulated hours, fresh encryption and 50-second expiry")
        let socketURL = try LiveRelay.endpoint(topic, socket: true)
        let postURL = try LiveRelay.endpoint(topic, socket: false)
        precondition(socketURL.absoluteString == "wss://router.metapage.io/hunter-map-v2-" + topic)
        precondition(postURL.absoluteString == "https://router.metapage.io/hunter-map-v2-" + topic)
        let listener = try LiveRelay.Inbox([contact])
        var active = LiveTrack()
        let frame = Data(wire.utf8)
        guard listener.consumeFrame(frame, topic: f["topic"]!, now:later/1000) == nil,
              let (from, first) = listener.consumeFrame(frame, topic:topic, now:later/1000),
              from == contact.peer, active.accept(first,later,86_401_000),
              listener.consumeFrame(frame, topic:topic, now:later/1000) == nil else { throw BookFailure.invalid }
        let stopBox = try BookRelay.seal(secret:secret, sender:contact.peer, event:LivePosition.stop(later+1))
        guard let (_, end) = listener.consumeFrame(Data(stopBox.utf8), topic:topic, now:later/1000),
              active.accept(end,later+1,86_401_001), active.spot(later+1,86_401_001) == nil,
              !active.accept(first,later+2,86_401_002) else { throw BookFailure.invalid }
        print("PASS Map v2 HTTPS/WSS address, encrypted binary frame, channel binding, duplicate rejection and stop")
        print("PASS LiveRelay independent Android/Swift fixture, topic separation, freshness and duplicate control")
        let gate = WatchGate()
        precondition(!gate.accept(received, start, 1000) && !gate.wanted(start, 1000))
        precondition(gate.sendHello(start, 1000) && !gate.sendHello(start, 1001))
        for signal in [WatchSignal.H1, WatchSignal.W1] {
            let box = try BookRelay.seal(secret: secret, sender: contact.peer, event: signal.event(start))
            let packet = try JSONEncoder().encode(["event": "message", "topic": topic, "message": box])
            var cleanTrack = LiveTrack()
            guard let (peer, control) = inbox.consume(packet, now: now), peer == contact.peer,
                  signal.read(control, start) == start, !cleanTrack.accept(control, start, 1000)
            else { throw BookFailure.invalid }
            if signal == .H1 {
                precondition(gate.answer(control, start, 1000) && !gate.answer(control, start, 1001))
                precondition(!gate.wanted(start, 1000))
            } else {
                precondition(gate.accept(control, start, 1000) && !gate.accept(control, start + 1, 1001))
                precondition(gate.wanted(start, 180_999) && !gate.wanted(start, 181_000))
            }
        }
        print("PASS LiveWatch native encrypted H1/W1, replay rejection and 180 s viewer expiry")
    }
}
#endif
