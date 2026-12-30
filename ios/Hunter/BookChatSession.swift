#if os(iOS) && canImport(CryptoKit)
import SwiftUI
import UIKit
import UserNotifications
import CryptoKit

/// Active sessions have explicit per-contact consent. Keeping a session here
/// never grants location/Bluetooth access, starts audio or restores a chat at boot.
@MainActor final class BookChats: NSObject, ObservableObject {
    static let shared = BookChats()
    @Published private(set) var sessions = [String:BookExchange]()
    @Published var importedPeer: String?
    private var backgroundID: UIBackgroundTaskIdentifier = .invalid

    private override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self,selector:#selector(revoke(_:)),name:.hunterCancelLocation,object:nil)
        center.addObserver(self,selector:#selector(resumed),name:UIApplication.didBecomeActiveNotification,object:nil)
        center.addObserver(self,selector:#selector(unlocked),name:UIApplication.protectedDataDidBecomeAvailableNotification,object:nil)
        center.addObserver(self,selector:#selector(background),name:UIApplication.didEnterBackgroundNotification,object:nil)
    }
    func activate(_ session: BookExchange, peer: String) {
        if let old = sessions[peer], old !== session { old.stop() }
        sessions[peer] = session
    }
    func remove(_ session: BookExchange, peer: String) {
        if sessions[peer] === session { sessions.removeValue(forKey:peer) }
        if sessions.isEmpty { endGrace() }
    }
    func stopAll() { for entry in Array(sessions.values) { entry.stop() } }
    @objc private func revoke(_ note: Notification) {
        guard let peer = note.object as? String else { return }
        if importedPeer == peer { importedPeer = nil }
        sessions[peer]?.stop()
        BookExchange.clearAlerts(peer)
    }
    @objc private func unlocked() {
        for entry in Array(sessions.values) { entry.reload() }
    }
    @objc private func resumed() {
        endGrace()
        for entry in Array(sessions.values) { entry.resumeConnection() }
    }
    @objc private func background() {
        for entry in Array(sessions.values) where !entry.backgroundAllowed { entry.stop() }
        guard !sessions.isEmpty, backgroundID == .invalid else { return }
        // Only finish outstanding sends and acknowledgements in the time iOS grants.
        guard sessions.values.contains(where: { $0.hasWork }) else { return }
        backgroundID = UIApplication.shared.beginBackgroundTask(withName:"Finish chat delivery") { [weak self] in
            Task { @MainActor in self?.endGrace() }
        }
        Task { @MainActor [weak self] in
            guard let taskID = self?.backgroundID else { return }
            for _ in 0..<18 {
                try? await Task.sleep(nanoseconds:1_000_000_000)
                guard let self, self.backgroundID == taskID else { return }
                if !self.sessions.values.contains(where: { $0.hasWork }) { break }
            }
            if self?.backgroundID == taskID { self?.endGrace() }
        }
    }
    private func endGrace() {
        if backgroundID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundID)
            backgroundID = .invalid
        }
    }
}

@MainActor struct BookChatBar: View {
    @ObservedObject private var hub = BookChats.shared
    var body: some View {
        let n = hub.sessions.values.filter { $0.backgroundAllowed }.count
        if hub.importedPeer != nil {
            HStack {
                Label("Сообщение сохранено в записной книге", systemImage:"envelope.fill").font(.footnote)
                Spacer()
                Button("Скрыть") { hub.importedPeer = nil }.font(.footnote)
            }.padding(.horizontal,14).background(HunterStyle.night)
        }
        if n > 0 {
            HStack {
                Label("Чаты в фоне · \(n)",systemImage:"message.badge")
                    .font(.footnote.weight(.semibold))
                Spacer()
                Button("Отключить чаты",role:.destructive) { hub.stopAll() }
                    .buttonStyle(.bordered).font(.footnote.bold())
            }.padding(.horizontal,14).background(HunterStyle.night)
        }
    }
}

