import Foundation

// A deterministic score for three compatible, confirmed answers. Distance does not
// contribute to compatibility and the score is never a substitute for consent.
struct RadarInfo: Equatable {
    let percent: Int
    let distance: String
    let detail: String
    let meters: Double?
    let trend: String
}

func radarInfo(_ local: Card, _ p: SearchPerson, _ now: Int64, _ db: Int, _ trend:String = "") -> RadarInfo? {
    guard p.state == "discovered", let preview = p.preview, preview.fresh(now),
          let a = local.confirmed, let b = preview.card.confirmed,
          local.matching(preview.card, nowMinutes: now).matched else { return nil }
    let modes = [a.details?.mode ?? "", b.details?.mode ?? ""]
    let format = modes.contains(RequestGuide.any) ? 10 : (modes.contains("") ? 0 : 25)
    let time = RequestGuide.timeLast(local.category)
    let condition: Int
    if time {
        if a.timeMode == "window" && b.timeMode == "window" { condition = 25 }
        else if a.timeMode == "any" || b.timeMode == "any" { condition = 10 }
        else { condition = 0 }
    } else {
        condition = a.budgetMode != "unspecified" && b.budgetMode != "unspecified" ? 25 : 10
    }
    let label = time ? "Время" : "Цена"
    let m = roughMeters(db)
    let display = p.radiusMeters.map { $0 < 1000 ? "до \($0) м" : "до \($0/1000) км" } ?? roughLabel(m)
    return RadarInfo(percent: 50 + format + condition, distance: display,
        detail: "Тема и цель 50/50 · Вариант \(format)/25 · \(label) \(condition)/25",
        meters:m, trend:m == nil ? "" : trend)
}

