import Foundation

/// Only measures foreground time spent waiting for discovery callbacks.
/// Public previews, chat invitations and connection consent use independent clocks.
struct DiscoveryWait {
    private var start: TimeInterval
    private var pausedAt: TimeInterval?
    init(now: TimeInterval, active: Bool) {
        start = now
        pausedAt = active ? nil : now
    }
    var active: Bool { pausedAt == nil }
    mutating func setActive(_ value: Bool, now: TimeInterval) {
        guard active != value else { return }
        if let pause = pausedAt {
            start += max(0, now - pause)
            pausedAt = nil
        } else {
            pausedAt = now
        }
    }
    func elapsed(_ now: TimeInterval) -> TimeInterval { max(0, (pausedAt ?? now) - start) }
}

/// Keep the service filter and the peripheral role intact. Renew at most once
/// after a silent start or the last failed connection. A stopped scanner
/// gets two bounded recovery attempts.
struct StreetScanHealth {
    enum Step { case wait, restart, paused, resumed, failed }
    private var next: TimeInterval
    private var silentUntil: TimeInterval?
    private var stoppedRetries = 0
    private var paused = false
    private var reportedSignal = false

    init(start: TimeInterval) {
        next = start + 2
        silentUntil = start + 20
    }
    mutating func signal(scanning: Bool) -> Bool {
        // A live advertisement can prove recovery between watchdog ticks.
        // Keep the five-second restart spacing and ignore delayed callbacks
        // from a stopped scan when counting consecutive failed attempts.
        if scanning && !paused { stoppedRetries = 0 }
        if scanning { silentUntil = nil }
        guard !reportedSignal else { return false }
        reportedSignal = true
        return true
    }
    mutating func lostLastLink(at now: TimeInterval) {
        // A new connection requires a fresh advertisement. A signal received
        // before disconnect cannot prove that the scanner still works.
        silentUntil = now + 20
    }
    mutating func returnedToForeground(at now: TimeInterval) {
        // Background silence and coalescing are expected on iOS. Use a fresh
        // observation period without discarding the bounded retry counter.
        next = now + 2
        silentUntil = now + 20
    }
    mutating func step(_ now: TimeInterval, scanning: Bool, hasLinks: Bool) -> Step {
        // An open GATT connection does not imply the scanner is still running.
        // Never tear one down solely because scanning has stopped.
        if scanning && paused {
            paused = false
            stoppedRetries = 0
            next = now + 5
            return .resumed
        }
        guard now >= next else { return .wait }
        if !scanning {
            if stoppedRetries >= 2 {
                guard hasLinks else { return .failed }
                guard !paused else { return .wait }
                paused = true
                return .paused
            }
            stoppedRetries += 1
        } else {
            stoppedRetries = 0
            guard !hasLinks, let deadline = silentUntil, now >= deadline else { return .wait }
            silentUntil = .infinity
        }
        next = now + 5
        return .restart
    }
}

/// Registration precedes advertising. A healthy scanner does not prove that
/// the peripheral manager finished installing its local GATT attributes.
struct StreetServiceRegistration {
    enum Step { case wait, retry, registered, failed }
    private var deadline: TimeInterval?
    private var retried = false

    mutating func begin(at now: TimeInterval) {
        deadline = now + 12
    }

    mutating func returnedToForeground(at now: TimeInterval) {
        // A system registration callback can already be waiting on the main queue.
        if let deadline { self.deadline = max(deadline, now + 2) }
    }

    /// Only a positive registration callback may advance to advertising.
    /// A timeout and a negative callback share the same single retry budget.
    mutating func step(_ now: TimeInterval, result: Bool? = nil) -> Step {
        guard let deadline, result != nil || now >= deadline else { return .wait }
        self.deadline = nil
        if result == true { return .registered }
        guard !retried else { return .failed }
        retried = true
        return .retry
    }
}

/// A GATT service and subscribed centrals can remain usable when the
/// advertisement stops. Recover the advertisement without removing either.
struct StreetPublicationHealth {
    enum Step { case wait, restart, paused, resumed, failed }
    private var next: TimeInterval
    private var attempts = 0
    private var paused = false
    private var startupFailed = false

