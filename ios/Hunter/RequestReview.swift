import Foundation

struct ConfirmedRequest: Codable, Equatable {
    var topicId: String
    var customTopic = ""
    var timeMode: String
    var timeStart: Int64? = nil
    var timeEnd: Int64? = nil
    var budgetMode: String
    var minKopecks: Int64? = nil
    var maxKopecks: Int64? = nil
    var unit = "total"
    var currency = "RUB"
    var exclusions: [String] = []
    var details: MatchDetails? = nil
    var laterStart: Int64? = nil
    var laterEnd: Int64? = nil
    static let inf: Int64 = 1_000_000_000_000
    func issues(_ category: String, now: Int64? = nil) -> [String] {
        var errors: [String] = []
        if laterStart != nil || laterEnd != nil {
            if timeMode == "window", let laterStart, let laterEnd, let timeEnd,
               (1...100000000).contains(laterStart), (1...100000000).contains(laterEnd),
               laterStart >= timeEnd, laterEnd-laterStart >= Int64(max(1,details?.minutes ?? 0)) {
                if let now, laterEnd - now < Int64(details?.minutes ?? 0) { errors.append("Осталось недостаточно времени") }
            } else { errors.append("Второй интервал должен начинаться после первого и иметь достаточную длительность") }
            if (details?.size ?? 4) + 8 + customTopic.utf8.count > 73 { errors.append("Сократите тему или дополнительные условия") }
        }
        let reference: Int64 = laterEnd == nil ? (now ?? 0) : 0
        if let details {
            if !details.valid || details.size + customTopic.utf8.count > 73 { errors.append("Сократите условия до 69 байт вместе с темой или укажите от 1 до 1440 минут") }
            if details.minutes > 0 {
                if timeMode != "window" || !(1...100000000).contains(timeEnd ?? 0) || (timeEnd ?? 0) < max(timeStart ?? 0,reference) || (timeEnd ?? 0) - max(timeStart ?? 0,reference) < Int64(details.minutes) {
                    errors.append("Укажите достаточный интервал для выбранной длительности")
                }
            }
        }
        let ids = SemanticCatalog.concepts.filter { $0.category == category }.map { $0.id }
        if topicId == "custom", customTopic.utf8.count > 73 { errors.append("Своя тема не помещается в публикацию: максимум 73 байта UTF-8. Сократите текст") }
        if topicId == "custom" {
            if customTopic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || customTopic.utf16.count > 80 || customTopic.range(of: "[a-zA-Zа-яА-ЯёЁ]", options: .regularExpression) == nil { errors.append("Какова тема запроса? Введите текст до 80 символов") }
        } else if !ids.contains(topicId) || !customTopic.isEmpty { errors.append("Выберите тему из своей категории") }
        if topicId == "custom" && !SemanticMatcher.detect(category, customTopic).isEmpty { errors.append("Для известной темы выберите вариант из списка, чтобы учитывать исключения") }
        if !["unspecified", "any", "window"].contains(timeMode) { errors.append("Когда вы доступны? Выберите вариант времени") }
        if timeMode == "window" {
            if let a = timeStart, let b = timeEnd, (1...100000000).contains(a), (1...100000000).contains(b), a < b {
                if let now, (laterEnd ?? b) <= now { errors.append("Этот интервал уже прошёл. Выберите другое время") }
            } else { errors.append("Укажите начало и конец: конец должен быть позже начала") }
        } else if timeStart != nil || timeEnd != nil { errors.append("Лишние значения времени") }
        if !["total", "hour", "shift", "day", "month"].contains(unit) || currency != "RUB" { errors.append("Поддерживаются RUB и известные единицы оплаты") }
        if budgetMode == "unspecified" {
            if minKopecks != nil || maxKopecks != nil { errors.append("Неуказанный бюджет не должен содержать сумму") }
        } else if let lo = minKopecks, let hi = maxKopecks, lo >= 0, hi <= Self.inf, lo <= hi {
            switch budgetMode {
            case "free": if lo != 0 || hi != 0 { errors.append("Бесплатно означает 0 рублей") }
            case "exact": if lo != hi || hi >= Self.inf { errors.append("Укажите одну конкретную цену") }
            case "max": if lo != 0 || hi >= Self.inf { errors.append("Укажите верхнюю границу бюджета") }
            case "min": if hi != Self.inf || lo >= Self.inf { errors.append("Укажите нижнюю границу цены") }
            case "range": if hi >= Self.inf { errors.append("Укажите конечный диапазон") }
            default: errors.append("Какой бюджет или цена? Выберите вариант")
            }
        } else { errors.append("Какой бюджет или цена? Укажите корректные суммы: максимум не меньше минимума") }
        if exclusions.count > 5 || Set(exclusions).count != exclusions.count || exclusions.contains(where: { !ids.contains($0) }) { errors.append("Выберите не более 5 исключений из своей категории") }
        if exclusions.contains(topicId) { errors.append("Желаемая тема одновременно исключена. Измените тему или исключения") }
        return errors
    }
    func label(_ category: String) -> String { topicId == "custom" ? customTopic : SemanticCatalog.concepts.first { $0.category == category && $0.id == topicId }?.label ?? "Тема не выбрана" }
    static func unitLabel(_ unit: String) -> String {
        switch unit { case "hour": return "за час"; case "shift": return "за смену"; case "day": return "за день"; case "month": return "за месяц"; default: return "за всю задачу / вещь" }
    }
    func summary(_ category: String, offset: Int) -> String {
        let alternative: String
        if let laterStart, let laterEnd {
            alternative = " · или " + RequestDraft.format(laterStart,offset) + " — " + RequestDraft.format(laterEnd,offset)
        } else { alternative = "" }
        let time: String
        switch timeMode { case "any": time = "в любое время"; case "window": time = "\(RequestDraft.format(timeStart ?? 0, offset)) — \(RequestDraft.format(timeEnd ?? 0, offset))"; default: time = "время не указано" }
        let money: String
        switch budgetMode {
        case "free": money = "бесплатно"
        case "exact": money = "\(RequestDraft.money(minKopecks ?? 0)) RUB"
        case "max": money = "до \(RequestDraft.money(maxKopecks ?? 0)) RUB"
        case "min": money = "от \(RequestDraft.money(minKopecks ?? 0)) RUB"
        case "range": money = "\(RequestDraft.money(minKopecks ?? 0))–\(RequestDraft.money(maxKopecks ?? 0)) RUB"
        default: money = "бюджет не указан"
        }
        let names = exclusions.compactMap { id in SemanticCatalog.concepts.first { $0.category == category && $0.id == id }?.label }
        return "\(label(category)); \(time); \(money)\(budgetMode == "unspecified" ? "" : " (\(Self.unitLabel(unit)))"); исключения: \(names.isEmpty ? "нет" : names.joined(separator: ", "))" + (details?.summary ?? "") + alternative
    }
}
struct RequestDraft {
    let source: Card
    var topicId = ""
    var customTopic = ""
    var timeMode = "unresolved"
    var startText = ""
    var endText = ""
    var budgetMode = "unresolved"
    var minimum = ""
    var maximum = ""
    var unit = "total"
    var exclusions = Set<String>()
    var recognitionNote = ""
    var reviewed = false
    var allowGeneralMaster = false
    var feature = ""
    var mode = ""
    var duration = ""
    var laterFrom = ""
    var laterTo = ""
    func selection() -> ConfirmedRequest {
        let lo: Int64?, hi: Int64?
        switch budgetMode { case "free", "max": lo = 0; case "exact", "min", "range": lo = Self.amount(minimum); default: lo = nil }
        switch budgetMode { case "free": hi = 0; case "exact": hi = lo; case "max", "range": hi = Self.amount(maximum); case "min": hi = ConfirmedRequest.inf; default: hi = nil }
        func optionalTime(_ value: String) -> Int64? {
            guard timeMode == "window", !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return Self.date(value, source.utcOffsetMinutes) ?? -1
        }
        return ConfirmedRequest(topicId: topicId, customTopic: topicId == "custom" ? customTopic.trimmingCharacters(in: .whitespacesAndNewlines) : "", timeMode: timeMode,
            timeStart: timeMode == "window" ? Self.date(startText, source.utcOffsetMinutes) : nil, timeEnd: timeMode == "window" ? Self.date(endText, source.utcOffsetMinutes) : nil,
            budgetMode: budgetMode, minKopecks: lo, maxKopecks: hi, unit: budgetMode == "unspecified" ? "total" : unit, exclusions: exclusions.sorted(), details: MatchDetails.from(feature,mode,duration), laterStart: optionalTime(laterFrom), laterEnd: optionalTime(laterTo))
    }
    func questions(now: Int64 = Int64(Date().timeIntervalSince1970 / 60)) -> [String] {
        var errors: [String] = []
        if !source.valid || source.topic.utf16.count > 200 { errors.append("Исправьте исходный запрос и выбранное намерение (до 200 символов)") }
        if !(1...100000000).contains(source.createdAtMinutes) || !(-720...840).contains(source.utcOffsetMinutes) { errors.append("Некорректные дата или часовой пояс") }
        errors += selection().issues(source.category, now: now)
        if topicId == "master" && !allowGeneralMaster { errors.append("Какой мастер нужен? Выберите специальность или подтвердите общий запрос") }
        if !reviewed { errors.append("Проверьте все поля и отметьте, что они отражают ваши условия") }
        return errors
    }
    func confirm(now: Int64 = Int64(Date().timeIntervalSince1970 / 60)) -> Card? {
        guard questions(now: now).isEmpty else { return nil }
        let value = selection()
        return Card(category: source.category, action: source.action, topic: value.summary(source.category, offset: source.utcOffsetMinutes), createdAtMinutes: source.createdAtMinutes, utcOffsetMinutes: source.utcOffsetMinutes, confirmed: value)
    }
    private static func formatter(_ offset: Int) -> DateFormatter {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(secondsFromGMT: offset * 60); f.dateFormat = "yyyy-MM-dd HH:mm"; f.isLenient = false; return f
    }
    static func format(_ minutes: Int64, _ offset: Int) -> String { guard (1...100000000).contains(minutes), (-720...840).contains(offset) else { return "" }; return formatter(offset).string(from: Date(timeIntervalSince1970: Double(minutes) * 60)) }
    static func date(_ text: String, _ offset: Int) -> Int64? {
        guard (-720...840).contains(offset) else { return nil }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines), f = formatter(offset)
        guard let d = f.date(from: t), f.string(from: d) == t else { return nil }; return Int64(d.timeIntervalSince1970 / 60)
    }
    static func money(_ value: Int64) -> String { "\(value / 100)" + (value % 100 == 0 ? "" : String(format: ".%02lld", value % 100)) }
    static func amount(_ text: String) -> Int64? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\u{00a0}", with: "").replacingOccurrences(of: ",", with: ".")
        guard t.range(of: #"^[0-9]{1,9}(?:\.[0-9]{1,2})?$"#, options: .regularExpression) != nil else { return nil }
        let parts = t.components(separatedBy: ".")
        guard let whole = Int64(parts[0]) else { return nil }
        return whole * 100 + (parts.count == 2 ? Int64(parts[1].padding(toLength: 2, withPad: "0", startingAt: 0)) ?? 0 : 0)
    }
    static func prepare(_ source: Card) -> RequestDraft {
        let p = SemanticMatcher.inspect(source)
        let ids = p.error == nil ? SemanticMatcher.detect(source.category, p.positive) : []
        var d = RequestDraft(source: source)
        d.topicId = ids.count == 1 ? ids[0].id : ""
        d.timeMode = p.time != nil ? "window" : p.anyTime ? "any" : "unresolved"
        d.startText = format(p.time?.start ?? source.createdAtMinutes, source.utcOffsetMinutes)
        d.endText = format(p.time?.end ?? source.createdAtMinutes + 60, source.utcOffsetMinutes)
        if let m = p.money {
            d.budgetMode = m.min == 0 && m.max == 0 ? "free" : m.min == m.max ? "exact" : m.max == ConfirmedRequest.inf ? "min" : m.min == 0 ? "max" : "range"
            d.minimum = money(m.min); d.maximum = m.max < ConfirmedRequest.inf ? money(m.max) : ""; d.unit = m.unit
        }
        d.exclusions = p.excluded
        d.recognitionNote = p.error ?? (ids.isEmpty ? "Желаемая тема не распознана. Выберите тему вручную" : ids.count > 1 ? "Распознано несколько тем. Выберите одну" : "Распознанные значения заполнены. Проверьте их перед поиском")
        return d
    }
}