struct MatchReport {
    let overall: MatchResult
    let topic: MatchResult
    let time: MatchResult
    let budget: MatchResult
    static func sameRoleHint(_ local: Card, _ remote: Card) -> String? {
        guard local.category == remote.category, local.action == remote.action,
              ["services", "goods", "work"].contains(local.category),
              local.action == "need" || local.action == "offer" else { return nil }
        let current = RequestGuide.role(local.category, local.action)
        let opposite = RequestGuide.role(local.category, local.action == "need" ? "offer" : "need")
        return "Вы выбрали одинаковую роль «" + current + "». Для совпадения нужен участник с ролью «" + opposite + "»."
    }
    static func statusLabel(_ status: String) -> String {
        switch status { case "match": return "Подходит"; case "no_match": return "Не подходит"; case "unspecified": return "Не ограничено"; default: return "Нужно уточнить" }
    }
    static func compare(_ a: Card, _ b: Card, now: Int64) -> MatchReport {
        let gate: MatchResult?
        if a.matcherVersion != SemanticCatalog.version || b.matcherVersion != SemanticCatalog.version { gate = MatchResult(status: "clarify", reason: "Обновите приложения: версии поиска различаются") }
        else if a.confirmed == nil || b.confirmed == nil { gate = MatchResult(status: "clarify", reason: "Обе стороны должны подтвердить поля запроса") }
        else if !a.valid || !b.valid { gate = MatchResult(status: "clarify", reason: "Некорректная карточка") }
        else { gate = nil }
        if let gate { return MatchReport(overall: gate, topic: gate, time: gate, budget: gate) }
        let av = a.confirmed!, bv = b.confirmed!
        func card(_ c: Card, _ v: ConfirmedRequest, category: String? = nil, action: String? = nil) -> Card {
            Card(category: category ?? c.category, action: action ?? c.action, topic: c.topic, matcherVersion: c.matcherVersion, createdAtMinutes: c.createdAtMinutes, utcOffsetMinutes: c.utcOffsetMinutes, confirmed: v)
        }
        func withoutLimits(_ c: Card) -> Card {
            var v = c.confirmed!; v.laterStart = nil; v.laterEnd = nil; v.details = MatchDetails.from(v.details?.feature ?? "",v.details?.mode ?? "",""); v.timeMode = "any"; v.timeStart = nil; v.timeEnd = nil; v.budgetMode = "unspecified"; v.minKopecks = nil; v.maxKopecks = nil; v.unit = "total"
            return card(c, v)
        }
        let topic = withoutLimits(a).matching(withoutLimits(b), nowMinutes: now)
        func timeOnly(_ c: Card) -> Card {
            var v = c.confirmed!; v.details = v.details.flatMap { $0.minutes > 0 ? MatchDetails(feature: "", mode: "", minutes: $0.minutes) : nil }; v.topicId = "coffee"; v.customTopic = ""; v.exclusions = []; v.budgetMode = "unspecified"; v.minKopecks = nil; v.maxKopecks = nil; v.unit = "total"
            return card(c, v, category: "social", action: "together")
        }
        let t = timeOnly(a).matching(timeOnly(b), nowMinutes: now)
        let unspecifiedTime = av.timeMode == "unspecified" && bv.timeMode == "unspecified"
        let time = t.matched ? MatchResult(status: unspecifiedTime ? "unspecified" : "match", reason: unspecifiedTime ? "Оба участника не указали время" : av.timeMode == "window" && bv.timeMode == "window" ? "Доступные интервалы пересекаются" : "Ограничения времени совместимы") : t
        let roles = a.category == b.category && (a.action == "together" ? b.action == a.action : a.action != b.action)
        func moneyOnly(_ c: Card) -> Card {
            var v = c.confirmed!; v.laterStart = nil; v.laterEnd = nil; v.details = nil; v.topicId = SemanticCatalog.concepts.first { $0.category == c.category }!.id; v.customTopic = ""; v.exclusions = []; v.timeMode = "any"; v.timeStart = nil; v.timeEnd = nil
            return card(c, v)
        }
        let m = roles ? moneyOnly(a).matching(moneyOnly(b), nowMinutes: now) : MatchResult(status: "clarify", reason: "Сначала согласуйте категорию и намерения для сравнения цены")
        let unspecifiedBudget = av.budgetMode == "unspecified" && bv.budgetMode == "unspecified"
        let budget = m.matched ? MatchResult(status: unspecifiedBudget ? "unspecified" : "match", reason: unspecifiedBudget ? "Оба участника не указали бюджет" : "Суммы и единицы оплаты совместимы") : m
        return MatchReport(overall: a.matching(b, nowMinutes: now), topic: topic, time: time, budget: budget)
    }
}
struct SearchPerson: Identifiable {
    let id: String
    let title: String
    var state = "discovered"
    var card: Card? = nil
    var receivedAt: Int64? = nil
    var preview: PublicPreview? = nil
    var radiusMeters: Int?
    var wantsChat = false
    var selectedOnline = false
    var knownPeer: String?
    var knownName: String?
    var displayName: String { knownName.map { "Снова рядом · " + $0 } ?? title }
    var connectTitle: String {
        if radiusMeters == nil { return "Предложить подключение" }
        if selectedOnline { return "Отменить приглашение" }
        return wantsChat ? "Принять приглашение в чат" : "Пригласить в чат"
    }
}
final class SearchResults {
    private(set) var people: [SearchPerson] = []
    private var nextNumber = 1
    private var hiddenUntil: [Int64:Int64] = [:]
    func hidden(_ nonce: Int64, now: Int64) -> Bool { (hiddenUntil[nonce] ?? 0) > now }
    @discardableResult func hide(_ id: String, now: Int64) -> Bool {
        guard let p = people.first(where: { $0.id == id && $0.state == "discovered" }),
              let preview = p.preview, preview.fresh(now) else { return false }
        hiddenUntil = hiddenUntil.filter { $0.value > now }
        guard hiddenUntil.count < 128 else { return false }
        hiddenUntil[preview.nonce] = preview.expiresAt
        people.removeAll { $0.state == "discovered" && $0.preview?.nonce == preview.nonce }
        return true
    }
    private func makeRoom(local: Card?, preview: PublicPreview, now: Int64) -> Bool {
        guard people.count >= 50 else { return true }
        var victim = people.firstIndex { $0.state == "offline" }
        if victim == nil {
            victim = people.firstIndex { $0.state == "discovered" && $0.preview?.fresh(now) != true }
        }
        if victim == nil, let local, local.matching(preview.card, nowMinutes: now).matched {
            victim = people.firstIndex { $0.state == "discovered" && !canRequest($0.id, local: local, now: now) }
        }
        guard let victim else { return false }
        people.remove(at: victim)
        return true
    }
    @discardableResult func found(_ id: String) -> Bool {
        if let i = people.firstIndex(where: { $0.id == id }) { if people[i].state == "offline" { people[i].state = "discovered"; people[i].preview = nil; people[i].card = nil; people[i].receivedAt = nil }; return true }
        guard people.count < 50 else { return false }
        people.append(SearchPerson(id: id, title: "Участник \(nextNumber)")); nextNumber += 1; return true
    }
    @discardableResult func advertised(_ id: String, data: Data, now: Int64, local: Card? = nil) -> Bool {
        guard let preview = PublicPreview.decode(data, now: now) else {
            if let i = people.firstIndex(where: { $0.id == id && $0.state == "discovered" }) { people[i].state = "offline"; people[i].preview = nil; people[i].card = nil }; return false
        }
        if hidden(preview.nonce, now: now) { lost(id); return false }
        guard people.contains(where: { $0.id == id }) || makeRoom(local: local, preview: preview, now: now) else { return false }
        guard found(id), let i = people.firstIndex(where: { $0.id == id }) else { return false }
        if people[i].state == "discovered" { people[i].preview = preview; people[i].card = nil; people[i].receivedAt = now }; return true
    }
    func canRequest(_ id: String, local: Card, now: Int64) -> Bool {
        guard let p = people.first(where: { $0.id == id }), p.state == "discovered", let preview = p.preview, preview.fresh(now) else { return false }
        return local.matching(preview.card, nowMinutes: now).matched
    }
    func ordered(local: Card, now: Int64, all: Bool = false, signal: SearchSignal? = nil) -> [SearchPerson] {
        let available = (signal?.sort(people,ProcessInfo.processInfo.systemUptime) ?? people).filter { all || ["connecting","connected"].contains($0.state) || canRequest($0.id, local: local, now: now) }
        func rank(_ p: SearchPerson) -> Int { canRequest(p.id, local: local, now: now) ? 0 : (["connecting","connected"].contains(p.state) ? 1 : 2) }
        return available.enumerated().sorted { rank($0.element) == rank($1.element) ? $0.offset < $1.offset : rank($0.element) < rank($1.element) }.map { $0.element }
    }
    func connecting(_ id: String) { guard found(id), let i = people.firstIndex(where: { $0.id == id }) else { return }; people[i].state = "connecting"; people[i].card = nil; people[i].receivedAt = nil }
    func connected(_ id: String) { if let i = people.firstIndex(where: { $0.id == id }) { people[i].state = "connected" } }
    func received(_ id: String, card: Card, now: Int64) { if let i = people.firstIndex(where: { $0.id == id && $0.state == "connected" }) { people[i].card = card; people[i].receivedAt = now } }
    func retainOnline(_ ids: Set<String>) {
        people.removeAll { $0.state == "discovered" && !ids.contains($0.id) }
    }
    func annotate(_ id: String, meters: Int, wants: Bool, selected: Bool) {
        guard let i = people.firstIndex(where: { $0.id == id }) else { return }
        people[i].radiusMeters = meters; people[i].wantsChat = wants; people[i].selectedOnline = selected
    }
    func familiar(_ id: String, peer: String?, name: String?) {
        guard let i = people.firstIndex(where: { $0.id == id && $0.state != "offline" }) else { return }
        people[i].knownPeer = peer; people[i].knownName = name
    }
    func lost(_ id: String) { familiar(id, peer: nil, name: nil); if let i = people.firstIndex(where: { $0.id == id && $0.state == "discovered" }) { people[i].state = "offline" } }
    func stop() {
        for i in people.indices {
            people[i].state = "offline"; people[i].knownName = nil; people[i].knownPeer = nil
            people[i].selectedOnline = false; people[i].wantsChat = false
        }
    }
    func clear() { people.removeAll(); nextNumber = 1 }
    func stateLabel(_ p: SearchPerson) -> String {
        switch p.state { case "discovered": return "Устройство найдено"; case "connecting": return "Проверка подключения"; case "connected": return p.card == nil ? "Ожидаем запрос" : "На связи"; default: return "Нет активной связи; данные могут устареть" }
    }
}
