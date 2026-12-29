import Foundation

struct MatchDetails: Codable, Equatable {
    let feature: String
    let mode: String
    let minutes: Int
    var size: Int { 4 + feature.utf8.count + mode.utf8.count }
    var summary: String {
        [feature, mode, minutes > 0 ? "от \(minutes) мин" : ""].filter { !$0.isEmpty }.map { " · " + $0 }.joined()
    }
    var valid: Bool {
        (0...1440).contains(minutes) && (minutes > 0 || !feature.isEmpty || !mode.isEmpty) && size <= 73 &&
        [feature,mode].allSatisfy { $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) && $0.rangeOfCharacter(from: .controlCharacters) == nil }
    }
    static func labels(_ category: String) -> (String,String) {
        switch category {
        case "activities": return ("Платформа или площадка","Режим игры или формат")
        case "goods": return ("Модель","Характеристика или состояние")
        case "work": return ("Навык","Формат работы")
        case "services": return ("Состав работ","Способ оказания услуги")
        default: return ("Язык общения","Формат встречи")
        }
    }
    static func from(_ feature: String, _ mode: String, _ duration: String) -> MatchDetails? {
        let a = feature.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = mode.trimmingCharacters(in: .whitespacesAndNewlines)
        let d = duration.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty && b.isEmpty && d.isEmpty { return nil }
        let minutes = Int(d) ?? -1
        return MatchDetails(feature: a, mode: b, minutes: d.isEmpty ? 0 : (minutes > 0 ? minutes : -1))
    }
    static func compare(_ a: Card, _ b: Card, _ now: Int64) -> MatchResult? {
        let x = a.confirmed?.details, y = b.confirmed?.details
        if x == nil && y == nil { return nil }
        let names = labels(a.category)
        var missing: String?
        for (name,l,r) in [(names.0, x?.feature ?? "", y?.feature ?? ""), (names.1, x?.mode ?? "", y?.mode ?? "")] {
            if name == names.1 && (l == RequestGuide.any || r == RequestGuide.any) { continue }
            if l.isEmpty != r.isEmpty { missing = name }
            else if name == names.1 && l.lowercased() != r.lowercased() {
                return MatchResult(status:"no_match",reason:"Выбраны разные варианты «\(l)» и «\(r)»")
            }
            else if l.lowercased() != r.lowercased() { return MatchResult(status: "no_match", reason: "Различается условие «\(name)»") }
        }
        let required = max(x?.minutes ?? 0, y?.minutes ?? 0)
        if required > 0 {
            let windows = [a.confirmed,b.confirmed].compactMap { $0 }.filter { $0.timeMode == "window" }
            guard let start = windows.compactMap({$0.timeStart}).max(), let end = windows.compactMap({$0.timeEnd}).min() else {
                return MatchResult(status: "clarify", reason: "Уточните интервал встречи")
            }
            if end - max(now,start) < Int64(required) { return MatchResult(status: "no_match", reason: "Общего времени меньше \(required) мин") }
        }
        return missing.map { MatchResult(status: "clarify", reason: "Уточните условие «\($0)»") }
    }
}
