import Foundation

extension Card {
    // This is an ordinary custom request. Both platforms encode it as NH08
    // with an independent, random publication nonce on every run.
    static func bluetoothPairCheck(now: Int64 = Int64(Date().timeIntervalSince1970 / 60),
                                   offset: Int = TimeZone.current.secondsFromGMT() / 60) -> Card {
        let request = ConfirmedRequest(topicId: "custom", customTopic: "Проверка связи",
                                       timeMode: "any", budgetMode: "unspecified")
        return Card(category: "social", action: "together", topic: request.summary("social", offset: offset),
                    createdAtMinutes: now, utcOffsetMinutes: offset, confirmed: request)
    }
}

/// Public, unauthenticated metadata; no private messages. Wire format matches Android NH08.
struct PublicPreview: Equatable {
    let card: Card
    let expiresAt: Int64
    let nonce: Int64
    static let service = "org.nearbyhunter.prototype.preview.v1"
    static let categories = ["social","services","goods","work","activities"]
    static let actions = ["together","need","offer"]
    static let times = ["unspecified","any","window"]
    static let budgets = ["unspecified","free","exact","max","min","range"]
    static let units = ["total","hour","shift","day","month"]
    static let topics = ["coffee","tea","english","technology","books","computer_repair","computer_setup","photo","cleaning","english_lesson","usb_c","powerbank","bicycle","laptop","book","event_assistant","courier","developer","designer","waiter","running","walking","chess","boardgames","volleyball","pubg","master"]
    enum Invalid: Error { case malformed, tooLong }
    static func create(_ card: Card, now: Int64, nonce: Int64 = Int64.random(in: Int64.min...Int64.max)) -> PublicPreview { PublicPreview(card: card, expiresAt: now + 15, nonce: nonce) }
    func fresh(_ now: Int64) -> Bool { expiresAt > now && expiresAt <= now + 16 && card.confirmed?.issues(card.category, now: now).isEmpty == true }
    static func sameCard(_ a: Card, _ b: Card) -> Bool { a.category == b.category && a.action == b.action && a.matcherVersion == b.matcherVersion && a.createdAtMinutes == b.createdAtMinutes && a.utcOffsetMinutes == b.utcOffsetMinutes && a.confirmed == b.confirmed }
    func encode(now: Int64) throws -> Data {
        guard let r = card.confirmed, card.valid, card.matcherVersion == 3, fresh(now), (1...100000000).contains(card.createdAtMinutes), (-720...840).contains(card.utcOffsetMinutes),
              let cat = Self.categories.firstIndex(of: card.category), let action = Self.actions.firstIndex(of: card.action), let time = Self.times.firstIndex(of: r.timeMode), let budget = Self.budgets.firstIndex(of: r.budgetMode), let unit = Self.units.firstIndex(of: r.unit) else { throw Invalid.malformed }
        let custom = Array(r.customTopic.utf8)
        guard custom.count <= 73 else { throw Invalid.tooLong }
        let topic: Int
        if r.topicId == "custom" { topic = 255 } else { guard let index = Self.topics.firstIndex(of: r.topicId) else { throw Invalid.malformed }; topic = index }
        let extra = r.details ?? (r.laterStart != nil ? MatchDetails(feature: "", mode: "", minutes: 0) : nil)
        var out: [UInt8] = [78,72,48,extra == nil ? 56 : 57]
        func put(_ value: Int64, _ count: Int) {
            let bits = UInt64(bitPattern: value)
            for i in stride(from: count - 1, through: 0, by: -1) { out.append(UInt8(truncatingIfNeeded: bits >> (i * 8))) }
        }
        put(3,1); put(Int64(cat),1); put(Int64(action),1); put(Int64(topic),1)
        put(card.createdAtMinutes,4); put(Int64(card.utcOffsetMinutes),2); put(expiresAt,4); put(nonce,8)
        put(Int64(time),1); put(r.timeStart ?? 0,4); put(r.timeEnd ?? 0,4)
        put(Int64(budget),1); put(r.minKopecks ?? -1,8); put(r.maxKopecks ?? -1,8); put(Int64(unit),1)
        var mask: Int64 = 0
        for id in r.exclusions { guard let index = Self.topics.firstIndex(of: id) else { throw Invalid.malformed }; mask |= 1 << index }
        put(mask,4); put(Int64(custom.count),1); out.append(contentsOf: custom)
        if let details = extra {
            for field in [details.feature,details.mode] {
                put(Int64(field.utf8.count),1)
                out.append(contentsOf: field.utf8)
            }
            put(Int64(details.minutes),2)
            if let start = r.laterStart, let end = r.laterEnd { put(start,4); put(end,4) }
        }
        guard out.count <= 131 else { throw Invalid.tooLong }
        return Data(out)
    }
    static func decode(_ data: Data, now: Int64) -> PublicPreview? { inspect(data, now: now).preview }
    static func inspect(_ data: Data, now: Int64) -> PreviewInspection {
        var reason = PreviewProblem.size
        func failure(_ value: PreviewProblem) -> PreviewInspection { PreviewInspection(preview: nil, problem: value) }
        do {
            guard (58...131).contains(data.count) else { return failure(.size) }
            let bytes = Array(data); var pos = 0
            func read(_ count: Int) throws -> UInt64 {
                guard pos + count <= bytes.count else { throw Invalid.malformed }
                var value: UInt64 = 0
                for _ in 0..<count { value = (value << 8) | UInt64(bytes[pos]); pos += 1 }
                return value
            }
            func item(_ values: [String]) throws -> String { let i = Int(try read(1)); guard i < values.count else { throw Invalid.malformed }; return values[i] }
            reason = .format
            let schema = try read(4)
            guard schema == 0x4e483038 || schema == 0x4e483039 else { return failure(.format) }
            guard try read(1) == 3 else { return failure(.version) }
            reason = .fields
            let category = try item(categories); let action = try item(actions); let ti = Int(try read(1))
            guard ti == 255 || ti < topics.count else { return failure(.fields) }
            let topic = ti == 255 ? "custom" : topics[ti]
            let created = Int64(try read(4)); let offset = Int(Int16(bitPattern: UInt16(try read(2))))
            let expires = Int64(try read(4)); let nonce = Int64(bitPattern: try read(8))
            let time = try item(times); let start = Int64(try read(4)); let end = Int64(try read(4))
            let budget = try item(budgets); let lo = Int64(bitPattern: try read(8)); let hi = Int64(bitPattern: try read(8)); let unit = try item(units)
            let mask = try read(4); guard mask >> topics.count == 0 else { return failure(.fields) }
            func field() throws -> String {
                let count = Int(try read(1))
                guard pos + count <= bytes.count else { throw Invalid.malformed }
                guard let text = String(bytes: bytes[pos..<(pos+count)], encoding: .utf8) else { reason = .utf8; throw Invalid.malformed }
                pos += count
                return text
            }
            let custom = try field()
            var details: MatchDetails?
            if schema == 0x4e483039 { details = try MatchDetails(feature: field(), mode: field(), minutes: Int(read(2))) }
            var laterStart: Int64?, laterEnd: Int64?
            if schema == 0x4e483039 && bytes.count-pos == 8 {
                laterStart = Int64(try read(4)); laterEnd = Int64(try read(4))
                if details == MatchDetails(feature: "",mode: "",minutes: 0) { details = nil }
            }
            guard pos == bytes.count else { return failure(.fields) }
            let exclusions = topics.enumerated().filter { (mask & (UInt64(1) << $0.offset)) != 0 }.map { $0.element }.sorted()
            let request = ConfirmedRequest(topicId: topic, customTopic: custom, timeMode: time, timeStart: start == 0 ? nil : start, timeEnd: end == 0 ? nil : end, budgetMode: budget, minKopecks: lo == -1 ? nil : lo, maxKopecks: hi == -1 ? nil : hi, unit: unit, currency: "RUB", exclusions: exclusions, details: details, laterStart: laterStart, laterEnd: laterEnd)
            guard (1...100000000).contains(created), (-720...840).contains(offset) else { return failure(.fields) }
            let card = Card(category: category, action: action, topic: request.summary(category, offset: offset), matcherVersion: 3, createdAtMinutes: created, utcOffsetMinutes: offset, confirmed: request)
            let preview = PublicPreview(card: card, expiresAt: expires, nonce: nonce)
            guard card.valid else { return failure(.fields) }
            guard expires > now else { return failure(.expired) }
            guard expires <= now + 16 else { return failure(.clock) }
            guard preview.fresh(now) else { return failure(.availability) }
            return PreviewInspection(preview: preview, problem: nil)
        } catch { return failure(reason) }
    }
}
final class ConnectionConsent {
    let preview: PublicPreview
    private let local: Card
    private let clock: () -> TimeInterval
    private let wall: () -> Int64
    private let deadline: TimeInterval
    private let seconds: () -> TimeInterval
    private let expires: TimeInterval
    private var approved = false
    private var cancelled = false
    init(local: Card, preview: PublicPreview, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         wall: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 / 60) },
         seconds: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 }) {
        self.local = local; self.preview = preview; self.clock = clock; self.wall = wall; deadline = clock() + 120
        self.seconds = seconds; expires = seconds() + 120
    }
    func valid() -> Bool { !cancelled && clock() < deadline && seconds() < expires && preview.fresh(wall()) && local.matching(preview.card, nowMinutes: wall()).matched }
    func approve() -> Bool { guard valid() else { return false }; approved = true; return true }
    func reject() { cancelled = true; approved = false }
    func canEstablish() -> Bool { approved && valid() }
}

