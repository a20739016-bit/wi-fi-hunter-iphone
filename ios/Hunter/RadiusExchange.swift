#if canImport(CryptoKit)
import Foundation
import CryptoKit

struct RadiusCard {
    let id: String
    let data: Data
    let meters: Int
    let wants: Bool
}

private final class RadiusRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// One consented, foreground search. No account IDs or location in chat packets.
/// The main thread owns the queue. Resend the same batch number until acknowledged.
final class RadiusExchange {
    static let endpoint = URL(string: "https://wifi-hunter-radius.erohine05.chatgpt.site/api/near")!
    static let radii = [100, 500, 1000, 5000, 10000]
    static func label(_ meters: Int) -> String { meters < 1000 ? "\(meters) м" : "\(meters/1000) км" }
    private static let transport: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 9
        config.timeoutIntervalForResource = 16
        return URLSession(configuration: config, delegate: RadiusRedirectGuard(), delegateQueue: nil)
    }()
    private static func valid(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private let publication: Data
    let radius: Int
    private let token = SymmetricKey(size: .bits256).withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
    private var join: [String:Any]?
    private var me: String?
    private var chosen: RadiusCard?
    private var action: [String:Any]?
    private var revision = 0
    private var outgoing: [Data] = []
    private var queuedBytes = 0
    private var packet: String?
    private var sent = 0
    private var ack = 0
    private var stopped = false
    private var started = false
    private var errors = 0
    private var task: URLSessionDataTask?
    private var next: DispatchWorkItem?
    private(set) var channel: StreetLink?
    private(set) var cards: [RadiusCard] = []
    var selected: String? { chosen?.id }
    var initiator: Bool { (me ?? "") < (selected ?? "") }
    var paired: Bool { channel != nil }
    var onCards: ([RadiusCard]) -> Void = { _ in }
    var onPair: (RadiusCard) -> Bool = { _ in false }
    var onConnected: (String, StreetLink) -> Void = { _,_ in }
    var onData: (Data) -> Void = { _ in }
    var onFailure: (String) -> Void = { _ in }
    var onNetwork: (Bool) -> Void = { _ in }
    init(publication: Data, latE4: Int, lonE4: Int, radius: Int) {
        self.publication = publication
        self.radius = radius
        self.join = ["op":"join","consent":true,"latE4":latE4,"lonE4":lonE4,
                     "radius":radius,"card":publication.base64EncodedString()]
    }
    func choose(_ id: String) {
        guard !stopped, !paired, chosen == nil, let row = cards.first(where: { $0.id == id }) else { return }
        chosen = row; revision += 1
        action = ["op":"select","target":id]
        schedule(0)
    }
    func cancelChoice() {
        guard !stopped, !paired, chosen != nil else { return }
        chosen = nil; revision += 1; action = ["op":"cancel"]
        schedule(0)
    }
    func skip(_ id: String) {
        guard !stopped, !paired, cards.contains(where: { $0.id == id }) else { return }
        if selected == id { chosen = nil }
        revision += 1; action = ["op":"skip","target":id]
        schedule(0)
    }
    private func enqueue(_ frame: Data) -> Bool {
        guard !stopped, (5...20).contains(frame.count), queuedBytes <= 196608 else { return false }
        outgoing.append(frame)
        queuedBytes += frame.count
        if outgoing.count == 1 { schedule(0) }
        return true
    }
    func request() -> [String:Any] {
        if let join { return join }
        if let action { return action }
        var body: [String:Any] = ["op":"poll"]
        guard paired else { return body }
        if packet == nil && !outgoing.isEmpty {
            var batch = Data()
            var count = 0
            for frame in outgoing {
                if batch.count + 21 > 34000 { break }
                batch.append(UInt8(frame.count)); batch.append(frame)
                queuedBytes -= frame.count
                count += 1
            }
            outgoing.removeFirst(count)
            packet = batch.base64EncodedString()
        }
        if let packet { body["seq"] = sent + 1; body["packet"] = packet }
        body["ack"] = ack
        return body
    }
    private enum Failure: Error { case invalid }
    func receive(_ result: [String:Any], version: Int? = nil) throws {
        if stopped { return }
        guard let id = result["id"] as? String, Self.valid(id), me == nil || me == id else { throw Failure.invalid }
        me = id; join = nil
        if version == nil || version == revision { action = nil }
        guard let pair = result["pair"] as? [String:Any] else {
            guard !paired, let list = result["cards"] as? [[String:Any]], list.count <= 41 else { throw Failure.invalid }
            cards = list.compactMap { row -> RadiusCard? in
                guard let other = row["id"] as? String, other != id, Self.valid(other),
                      let meters = row["meters"] as? Int, Self.radii.contains(meters), meters <= radius,
                      let raw = row["card"] as? String, let data = Data(base64Encoded: raw),
                      (58...131).contains(data.count), data != publication else { return nil }
                return RadiusCard(id: other, data: data, meters: meters, wants: row["wants"] as? Bool == true)
            }
            if action == nil && selected != (result["selected"] as? String) { chosen = nil }
            onCards(cards)
            return
        }
        guard let match = chosen, pair["id"] as? String == match.id,
              let raw = pair["card"] as? String, Data(base64Encoded: raw) == match.data else {
            onFailure("Приглашение отменено или карточка изменилась. Начните новый поиск.")
            return
        }
        action = nil
        if !paired {
            guard onPair(match), !stopped else {
                if !stopped { onFailure("Согласие или карточка устарели. Повторите поиск.") }
                return
            }
            let link = StreetLink(publicData: publication, isPeripheral: !initiator) { [weak self] in self?.enqueue($0) ?? false }
            channel = link
            link.onPreview = { [weak self, weak link] data in
                guard let self, let link else { return }
                if data != match.data { self.onFailure("Запрос изменился. Подтвердите его заново.") }
                else if self.initiator { link.propose(); link.approve() }
            }
            link.onProposal = { [weak self, weak link] in if self?.initiator == false { link?.approve() } }
            link.onEstablished = { [weak self, weak link] in
                if let self, let link, !self.stopped { self.onConnected(match.id,link) }
            }
            link.onData = { [weak self] in self?.onData($0) }
            link.onClosed = { [weak self] _ in
                if let self, !self.stopped { self.onFailure("Канал чата закрыт. Запустите поиск ещё раз.") }
            }
            link.start()
        }
        guard let accepted = result["sent"] as? Int else { throw Failure.invalid }
        if packet != nil && accepted == sent + 1 { packet = nil; sent = accepted }
        guard accepted == sent else { throw Failure.invalid }
        if let encoded = result["packet"] as? String {
            guard result["seq"] as? Int == ack+1, let raw = Data(base64Encoded: encoded) else { throw Failure.invalid }
            var i = 0
            while i < raw.count && !stopped {
                let length = Int(raw[i]); i += 1
                guard (5...20).contains(length), i+length <= raw.count else { throw Failure.invalid }
                channel?.receive(raw.subdata(in: i..<(i+length)))
                i += length
            }
            ack += 1
        }
    }
    private func post(_ body: [String:Any]) -> URLRequest {
        var request = URLRequest(url: Self.endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.setValue(token, forHTTPHeaderField: "X-Hunter-Token")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }
    private func schedule(_ delay: TimeInterval) {
        guard started, !stopped, task == nil else { return }
        next?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.send() }
        next = item
        DispatchQueue.main.asyncAfter(deadline: .now()+delay, execute: item)
    }
    private func send() {
        guard started, !stopped, task == nil else { return }
        let version = revision
        task = Self.transport.dataTask(with: post(request())) { [weak self] data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            DispatchQueue.main.async {
                guard let self, !self.stopped else { return }
                self.task = nil
                switch status {
                case 200:
                    if self.errors > 0 { self.onNetwork(true) }
                    self.errors = 0
                    do {
                        guard let data, data.count <= 100000,
                              let dict = try JSONSerialization.jsonObject(with: data) as? [String:Any] else { throw Failure.invalid }
                        try self.receive(dict, version: version)
                        let urgent = self.action != nil || !self.outgoing.isEmpty || dict["packet"] != nil
                        self.schedule(urgent ? 0.02 : self.paired ? 0.85 : self.selected == nil ? 4 : 1.3)
                    } catch { self.onFailure("Сервис вернул некорректный ответ. Запустите поиск ещё раз.") }
                case 410: self.onFailure("Поиск завершён или собеседник вышел. Начните новый поиск.")
                case 400,401,403,409,413: self.onFailure("Проверьте время телефона, радиус и данные запроса.")
                default:
                    self.errors += 1; self.onNetwork(false)
                    if self.errors >= 5 { self.onFailure("Нет связи с поиском. Проверьте интернет или выберите Bluetooth.") }
                    else { self.schedule(2.5) }
                }
            }
        }
        task?.resume()
    }
    func start() {
        guard !stopped, !started else { return }
        started = true; send()
    }
    func stop() {
        if stopped { return }
        stopped = true
        next?.cancel(); next = nil; task?.cancel(); task = nil
        channel?.dispose(); channel = nil
        action = nil; join = nil; chosen = nil; cards = []; outgoing = []; packet = nil
        if started { Self.transport.dataTask(with: post(["op":"leave"])).resume() }
    }
}
#endif
