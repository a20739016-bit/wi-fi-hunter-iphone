import Foundation
import Combine
import UIKit
import UserNotifications
import CoreBluetooth
import NearbyConnections

// Nearby delegates use the main queue. Keep all UI/session mutations on that queue.
final class NearbyModel: NSObject, ObservableObject {
    let meet = MeetingRadar()
    var counterpart: SearchPerson? {
        guard connected else { return nil }
        return results.people.first { activeResult($0.id) && $0.state == "connected" }
    }
    func beginMeeting(geoEnabled:Bool=false) {
        guard !byRadius, connected, session?.remote != nil, counterpart != nil, !geoEnabled || street == nil else { return }
        meet.begin(geoEnabled: geoEnabled, street: street != nil)
    }
    let diagnostics = DiscoveryDiagnostics()
    var needsBluetoothSettings: Bool { CBManager.authorization == .denied }
    private var bluetoothAccess: String {
        switch CBManager.authorization {
        case .allowedAlways: return "разрешён"
        case .denied: return "запрещён для приложения"
        case .restricted: return "ограничен системой"
        case .notDetermined: return "ответ ещё не получен"
        @unknown default: return "неизвестен"
        }
    }
    private var bluetoothHint: String? {
        switch CBManager.authorization {
        case .denied: return "Bluetooth запрещён для приложения. Разрешите его в настройках iPhone."
        case .restricted: return "Система ограничивает доступ к Bluetooth."
        default: return nil
        }
    }
    private var networkHint: String {
        let wifi = "Подключите оба телефона к одной обычной сети Wi-Fi без изоляции устройств. На iPhone откройте «Настройки» → «Конфиденциальность и безопасность» → «Локальная сеть» и разрешите доступ приложению."
        return wifi + " " + (bluetoothHint ?? "Проверьте Bluetooth на обоих телефонах.")
    }
    var diagnosticReport: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "неизвестна"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return [diagnostics.report, preparationReport, "Доступ к Bluetooth — " + bluetoothAccess,
                "iOS " + UIDevice.current.systemVersion, "Версия приложения: " + version + " (" + build + ")",
                "Режим последнего поиска: " + searchMode,
                "Время UTC: " + ISO8601DateFormatter().string(from: Date())].joined(separator: "\n")
    }
    @Published var internet = false {
        didSet { if !running && oldValue != internet { publicDisclosure = false } }
    }
    @Published var radius = 1000 {
        didSet { if !running && oldValue != radius { publicDisclosure = false } }
    }
    @Published var recognizeContacts = false
    var byRadius: Bool { internet && !checkingPair }
    var radiusText: String { RadiusExchange.label(radius) }
    @Published var radiusBackground = false {
        didSet { if !running && oldValue != radiusBackground { publicDisclosure = false } }
    }
    var watching: Bool { byRadius && radiusBackground }
    @Published private(set) var watchReady = false
    @Published private(set) var leavingWatch = false
    @Published private(set) var watchAlerts = false
    private var alertLink = RadiusAlertLink()
    var waitingForNetwork: Bool { byRadius && running && !onlineNetwork }
    @Published var bellReady = RadiusStorage.bell != nil
    @Published var bellMessage = ""
    @Published var bellBusy = false
    @Published var showBellSetup = false
    private var leaveInFlight = false
    private var nextLeave: TimeInterval = 0
    var radiusConsent: String {
        let term = watching ? "Искать и при блокировке до «Стоп», взаимного выбора или конца указанного времени. Без срока запрос останется на сервере до отключения." :
            "Искать до 15 минут. Стоп или сворачивание завершат поиск."
        return "До \(radiusText). Разрешаю передать серверу запрос и одну округлённую точку. Подходящие участники увидят условия и диапазон расстояния. " + term
    }
    private var currentPublication: Data {
        guard watching else { return publicData }
        return RadiusTicket.display(publicData, Int64(Date().timeIntervalSince1970 / 60))
    }
    // Called at launch and on foregrounding. Never re-take a location, re-join,
    // re-send an invitation or inherit a chat approval from an earlier scene.
    func resumeRadius() {
        guard !running, !inBackground, UIApplication.shared.applicationState == .active,
              let saved = RadiusTicket.read() else { return }
        if saved.ending { leaveWatch(saved); return }
        let now = Int64(Date().timeIntervalSince1970 / 60)
        guard let item = PublicPreview.decode(RadiusTicket.display(saved.card, now), now: now) else {
            leaveWatch(saved)
            status = "Время запроса закончилось. Проверяем удаление."
            return
        }
        internet = true; radius = saved.radius; radiusBackground = true
        publicData = saved.card
        category = item.card.category; action = item.card.action
        topic = item.card.confirmed?.label(category) ?? item.card.topic
        local = item.card; confirmedCard = item.card; publicDisclosure = true
        results.clear(); knownEndpoints.removeAll()
        let run = DualSearch(nonce: item.nonce)
        radio = run
        discoveryWait = DiscoveryWait(now: ProcessInfo.processInfo.systemUptime, active: true)
        discoverySince = .infinity
        searchDeadline = .infinity; publicationEnds = .infinity
        searchMode = "интернет в фоне · до " + radiusText
        preparationReport = "Восстанавливаем поиск от прежней точки без повторной геопозиции."
        diagnostics.begin(bluetoothOnly:false); diagnostics.record(.starting)
        running = true; connected = false; peer = nil; session = nil
        onlineNetwork = true; onlineAutoInvite = false; onlineChatShown = false
        let net = RadiusExchange(resuming:saved)
        onlineSearch = net
        listen(net, run)
    }
    private func leaveWatch(_ ticket: RadiusTicket) {
        guard !leaveInFlight else { return }
        leavingWatch = true
        leaveInFlight = true
        var pending = ticket
        pending.ending = true
        do { try pending.save() } catch { status = "Не удалось записать отмену. Дождитесь ответа сервера." }
        RadiusExchange.command(ticket.token, ["op":"leave"]) { [weak self] code, body in
            guard let self else { return }
            self.leaveInFlight = false
            if (code == 200 && body["left"] as? Bool == true) || code == 410 {
                ticket.remove()
                self.leavingWatch = false
                if !self.running && self.status.hasPrefix("Завершаем") { self.status = "Поиск остановлен. Запрос удалён." }
            } else {
                self.nextLeave = ProcessInfo.processInfo.systemUptime + 12
                if !self.running { self.status = "Завершаем поиск. До подтверждения сервером запрос может оставаться видимым. Проверьте сеть." }
            }
        }
    }
    func retryRadiusStop() {
        if let saved = RadiusTicket.read(), leavingWatch || saved.ending { leaveWatch(saved) }
    }
    private func resetAlerts() {
        alertLink = RadiusAlertLink()
        if watchAlerts { watchAlerts = false }
    }
    private func refreshAlerts(confirmed: Bool) {
        guard watchReady, !connected, !leavingWatch, !bellBusy,
              let net = onlineSearch, let active = net.ticket, !net.paired else { return }
        let key = bellReady && !confirmed ? RadiusStorage.bell : nil
        let request = alertLink.observe(confirmed, enrolled: bellReady && (confirmed || key != nil),
                                        now: ProcessInfo.processInfo.systemUptime)
        if watchAlerts != alertLink.linked { watchAlerts = alertLink.linked }
        guard let request, let key else { return }
        RadiusExchange.command(active.token, ["op":"alerts","bell":key]) { [weak self, weak net] status, reply in
            guard let self, let net, self.onlineSearch === net, !net.paired, self.watchReady,
                  !self.leavingWatch, self.bellReady, RadiusStorage.bell == key else { return }
            switch self.alertLink.complete(request, status:status, confirmed:reply["linked"] as? Bool == true,
                                           now:ProcessInfo.processInfo.systemUptime) {
            case .success: self.watchAlerts = true
            case .expired:
                RadiusStorage.delete("bell")
                self.bellReady = false
                self.resetAlerts()
                self.bellMessage = "Подписка отключена. Получите новый код в «Совпадениях»."
            case .retry, .stale: break
            }
        }
    }
    func configureBell(_ action: String, code: String = "") {
        guard !bellBusy, ["bind","test","unlink"].contains(action) else { return }
        let value = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let existing = RadiusStorage.bell
        let key = existing ?? RadiusTicket.random()
        var body: [String:Any] = ["op":action]
        if action == "bind" {
            guard value.utf8.count == 32, RadiusStorage.valid(value + value) else {
                bellMessage = "Вставьте код из 32 знаков с экрана «Совпадения»."; return
            }
            body["code"] = value; body["consent"] = true
        } else if existing == nil { bellReady = false; resetAlerts(); return }
        if action != "test" { resetAlerts() }
        bellBusy = true; bellMessage = "Соединяемся…"
        RadiusExchange.command(key, body, bell:true) { [weak self] status, reply in
            guard let self else { return }
            self.bellBusy = false
            if status == 410 && action == "bind" {
                self.bellMessage = "Этот код уже использован или истёк. Получите новый в «Совпадениях»."; return
            }
            if status == 429 { self.bellMessage = "Повторите пробу через 30 секунд."; return }
            if (action == "test" && status == 410) || (action == "unlink" && status == 200 && reply["linked"] as? Bool == false) {
                RadiusStorage.delete("bell"); self.bellReady = false; self.resetAlerts()
                self.bellMessage = "Уведомления отключены. Это не останавливает сам поиск."; return
            }
            guard status == 200 else {
                self.bellMessage = "Подтверждения нет. Проверьте интернет и повторите."; return
            }
            if action == "test" && reply["accepted"] as? Bool == true {
                self.bellMessage = "Apple приняла пробное уведомление. Проверьте Центр уведомлений и режим фокусирования."; return
            }
            guard action == "bind", reply["linked"] as? Bool == true else { self.bellMessage = "Подключение не подтверждено."; return }
            do { try RadiusStorage.put(Data(key.utf8), name:"bell") } catch {
                if existing == nil { RadiusExchange.command(key, ["op":"unlink"], bell:true) }
                self.bellMessage = "Не удалось сохранить подключение."; return
            }
            self.bellReady = true; self.bellMessage = "Подключено. Отправьте пробное уведомление."
            self.resetAlerts()
            self.refreshAlerts(confirmed:false)
        }
    }
    private var locator: RadiusLocation?
    private var onlineSearch: RadiusExchange?
    private var onlineAutoInvite = false
    private var onlineChatShown = false
    private var onlineNetwork = true
    private var choiceTime: TimeInterval = 0
    private var knownContacts: [String:String] = [:]
    private func startRadius(_ run: DualSearch) {
        let once = RadiusLocation()
        locator = once
        onlineNetwork = true
        onlineAutoInvite = false
        onlineChatShown = false
        diagnostics.record(.starting)
        status = "Интернет · до \(radiusText). Определяем место один раз…"
        once.start(radius: radius, success: { [weak self, weak once, weak run] lat, lon in
            guard let self, let run, let once, self.radio === run, self.locator === once,
                  self.running, !self.inBackground, self.byRadius else { return }
            self.locator = nil
            guard self.hasLivePublication else { self.fail("Подтвердите запрос ещё раз."); return }
            let net = RadiusExchange(publication: self.publicData, latE4: lat, lonE4: lon, radius: self.radius,
                                     watch: self.watching, bell: RadiusStorage.bell)
            if let ticket = net.ticket {
                do { try ticket.save() } catch {
                    self.fail("Не удалось сохранить управление фоновым поиском. Проверьте свободное место."); return
                }
            }
            self.onlineSearch = net
            self.listen(net, run)
        }, fail: { [weak self, weak run] reason in
            if let self, let run, self.radio === run { self.fail(reason) }
        })
    }
    private func listen(_ net: RadiusExchange, _ run: DualSearch) {
        status = "Подключаем поиск через интернет…"
        net.onWatch = { [weak self, weak net] linked in
            guard let self, let net, self.onlineSearch === net else { return }
            if !self.watchReady { self.watchReady = true }
            self.refreshAlerts(confirmed:linked)
        }
        net.onNetwork = { [weak self, weak net] ok in
            guard let self, let net, self.onlineSearch === net else { return }
            self.onlineNetwork = ok
            self.status = ok ? "Поиск восстановлен" : "Связь с поиском потеряна. Повторяем…"
        }
        net.onFailure = { [weak self, weak net] reason in
            if let self, let net, self.onlineSearch === net { self.fail(reason) }
        }
        net.onCards = { [weak self, weak net, weak run] cards in
            guard let self, let net, let run, self.radio === run, self.onlineSearch === net, self.peer == nil else { return }
            self.receiveOnline(cards, net, run)
        }
        net.onPair = { [weak self, weak net, weak run] match in
            guard let self, let net, let run, self.radio === run, self.onlineSearch === net, self.peer == nil,
                  self.hasLivePublication, self.discoveryWait.active, !self.inBackground,
                  let approval = self.consent, approval.canEstablish(),
                  let preview = PublicPreview.decode(match.display(Int64(Date().timeIntervalSince1970 / 60)), now: Int64(Date().timeIntervalSince1970 / 60)),
                  preview.nonce == approval.preview.nonce, PublicPreview.sameCard(preview.card, approval.preview.card),
                  self.canCompare(match.id) else { return false }
            net.ticket?.remove()
            self.watchReady = false; self.resetAlerts()
            self.peer = match.id; self.results.connecting(match.id)
            for person in self.results.people where person.id != match.id { self.results.lost(person.id) }
            self.status = "Оба согласны. Открываем защищённый канал…"
            self.onlineAutoInvite = true
            return true
        }
        net.onConnected = { [weak self, weak net] id, link in
            guard let self, let net, self.onlineSearch === net, self.peer == id else { return }
            self.streetRoute = id; self.streetLinks[id] = link
            self.establish(id)
        }
        net.onData = { [weak self, weak net] data in
            if let self, let net, self.onlineSearch === net, self.connected { self.acceptData(data) }
        }
        net.start()
    }
    private func receiveOnline(_ cards: [RadiusCard], _ net: RadiusExchange, _ run: DualSearch) {
        if !run.ready {
            run.started(.publication); run.started(.discovery)
            diagnostics.record(.published); diagnostics.record(.scanning); diagnostics.record(.active)
            discoverySince = elapsed
        }
        let expiredChoice = consent != nil && net.selected == nil
        if expiredChoice { consent?.reject(); consent = nil }
        let now = Int64(Date().timeIntervalSince1970 / 60)
        let valid = cards.filter { row in
            guard let preview = PublicPreview.decode(row.display(now), now: now), preview.nonce != run.nonce else { return false }
            return local.matching(preview.card, nowMinutes: now).matched
        }
        let ids = Set(valid.map(\.id))
        knownEndpoints = knownEndpoints.filter { ids.contains($0.key) }
        results.retainOnline(ids)
        for row in valid {
            if knownEndpoints[row.id] == nil { recordPreview(row.id, row.display(now)) }
            else if row.watch, let old = results.people.first(where: { $0.id == row.id })?.preview,
                    old.expiresAt <= now + 4 {
                results.advertised(row.id, data: row.display(now), now: now, local: local)
            }
            results.annotate(row.id, meters: row.meters, wants: row.wants, selected: row.id == net.selected)
        }
        if expiredChoice { status = "Приглашение больше не действует. Поиск продолжается." }
        else if net.selected != nil { status = "Приглашение отправлено. Ждём взаимного согласия." }
        else if valid.contains(where: { $0.wants }) { status = "Есть приглашение. Откройте карточку, чтобы ответить." }
        else { status = "Интернет · до \(radiusText). Ищем людей с подходящими условиями." }
        objectWillChange.send()
    }
    private func selectOnline(_ id: String, _ net: RadiusExchange) {
        guard canCompare(id), let row = net.cards.first(where: { $0.id == id }) else { return }
        if net.selected == id {
            net.cancelChoice(); consent?.reject(); consent = nil
            results.annotate(id, meters: row.meters, wants: row.wants, selected: false)
            status = "Приглашение отменено. Поиск продолжается."
            return
        }
        guard onlineNetwork, net.selected == nil else {
            status = onlineNetwork ? "Сначала отмените текущее приглашение" : "Ждём сеть"
            return
        }
        guard let preview = results.people.first(where: { $0.id == id })?.preview else { return }
        let approval = ConnectionConsent(local: local, preview: preview)
        guard approval.approve() else { return }
        net.choose(id)
        guard net.selected == id else { return }
        consent = approval
        choiceTime = ProcessInfo.processInfo.systemUptime
        diagnostics.record(.connecting)
        results.annotate(id, meters: row.meters, wants: row.wants, selected: true)
        showingResults = false
        status = "Приглашение отправлено. Ждём взаимного согласия."
    }
    private func tickOnline() {
        guard let net = onlineSearch else { return }
        if !connected { net.channel?.tick() }
        if !net.paired, let id = net.selected, ProcessInfo.processInfo.systemUptime - choiceTime >= 120 {
            net.cancelChoice(); consent?.reject(); consent = nil
            if let row = net.cards.first(where: { $0.id == id }) {
                results.annotate(id, meters: row.meters, wants: row.wants, selected: false)
            }
            status = "Приглашение истекло. Поиск продолжается."
        }
        guard connected, net.paired, let session, session.remote != nil, session.matches,
              UIApplication.shared.applicationState == .active else { return }
        if onlineAutoInvite {
            if net.initiator && session.canInvite { onlineAutoInvite = false; session.invite() }
            else if !net.initiator && session.incoming != nil { onlineAutoInvite = false; session.respond(true) }
        }
        if session.chatId != nil && !onlineChatShown && !showingResults {
            onlineChatShown = true
            showingChat = true
        }
    }
    func saveFromChat() {
        guard let session, let run = radio, let consent, connected, !checkingPair else { return }
        session.saveContact {
            let name = profileNickname.trimmingCharacters(in: .whitespacesAndNewlines)
            return try RememberPeer.make(storage: storage, mine: run.nonce, theirs: consent.preview.nonce,
                                         name: name.isEmpty ? "Участник" : name)
        }
        bookChanged()
        objectWillChange.send()
    }
    func isNearby(_ key: String) -> Bool {
        running && street != nil && results.people.contains { $0.knownPeer == key && $0.state != "offline" }
    }
    private func refreshKnown(_ id: String) {
        guard let key = knownContacts[id] else { return }
        if let item = try? storage.book.find(key) {
            results.familiar(id, peer: key, name: item.name)
        } else {
            knownContacts.removeValue(forKey: id)
            results.familiar(id, peer: nil, name: nil)
        }
    }
    private func recognizePeer(_ id: String, _ link: StreetLink, _ preview: PublicPreview) {
        guard recognizeContacts, !checkingPair, let run = radio,
              (run.nonce & 0xffffff) == 0x575936, (preview.nonce & 0xffffff) == 0x575936 else { return }
        link.onKnown = { [weak self, weak link] key in
            guard let self, let link, self.streetLinks[id] === link, self.running, self.recognizeContacts else { return }
            self.knownContacts[id] = key
            self.refreshKnown(id)
            self.objectWillChange.send()
        }
        let contacts = (try? storage.book.contacts()) ?? []
        link.recognize(contacts.prefix(64).map { ($0.peer, $0.secret) })
    }
    @Published var bluetoothOnly = true {
        didSet { if !running && oldValue != bluetoothOnly { publicDisclosure = false } }
    }
    @Published var backgroundSearch = true {
        didSet { if !running && oldValue != backgroundSearch { publicDisclosure = false } }
    }
    var backgroundEnabled: Bool { !byRadius && bluetoothOnly && backgroundSearch }
    @Published private(set) var checkingPair = false
    private var searchMode = "не запускался"
    var waitingHint: String {
        if waitingForNetwork { return "Нет связи с сервером. Повторяем подключение автоматически." }
        if watching { return watchReady ? "Сервер ищет от места запуска даже при блокировке. Для ответа откройте приложение." : "Дождитесь подтверждения сервера перед блокировкой." }
        if byRadius { return "На обоих телефонах включите поиск через интернет и оставьте приложение открытым. Учитывается меньший радиус." }
        if checkingPair && street != nil {
            if let progress = diagnostics.pairProgress { return progress }
            if discoverySince.isFinite && elapsed - discoverySince >= 15 {
                return "Проверьте Bluetooth на обоих телефонах. Оставьте оба приложения открытыми. Поиск продолжается автоматически."
            }
        }
        if checkingPair { return "На втором телефоне нажмите «Проверить два телефона» → «Опубликовать и искать». Оставьте оба приложения открытыми." }
        return backgroundEnabled
            ? "Ищем и при заблокированном экране. В фоне iOS может обнаруживать людей медленнее. Для подтверждения откройте приложение."
            : "Для поиска оставьте приложение открытым. Здесь появятся совпадения."
    }
    @Published var searchAlerts = false
    @Published private(set) var alertsDenied = false
    private var inBackground = false
    private var deferred = DeferredStreetProposal()
    private var sentMatchAlert = false
    private let matchAlert = "hunter.search.match"
    private let proposalAlert = "hunter.search.proposal"

    func setSearchAlerts(_ enabled: Bool) {
        searchAlerts = enabled
        alertsDenied = false
        guard enabled else { clearSearchAlerts(); return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { [weak self] granted, _ in
            DispatchQueue.main.async {
                guard let self, self.searchAlerts else { return }
                self.alertsDenied = !granted
                self.searchAlerts = granted
            }
        }
    }
    private func clearSearchAlerts(_ id: String? = nil) {
        let center = UNUserNotificationCenter.current()
        let ids = id.map { [$0] } ?? [matchAlert, proposalAlert]
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }
    private func notifySearch(proposal: Bool) {
        guard inBackground, backgroundEnabled, searchAlerts, hasLivePublication, canScan else { return }
        if !proposal {
            guard !sentMatchAlert else { return }
            sentMatchAlert = true
        }
        let content = UNMutableNotificationContent()
        content.title = "WI FI охотник"
        content.body = proposal ? "Поступило предложение подключения. Откройте приложение для сверки кода."
                                : "Найдено совпадение. Проверьте результаты в приложении."
        let request = UNNotificationRequest(identifier: proposal ? proposalAlert : matchAlert,
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
    @Published var category = "social" { didSet { if category != oldValue { invalidateReview() } } }
    @Published var action = "together" { didSet { if action != oldValue { invalidateReview() } } }
    @Published var topic = "" { didSet { if topic != oldValue { invalidateReview() } } }
    @Published var showingReview = false
    @Published var showingResults = false
    @Published var publicDisclosure = false
    @Published var remember = false
    @Published var profileNickname = ""
    @Published var keepEncounterHistory = UserDefaults.standard.object(forKey: "hunter.saveEncounters") as? Bool ?? true {
        didSet { UserDefaults.standard.set(keepEncounterHistory, forKey: "hunter.saveEncounters") }
    }
    @Published private(set) var bookRevision = 0
    @Published private(set) var encounterWarning = ""
    func bookChanged() {
        bookRevision &+= 1
        for id in Array(knownContacts.keys) { refreshKnown(id) }
    }
    private func recordEncounter(_ preview: PublicPreview) {
        guard keepEncounterHistory, !checkingPair else { return }
        do {
            try storage.book.record(preview)
            encounterWarning = ""
            bookChanged()
        } catch {
            encounterWarning = "Не удалось записать встречу. Проверьте доступность хранилища."
        }
    }
    @Published var lastReport: String = UserDefaults.standard.string(forKey: "lastHunterReport") ?? ""
    func hide(_ person: SearchPerson, reason: String? = nil) {
        guard let preview = person.preview,
              results.people.first(where: { $0.id == person.id })?.preview == preview,
              results.hide(person.id, now: Int64(Date().timeIntervalSince1970 / 60)) else {
            status = "Не удалось скрыть карточку"; return
        }
        knownEndpoints = knownEndpoints.filter { id,_ in results.people.contains(where: { $0.id == id }) }
        onlineSearch?.skip(person.id)
        if street != nil { forgetStreet(person.id) }
        if let reason {
            lastReport = reason + " · " + Date().description + " · публикация " + String(preview.nonce)
            UserDefaults.standard.set(lastReport, forKey: "lastHunterReport")
            status = "Карточка скрыта. Жалоба сохранена только здесь"
        }
        objectWillChange.send()
    }
    func deleteReport() {
        lastReport = ""
        UserDefaults.standard.removeObject(forKey: "lastHunterReport")
    }
    @Published var showingChat = false
    let storage = ChatArchive(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Hunter-v1"))
    private let invites = InviteGate()
    private let connections = InviteGate()

    func blockCurrent() {
        guard let key = session?.contact else { return }
        do {
            try storage.block(key)
            stop(); session = nil; bookChanged(); status = "Профиль заблокирован"
        } catch { status = "Не удалось сохранить блокировку" }
    }
    func saveRequest() {
        guard !running, !topic.isEmpty, topic.utf16.count <= 200 else { status = "Длина запроса от 1 до 200 символов"; return }
        do {
            let data = try JSONEncoder().encode([category, action, topic])
            try storage.write(data, to: storage.directory.appendingPathComponent("request.local"))
            status = "Запрос сохранён локально, без публикации"
        } catch { status = "Запрос не сохранён" }
    }
    func restoreRequest() {
        guard !running else { return }
        let path = storage.directory.appendingPathComponent("request.local")
        guard let data = try? Data(contentsOf: path), let fields = try? JSONDecoder().decode([String].self, from: data),
              fields.count == 3 else { status = "Сохранённого запроса нет"; return }
        invalidateReview(); category = fields[0]; action = fields[1]; topic = fields[2]
        status = "Проверьте условия и подтвердите запрос заново"
    }
    func removeRequest() {
        do { try FileManager.default.removeItem(at: storage.directory.appendingPathComponent("request.local")); status = "Запрос удалён" }
        catch { status = "Файл запроса отсутствует или недоступен" }
    }
    private var publicData = Data()
    private var consent: ConnectionConsent?
    var connectionSummary: String { consent?.preview.card.topic ?? "" }
    let results = SearchResults()
    private var knownEndpoints: [String: EndpointID] = [:]
    private var street: StreetRadio?
    private var streetLinks: [String: StreetLink] = [:]
    // Keep the selected result stable when CoreBluetooth allocates a new channel.
    private var streetRoute: String?
    private var resumeCredential: StreetLink.Resume?
    private var resumeDeadline: TimeInterval = 0
    private var restoredLinks = 0
    private var radio: DualSearch?
    var resultLocal: Card { checkingPair ? local : (confirmedCard ?? local) }
    var ready: Bool { radio?.available == true && discoverySince.isFinite && !refreshing }
    private var publicationEnds: TimeInterval = 0
    private var discoveryWait = DiscoveryWait(now: 0, active: false)
    private var elapsed: TimeInterval { discoveryWait.elapsed(ProcessInfo.processInfo.systemUptime) }
    private var discoverySince = TimeInterval.infinity
    private var refreshedDiscovery = false
    private var refreshSince = TimeInterval.infinity
    private var refresh = DiscoveryRefresh()
    private var preparation: DiscoveryPreflight?
    private var preparationReport = "Проверка сети ещё не выполнена"
    var refreshing: Bool { refresh.phase != .idle && peer == nil }
    private var withinSearchWindow: Bool {
        running && ProcessInfo.processInfo.systemUptime < searchDeadline && Date().timeIntervalSince1970 < publicationEnds
    }
    private var canScan: Bool {
        withinSearchWindow && radio?.available == true && peer == nil && !connected && verify == nil
    }
    var offerRefresh: Bool {
        guard !byRadius, canScan, discoveryWait.active, ready, elapsed - discoverySince >= 30 else { return false }
        let now = Int64(Date().timeIntervalSince1970 / 60)
        return !results.people.contains { $0.state == "discovered" && $0.preview?.fresh(now) == true }
    }
    var discoveryHelp: String {
        if diagnostics.reasons[.clock, default: 0] > 0 || diagnostics.reasons[.expired, default: 0] > 0 {
            return "Проверьте автоматическую дату и время на обоих телефонах. Найдены карточки с неподходящим сроком действия."
        }
        if checkingPair { return waitingHint }
        if street != nil {
            return "Проверьте разрешение на Bluetooth и запустите поиск на обоих телефонах. " + waitingHint
        }
        return "Пока нет карточек. Оставьте поиск открытым. " + networkHint
    }
    var searchCountdown: String? {
        guard running, ready, !connected, !watching else { return nil }
        let sessionLeft = searchDeadline - ProcessInfo.processInfo.systemUptime
        let cardLeft = publicationEnds - Date().timeIntervalSince1970
        let seconds = max(0, Int(ceil(min(sessionLeft, cardLeft))))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
    func radarSummary(_ person: SearchPerson) -> RadarInfo? {
        guard running, ready else { return nil }
        let t = ProcessInfo.processInfo.systemUptime
        let db = proximity.signal.score(person.preview?.nonce,t)
        return radarInfo(resultLocal, person, Int64(Date().timeIntervalSince1970 / 60), db, proximity.signal.trend(person.preview?.nonce,t))
    }
    var phaseLabel: String {
        if leavingWatch && !running { return "Завершаем" }
        if waitingForNetwork { return "Ждём сеть" }
        if connected && session?.recovering == true { return "Возвращаем связь" }
        if connected { return session?.chatId != nil ? "Чат открыт" : "На связи" }
        if peer != nil { return "Подключение" }
        if refreshing { return "Обновление" }
        if ready { return "Поиск активен" }
        return running ? "Запуск" : "Поиск выключен"
    }
    private let tracker = RadarSlots()
    var dashboard: DashboardSnapshot {
        let t = ProcessInfo.processInfo.systemUptime
        return DashboardSnapshot(ready ? results.people : [], local: local, now: Int64(Date().timeIntervalSince1970 / 60),
            tracker: tracker, trend: { self.proximity.signal.trend($0.preview?.nonce, t) },
            signal: { self.proximity.signal.score($0.preview?.nonce, t) })
    }
    func activeResult(_ id: String) -> Bool { connected && peer.map { String(describing: $0) == id } == true }
    func canCompare(_ id: String) -> Bool {
        canScan && discoveryWait.active && ready && knownEndpoints[id] != nil &&
            results.canRequest(id, local: local, now: Int64(Date().timeIntervalSince1970 / 60))
    }
    func connectResult(_ id: String) {
        if let net = onlineSearch { selectOnline(id, net); return }
        if street != nil {
            guard canCompare(id), let link = streetLinks[id] else { return }
            selectStreet(id, link, incoming: false)
            return
        }
        guard canCompare(id), let endpoint = knownEndpoints[id], let d = discoverer, let radio,
              let preview = results.people.first(where: { $0.id == id })?.preview,
              let delay = radio.reserve(id, preview) else { return }
        consent = ConnectionConsent(local: local, preview: preview)
        diagnostics.record(.connecting)
        peer = endpoint
        results.connecting(id)
        status = "Предлагаем подключение. Дождитесь кода на обоих экранах."
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) { [weak self, weak d, weak radio] in
            guard let self, let d, let radio, self.radio === radio, self.discoverer === d,
                  radio.beginSend(id) else { return }
            guard self.consent?.valid() == true else { self.fail("Срок карточки истёк"); return }
            d.requestConnection(to: endpoint, using: self.publicData) { [weak self, weak radio] error in
                DispatchQueue.main.async {
                    guard let self, let radio, self.radio === radio, radio.awaitingSendResult(id), let error else { return }
                    self.fail("Не удалось подключиться. " + error.localizedDescription)
                }
            }
        }
        objectWillChange.send()
    }
    func continueSearch() { guard !checkingPair else { return }; stop(); start() }
    func inviteResult(_ id: String) { if activeResult(id) { invite() } }
    func syncResult() {
        guard let peer, let remote = session?.remote else { return }
        let id = String(describing: peer)
        if results.people.first(where: { $0.id == id })?.card == nil { results.received(id, card: remote, now: Int64(Date().timeIntervalSince1970 / 60)) }
    }
    @Published var confirmedCard: Card?
    var draft: RequestDraft?
    @Published var running = false
    @Published var connected = false
    @Published var status = "Остановлено"
    @Published var verificationCode: String?
    private(set) var session: Session?
    private var manager: ConnectionManager?
    private var advertiser: Advertiser?
    private var discoverer: Discoverer?
    private var peer: EndpointID?
    private var verify: ((Bool) -> Void)?
    let proximity = SearchBeacon()
    private var timer: Timer?
    private var searchDeadline: TimeInterval = 0
    private var local = Card(category: "social", action: "together", topic: "кофе")
    override init() {
        super.init()
        proximity.changed = { [weak self] in
            guard let self, self.running, self.ready else { return }
            self.objectWillChange.send()
        }
        meet.changed = { [weak self] in self?.objectWillChange.send() }
        meet.send = { [weak self] data in
            guard let self, !self.byRadius, self.connected, self.session?.remote != nil else { return }
            self.transmit(data)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.leavingWatch && !self.leaveInFlight && ProcessInfo.processInfo.systemUptime >= self.nextLeave {
                self.retryRadiusStop()
            }
            if self.running && self.session?.chatId == nil && !self.withinSearchWindow { self.fail("Поиск истёк. Запустите заново"); return }
            self.session?.tick()
            self.tickOnline()
            if self.connected && self.session?.recovering != true { self.meet.tick() }
            if self.running && !self.connected && PublicPreview.decode(self.currentPublication, now: Int64(Date().timeIntervalSince1970 / 60)) == nil { self.fail("Срок публичной карточки истёк. Запустите поиск заново"); return }
            if self.peer != nil && !self.connected && self.consent?.valid() != true { self.fail("Срок карточки или ожидания согласия истёк"); return }
            self.expireDeferred()
            for (id, link) in Array(self.streetLinks) where self.streetLinks[id] === link { link.tick() }
            if let radio = self.street {
                if self.peer == nil {
                    let minute = Int64(Date().timeIntervalSince1970 / 60)
                    for person in self.results.people where person.state == "discovered" && person.preview?.fresh(minute) == false {
                        self.forgetStreet(person.id, retry: true)
                    }
                }
                for id in radio.routes.expired(ProcessInfo.processInfo.systemUptime) where self.street === radio {
                    self.forgetStreet(id, retry: true)
                }
            }
            self.checkDiscovery()
            self.objectWillChange.send()
        }
    }
    func invalidateReview() { publicDisclosure = false; draft = nil; confirmedCard = nil; results.clear(); knownEndpoints.removeAll() }
    func prepareReview() {
        guard !running else { return }
        let input=topic.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = Card(category: category, action: action, topic: input.isEmpty ? "Выбрать тему" : input)
        guard source.valid, source.topic.utf16.count <= 200 else { status = "Выберите подходящее намерение: Вместе для общения/занятий, Ищу или Предлагаю для остальных. Запрос: 1–200 символов"; return }
        if draft == nil { draft = RequestDraft.prepare(source) }
        draft?.reviewed = false; publicDisclosure = false; confirmedCard = nil; results.clear(); knownEndpoints.removeAll(); showingReview = true
    }
    func start() { beginSearch(pairCheck: false) }

    // Called only by the explicit publication action in the pair check alert.
    // Do not change the user's draft, preferences or consent for a real request.
    func publishPairCheck() { beginSearch(pairCheck: true) }

    private func beginSearch(pairCheck: Bool) {
        guard !running else { return }
        let useInternet = !pairCheck && internet
        if useInternet && (leavingWatch || RadiusTicket.read() != nil) {
            retryRadiusStop()
            status = "Сначала дождитесь остановки предыдущего поиска."; return
        }
        let useBluetooth = pairCheck || (bluetoothOnly && !useInternet)
        searchMode = pairCheck ? "проверка двух телефонов · автоматический Bluetooth"
                               : (useBluetooth ? "запрос · автоматический Bluetooth" : "запрос Nearby")
        diagnostics.begin(bluetoothOnly: useBluetooth)
        preparationReport = useBluetooth ? "Только Bluetooth · Запускаем публикацию и поиск" : "Проверка сети ещё не выполнена"
        let now = Int64(Date().timeIntervalSince1970 / 60)
        let request = pairCheck ? Card.bluetoothPairCheck(now: now) : confirmedCard
        guard let card = request, card.valid, let value = card.confirmed, value.issues(card.category, now: now).isEmpty else { diagnostics.record(.invalidQuery); status = "Подтвердите запрос; проверьте, что время ещё не прошло"; return }
        guard pairCheck || publicDisclosure else { diagnostics.record(.invalidQuery); status = "Разрешите передачу публичной карточки до подключения"; return }
        // A first use (.notDetermined) must still start Core Bluetooth so
        // iOS can present its permission sheet. A denial cannot be re-prompted.
        if useBluetooth, let reason = bluetoothHint {
            diagnostics.record(.startFailed)
            preparationReport = reason
            status = reason
            return
        }
        let generated = Int64.random(in: Int64.min...Int64.max)
        let nonce = useBluetooth && !pairCheck && recognizeContacts ? ((generated & ~0xffffff) | 0x575936) : generated
        let publication = PublicPreview.create(card, now: now, nonce: nonce)
        do { publicData = try publication.encode(now: now) }
        catch PublicPreview.Invalid.tooLong { diagnostics.record(.invalidQuery); status = "Карточка не помещается в публикацию. Сократите тему или дополнительные условия"; return }
        catch { diagnostics.record(.invalidQuery); status = "Карточка устарела или некорректна"; return }
        local = card
        checkingPair = pairCheck
        results.clear(); knownEndpoints.removeAll()
        let run = DualSearch(nonce: publication.nonce)
        radio = run
        discoveryWait = DiscoveryWait(now: ProcessInfo.processInfo.systemUptime,
                                      active: UIApplication.shared.applicationState == .active)
        discoverySince = .infinity
        refreshedDiscovery = false
        refresh.cancel()
        running = true; connected = false; peer = nil; session = nil
        searchDeadline = watching ? .infinity : ProcessInfo.processInfo.systemUptime + 900
        publicationEnds = watching ? .infinity : TimeInterval(publication.expiresAt) * 60
        sentMatchAlert = false
        UIApplication.shared.isIdleTimerDisabled = !watching && (!useBluetooth || pairCheck || !backgroundEnabled)
        if useInternet {
            searchMode = (watching ? "интернет в фоне · до " : "интернет · до ") + radiusText
            preparationReport = "Одна позиция при запуске. Координаты скрыты от участников."
            startRadius(run)
            return
        }
        if useBluetooth {
            startStreet(run)
            return
        }
        // Request local-network access before Nearby starts its short-lived Bonjour browser.
        // The probe never publishes the card, opens sockets to peers or renews its deadline.
        guard let service = (Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String])?.first else {
            diagnostics.record(.startFailed)
            fail("В сборке отсутствует тип Bonjour. Обновите приложение.")
            return
        }
        let probe = DiscoveryPreflight()
        preparation = probe
        diagnostics.record(.preparing)
        status = "Проверяем Bluetooth и локальную сеть. Разрешите доступ, если iPhone спросит."
        probe.setActive(discoveryWait.active)
        probe.start(serviceType: service) { [weak self, weak probe, weak run] summary in
            guard let self, let probe, let run, self.preparation === probe,
                  self.radio === run, self.running, !self.connected else { return }
            self.preparationReport = summary
            self.preparation = nil
            self.diagnostics.record(.prepared)
            self.checkDiscovery()
        }
    }
    private func startNearby(_ run: DualSearch) {
        discoveryWait = DiscoveryWait(now: ProcessInfo.processInfo.systemUptime, active: true)
        let m = ConnectionManager(serviceID: PublicPreview.service, strategy: .cluster, queue: .main)
        manager = m; m.delegate = self
        let a = Advertiser(connectionManager: m); a.delegate = self; advertiser = a
        let d = Discoverer(connectionManager: m); d.delegate = self; discoverer = d
        diagnostics.record(.starting)
        status = "Ожидаем подтверждение запуска от Nearby…"
        func completion(_ channel: DualSearch.Channel) -> (Error?) -> Void {
            { [weak self, weak m] error in
                DispatchQueue.main.async {
                    guard let self, let m, self.manager === m, self.radio === run else { return }
                    if let error {
                        self.diagnostics.record(channel == .publication ? .publicationFailed : .discoveryFailed)
                        self.diagnostics.record(.startFailed, code: (error as NSError).code)
                        let reason = channel == .publication ? "Не удалось опубликовать запрос." : "Не удалось запустить поиск."
                        self.fail(reason + " " + self.networkHint)
                        return
                    }
                    run.started(channel)
                    self.diagnostics.record(channel == .publication ? .published : .scanning)
                    if run.available { self.checkDiscovery() }
                }
            }
        }
        a.startAdvertising(using: publicData, completionHandler: completion(.publication))
        d.startDiscovery(completionHandler: completion(.discovery))
    }
    func discoverySceneActive(_ active: Bool, background: Bool) {
        if active {
            inBackground = false
            clearSearchAlerts()
            resumeRadius()
        }
        guard running else { return }
        // A permission sheet is merely inactive. Only a real background
        // transition can stop Nearby, verification, radar or an open chat.
        if background {
            if watching, let net = onlineSearch, net.ticket != nil, !net.paired, peer == nil, !connected {
                finish(parking:true)
                inBackground = true
                return
            }
            guard backgroundEnabled, street != nil, peer == nil, !connected, verify == nil else {
                fail("Приложение свёрнуто. Поиск и связь остановлены.")
                return
            }
            inBackground = true
        }
        guard !connected else { return }
        if discoveryWait.active != active {
            discoveryWait.setActive(active, now: ProcessInfo.processInfo.systemUptime)
            diagnostics.record(active ? .resumed : .inactive)
            preparation?.setActive(active)
        }
        guard active || background else { return }
        if street != nil {
            guard hasLivePublication else { fail("Срок поиска истёк. Запустите поиск заново."); return }
            expireDeferred()
            for link in Array(streetLinks.values) { link.setDiscoveryBackground(inBackground) }
            street?.setBackground(inBackground)
        }
        if active {
            checkDiscovery()
            resumeDeferred()
        }
    }
    private func checkDiscovery() {
        guard !byRadius, running, let run = radio, discoveryWait.active, peer == nil, !connected else { return }
        guard ProcessInfo.processInfo.systemUptime < searchDeadline,
              Date().timeIntervalSince1970 < publicationEnds,
              PublicPreview.decode(publicData, now: Int64(Date().timeIntervalSince1970 / 60)) != nil else {
            fail("Срок публичной карточки истёк. Запустите поиск заново.")
            return
        }
        if street != nil {
            if !discoverySince.isFinite && elapsed - refreshSince >= 30 {
                diagnostics.record(.startFailed)
                fail(bluetoothHint ?? "Bluetooth не подтвердил запуск. Проверьте Bluetooth и начните поиск заново.")
            }
            return
        }
        guard preparation == nil else { return }
        if manager == nil { startNearby(run); return }
        guard run.ready else {
            if elapsed >= 90 {
                diagnostics.record(.startFailed)
                fail("Nearby не подтвердил запуск за 90 секунд. " + networkHint)
            } else if elapsed >= 15 && diagnostics.counts[.slowStartup] == nil {
                diagnostics.record(.slowStartup)
                status = "Nearby запускается дольше обычного. Оставьте вкладку «Радар» открытой и подтвердите запросы разрешений."
            }
            return
        }
        guard canScan else { return }
        if !discoverySince.isFinite {
            diagnostics.record(.active)
            discoverySince = elapsed
            status = bluetoothHint.map { "Поиск начат. Используйте одну сеть Wi-Fi и разрешите доступ к локальной сети. " + $0 }
                ?? "Поиск начат. Ищем совпадения до 15 минут."
        } else if refreshing && elapsed - refreshSince >= 30 {
            diagnostics.record(.refreshTimeout)
            fail("Nearby не ответил при обновлении. " + networkHint + " Запустите поиск заново.")
        } else if refresh.phase == .pendingStart {
            resumeDiscovery()
        } else if !refreshedDiscovery, elapsed - discoverySince >= 35, offerRefresh {
            // A rejected or lost announcement should not permanently suppress recovery.
            refreshDiscovery(automatic: true)
        }
        // Give Nearby the Bluetooth advertising budget until a current card is known.
        // A separate ranging advertisement is optional and must never gate a match.
        if ready && canScan {
            let now = Int64(Date().timeIntervalSince1970 / 60)
            let visible = results.people.contains { $0.state == "discovered" && $0.preview?.fresh(now) == true }
            if visible && !proximity.running { proximity.start(run.nonce) }
            if !visible && proximity.running { proximity.stop() }
        }
    }
    // Bonjour may have stopped before the user answered the first permission prompt.
    // Recover both directions, reusing the original bytes, nonce, SDK objects and deadline.
    func refreshDiscovery(automatic: Bool = false) {
        if let street, let run = radio, offerRefresh {
            diagnostics.record(.manualRefresh)
            deferred.clear()
            clearSearchAlerts()
            street.stop()
            streetLinks.removeAll()
            knownEndpoints.removeAll()
            proximity.stop()
            startStreet(run)
            return
        }
        guard offerRefresh, let d = discoverer, let a = advertiser, let run = radio,
              let id = refresh.begin() else { return }
        refreshedDiscovery = true
        refreshSince = elapsed
        proximity.stop()
        diagnostics.record(automatic ? .autoRefresh : .manualRefresh)
        status = "Обновляем публикацию и поиск. Время запроса не продлевается."
        d.stopDiscovery(completionHandler: refreshCallback(.stopping, .discovery, id, run))
        a.stopAdvertising(completionHandler: refreshCallback(.stopping, .publication, id, run))
    }
    private func refreshCallback(_ phase: DiscoveryRefresh.Phase, _ channel: DualSearch.Channel,
                                 _ id: UInt64, _ run: DualSearch) -> (Error?) -> Void {
        { [weak self, weak run] error in
            DispatchQueue.main.async {
                guard let self, let run, self.radio === run, self.canScan,
                      self.refresh.accepts(phase, channel, id) else { return }
                if let error {
                    self.diagnostics.record(channel == .publication ? .publicationFailed : .discoveryFailed,
                                            code: (error as NSError).code)
                    self.diagnostics.record(.refreshFailed)
                    self.fail("Не удалось обновить публикацию и поиск. " + self.networkHint + " Запустите поиск заново.")
                    return
                }
                self.refresh.acknowledge(phase, channel, id)
                if phase == .starting {
                    self.diagnostics.record(channel == .publication ? .published : .scanning)
                }
                switch self.refresh.phase {
                case .pendingStart: self.checkDiscovery()
                case .idle:
                    self.diagnostics.record(.refreshed)
                    self.discoverySince = self.elapsed
                    self.status = "Публикация и поиск обновлены. Время запроса не изменилось."
                default: break
                }
            }
        }
    }
    private func resumeDiscovery() {
        guard let d = discoverer, let a = advertiser, let run = radio else { return }
        let allowed = canScan
        guard let id = refresh.resume(foreground: discoveryWait.active, canScan: allowed) else { return }
        a.startAdvertising(using: publicData, completionHandler: refreshCallback(.starting, .publication, id, run))
        d.startDiscovery(completionHandler: refreshCallback(.starting, .discovery, id, run))
    }
    func confirm(_ accepted: Bool) {
        guard verify != nil, verificationCode != nil else { return }
        let handler = verify; verify = nil; verificationCode = nil
        let allowed = accepted && hasLivePublication && consent?.approve() == true
        if allowed { diagnostics.record(.localConsent); status = "Ожидаем подтверждения собеседника" }
        handler?(allowed)
        if !allowed && running { stop(); status = "Подключение отклонено" }
    }
    func stop() { finish(parking: false) }
    private func finish(parking: Bool) {
        let closingOnline = byRadius && running
        locator?.cancel(); locator = nil
        let active = onlineSearch?.ticket
        let paired = onlineSearch?.paired == true
        onlineSearch?.stop(parking:parking); onlineSearch = nil
        watchReady = false; resetAlerts()
        if let active, !parking {
            if paired { RadiusExchange.command(active.token, ["op":"leave"]) }
            else { leaveWatch(active) }
        }
        onlineAutoInvite = false; onlineChatShown = false
        knownContacts.removeAll()
        deferred.clear()
        clearSearchAlerts()
        inBackground = false
        if connected, let street, let route = streetRoute, let link = streetLinks[route] {
            // End locally now, allowing the other device to receive the encrypted
            // stop notice instead of interpreting a voluntary stop as a radio loss.
            link.onClosed = { _ in }
            link.decline()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { street.stop() }
        } else {
            street?.stop()
        }
        street = nil
        resumeCredential?.clear()
        resumeCredential = nil
        resumeDeadline = 0
        streetRoute = nil
        streetLinks.values.forEach { $0.dispose() }
        streetLinks.removeAll()
        preparation?.cancel()
        preparation = nil
        refresh.cancel()
        discoverySince = .infinity
        proximity.stop()
        meet.reset()
        if running { diagnostics.record(.stopped) }
        radio?.stop(); radio = nil
        knownEndpoints.removeAll(); syncResult(); results.stop(); consent?.reject(); consent = nil; publicData = Data()
        if closingOnline { results.clear(); publicDisclosure = false }
        if checkingPair { results.clear(); checkingPair = false }
        let handler = verify; verify = nil; verificationCode = nil; handler?(false)
        running = false; connected = false; showingChat = false; session?.close()
        advertiser?.stopAdvertising(); discoverer?.stopDiscovery()
        if let peer { manager?.disconnect(from: peer) }
        manager?.delegate = nil; advertiser?.delegate = nil; discoverer?.delegate = nil
        advertiser = nil; discoverer = nil; manager = nil; peer = nil
        UIApplication.shared.isIdleTimerDisabled = false
        status = parking ? "Проверим поиск при возврате." : leavingWatch ? "Завершаем поиск. Ждём подтверждения сервера…" : "Остановлено"
        objectWillChange.send()
    }
    private func fail(_ reason: String) { stop(); status = reason }
    func invite() { session?.invite(); objectWillChange.send() }
    func respond(_ accept: Bool) { session?.respond(accept); if let reason = session?.fatal { fail(reason) }; objectWillChange.send() }
    func send(_ text: String) { session?.send(text); objectWillChange.send() }
}
// In Bluetooth-only mode the iPhone accepts GATT subscriptions. A subscription
// exchanges public previews only and is never an approval to connect or chat.
private extension NearbyModel {
    var hasLivePublication: Bool {
        withinSearchWindow &&
        PublicPreview.decode(currentPublication, now: Int64(Date().timeIntervalSince1970 / 60)) != nil
    }

    func startStreet(_ run: DualSearch) {
        guard hasLivePublication else { fail("Срок карточки истёк. Начните поиск заново."); return }
        let transport = StreetRadio(run.nonce)
        restoredLinks = 0
        street = transport
        transport.canContinueSearch = { [weak self] in
            guard let self else { return false }
            return self.connected || self.hasLivePublication
        }
        discoverySince = .infinity
        refreshSince = elapsed
        diagnostics.record(.starting)
        status = "Включаем поиск по Bluetooth. Разрешите доступ, если iPhone спросит."
        transport.onProgress = { [weak self, weak transport] event in
            guard let self, let transport, self.street === transport else { return }
            self.diagnostics.record(event)
        }
        transport.onRoleReady = { [weak self, weak transport, weak run] publishing in
            guard let self, let transport, self.street === transport, let run, self.radio === run else { return }
            run.startedBluetooth(publishing ? .publication : .discovery)
            self.diagnostics.record(publishing ? .published : .scanning)
        }
        transport.onReady = { [weak self, weak transport, weak run] in
            guard let self, let transport, self.street === transport, let run, self.radio === run else { return }
            guard self.hasLivePublication else { self.fail("Срок карточки истёк."); return }
            self.discoverySince = self.elapsed
            self.diagnostics.record(.active)
            self.status = "Поиск по Bluetooth запущен. Начните поиск на втором телефоне."
        }
        transport.onState = { [weak self, weak transport] message in
            guard let self, let transport, self.street === transport else { return }
            self.preparationReport = message
            if self.peer == nil && self.running && !message.contains("остановлены") {
                self.status = message
            }
        }
        transport.onSignal = { [weak self, weak transport] id, db in
            guard let self, let transport, self.street === transport,
                  let link = self.streetLinks[id] else { return }
            link.signal(db)
            if self.streetLinks[id] === link { link.onSignal(db) }
        }
        transport.onFailure = { [weak self, weak transport] message in
            guard let self, let transport, self.street === transport else { return }
            self.diagnostics.record(.startFailed)
            self.fail(message)
        }
        transport.onOpen = { [weak self, weak transport] id in
            guard let self, let transport, self.street === transport else { return }
            self.openStreet(id, transport)
        }
        transport.onFrame = { [weak self, weak transport] id, data in
            guard let self, let transport, self.street === transport else { return }
            if self.deferred.id == id { self.expireDeferred() }
            self.streetLinks[id]?.receive(data)
        }
        transport.onClose = { [weak self, weak transport] id in
            guard let self, let transport, self.street === transport else { return }
            self.forgetStreet(id, retry: true)
        }
        transport.setBackground(inBackground)
        transport.start()
    }

    func forgetStreet(_ id: String, reason: String = "Bluetooth-связь прервана. Начните поиск заново.",
                      retry: Bool = false, duplicateOf: String? = nil) {
        guard let link = streetLinks[id] else { return }
        if connected, streetRoute == id {
            if retry && recoverStreet(id) { return }
            fail(reason)
            return
        }
        if connected, session?.recovering == true {
            streetLinks[id] = nil
            link.dispose()
            street?.retry(id)
            return
        }
        if retry, !connected, peer == id, hasLivePublication, radio?.releaseVerification(id) == true {
            consent?.reject()
            consent = nil
            peer = nil
            verify = nil
            verificationCode = nil
            UIApplication.shared.isIdleTimerDisabled = checkingPair || !backgroundEnabled
        }
        streetLinks[id] = nil
        link.dispose()
        if deferred.id == id {
            deferred.clear()
            clearSearchAlerts(proposalAlert)
        }
        let fallback = street?.routes.remove(id)
        if retry { street?.retry(id) } else { street?.drop(id, duplicateOf: duplicateOf) }
        if let fallback, let link = streetLinks[fallback], peer == nil {
            applyRoute(fallback, link, .choose)
        }
        if knownEndpoints[id] == nil && peer != id { return }
        knownEndpoints[id] = nil
        results.lost(id)
        diagnostics.record(.lost)
        if peer == id { fail(reason); return }
        if retry && running && peer == nil { status = "Сигнал Bluetooth потерян. Поиск продолжается." }
        objectWillChange.send()
    }

    func openStreet(_ id: String, _ transport: StreetRadio) {
        guard hasLivePublication, !connected, peer == nil, ready, streetLinks[id] == nil,
              streetLinks.count < 50 else { transport.drop(id); return }
        weak var owner: StreetLink?
        let link = StreetLink(publicData: publicData, isPeripheral: transport.isPeripheral(id),
                              supportsSelection: transport.supportsSelection(id)) { [weak self, weak transport] frame in
            guard let self, let transport, self.street === transport,
                  let owner, self.streetLinks[id] === owner else { return false }
            return transport.send(id, frame)
        }
        owner = link
        streetLinks[id] = link
        diagnostics.record(.subscribed)
        diagnostics.record(transport.isPeripheral(id) ? .bleInbound : .bleOutbound)
        link.onPreview = { [weak self, weak link] data in
            guard let self, let link, self.streetLinks[id] === link else { return }
            guard self.hasLivePublication, self.peer == nil else {
                if self.peer != id { self.forgetStreet(id) }
                return
            }
            guard let routes = self.street?.routes else { return }
            self.diagnostics.record(.blePreviewReceived)
            let now = Int64(Date().timeIntervalSince1970 / 60)
            let inspected = PublicPreview.inspect(data, now: now)
            guard let card = inspected.preview else {
                self.recordPreview(id, data)
                self.forgetStreet(id, retry: inspected.retryAfterFreshSignal)
                return
            }
            self.recognizePeer(id, link, card)
            let step = routes.preview(id, card.nonce, data, link.supportsSelection, ProcessInfo.processInfo.systemUptime)
            if step == .discard {
                self.forgetStreet(id, duplicateOf: routes.duplicateOwner(id, card.nonce))
                return
            }
            self.applyRoute(id, link, step)
        }
        link.onChoice = { [weak self, weak link] in
            guard let self, let link, self.streetLinks[id] === link,
                  let routes = self.street?.routes else { return }
            self.applyRoute(id, link, routes.choice(id))
        }
        link.onProposal = { [weak self, weak link] in
            guard let self, let link, self.streetLinks[id] === link else { return }
            if self.discoveryWait.active && UIApplication.shared.applicationState == .active {
                self.selectStreet(id, link, incoming: true)
            } else {
                self.deferStreet(id, link)
            }
        }
        link.onEstablished = { [weak self, weak link] in
            guard let self, let link, self.streetLinks[id] === link,
                  self.peer == id, self.verify == nil, self.verificationCode == nil else { return }
            self.establish(id)
        }
        link.onData = { [weak self, weak link] data in
            guard let self, let link, self.streetLinks[id] === link,
                  self.peer == id, self.connected else { return }
            self.acceptData(data)
        }
        link.onSignal = { [weak self, weak link] db in
            guard let self, let link, self.streetLinks[id] === link,
                  (-103 ... -1).contains(db), let preview = self.results.people.first(where: { $0.id == id })?.preview else { return }
            let t = ProcessInfo.processInfo.systemUptime
            if self.connected && self.peer == id {
                self.meet.streetSignal(db, t)
            } else if self.knownEndpoints[id] != nil {
                self.proximity.signal.record(SearchSignal.name(preview.nonce), db, t)
            }
        }
        link.onClosed = { [weak self, weak link] reason in
            guard let self, let link, self.streetLinks[id] === link else { return }
            self.forgetStreet(id, reason: reason, retry: link.canRetry)
        }
        link.setDiscoveryBackground(inBackground)
        link.start()
    }

    func recoverStreet(_ previous: String) -> Bool {
        guard running, connected, let session, !session.recovering, session.fatal == nil,
              session.chatId != nil || withinSearchWindow,
              let old = street, let credential = resumeCredential else { return false }
        let peripheral = old.isPeripheral(previous)
        let transport = StreetRadio(0, resumeAsPeripheral: peripheral, service: credential.service)
        resumeDeadline = ProcessInfo.processInfo.systemUptime + 45
        streetRoute = nil
        session.pauseBle()
        street = transport
        streetLinks.values.forEach { $0.dispose() }
        streetLinks.removeAll()
        old.stop()
        status = "Восстанавливаем Bluetooth…"
        preparationReport = status
        transport.canContinueSearch = { [weak self, weak transport] in
            guard let self, let transport, self.street === transport else { return false }
            return self.running && self.connected && self.session?.recovering == true &&
                ProcessInfo.processInfo.systemUptime < self.resumeDeadline
        }
        transport.onFailure = { [weak self, weak transport] message in
            guard let self, let transport, self.street === transport else { return }
            self.fail(message)
        }
        transport.onOpen = { [weak self, weak transport] id in
            guard let self, let transport, self.street === transport else { return }
            self.openRecoveryLink(id, transport)
        }
        transport.onFrame = { [weak self, weak transport] id, data in
            guard let self, let transport, self.street === transport else { return }
            self.streetLinks[id]?.receive(data)
        }
        transport.onClose = { [weak self, weak transport] id in
            guard let self, let transport, self.street === transport else { return }
            self.forgetStreet(id, retry: true)
        }
        transport.onSignal = { [weak self, weak transport] id, db in
            guard let self, let transport, self.street === transport, self.streetRoute == id,
                  let link = self.streetLinks[id] else { return }
            link.signal(db)
            if self.streetLinks[id] === link { link.onSignal(db) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self, weak transport] in
            guard let self, let transport, self.street === transport, self.session?.recovering == true else { return }
            transport.start()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self, weak transport] in
            guard let self, let transport, self.street === transport, self.session?.recovering == true else { return }
            self.fail("Bluetooth не восстановлен за 45 секунд. Сблизьте телефоны и повторите поиск.")
        }
        objectWillChange.send()
        return true
    }

    func openRecoveryLink(_ id: String, _ transport: StreetRadio) {
        guard transport.canContinueSearch(), let credential = resumeCredential,
              streetLinks[id] == nil, streetLinks.count < 4 else { transport.drop(id); return }
        weak var owner: StreetLink?
        let link = StreetLink(publicData: Data([0]), isPeripheral: transport.isPeripheral(id),
                              resume: credential) { [weak self, weak transport] frame in
            guard let self, let transport, self.street === transport,
                  let owner, self.streetLinks[id] === owner else { return false }
            return transport.send(id, frame)
        }
        owner = link
        streetLinks[id] = link
        link.onEstablished = { [weak self, weak transport, weak link] in
            guard let self, let transport, let link, self.street === transport,
                  self.streetLinks[id] === link, let session = self.session, session.recovering else { return }
            guard transport.canContinueSearch(), session.chatId != nil || self.withinSearchWindow else {
                self.fail("Время восстановления истекло. Повторите поиск.")
                return
            }
            transport.keepOnly(id)
            guard let writes = transport.writeProgress(id) else {
                self.fail("Канал Bluetooth закрыт. Повторите поиск.")
                return
            }
            for (key, value) in self.streetLinks where key != id { value.dispose() }
            self.streetLinks = [id: link]
            self.streetRoute = id
            self.resumeDeadline = 0
            self.restoredLinks += 1
            self.preparationReport = "Восстановлений связи Bluetooth: \(self.restoredLinks)"
            self.status = "Связь Bluetooth восстановлена"
            session.captureBLECompletion = { [weak writes] in writes?.capture() ?? { false } }
            session.bleWriteProgress = { [weak writes] in writes?.completed ?? 0 }
            session.resumeBle()
            self.objectWillChange.send()
        }
        link.onSignal = { [weak self, weak link] db in
            guard let self, let link, self.streetLinks[id] === link, self.streetRoute == id,
                  (-103 ... -1).contains(db) else { return }
            self.meet.streetSignal(db, ProcessInfo.processInfo.systemUptime)
        }
        link.onData = { [weak self, weak link] data in
            guard let self, let link, self.streetLinks[id] === link, self.streetRoute == id,
                  self.connected, self.session?.recovering == false else { return }
            self.acceptData(data)
        }
        link.onClosed = { [weak self, weak link] reason in
            guard let self, let link, self.streetLinks[id] === link else { return }
            self.forgetStreet(id, reason: reason, retry: self.streetRoute != id || link.canRetry)
        }
        link.start()
    }

    func applyRoute(_ id: String, _ link: StreetLink, _ step: StreetRoutes.Step) {
        guard streetLinks[id] === link, let routes = street?.routes else { return }
        guard peer == nil, hasLivePublication else {
            if peer != id { forgetStreet(id) }
            return
        }
        switch step {
        case .discard: forgetStreet(id, duplicateOf: routes.duplicateOwner(id)); return
        case .wait: return
        case .choose, .confirm:
            guard link.choose(), streetLinks[id] === link else { forgetStreet(id, retry: true); return }
            if step == .choose { return }
        case .show: break
        }
        guard let data = routes.card(id) else { forgetStreet(id); return }
        diagnostics.record(.bleRouteSelected)
        for extra in routes.redundant(id) { forgetStreet(extra, duplicateOf: id) }
        recordPreview(id, data)
        if knownEndpoints[id] == nil { forgetStreet(id) }
    }

    func expireDeferred() {
        guard let id = deferred.id, deferred.expired else { return }
        deferred.clear()
        clearSearchAlerts(proposalAlert)
        streetLinks[id]?.decline()
    }

    func deferStreet(_ id: String, _ link: StreetLink) {
        expireDeferred()
        guard deferred.id == nil, canScan, ready, hasLivePublication, knownEndpoints[id] != nil,
              let preview = results.people.first(where: { $0.id == id && $0.state == "discovered" })?.preview,
              radio?.canReceive(id, preview) == true, connections.allow(id),
              deferred.offer(id, request: ConnectionConsent(local: local, preview: preview))
        else { link.decline(); return }
        notifySearch(proposal: true)
    }

    func resumeDeferred() {
        guard let id = deferred.id else { return }
        guard let link = streetLinks[id] else { deferred.clear(); return }
        let preview = results.people.first(where: { $0.id == id })?.preview
        let eligible = canCompare(id) && hasLivePublication && link.pendingProposalIsLive
        guard let request = deferred.take(id, current: preview, eligible: eligible) else {
            link.decline()
            return
        }
        selectStreet(id, link, incoming: true, pending: request)
    }

    func selectStreet(_ id: String, _ link: StreetLink, incoming: Bool, pending: ConnectionConsent? = nil) {
        guard canCompare(id), hasLivePublication, let run = radio,
              let preview = results.people.first(where: { $0.id == id })?.preview else {
            if incoming { link.decline() }
            return
        }
        if incoming {
            guard pending != nil || connections.allow(id), run.receive(id, preview) else { link.decline(); return }
        } else {
            guard run.reserve(id, preview) != nil, run.beginSend(id) else { return }
        }
        peer = id
        // The Bluetooth search can sleep. Once the user needs to compare
        // codes, keep the display awake until stop() resets the idle timer.
        // A manual lock still enters .background and closes the connection.
        UIApplication.shared.isIdleTimerDisabled = true
        consent = pending ?? ConnectionConsent(local: local, preview: preview)
        results.connecting(id)
        diagnostics.record(.connecting)
        if !incoming { link.propose() }
        guard streetLinks[id] === link, peer == id else { return }
        guard consent?.valid() == true, run.beginVerification(id), !link.code.isEmpty else {
            link.decline()
            return
        }
        verify = { [weak self, weak link] accepted in
            guard let self, let link, self.streetLinks[id] === link, self.peer == id else { return }
            if accepted { link.approve() } else { link.decline() }
        }
        status = "Сверьте код на обоих телефонах."
        verificationCode = link.code
    }
}

extension NearbyModel: AdvertiserDelegate {
    func advertiser(_ advertiser: Advertiser, didReceiveConnectionRequestFrom endpointID: EndpointID, with context: Data, connectionRequestHandler: @escaping (Bool) -> Void) {
        guard running, !connected, refresh.phase == .idle, discoveryWait.active, let radio, self.advertiser === advertiser,
              ProcessInfo.processInfo.systemUptime < searchDeadline, Date().timeIntervalSince1970 < publicationEnds
        else { connectionRequestHandler(false); return }
        let id = String(describing: endpointID)
        let now = Int64(Date().timeIntervalSince1970 / 60)
        guard let preview = PublicPreview.decode(context, now: now), radio.canReceive(id, preview),
              !results.hidden(preview.nonce, now: now), local.matching(preview.card, nowMinutes: now).matched,
              connections.allow(id), results.advertised(id, data: context, now: now, local: local),
              radio.receive(id, preview) else { connectionRequestHandler(false); return }
        recordEncounter(preview)
        consent?.reject()
        consent = ConnectionConsent(local: local, preview: preview)
        knownEndpoints[id] = endpointID; results.connecting(id)
        peer = endpointID; connectionRequestHandler(true); objectWillChange.send()
    }
}
extension NearbyModel: DiscovererDelegate {
    func discoverer(_ discoverer: Discoverer, didFind endpointID: EndpointID, with context: Data) {
        guard self.discoverer === discoverer else { return }
        recordPreview(endpointID, context)
    }
    private func recordPreview(_ endpointID: EndpointID, _ context: Data) {
        guard running, let radio, peer == nil else { return }
        let id = String(describing: endpointID)
        let now = Int64(Date().timeIntervalSince1970 / 60)
        diagnostics.record(.found)
        guard refresh.phase != .stopping && refresh.phase != .pendingStart else { return }
        let inspected = PublicPreview.inspect(context, now: now)
        if let preview = inspected.preview {
            if preview.nonce == radio.nonce {
                results.lost(id); knownEndpoints.removeValue(forKey: id); objectWillChange.send(); return
            }
            for old in results.people where old.id != id && old.preview?.nonce == preview.nonce {
                results.lost(old.id); knownEndpoints.removeValue(forKey: old.id)
                if street != nil { forgetStreet(old.id) }
            }
        }
        if results.advertised(id, data: context, now: now, local: local) {
            knownEndpoints[id] = endpointID; diagnostics.record(.accepted)
            refreshKnown(id)
            if let preview = inspected.preview {
                recordEncounter(preview)
                let status = local.matching(preview.card, nowMinutes: now).status
                diagnostics.record(status == "match" ? .match : status == "no_match" ? .noMatch : .clarify)
                if status == "match" { notifySearch(proposal: false) }
            }
        } else if let problem = inspected.problem { diagnostics.reject(problem) }
        else { diagnostics.record(.hiddenOrCapacity) }
        let visible = Set(results.people.filter { $0.state == "discovered" && $0.preview?.fresh(now) == true }.map { $0.id })
        knownEndpoints = knownEndpoints.filter { visible.contains($0.key) }
        objectWillChange.send()
    }
    func discoverer(_ discoverer: Discoverer, didLose endpointID: EndpointID) {
        guard self.discoverer === discoverer else { return }; diagnostics.record(.lost); knownEndpoints.removeValue(forKey: String(describing: endpointID)); results.lost(String(describing: endpointID)); objectWillChange.send()
    }
}
extension NearbyModel: ConnectionManagerDelegate {
    func connectionManager(_ connectionManager: ConnectionManager, didReceive verificationCode: String, from endpointID: EndpointID, verificationHandler: @escaping (Bool) -> Void) {
        guard running, manager === connectionManager, peer == endpointID, consent?.valid() == true, verify == nil, !verificationCode.isEmpty, radio?.beginVerification(String(describing: endpointID)) == true else { verificationHandler(false); return }
        diagnostics.record(.connecting)
        verify = verificationHandler; self.verificationCode = verificationCode
    }
    func connectionManager(_ connectionManager: ConnectionManager, didChangeTo state: ConnectionState, for endpointID: EndpointID) {
        guard running, manager === connectionManager, peer == endpointID else { return }
        switch state {
        case .connecting: status = "Подключение…"
        case .connected:
            establish(endpointID)
        case .disconnected: fail("Связь потеряна. Запустите поиск заново")
        case .rejected: fail("Подключение отклонено")
        @unknown default: fail("Неизвестное состояние соединения")
        }
        objectWillChange.send()
    }

    private func establish(_ id: EndpointID) {
        guard !connected, peer == id, let run = radio else { return }
        guard hasLivePublication, let consent, consent.canEstablish() else {
            fail("Нет действующего согласия на подключение")
            return
        }
        let memory: RememberPeer?
        if remember && !checkingPair {
            do {
                let name = profileNickname.trimmingCharacters(in: .whitespacesAndNewlines)
                memory = try RememberPeer.make(storage: storage, mine: run.nonce, theirs: consent.preview.nonce,
                                               name: name.isEmpty ? "Участник" : name)
            }
            catch { fail("Не удалось открыть ключ профиля"); return }
        } else { memory = nil }
        diagnostics.record(.connected)
        run.stop()
        for old in results.people where old.state == "discovered" { results.lost(old.id) }
        knownEndpoints.removeAll()
        proximity.stop()
        if let street {
            street.keepOnly(id)
            streetRoute = id
            resumeCredential = streetLinks[id]?.takeResume()
            streetLinks = streetLinks.filter { $0.key == id }
        } else {
            advertiser?.stopAdvertising()
            discoverer?.stopDiscovery()
        }
        results.connected(id)
        connected = true
        status = "Соединение подтверждено"
        session = Session(local: local, expectedRemote: consent.preview.card, memory: memory, invites: invites,
                          searchIsLive: { [weak self] in self?.withinSearchWindow == true }) { [weak self, weak run] data in
            guard let self, let run, self.radio === run, self.connected, self.peer == id else { return }
            self.transmit(data)
        }
        if let street {
            guard let writes = street.writeProgress(id) else { fail("Канал Bluetooth закрыт. Повторите поиск."); return }
            session?.captureBLECompletion = { [weak writes] in writes?.capture() ?? { false } }
            session?.bleWriteProgress = { [weak writes] in writes?.completed ?? 0 }
        }
        session?.start()
    }

    private func transmit(_ data: Data) {
        guard connected, let peer else { return }
        if let net = onlineSearch {
            if net.channel?.sendData(data) != true { status = "Связь с чатом прервалась. Проверьте интернет." }
        } else if street != nil {
            guard let id = streetRoute, let link = streetLinks[id] else { return }
            if !link.sendData(data) && streetLinks[id] === link {
                status = "Не удалось передать данные по Bluetooth. Проверьте связь."
            }
        } else if let manager {
            _ = manager.send(data, to: [peer]) { [weak self, weak manager] error in
                DispatchQueue.main.async {
                    guard let self, let manager, self.manager === manager else { return }
                    if error != nil { self.status = "Ошибка передачи. Ожидаем повтор или подтверждение" }
                }
            }
        }
    }

    func connectionManager(_ connectionManager: ConnectionManager, didReceive data: Data, withID payloadID: PayloadID, from endpointID: EndpointID) {
        guard manager === connectionManager, connected, peer == endpointID else { return }
        acceptData(data)
    }
    private func acceptData(_ data: Data) {
        if data.starts(with:"WHR1|".utf8) {return}
        if data.starts(with:"WHI2|".utf8) || data.starts(with:"WHD2|".utf8) {
            if onlineSearch == nil && session?.remote != nil { meet.receive(data) }
            return
        }
        session?.receive(data); if let reason = session?.fatal { fail(reason); return }; syncResult(); tickOnline(); objectWillChange.send()
    }
    func connectionManager(_ connectionManager: ConnectionManager, didReceive stream: InputStream, withID payloadID: PayloadID, from endpointID: EndpointID, cancellationToken token: CancellationToken) { stream.close() }
    func connectionManager(_ connectionManager: ConnectionManager, didStartReceivingResourceWithID payloadID: PayloadID, from endpointID: EndpointID, at localURL: URL, withName name: String, cancellationToken token: CancellationToken) {}
    func connectionManager(_ connectionManager: ConnectionManager, didReceiveTransferUpdate update: TransferUpdate, from endpointID: EndpointID, forPayload payloadID: PayloadID) {
        guard manager === connectionManager, peer == endpointID else { return }
        switch update {
        case .failure, .canceled: status = "Ошибка передачи. Ожидаем повтор или подтверждение"
        default: break // Delivery is confirmed only by application-level ACK.
        }
    }
}