/// One pending request, with no reservation, approval or persistent data.
/// Transfer the original consent timer to the foreground instead of restarting it.
struct DeferredStreetProposal {
    private(set) var id: String?
    private var request: ConnectionConsent?
    var expired: Bool { request?.valid() == false }

    mutating func offer(_ id: String, request: ConnectionConsent) -> Bool {
        guard self.id == nil, !id.isEmpty, request.valid(), !request.canEstablish() else { return false }
        self.id = id
        self.request = request
        return true
    }

    mutating func clear() {
        request?.reject()
        request = nil
        id = nil
    }

    mutating func take(_ id: String, current: PublicPreview?, eligible: Bool) -> ConnectionConsent? {
        guard self.id == id else { return nil }
        guard eligible, let request, request.valid(), request.preview == current, !request.canEstablish() else {
            clear()
            return nil
        }
        self.id = nil
        self.request = nil
        return request
    }
}


enum PreviewProblem: String {
    case size, format, version, fields, utf8, expired, clock, availability
    var label: String {
        switch self {
        case .size: return "Неверный размер карточки"
        case .format: return "Неподдерживаемый формат: обновите оба приложения"
        case .version: return "Разные версии правил поиска"
        case .fields: return "Некорректные поля карточки"
        case .utf8: return "Повреждённый текст карточки"
        case .expired: return "Карточка истекла: повторите публикацию и проверьте часы"
        case .clock: return "Карточка из будущего: проверьте автоматическое время"
        case .availability: return "Время встречи прошло или оставшегося времени недостаточно"
        }
    }
}
struct PreviewInspection {
    let preview: PublicPreview?
    let problem: PreviewProblem?
    // Only retry discovery. Validation of the next card is still mandatory.
    var retryAfterFreshSignal: Bool { problem == .clock || problem == .expired }
}