    init(start: TimeInterval) { next = start + 5 }

    // Remember a negative callback even if the screen locks before the
    // normal watchdog tick. Silence alone is expected while suspended.
    mutating func recordStartupFailure() { startupFailed = true }

    mutating func returnedToForeground(at now: TimeInterval) {
        next = max(next, now + 2)
    }

    mutating func step(_ now: TimeInterval, advertising: Bool, hasLinks: Bool, background: Bool = false) -> Step {
        if advertising {
            startupFailed = false
            guard attempts > 0 else { return .wait }
            attempts = 0
            paused = false
            next = now + 5
            return .resumed
        }
        // While locked, spend at most one retry per confirmed error, using
        // the same two-attempt budget as the foreground watchdog.
        guard (background ? startupFailed : now >= next) else { return .wait }
        startupFailed = false
        if attempts < 2 {
            attempts += 1
            next = now + 5
            return .restart
        }
        guard hasLinks else { return .failed }
        guard !paused else { return .wait }
        paused = true
        return .paused
    }
}

/// Fixed events only; never records request text, endpoint IDs or messages.
final class DiscoveryDiagnostics {
    enum Event: String {
        case signal, bleAttempt, bleConnected, bleService, bleRestart, blePaused, bleResumed
        case bleServiceRediscovery, bleSubscriptionFailed
        case bleInbound, bleOutbound, blePreviewReceived, bleRouteSelected, bleEarlyWrite, bleProbe
        case bleBackground, bleForeground, bleBackgroundDiscovery
        case bleServiceRetry, bleServiceRegistered, blePublicationRestart, blePublicationPaused, blePublicationResumed
        case published, scanning, publicationFailed, discoveryFailed, checking, waitingPermission
        case invalidQuery, starting, active, startFailed, subscribed, found, accepted, rejected, match, noMatch
        case clarify, hiddenOrCapacity, lost, connecting, localConsent, connected, stopped
        case preparing, prepared, inactive, resumed, slowStartup, autoRefresh, manualRefresh, refreshed, refreshFailed, refreshTimeout
    }
    private(set) var stage = "Не запущено"
    private(set) var counts: [Event: Int] = [:]
    private(set) var events: [String] = []
    private(set) var reasons: [PreviewProblem: Int] = [:]
    func reject(_ reason: PreviewProblem) { reasons[reason, default: 0] += 1; record(.rejected) }
    private var since: TimeInterval = 0
    private let clock: () -> TimeInterval
    init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) { self.clock = clock }
    private var bluetoothOnly = false
    private var lastServiceEvent: Event?
    func begin(bluetoothOnly: Bool = false) {
        self.bluetoothOnly = bluetoothOnly
        lastServiceEvent = nil
        counts = [:]; reasons = [:]; events = []; since = clock(); record(.checking)
    }
    func record(_ event: Event, code: Int? = nil) {
        switch event {
        case .checking: stage = "Проверка условий запуска"
        case .preparing: stage = "Проверяем локальную сеть и Bluetooth"
        case .prepared: stage = "Подготовка завершена"
        case .waitingPermission: stage = "Нужны разрешения"
        case .bleAttempt, .bleConnected, .bleService, .bleServiceRediscovery, .bleSubscriptionFailed:
            lastServiceEvent = event
        case .invalidQuery: stage = "Проверьте запрос и согласие на публикацию"
        case .starting: stage = bluetoothOnly ? "Запускаем Bluetooth" : "Ожидаем ответ Nearby"
        case .active:
            if stage == "Ожидаем ответ Nearby" { stage = "Nearby подтвердил запуск" }
            if stage == "Запускаем Bluetooth" { stage = "Bluetooth готов. Ищем людей рядом" }
        case .autoRefresh, .manualRefresh: stage = "Обновляем поиск"
        case .refreshed: if stage == "Обновляем поиск" { stage = "Поиск обновлён" }
        case .refreshFailed, .refreshTimeout: stage = "Не удалось обновить поиск"
        case .startFailed: stage = bluetoothOnly ? "Ошибка Bluetooth" : "Ошибка запуска Nearby"
        case .connecting: stage = "Ожидаем согласие на подключение"
        case .connected: stage = "Соединение подтверждено"
        case .stopped: if !["Ошибка запуска Nearby", "Ошибка Bluetooth", "Не удалось обновить поиск"].contains(stage) { stage = "Остановлено" }
        default: break
        }
        counts[event, default: 0] += 1
        if events.count == 64 { events.removeFirst() }
        events.append("+" + String(Int(max(0, clock() - since) * 1000)) + "ms " + event.rawValue + (code.map { " code=\($0)" } ?? ""))
    }
    var pairProgress: String? {
        guard bluetoothOnly, counts[.accepted] == nil else { return nil }
        if let reason = reasons.keys.sorted(by: { $0.rawValue < $1.rawValue }).first {
            return "Карточка отклонена. " + reason.label
        }
        if counts[.blePreviewReceived] != nil && counts[.bleRouteSelected] == nil {
            return "Карточка получена. Согласуем общий канал Bluetooth."
        }
        if counts[.subscribed] != nil || counts[.signal] != nil || lastServiceEvent != nil {
            return discoverySummary
        }
        return nil
    }
    var discoverySummary: String {
        let found = counts[.found, default: 0]
        let accepted = counts[.accepted, default: 0]
        let matches = counts[.match, default: 0]
        if bluetoothOnly {
            if counts[.startFailed] != nil { return "Проверьте Bluetooth и доступ приложения к нему." }
            if stage == "Остановлено" { return "Сеанс завершён. Ниже приведены события последнего поиска." }
            if counts[.subscribed] == nil {
                switch lastServiceEvent {
                case .bleServiceRediscovery:
                    return "Служба Bluetooth на втором телефоне изменилась. Проверяем её повторно."
                case .bleSubscriptionFailed:
                    return "Телефон ответил, но подписка на сообщения не удалась. Оставьте поиск открытым на обоих устройствах."
                case .bleService:
                    return "Служба Bluetooth найдена. Подписка на сообщения пока не подтверждена."
                case .bleConnected:
                    return "Устройство ответило. Проверяем службу Bluetooth."
                default: break
                }
                if counts[.signal] != nil { return "Сигнал приложения получен. Служебное соединение пока не открыто." }
                return "Служебных соединений Bluetooth пока нет."
            }
            if found == 0 { return "Было соединение Bluetooth. Публичная карточка ещё не получена." }
        }
        if counts[.startFailed] != nil { return "Nearby не подтвердил запуск обоих каналов." }
        if found == 0 { return "Объявлений Nearby пока не получено." }
        if accepted == 0 { return "Объявления получены, но карточки не прошли проверку. См. причины отклонения." }
        if matches == 0 { return "Карточки получены. Проверьте категорию, намерения, время и бюджет." }
        return "За этот запуск получены подходящие карточки. Число событий не равно числу людей рядом."
    }
    var report: String {
        let countRows = counts.keys.sorted { $0.rawValue < $1.rawValue }.map {
            "\($0.rawValue): \(counts[$0, default: 0])"
        }
        let reasonRows = reasons.keys.sorted { $0.rawValue < $1.rawValue }.map {
            "\($0.rawValue): \(reasons[$0, default: 0]) — \($0.label)"
        }
        return [
            "WI FI охотник — диагностика", "Публикация и поиск", stage, discoverySummary,
            "Счётчики событий (не уникальных людей):", countRows.joined(separator: "\n"),
            "Причины отклонения:", reasonRows.joined(separator: "\n"),
            "Последние события (до 64):", events.joined(separator: "\n"),
            bluetoothOnly ? "Поиск работает автоматически по Bluetooth. Проверьте разрешения и запуск поиска на обоих телефонах. В фоне обнаружение может занять больше времени. Для подтверждения откройте приложение." :
                "Подключите оба телефона к одной обычной сети Wi-Fi. Разрешите приложению доступ к локальной сети и Bluetooth в настройках iPhone. Оставьте приложения на экране.",
            "Запросы, сообщения и идентификаторы участников в журнал не записываются."
        ].joined(separator: "\n")
    }
}
