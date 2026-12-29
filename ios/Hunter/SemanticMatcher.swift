import Foundation

struct MatchResult { let status: String; let reason: String; var matched: Bool { status == "match" } }
enum SemanticMatcher {
    private static let inf: Int64 = 1_000_000_000_000
    private static func normalize(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "\u{00a0}", with: " ") }
    private static func tokens(_ text: String) -> [String] {
        normalize(text).components(separatedBy: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzабвгдежзийклмнопрстуфхцчшщъыьэюя0123456789").inverted).filter { !$0.isEmpty }
    }
    private static func has(_ words: [String], _ pattern: String) -> Bool { pattern.split(separator: " ").allSatisfy { p in words.contains { w in p.hasSuffix("*") ? w.hasPrefix(String(p.dropLast())) : w == String(p) } } }
    private static func any(_ words: [String], _ patterns: [String]) -> Bool { patterns.contains { has(words, $0) } }
    private static func concepts(_ category: String, _ text: String) -> [Concept] {
        let all = SemanticCatalog.concepts.filter { $0.category == category && any(tokens(text), $0.patterns) }
        return all.count > 1 ? all.filter { $0.id != "master" } : all
    }
    struct Budget { let min: Int64; let max: Int64; let unit: String }
    struct Window { let start: Int64; let end: Int64 }
    struct Parsed { let positive: String; let excluded: Set<String>; let time: Window?; let anyTime: Bool; let money: Budget?; let error: String? }
    private static func expanded(_ pattern: String) -> String { pattern.replacingOccurrences(of: #"\b"#, with: "(?:(?<![a-zа-я0-9_])(?=[a-zа-я0-9_])|(?<=[a-zа-я0-9_])(?![a-zа-я0-9_]))") }
    private struct Hit { let range: NSRange; let values: [String] }
    private static func hits(_ pattern: String, _ text: String) -> [Hit] {
        guard let regex = try? NSRegularExpression(pattern: expanded(pattern)) else { return [] }
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).map { m in
            Hit(range: m.range, values: (0..<m.numberOfRanges).map { i in m.range(at: i).location == NSNotFound ? "" : source.substring(with: m.range(at: i)) })
        }
    }
    private static func replace(_ pattern: String, _ text: String, _ with: String = " ") -> String { text.replacingOccurrences(of: expanded(pattern), with: with, options: .regularExpression) }
    private static func remove(_ hit: Hit, _ text: String) -> String { (text as NSString).replacingCharacters(in: hit.range, with: " ") }
    private static func amount(_ s: String) -> Int64? {
        let parts = s.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ",", with: ".").components(separatedBy: ".")
        guard parts.count <= 2, let whole = Int64(parts[0]), whole >= 0, whole <= 999999999 else { return nil }
        var fraction: Int64 = 0
        if parts.count == 2 {
            guard parts[1].count <= 2, let f = Int64(parts[1].padding(toLength: 2, withPad: "0", startingAt: 0)) else { return nil }
            fraction = f
        }
        return whole * 100 + fraction
    }
    static func inspect(_ c: Card) -> Parsed {
        let p = parse(c)
        guard c.confirmed == nil, p.error == nil else { return p }
        return Parsed(positive: p.positive, excluded: p.excluded, time: p.time, anyTime: p.anyTime, money: p.money, error: issue(c, tokens(p.positive)))
    }
    static func detect(_ category: String, _ text: String) -> [Concept] { concepts(category, text) }
    private static func resolved(_ c: Card, _ p: Parsed) -> [Concept] {
        guard let v = c.confirmed else { return concepts(c.category, p.positive) }
        return SemanticCatalog.concepts.filter { $0.category == c.category && $0.id == v.topicId }
    }
    private static func parse(_ c: Card) -> Parsed {
        if let v = c.confirmed {
            let error = v.issues(c.category).first ?? ((1...100000000).contains(c.createdAtMinutes) && (-720...840).contains(c.utcOffsetMinutes) ? nil : "Некорректные дата или часовой пояс")
            return Parsed(positive: v.label(c.category), excluded: Set(v.exclusions), time: v.timeMode == "window" ? Window(start: v.timeStart ?? 0, end: v.timeEnd ?? 0) : nil, anyTime: v.timeMode == "any", money: v.budgetMode == "unspecified" ? nil : Budget(min: v.minKopecks ?? 0, max: v.maxKopecks ?? 0, unit: v.unit), error: error)
        }
        var text = normalize(c.topic); var budget: Budget? = nil; var excluded = Set<String>()
        func fail(_ reason: String) -> Parsed { Parsed(positive: text, excluded: excluded, time: nil, anyTime: false, money: budget, error: reason) }
        if !hits(#"[$€]|\b(?:usd|eur|доллар[а-я]*|евро)\b"#,text).isEmpty { return fail("Поддерживается только RUB; другую валюту нужно уточнить") }

        for chunk in replace(#"[,;!?]|\b(?:а|но|зато)\b"#,text,"\u{001f}").components(separatedBy: "\u{001f}") {
            if let neg = hits(#"\b(?:не(?!\s+(?:дороже|больше|менее)\b)|без|кроме)\b"#,chunk).first {
                let tail = (chunk as NSString).substring(from: NSMaxRange(neg.range))
                if !hits(#"[0-9]|\b(?:сегодня|завтра|послезавтра|утром|днем|вечером|сейчас|руб[а-я]*|бесплатно)\b"#,tail).isEmpty && !concepts(c.category,tail).isEmpty { return fail("Условное отрицание по времени или цене: уточните запрос") }
            }
        }
        let num = #"([0-9]+(?: [0-9]{3})*(?:[.,][0-9]{1,2})?)"#
        let currency = #"(?:руб(?:лей|ля|ль)?\.?|р\.|₽|rub)(?![a-zа-я])"#
        let range = #"(?<![0-9.,-])(?:от\s+)?"# + num + #"\s*(?:до|[-–])\s*"# + num + #"\s*"# + currency
        let single = #"(?<![0-9.,-])(?:(не дороже|не больше|не менее|до|от|бюджет|цена|оплата|ставка|за)\s+)?"# + num + #"\s*"# + currency
        let ranges = hits(range,text); var lo: Int64? = nil; var hi: Int64? = nil
        if ranges.count > 1 { return fail("Укажите один диапазон цены") }
        if let m = ranges.first { lo = amount(m.values[1]); hi = amount(m.values[2]); text = remove(m,text) }
        let singles = hits(single,text)
        if singles.count > 1 || (!ranges.isEmpty && !singles.isEmpty) { return fail("Укажите одну цену или диапазон") }
        if let m = singles.first {
            guard let n = amount(m.values[2]) else { return fail("Некорректная сумма") }
            switch m.values[1] {
            case "от", "не менее": lo = n; hi = inf
            case "до", "не дороже", "не больше", "бюджет": lo = 0; hi = n
            default: lo = c.action == "offer" ? n : 0; hi = n
            }
            text = remove(m,text)
        }
        if !hits(#"\bне\s+бесплатно\b"#,text).isEmpty { return fail("Укажите стоимость вместо 'не бесплатно'") }
        if !hits(#"\bбесплатно\b"#,text).isEmpty {
            if lo != nil { return fail("Одновременно указаны бесплатно и цена") }
            lo = 0; hi = 0; text = replace(#"\bбесплатно\b"#,text)
        }
        let units = [("hour", #"(?:/\s*час|за час|в час)"#), ("shift", #"(?:/\s*смену|за смену)"#), ("month", #"(?:/\s*месяц|за месяц|в месяц)"#), ("day", #"(?:/\s*день|за день)"#), ("total", #"(?:за задачу|за работу|за услугу)"#)]
        let found = units.filter { !hits($0.1 + "(?![а-я])",text).isEmpty }
        if found.count > 1 { return fail("Уточните единицу оплаты") }
        if let l = lo {
            guard let h = hi, l <= h, h <= inf else { return fail("Некорректный диапазон цены") }
            budget = Budget(min: l, max: h, unit: found.first?.0 ?? "total")
        } else if !found.isEmpty || !ranges.isEmpty { return fail("Не удалось определить сумму оплаты") }
        for entry in found { text = replace(entry.1 + "(?![а-я])",text) }
        var positive: [String] = []
        for chunk in replace(#"[,;.!?]|\b(?:а|но|зато)\b"#,text,"\u{001f}").components(separatedBy: "\u{001f}") {
            if chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            if !hits(#"\b(?:не\s+(?:против|только|не)|ни|not|without|нет|нельзя)\b"#,chunk).isEmpty { return fail("Сложное отрицание: уточните запрос") }
            guard let neg = hits(#"\b(?:не|без|кроме)\b"#,chunk).first else { positive.append(chunk); continue }
            let ns = chunk as NSString
            let tail = ns.substring(from: NSMaxRange(neg.range))
            if !hits(#"\b(?:или|либо|не|без|кроме)\b"#,tail).isEmpty { return fail("Уточните область отрицания") }
            let denied = concepts(c.category,tail)
            if denied.isEmpty { return fail("Неясно, что исключено: уточните отрицание") }
            excluded.formUnion(denied.map { $0.id }); positive.append(ns.substring(to: neg.range.location))
        }
        text = positive.joined(separator: " ")
        let anyTime = !hits(#"\bв любое время\b"#,text).isEmpty
        text = replace(#"\bв любое время\b"#,text)
        let dayPattern = #"\b(сегодня|завтра|послезавтра)\b"#
        let days = Set(hits(dayPattern,text).map { $0.values[0] })
        if days.count > 1 { return fail("Укажите один день") }
        let day: Int64 = days.first == "завтра" ? 1 : (days.first == "послезавтра" ? 2 : 0)
        text = replace(dayPattern,text)
        var low: Int64? = nil; var high: Int64? = nil
        let periodPattern = #"\b(утром|днем|вечером)\b"#
        let periods = Set(hits(periodPattern,text).map { $0.values[0] })
        if periods.count > 1 { return fail("Укажите один временной интервал") }
        switch periods.first { case "утром": low = 480; high = 720; case "днем": low = 720; high = 1080; case "вечером": low = 1080; high = 1380; default: break }
        text = replace(periodPattern,text)
        func minute(_ hour: String, _ minutes: String) -> Int64? {
            guard let h = Int64(hour), let m = Int64(minutes.isEmpty ? "0" : minutes), (0...23).contains(h), (0...59).contains(m) else { return nil }
            return h * 60 + m
        }
        let intervals = hits(#"\bс\s+(\d{1,2})(?::(\d{2}))?\s+до\s+(\d{1,2})(?::(\d{2}))?(?![0-9:])"#,text)
        if intervals.count > 1 || (!intervals.isEmpty && low != nil) { return fail("Укажите один временной интервал") }
        if let m = intervals.first {
            guard let l = minute(m.values[1],m.values[2]), let h = minute(m.values[3],m.values[4]) else { return fail("Некорректные часы") }
            low = l; high = h; text = remove(m,text)
        }
        let points = hits(#"\b(до|после|в)\s+(\d{1,2}):(\d{2})(?![0-9:])"#,text)
        if points.count > 1 || (!points.isEmpty && low != nil) { return fail("Укажите один временной интервал") }
        if let m = points.first {
            guard let n = minute(m.values[2],m.values[3]) else { return fail("Некорректные часы") }
            switch m.values[1] { case "до": low = 0; high = n; case "после": low = n; high = 1440; default: low = n; high = n + 1 }
            text = remove(m,text)
        }
        let now = !hits(#"\bсейчас\b"#,text).isEmpty; text = replace(#"\bсейчас\b"#,text)
        let hasTime = !days.isEmpty || low != nil || now
        if anyTime && hasTime { return fail("Время задано противоречиво") }
        if now && (low != nil || day != 0) { return fail("Время 'сейчас' конфликтует с другим интервалом") }
        guard (1...100000000).contains(c.createdAtMinutes), (-720...840).contains(c.utcOffsetMinutes) else { return fail("Некорректные дата или часовой пояс карточки") }
        var window: Window? = nil
        if hasTime {
            if now { window = Window(start: c.createdAtMinutes, end: c.createdAtMinutes + 60) }
            else {
                let l = low ?? 0, h = high ?? 1440
                guard l < h else { return fail("Обратный или ночной интервал: уточните время") }
                let offset = Int64(c.utcOffsetMinutes)
                let midnight = ((c.createdAtMinutes + offset) / 1440 + day) * 1440 - offset
                window = Window(start: max(midnight + l,c.createdAtMinutes), end: midnight + h)
            }
        }
        if !hits(#"[0-9]|[$€₽]|\b(?:руб[а-я]*|платн[а-я]*|бесплат[а-я]*|вчера|ночью|послезавтрашн[а-я]*|понедельник|вторник|среду|четверг|пятницу|субботу|воскресенье)\b"#,text).isEmpty { return fail("Не удалось разобрать время, цену или числовые характеристики") }
        return Parsed(positive: text, excluded: excluded, time: window, anyTime: anyTime, money: budget, error: nil)
    }
    private static func issue(_ c: Card, _ words: [String]) -> String? {
        if any(words,["аренд*","одолж*","напрокат","обмен*","отдам"]) { return "Аренда, обмен и передача бесплатно пока требуют уточнения" }
        let buy = any(words,["куплю","купить","покупаю"])
        let sell = any(words,["продам","продать","продаю"])
        if (buy || sell) && c.category != "goods" { return "Текст относится к покупке или продаже: проверьте категорию" }
        if c.category == "goods" && ((buy && c.action != "need") || (sell && c.action != "offer")) { return "Текст противоречит выбранному намерению Ищу/Предлагаю" }
        if c.category == "services" {
            let need = any(words,["нужен","нужна","нужно","нужны","ищу","помогите","сломал*"])
            let offer = any(words,["ремонтирую","чиню","настраиваю","фотографирую","убираю","преподаю","обучаю"])
            if (need && c.action != "need") || (offer && c.action != "offer") { return "Текст противоречит выбранному намерению Ищу/Предлагаю" }
        }
        if c.category == "work" {
            let need = any(words,["найму","ищу исполнител*","нужен помощник*","нужны сотрудник*"])
            let offer = any(words,["ищу работу","ищу подработку","готов работать","могу работать","предлагаю навык*"])
            if (need && c.action != "need") || (offer && c.action != "offer") { return "Текст противоречит роли: нужен исполнитель или предлагаю навыки" }
        }
        if any(words,["или","либо","только","новый","новую","новое","б у","быстр*","медлен*","примерно","около","через","недел*","выходн*","полдень","полночь","часов","минут*"]) { return "Уточните альтернативы или характеристики" }
        return nil
    }

    static func compare(_ a: Card, _ b: Card, nowMinutes: Int64? = nil) -> MatchResult {
        func result(_ s: String,_ r: String) -> MatchResult { MatchResult(status: s,reason: r) }
        guard a.valid && b.valid else { return result("no_match","Некорректная карточка") }
        if a.confirmed?.laterStart != nil || b.confirmed?.laterStart != nil {
            func choices(_ c: Card) -> [Card] {
                guard var r = c.confirmed, let start = r.laterStart, let end = r.laterEnd else { return [c] }
                func make(_ value: ConfirmedRequest) -> Card {
                    Card(category: c.category, action: c.action, topic: c.topic, matcherVersion: c.matcherVersion,
                         createdAtMinutes: c.createdAtMinutes, utcOffsetMinutes: c.utcOffsetMinutes, confirmed: value)
                }
                r.laterStart = nil; r.laterEnd = nil
                let first = make(r)
                r.timeStart = start; r.timeEnd = end
                return [first,make(r)]
            }
            let outcomes = choices(a).flatMap { x in choices(b).map { y in compare(x,y,nowMinutes: nowMinutes) } }
            return outcomes.first { $0.matched } ?? outcomes.first { $0.status == "clarify" } ?? outcomes[outcomes.count-1]
        }
        guard a.matcherVersion == SemanticCatalog.version && b.matcherVersion == SemanticCatalog.version else { return result("clarify","Обновите оба приложения: версии смыслового поиска различаются") }
        guard a.category == b.category else { return result("no_match","Разные категории") }
        guard (a.action == "together" ? b.action == a.action : a.action != b.action) else { return result("no_match","Намерения несовместимы") }
        let ap = parse(a), bp = parse(b)
        if let error = ap.error { return result("clarify",error) }; if let error = bp.error { return result("clarify",error) }
        let ac = resolved(a,ap), bc = resolved(b,bp)
        if ac.contains(where: { bp.excluded.contains($0.id) }) || bc.contains(where: { ap.excluded.contains($0.id) }) { return result("no_match","Тема исключена отрицанием: предложение не подходит") }
        if ac.contains(where: { ap.excluded.contains($0.id) }) || bc.contains(where: { bp.excluded.contains($0.id) }) { return result("clarify","В запросе одна тема одновременно нужна и исключена") }
        if a.confirmed == nil, let error = issue(a,tokens(ap.positive)) { return result("clarify",error) }; if b.confirmed == nil, let error = issue(b,tokens(bp.positive)) { return result("clarify",error) }
        if ac.count > 1 || bc.count > 1 { return result("clarify","Распознано несколько тем. Оставьте одну") }
        if tokens(ap.positive).isEmpty || tokens(bp.positive).isEmpty { return result("clarify","Укажите желаемую тему, а не только исключения") }
        let label: String
        if ac.count == 1 && bc.count == 1 {
            if ac[0].id != bc[0].id {
                return (ac[0].id == "master" || bc[0].id == "master") ? result("clarify","Уточните специальность мастера") : result("no_match","Разные темы: \(ac[0].label) / \(bc[0].label)")
            }
            label = "Совпадение по смыслу: \(ac[0].label)"
        } else if tokens(ap.positive) == tokens(bp.positive) { label = "Текст тем совпадает" }
        else { return result("clarify","Смысл пока не распознан. Уточните тему") }
        let now = max(nowMinutes ?? 0,max(a.createdAtMinutes,b.createdAtMinutes))
        if let detail = MatchDetails.compare(a,b,now) { return detail }
        if let w = ap.time, w.end <= now { return result("no_match","Указанное время уже прошло") }
        if let w = bp.time, w.end <= now { return result("no_match","Указанное время уже прошло") }
        if let aw = ap.time, let bw = bp.time, max(now,max(aw.start,bw.start)) >= min(aw.end,bw.end) { return result("no_match","Временные интервалы не пересекаются") }
        if (ap.time != nil && bp.time == nil && !bp.anyTime) || (bp.time != nil && ap.time == nil && !ap.anyTime) { return result("clarify","Вторая сторона не указала время; подтвердите доступность") }
        if (ap.money == nil) != (bp.money == nil) { return result("clarify","Вторая сторона не указала цену или бюджет") }
        if let am = ap.money, let bm = bp.money {
            if am.unit != bm.unit { return result("clarify","Разные единицы оплаты: сравните цену за час, смену или всю задачу") }
            if max(am.min,bm.min) > min(am.max,bm.max) { return result("no_match","Цена и бюджет несовместимы") }
            if ["services","goods"].contains(a.category) {
                let request = a.action == "need" ? am : bm, offer = a.action == "offer" ? am : bm
                if offer.min < request.min || offer.max > request.max { return result("clarify","Диапазон предложения частично подходит. Нужна окончательная цена") }
            }
        }
        return result("match",label + ". " + ((ap.time != nil || bp.time != nil) ? "Время совместимо. " : "") + (ap.money != nil ? "Бюджет совместим. " : "") + "Намерения совместимы")
    }
}