extension RequestDraft {
    mutating func pickTime(_ key:String, now:Int64 = Int64(Date().timeIntervalSince1970/60)) {
        timeMode=key=="any" ? "any":"window"
        guard ["now","today","tomorrow"].contains(key) else {return}
        let offset=Int64(source.utcOffsetMinutes)
        let midnight=(now+offset)/1440*1440-offset+1440
        startText=Self.format(key=="tomorrow" ? midnight : now,source.utcOffsetMinutes)
        endText=Self.format(key=="now" ? now+60 : key=="today" ? midnight : midnight+1440,source.utcOffsetMinutes)
    }
}

extension RequestDraft {
    private func preset(_ label:String) -> (String,String,String)? {
        guard let n=RequestGuide.priceAmount(topicId,source.category,source.action,label) else {return nil}
        return (source.action=="need" ? "max":"exact", String(n), RequestGuide.priceUnit(topicId,source.category))
    }
    mutating func pickPrice(_ label:String) {
        guard let (type,sum,basis)=preset(label) else {return}
        budgetMode=type
        minimum=type=="exact" ? sum : ""
        maximum=type=="max" ? sum : ""
        unit=basis
        reviewed=false
    }
    func priceSelected(_ label:String) -> Bool {
        guard let (type,sum,basis)=preset(label), budgetMode==type, unit==basis else {return false}
        return Self.amount(type=="max" ? maximum:minimum)==Self.amount(sum)
    }
}