/// While the phone is locked, only already authenticated ciphertext may be spooled.
/// Never weaken the file protection of the archive or persist a decryption key here.
@MainActor final class BookExchange: ObservableObject {
    @Published private(set) var contact: BookContact?
    @Published private(set) var archive: SavedChat?
    @Published private(set) var allowed = false
    @Published private(set) var backgroundAllowed = false
    @Published private(set) var status = ""
    @Published private(set) var delivered = Set<String>()
    @Published private(set) var remoteKey: String?
    @Published var alertNote = ""
    private var setup: BookEvent?
    private var alertJobs = [String:Task<Void,Never>]()
    private var attemptedPush = Set<String>()
    private var offeredAt: TimeInterval = -100
    @Published var note = ""
    @Published var message = ""
    @Published var placeDraft = ""
    var busy: Bool { false }
    var hasWork: Bool { !posts.isEmpty || contact?.pending.isEmpty == false }
    private var storage: ChatArchive?
    private var subscription: Task<Void,Never>?
    private var retries: Task<Void,Never>?
    private var posts = [String:Task<Void,Never>]()
    private var next = [String:TimeInterval]()
    private var attempts = [String:Int]()
    private var generation = UUID()
    private var connected = false
    private var helloTime: TimeInterval = -100
    private var visible = false
    private var seenLocked = Set<String>()
    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var unlocked: Bool { UIApplication.shared.isProtectedDataAvailable }
    private var active: Bool { UIApplication.shared.applicationState == .active }
    private static func alertID(_ peer: String) -> String { "hunter-book-" + String(peer.prefix(24)) }
    static func clearAlerts(_ peer: String) {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers:[alertID(peer)])
        center.removePendingNotificationRequests(withIdentifiers:[alertID(peer)])
    }
    private func showAlert(_ peer: String) {
        guard backgroundAllowed, !active || !visible else { return }
        let content = UNMutableNotificationContent()
        content.title = "WI FI охотник"
        content.body = "Новое сообщение в записной книге"
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier:Self.alertID(peer),content:content,trigger:nil),
            withCompletionHandler:nil)
    }
    func show(_ storage: ChatArchive, _ peer: String) {
        visible = true
        load(storage,peer)
        Self.clearAlerts(peer)
    }
    func hide() {
        visible = false
        message = ""
        placeDraft = ""
        if !backgroundAllowed { stop() }
    }
    private func inbox(_ c: BookContact, _ disk: ChatArchive) -> URL {
        disk.directory.appendingPathComponent(c.peer + ".book-inbox")
    }
    private func encryptedRows(_ file: URL) throws -> [String] {
        guard FileManager.default.fileExists(atPath:file.path) else { return [] }
        guard let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= 6_000_000
        else { throw BookFailure.invalid }
        let rows = try JSONDecoder().decode([String].self,from:Data(contentsOf:file))
        guard rows.count <= 1100 else { throw BookFailure.invalid }
        return rows
    }
    private func spool(_ event: BookEvent, wire: String, current: BookContact, disk: ChatArchive) throws -> Bool {
        let key = event.kind + event.id
        if seenLocked.contains(key) { return false }
        let file = inbox(current,disk)
        var rows = try encryptedRows(file)
        guard rows.count < 1100, wire.utf8.count <= 4096 else { throw BookFailure.invalid }
        rows.append(wire)
        let data = try JSONEncoder().encode(rows)
        guard data.count <= 6_000_000 else { throw BookFailure.invalid }
        try data.write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        seenLocked.insert(key)
        return true
    }
    private func drain(_ c: BookContact, disk: ChatArchive) throws {
        let file = inbox(c,disk)
        guard FileManager.default.fileExists(atPath:file.path) else { seenLocked.removeAll(); return }
        let events = try encryptedRows(file).compactMap {
            try? BookRelay.open(secret:c.secret,peer:c.peer,envelope:$0,now:bookNow())
        }.filter { $0.at >= c.since-300 }
        let incoming = events.filter { $0.kind != "ack" && $0.kind != "hello" }
        if !incoming.isEmpty { try disk.book.merge(c.peer,events:incoming) }
        for event in events where event.kind == "ack" && c.pending.contains(event.id) {
            try disk.book.acknowledge(c.peer,id:event.id)
            delivered.insert(event.id)
        }
        try FileManager.default.removeItem(at:file)
        seenLocked.removeAll()
    }
    func load(_ storage: ChatArchive, _ peer: String) {
        guard unlocked else { return }
        do {
            guard !storage.blocked(peer), let current = try storage.book.find(peer) else {
                stop()
                contact = nil
                archive = nil
                note = "Контакт больше недоступен."
                return
            }
            if let old = contact, old.secret != current.secret || old.selfId != current.selfId || old.since != current.since {
                stop()
                delivered.removeAll()
            }
            self.storage = storage
            try drain(current,disk:storage)
            contact = try storage.book.find(peer)
            archive = try storage.load(peer)
        } catch {
            stop()
            contact = nil
            archive = nil
            note = "Не удалось открыть сохранённые данные."
        }
    }
    func reload() {
        if let disk = storage, let c = contact { load(disk,c.peer) }
    }
    func allow(background: Bool) {
        guard active, unlocked, let c = contact, let disk = storage else { return }
        load(disk,c.peer)
        guard let current = contact, current.secret == c.secret, current.since == c.since,
              current.selfId == c.selfId, !disk.blocked(c.peer) else { return }
        guard BookChats.shared.sessions.count < 10 || BookChats.shared.sessions[c.peer] != nil else {
            note = "Уже включены десять чатов. Отключите один из них."
            return
        }
        allowed = true
        backgroundAllowed = background
        BookChats.shared.activate(self,peer:c.peer)
        note = ""
        if background {
            UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound]) { [weak self] ok,_ in
                Task { @MainActor in
                    if !ok, self?.backgroundAllowed == true { self?.note = "Чтобы видеть оповещения, разрешите уведомления в настройках iPhone." }
                }
            }
        }
        connect()
    }
    private func reset() {
        generation = UUID()
        subscription?.cancel()
        retries?.cancel()
        subscription = nil
        retries = nil
        for task in posts.values { task.cancel() }
        for task in alertJobs.values { task.cancel() }
        alertJobs.removeAll()
        posts.removeAll()
        next.removeAll()
        attempts.removeAll()
        connected = false
    }
    func stop() {
        allowed = false
        backgroundAllowed = false
        setup = nil
        remoteKey = nil
        alertNote = ""
        reset()
        status = ""
        if let c = contact {
            BookChats.shared.remove(self,peer:c.peer)
            Self.clearAlerts(c.peer)
        }
    }
    func resumeConnection() {
        guard allowed, active else { return }
        reload()
        if allowed { connect() }
    }
    func refresh() { resumeConnection() }
    private func route(_ c: BookContact) -> BookContact {
        BookContact(peer:c.peer,selfId:c.selfId,name:"",topic:"",at:c.at,secret:c.secret,events:[],since:c.since)
    }
    private func connect() {
        guard allowed, let c = contact else { return }
        reset()
        let token = generation, address = route(c)
        status = "Подключаемся…"
        subscription = Task { @MainActor [weak self] in
            var delay: UInt64 = 2
            while !Task.isCancelled {
                let started = ProcessInfo.processInfo.systemUptime
                do {
                    try await BookWire.stream(contact:address,ready:{ [weak self] in
                        Task { @MainActor in
                            guard let self, self.generation == token, self.allowed else { return }
                            self.connected = true
                            self.status = "На связи с сервером"
                            self.post(BookWire.hello())
                            self.offerKey()
                            self.pump()
                        }
                    },receive:{ [weak self] event, wire in
                        Task { @MainActor in
                            guard let self, self.generation == token, self.allowed else { return }
                            self.receive(event,wire:wire)
                        }
                    })
                } catch { if Task.isCancelled { return } }
                guard !Task.isCancelled, self?.generation == token else { return }
                self?.connected = false
                self?.status = "Связь прервалась. Подключаемся снова…"
                if ProcessInfo.processInfo.systemUptime - started >= 30 { delay = 2 }
                do { try await Task.sleep(nanoseconds:delay*1_000_000_000) } catch { return }
                delay = min(30,delay*2)
            }
        }
        retries = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds:2_000_000_000) } catch { return }
                guard let self, self.generation == token, self.allowed else { return }
                self.pump()
            }
        }
    }
    func send(_ kind: String, _ text: String, storage: ChatArchive) {
        guard allowed, active, let c = contact else { return }
        do {
            let event = try BookEvent.create(kind:kind,text:text.trimmingCharacters(in:.whitespacesAndNewlines))
            guard let current = try storage.book.find(c.peer), current.secret == c.secret,
                  current.selfId == c.selfId, current.since == c.since else { stop(); return }
            _ = try BookWire.publication(contact:current,event:event,now:bookNow())
            try storage.book.queue(c.peer,event:event)
            contact = try storage.book.find(c.peer)
            if kind == "text" { message = "" }
            if kind == "place" { placeDraft = "" }
            note = ""
            pump()
        } catch { note = "Не удалось сохранить сообщение. Проверьте текст, память и очередь отправки." }
    }
    func imported(_ event: BookEvent) {
        guard allowed else { return }
        reload()
        if contact?.events.contains(event) == true { post(BookWire.ack(event.id)) }
    }
    func requestKey() {
        guard connected else { alertNote = "Сначала дождитесь подключения к чату."; return }
        post(BookWire.hello())
        alertNote = "Ожидаем открытый ключ. Оба телефона должны быть на связи."
    }
    private func offerKey() {
        guard uptime - offeredAt >= 4, let disk = storage, let c = contact,
              let value = try? BookWake.key(c,disk) else { return }
        offeredAt = uptime
        post(BookWire.vapid(value))
    }
    func configure(_ subscription: String) {
        guard connected, active, backgroundAllowed, let disk = storage, let c = contact else {
            alertNote = "Подключите фоновый чат на обоих телефонах."
            return
        }
        guard subscription == "-" || (remoteKey != nil && AppleWebPush.valid(subscription,publicKey:remoteKey ?? "")) else {
            alertNote = "Код не подходит. Проверьте собеседника и ключ подписки."
            return
        }
        do {
            var item = try BookWake.state(c,disk,create:true)
            item.receiving = subscription != "-"
            try BookWake.write(item,c,disk)
            let event = BookWire.push(subscription)
            setup = event
            alertNote = "Запрос отправлен. Дождитесь подтверждения второго телефона."
            post(event)
        } catch { alertNote = "Не удалось сохранить настройку уведомлений." }
    }
    private func scheduleAlert(_ event: BookEvent, _ token: UUID) {
        guard event.kind == "text", alertJobs[event.id] == nil, !attemptedPush.contains(event.id),
              let c = contact, let disk = storage, (try? BookWake.state(c,disk))?.route != nil else { return }
        let target = route(c)
        alertJobs[event.id] = Task { @MainActor [weak self] in
            defer { if self?.generation == token { self?.alertJobs[event.id] = nil } }
            do { try await Task.sleep(nanoseconds:3_000_000_000) } catch { return }
            guard let self, self.allowed, self.generation == token, self.contact?.pending.contains(event.id) == true,
                  !self.seenLocked.contains("ack" + event.id) else { return }
            self.attemptedPush.insert(event.id)
            do { try await BookWake.alert(event,target,disk) }
            catch { if !Task.isCancelled { self.alertNote = "Оповещение не подтверждено. Сообщение остаётся в очереди." } }
        }
    }
    private func receive(_ event: BookEvent, wire: String) {
        guard allowed, let c = contact, let disk = storage else { return }
        if event.kind == "vapid" {
            remoteKey = event.text
            if setup == nil { alertNote = "" }
            return
        }
        if event.kind == "push" {
            if (try? BookWake.enroll(event,c,disk)) != nil { post(BookWire.pushAck(event.id)) }
            return
        }
        if event.kind == "pushack" {
            if let setup, setup.id == event.id {
                alertNote = setup.text == "-" ? "Контакт отключил оповещения." : "Подписка подтверждена собеседником."
                self.setup = nil
            }
            return
        }
        if event.kind == "hello" {
            offerKey()
            if uptime - helloTime >= 5 {
                helloTime = uptime
                next.removeAll()
                pump()
            }
            return
        }
        let receipt = event.kind == "ack"
        guard receipt || ["text","place","clear"].contains(event.kind) else { return }
        if receipt && !c.pending.contains(event.id) { return }
        let known = c.events.contains { !$0.outgoing && $0.id == event.id }
        do {
            var isNew = !known
            if !unlocked {
                if receipt || !known { isNew = try spool(event,wire:wire,current:c,disk:disk) }
            } else {
                guard let saved = try disk.book.find(c.peer), saved.secret == c.secret,
                      saved.selfId == c.selfId, saved.since == c.since else { stop(); return }
                if receipt {
                    try disk.book.acknowledge(c.peer,id:event.id)
                    delivered.insert(event.id)
                } else if !known {
                    try disk.book.merge(c.peer,events:[event])
                }
                contact = try disk.book.find(c.peer)
                if !receipt && contact?.events.contains(where: { !$0.outgoing && $0.id == event.id }) != true { return }
            }
            if receipt {
                alertJobs.removeValue(forKey:event.id)?.cancel()
                attemptedPush.remove(event.id)
                next[event.id] = nil
                attempts[event.id] = nil
            } else {
                post(BookWire.ack(event.id))
                if isNew && event.kind == "text" { showAlert(c.peer) }
            }
        } catch { note = "Запись не сохранена. Доставка не подтверждена." }
    }
    private func pump() {
        guard allowed, connected, let c = contact, let storage else { return }
        if unlocked {
            guard let current = try? storage.book.find(c.peer), current.secret == c.secret,
                  current.selfId == c.selfId, current.since == c.since else { stop(); return }
            if current.events != c.events || current.pending != c.pending { contact = current }
        }
        guard let current = contact else { return }
        let ids = Set(current.pending)
        let rows = current.events.filter { e in
            e.outgoing && ids.contains(e.id) && posts["data" + e.id] == nil &&
            (next[e.id] ?? 0) <= uptime && !seenLocked.contains("ack" + e.id) &&
            (e.until == 0 || e.until > bookNow())
        }.sorted { (attempts[$0.id] ?? 0) < (attempts[$1.id] ?? 0) }
        let available = max(0,3-posts.keys.filter { $0.hasPrefix("data") }.count)
        for event in rows.prefix(available) { post(event) }
    }
    private func post(_ event: BookEvent) {
        guard allowed, let c = contact else { return }
        let control = !["text","place","clear"].contains(event.kind)
        let key = (control ? event.kind : "data") + event.id
        guard posts[key] == nil, posts.count < 24 else { return }
        if !control {
            let count = min((attempts[event.id] ?? 0)+1,7)
            attempts[event.id] = count
            next[event.id] = uptime + [0.0,6,15,35,75,150,300,600][count]
        }
        let token = generation, target = route(c)
        posts[key] = Task { @MainActor [weak self] in
            guard let self, self.allowed, self.generation == token, !Task.isCancelled else { return }
            defer { if self.generation == token { self.posts[key] = nil } }
            if !control && self.contact?.pending.contains(event.id) != true { return }
            do {
                try await BookWire.publish(contact:target,event:event)
                if self.generation == token && !Task.isCancelled && self.contact?.pending.contains(event.id) == true {
                    self.scheduleAlert(event,token)
                }
            }
            catch {
                if !Task.isCancelled && self.generation == token && !control {
                    self.status = "Сообщение в очереди. Повторим отправку."
                }
            }
        }
    }
}
#endif
