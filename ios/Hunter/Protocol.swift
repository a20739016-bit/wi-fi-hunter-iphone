import Foundation

struct Card: Codable, Equatable {
    let category: String
    let action: String
    let topic: String
    let matcherVersion: Int
    let createdAtMinutes: Int64
    let utcOffsetMinutes: Int
    let confirmed: ConfirmedRequest?
    init(category: String, action: String, topic: String, matcherVersion: Int = SemanticCatalog.version, createdAtMinutes: Int64 = Int64(Date().timeIntervalSince1970 / 60), utcOffsetMinutes: Int = TimeZone.current.secondsFromGMT() / 60, confirmed: ConfirmedRequest? = nil) {
        self.category = category; self.action = action; self.topic = topic; self.matcherVersion = matcherVersion; self.createdAtMinutes = createdAtMinutes; self.utcOffsetMinutes = utcOffsetMinutes; self.confirmed = confirmed
    }
    private enum CodingKeys: String, CodingKey { case category, action, topic, matcherVersion, createdAtMinutes, utcOffsetMinutes, confirmed }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        confirmed = try c.decodeIfPresent(ConfirmedRequest.self, forKey: .confirmed)
        category = try c.decode(String.self, forKey: .category)
        action = try c.decode(String.self, forKey: .action)
        topic = try c.decode(String.self, forKey: .topic)
        matcherVersion = try c.decodeIfPresent(Int.self, forKey: .matcherVersion) ?? 0
        createdAtMinutes = try c.decodeIfPresent(Int64.self, forKey: .createdAtMinutes) ?? 0
        utcOffsetMinutes = try c.decodeIfPresent(Int.self, forKey: .utcOffsetMinutes) ?? 9999
    }
    var valid: Bool {
        let categories = ["social", "services", "goods", "work", "activities"]
        let actions = ["social", "activities"].contains(category) ? ["together"] : ["need", "offer"]
        return categories.contains(category) && actions.contains(action) && !topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && topic.utf16.count <= 1000 && (confirmed?.issues(category).isEmpty ?? true)
    }
    func matching(_ other: Card, nowMinutes: Int64? = nil) -> MatchResult { SemanticMatcher.compare(self, other, nowMinutes: nowMinutes) }
    func matches(_ other: Card) -> Bool { matching(other).matched }
}
struct Wire: Codable {
    var v = 1
    var id = UUID().uuidString
    var type: String
    var card: Card? = nil
    var inviteId: String? = nil
    var text: String? = nil
    var replyTo: String? = nil
    var profile: PeerOffer? = nil
    // Missing on the first INVITE and on legacy senders.
    var remainingMs: Int? = nil
}
struct ChatLine: Identifiable, Codable {
    let id: String
    let text: String
    var status: String
    var outgoing = false
    var attempts = 0
}
final class Session {
    let local: Card
    private let clock: () -> TimeInterval
    private let wallClock: () -> Int64
    // Connection approval may have spent most of the original search window
    // waiting for unlock. Never grant a new search window at that point.
    private let searchIsLive: () -> Bool
    private let expectedRemote: Card?
    private let output: (Data) -> Void
    private(set) var remote: Card?
    private(set) var outgoing: String?
    private(set) var incoming: String?
    private(set) var chatId: String?
    private(set) var recovering = false
    private(set) var lines: [ChatLine] = []
    var notice = "Ожидаем карточку"
    var draft = ""
    private var memory: RememberPeer?
    private let preauthorized: Bool
    private let invites: InviteGate
    private(set) var contact: String?
    private var pendingBook: BookLink?
    private(set) var bookSaved = false
    private(set) var fatal: String?
    private var ready = false
    private var dirty = false
    private var invitation: Wire?
    // Keep at most one reordered invitation until this session verifies its CARD.
    // Time spent waiting for the card counts towards the original response window.
    private var earlyInvite: (id: String, until: TimeInterval)?
    private func receiveInvitation(_ id: String, until: TimeInterval) {
        guard active, clock() < until, chatId == nil, incoming == nil, outgoing == nil else {
            emit(Wire(type: "REJECT", inviteId: id))
            return
        }
        if remote == nil && earlyInvite == nil {
            earlyInvite = (id, until)
            return
        }
        guard matches, invites.allow(contact ?? "anonymous") else {
            emit(Wire(type: "REJECT", inviteId: id))
            return
        }
        incoming = id; pendingUntil = until; notice = "Входящее приглашение"
    }
    private var lastAnswer: Wire?
    private var answerRepeats = 0
    private var nextAnswer: TimeInterval = 0
    private var answerUntil: TimeInterval = 0
    private var peerInChat = false
    private var nextInvite: TimeInterval = 0
    private var repeatCount = 0
    private var cardPacket: Wire?
    private var nextCard: TimeInterval = 0
    private var cardAttempts = 0
    private var pending: [String: Wire] = [:]
    private var retryAt: [String: TimeInterval] = [:]
    private var retries: [String: Int] = [:]
    // Installed only on direct Bluetooth sessions. Capture after output has
    // enqueued the entire message. The completion belongs to this attempt.
    var captureBLECompletion: (() -> (() -> Bool))?
    var bleWriteProgress: (() -> UInt64)?
    private struct PendingWrite {
        let complete: () -> Bool
        var progress: UInt64
        var lastAdvance: TimeInterval
        var stalled = false
    }
    private var queued: [String: PendingWrite] = [:]
    private var awaitingAckSince: [String: TimeInterval] = [:]
    private var bleAckWait: TimeInterval = 12
    private var writeEpoch: UInt64 = 0

    // Keep the original chat, draft, invitation deadlines and attempt counts.
    // A CoreBluetooth completion from the old transport cannot acknowledge a
    // new write. Only actively scheduled messages are eligible for replay.
    func pauseBle() {
        guard alive, !recovering else { return }
        findMine = 0; findOther = 0
        recovering = true
        writeEpoch &+= 1
        for id in Array(retryAt.keys) { retryAt[id] = .infinity }
        for (id, write) in queued {
            if !write.stalled {
                retryAt[id] = .infinity
            } else if let i = lines.firstIndex(where: { $0.id == id }) {
                lines[i].status = "Нет подтверждения"
                dirty = true
            }
        }
        queued.removeAll()
        awaitingAckSince.removeAll()
    }

    // The owner calls this after binding the previous session to a verified
    // fresh link. Never run start() again or implicitly grant an invitation.
    func resumeBle() {
        guard alive, recovering else { return }
        tick() // Expire invitations before emitting anything.
        recovering = false
        let epoch = writeEpoch
        func current() -> Bool { alive && !recovering && epoch == writeEpoch }
        if active, chatId == nil, let cardPacket {
            nextCard = clock() + 3
            cardAttempts += 1
            emit(cardPacket)
        }
        if current(), active, outgoing != nil, clock() < pendingUntil {
            nextInvite = clock() + 3
            repeatCount += 1
            repeatInvitation()
        }
        if current(), active, !peerInChat, clock() < answerUntil, let lastAnswer {
            nextAnswer = clock() + 3
            answerRepeats += 1
            emit(lastAnswer)
        }
        // Queue in display order. A synchronous ACK, pause or close can
        // invalidate the remainder during any single attempt.
        for id in lines.map(\.id) {
            guard current() else { return }
            if retryAt[id] == TimeInterval.infinity { attempt(id) }
        }
    }

    private func repeatInvitation() {
        guard var packet = invitation else { return }
        let remaining = Int(min(120, max(0, pendingUntil - clock())) * 1000)
        guard remaining > 0 else { return }
        packet.remainingMs = remaining
        emit(packet)
    }

    private func abort(_ reason: String) {
        close(); fatal = reason; notice = reason
    }
    @discardableResult private func save() -> Bool {
        guard ready, let memory, let contact, let remote else { dirty = false; return true }
        do {
            try memory.storage.save(SavedChat(peer: contact, topic: remote.topic, draft: draft,
                                              lines: lines, updated: wallClock()))
            dirty = false
            return true
        } catch { notice = "Ошибка сохранения. Проверьте свободное место"; return false }
    }
    func saveDraft() { if alive && ready { save() } }
    // A profile received after the chat starts lives in memory until both opt in.
    private var pendingSave: PeerOffer?
    private var pendingUntilSave: TimeInterval = 0
    private var savingUntil: TimeInterval = 0
    private var saveRetry: TimeInterval = 0
    private var saveTries = 0
    var saveOffered: Bool { pendingSave != nil && pendingUntilSave > clock() && !bookSaved }
    var saving: Bool { chatId != nil && !bookSaved && savingUntil > clock() }
    var saveTitle: String {
        if bookSaved { return "Контакт сохранён" }
        if saving { return "Ждём согласия на сохранение" }
        return saveOffered ? "Сохранить друг друга" : "Добавить в контакты"
    }
    func saveContact(_ identity: () throws -> RememberPeer) {
        guard let id = chatId, alive, !recovering, !bookSaved, !saving else { return }
        if memory == nil {
            do { memory = try identity() } catch { notice = "Не удалось открыть ключ контакта"; return }
        }
        savingUntil = clock() + 90
        saveTries = 0
        notice = "Запрос на сохранение отправлен"
        if saveOffered, let pendingSave { acceptSave(id, pendingSave, reply: true) }
        else { sendSave(id) }
    }
    private func sendSave(_ id: String) {
        guard let memory else { return }
        saveRetry = clock() + 5
        saveTries += 1
        emit(Wire(type: "SAVE", inviteId: id, profile: memory.offer))
    }
    private func acceptSave(_ id: String, _ offer: PeerOffer, reply: Bool) {
        guard let memory, let remote else { return }
        guard let key = memory.identify(offer), contact == nil || contact == key, let makeLink = memory.bookLink
        else { notice = "Не удалось проверить профиль"; savingUntil = 0; return }
        guard !memory.storage.blocked(key) else { abort("Этот профиль заблокирован"); return }
        do {
            let link = try makeLink(offer, key)
            if !bookSaved {
                if !ready {
                    let old = try memory.storage.load(key)
                    var ids = Set<String>()
                    let combined = ((old?.lines ?? []) + lines).filter { ids.insert($0.id).inserted }
                    var drafts = draft
                    if let text = old?.draft, !text.isEmpty, text != draft {
                        drafts = draft.isEmpty ? text : text + "\n" + draft
                    }
                    guard combined.count <= 500, drafts.utf16.count <= 2000 else {
                        notice = "В истории мало места. Прежняя переписка сохранена"; savingUntil = 0; return
                    }
                    try memory.storage.save(SavedChat(peer: key, topic: remote.topic, draft: drafts,
                                                      lines: combined, updated: wallClock()))
                    lines = combined; draft = drafts; ready = true; contact = key
                }
                try memory.storage.book.remember(key, link: link, topic: remote.topic)
                bookSaved = true; pendingSave = nil; savingUntil = 0
                notice = "Контакт и переписка сохранены"
            }
            if reply { emit(Wire(type: "SAVE_OK", inviteId: id, profile: memory.offer)) }
        } catch { savingUntil = 0; notice = "Не удалось проверить или записать контакт" }
    }
    private var findMine: TimeInterval = 0
    private var findOther: TimeInterval = 0
    var findWaiting: Bool { chatId != nil && findMine > clock() }
    var findAsked: Bool { chatId != nil && findOther > clock() }
    var findIndex: Int? {
        guard let chatId, findWaiting, findAsked, !recovering else { return nil }
        return chatId.utf8.reduce(0) { $0 + Int($1) } % 4
    }
    var findTitle: String {
        if findIndex != nil { return "Скрыть сигнал" }
        if findWaiting { return "Отменить запрос сигнала" }
        return findAsked ? "Показать общий цвет" : "Найти друг друга"
    }
    func findEachOther() {
        guard let id = chatId, alive, !recovering else { return }
        if findWaiting {
            findMine = 0; findOther = 0
            emit(Wire(type: "FIND_STOP", inviteId: id))
        } else {
            findMine = clock() + 45
            emit(Wire(type: "FIND", inviteId: id))
        }
    }
    private func socialPacket(_ m: Wire) {
        guard let id = chatId, id == m.inviteId, alive, !recovering else { return }
        switch m.type {
        case "FIND":
            findOther = clock() + 45
            if !findWaiting { notice = "Собеседник предлагает показать общий цвет" }
        case "FIND_STOP":
            findOther = 0; findMine = 0
        case "SAVE", "SAVE_OK":
            guard m.type == "SAVE" || (saving && !bookSaved), let offer = m.profile, offer.extended else { return }
            if !preauthorized && !saving && !bookSaved {
                pendingSave = offer; pendingUntilSave = clock() + 75
                notice = "Собеседник предлагает сохранить контакт и чат"
            } else { acceptSave(id, offer, reply: m.type == "SAVE") }
        default: break
        }
    }
    @discardableResult private func open(_ id: String) -> Bool {
        guard alive, chatId == nil else { return false }
        if let memory, let contact {
            do {
                guard !memory.storage.blocked(contact) else { abort("Профиль заблокирован"); return false }
                if let old = try memory.storage.load(contact) {
                    draft = old.draft
                    lines = old.lines
                    for row in lines where row.outgoing && row.status != "Доставлено" {
                        pending[row.id] = Wire(id: row.id, type: "CHAT", inviteId: id, text: String(row.text.dropFirst(3)))
                    }
                }
            } catch { abort("История недоступна. Проверьте сохранённый чат"); return false }
            ready = true
            guard save() else { abort("Невозможно сохранить чат"); return false }
        }
        chatId = id
        notice = contact == nil ? "Чат открыт без сохранения" : "Чат сохранён на устройстве"
        if let memory, let contact, let pendingBook, let remote {
            do {
                try memory.storage.book.remember(contact, link: pendingBook, topic: remote.topic)
                bookSaved = true
                notice = "Чат сохранён. Контакт в записной книге"
            } catch { notice = "Чат сохранён, но контакт записать не удалось" }
            self.pendingBook = nil
        }
        return true
    }
    private func answer(_ type: String, _ id: String) {
        let wire = Wire(type: type, inviteId: id)
        lastAnswer = wire; answerRepeats = 0; nextAnswer = clock() + 3
        emit(wire)
    }
    private func deliver(_ m: Wire) {
        guard let chatId, m.inviteId == chatId, let text = m.text, text.utf16.count <= 2000,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let old = lines.first(where: { $0.id == m.id }) {
            guard !old.outgoing, old.text == "Собеседник: \(text)" else { return }
        } else {
            guard lines.count < 500, seen.count < 2000, !seen.contains(m.id) else { return }
            lines.append(ChatLine(id: m.id, text: "Собеседник: \(text)", status: "Получено"))
            guard save() else { lines.removeLast(); return }
            seen.insert(m.id)
        }
        peerInChat = true
        answerRepeats = 2
        emit(Wire(type: "ACK", inviteId: chatId, replyTo: m.id))
    }
    func canRetry(_ id: String) -> Bool {
        guard alive, !recovering, chatId != nil, pending[id] != nil, retryAt[id] == nil else { return false }
        guard let write = queued[id] else { return true }
        return write.stalled && write.complete()
    }
    @discardableResult func retryMessage(_ id: String) -> Bool {
        guard canRetry(id) else { return false }
        queued[id] = nil
        awaitingAckSince[id] = nil
        retries[id] = 0
        attempt(id)
        return true
    }
    private func attempt(_ id: String) {
        guard alive, !recovering, queued[id] == nil, let wire = pending[id], wire.inviteId == chatId,
              let j = lines.firstIndex(where: { $0.id == id && $0.outgoing }) else { return }
        awaitingAckSince[id] = nil
        if retries[id, default: 0] >= 3 {
            retryAt[id] = nil
            lines[j].status = "Нет подтверждения"
            dirty = true
            return
        }
        retries[id, default: 0] += 1
        lines[j].attempts += 1
        lines[j].status = "Ожидает подтверждения"
        guard let captureBLECompletion else {
            retryAt[id] = clock() + 3
            emit(wire)
            return
        }
        // A synchronous ACK or disconnect during output must win over the
        // code below. Do not recreate state for an already delivered message.
        retryAt[id] = TimeInterval.infinity
        let epoch = writeEpoch
        emit(wire)
        guard alive, !recovering, writeEpoch == epoch, pending[id] != nil else { return }
        let complete = captureBLECompletion()
        let now = clock()
        if complete() {
            beginAckWait(id, now)
        } else {
            queued[id] = PendingWrite(complete: complete, progress: bleWriteProgress?() ?? 0, lastAdvance: now)
            retryAt[id] = nil
        }
    }
    private func beginAckWait(_ id: String, _ now: TimeInterval) {
        awaitingAckSince[id] = now
        retryAt[id] = now + bleAckWait
    }
    private func checkWrites() {
        guard !queued.isEmpty else { return }
        let now = clock()
        let progress = bleWriteProgress?() ?? 0
        for (id, state) in Array(queued) {
            var write = state
            if write.complete() {
                queued[id] = nil
                if write.stalled {
                    if let j = lines.firstIndex(where: { $0.id == id }) {
                        lines[j].status = "Нет подтверждения"
                        dirty = true
                    }
                } else {
                    beginAckWait(id, now)
                }
            } else if !write.stalled {
                if progress > write.progress {
                    write.progress = progress
                    write.lastAdvance = now
                    queued[id] = write
                } else if now - write.lastAdvance >= 90 {
                    write.stalled = true
                    queued[id] = write
                    if let j = lines.firstIndex(where: { $0.id == id }) {
                        lines[j].status = "Очередь Bluetooth не продвигается. Проверьте связь."
                        dirty = true
                    }
                }
            }
        }
    }
    private var deadline: TimeInterval = 0
    private var pendingUntil: TimeInterval = 0
    private var alive = true
    private var seen = Set<String>()
    private var matchResult: MatchResult? {
        guard let remote else { return nil }
        if remote.matcherVersion == SemanticCatalog.version && (local.confirmed == nil || remote.confirmed == nil) { return MatchResult(status: "clarify", reason: "Обе стороны должны подтвердить поля запроса") }
        return local.matching(remote, nowMinutes: wallClock())
    }
    var matchExplanation: String { matchResult?.reason ?? "" }
    var matches: Bool { matchResult?.matched ?? false }
    init(local: Card, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, wallClock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 / 60) }, expectedRemote: Card? = nil, memory: RememberPeer? = nil, invites: InviteGate = InviteGate(), searchIsLive: @escaping () -> Bool = { true }, output: @escaping (Data) -> Void) {
        self.searchIsLive = searchIsLive
        self.memory = memory; self.preauthorized = memory != nil; self.invites = invites
        self.expectedRemote = expectedRemote; self.local = local; self.clock = clock; self.wallClock = wallClock; self.output = output
    }
    private func emit(_ wire: Wire) {
        guard alive, !recovering, let data = try? JSONEncoder().encode(wire) else { return }
        output(data)
    }
    func start() { guard local.valid, let confirmed = local.confirmed, confirmed.issues(local.category, now: wallClock()).isEmpty else { notice = "Сначала подтвердите корректные поля запроса"; return }; deadline = clock() + 900; let request = Wire(type: "CARD", card: local, profile: memory?.offer)
        cardPacket = request; nextCard = clock()+3; cardAttempts = 1; emit(request)
    }
    func close() {
        guard alive else { return }
        recovering = false
        queued.removeAll(); awaitingAckSince.removeAll()
        captureBLECompletion = nil; bleWriteProgress = nil
        pending.removeAll(); retryAt.removeAll(); retries.removeAll(); cardPacket = nil; invitation = nil; earlyInvite = nil
        pendingSave = nil; savingUntil = 0; findMine = 0; findOther = 0
        alive = false; chatId = nil; incoming = nil; outgoing = nil; notice = "Связь закрыта"
        for i in lines.indices where lines[i].outgoing && lines[i].status != "Доставлено" { lines[i].status = "Нет подтверждения — связь закрыта" }
        if ready { save() }
    }
    func tick() {
        guard alive else { return }
        if dirty { save() }
        if pendingUntilSave <= clock() { pendingSave = nil }
        if !recovering, saving, saveTries < 3, clock() >= saveRetry, let chatId { sendSave(chatId) }
        if savingUntil > 0, clock() >= savingUntil {
            savingUntil = 0; notice = "Нет подтверждения сохранения. Повторите в открытом чате"
        }
        if chatId == nil && !active {
            earlyInvite = nil; incoming = nil; outgoing = nil; pendingUntil = 0
            notice = "Поиск истёк. Остановите и начните заново"
            return
        }
        if let earlyInvite, !active || clock() >= earlyInvite.until { self.earlyInvite = nil }
        if pendingUntil > 0 && clock() >= pendingUntil { incoming = nil; outgoing = nil; pendingUntil = 0; notice = "Приглашение истекло" }
        guard !recovering else { return }
        if let lastAnswer, answerRepeats < 2, clock() >= nextAnswer, clock() < answerUntil {
            answerRepeats += 1; nextAnswer = clock() + 3; emit(lastAnswer)
        }
        checkWrites()
        for (id, time) in Array(retryAt) where time <= clock() && retryAt[id] == time { attempt(id) }
        if !recovering, active, chatId == nil, let cardPacket, cardAttempts < 3, clock() >= nextCard {
            cardAttempts += 1; nextCard = clock() + 3; emit(cardPacket)
        }
        if !recovering, active, outgoing != nil, clock() < pendingUntil, repeatCount < 2, clock() >= nextInvite {
            repeatCount += 1; nextInvite = clock() + 3; repeatInvitation()
        }
    }
    private var active: Bool { alive && clock() < deadline && searchIsLive() }
    var invitationBlockReason: String {
        if !alive { return "Связь закрыта" }
        if recovering { return "Восстанавливаем связь Bluetooth" }
        if chatId != nil { return "Чат уже открыт" }
        if !active { return "Время поиска истекло" }
        if incoming != nil { return "Ответьте на входящее приглашение" }
        if outgoing != nil { return "Приглашение отправлено; ожидаем согласие" }
        if remote == nil { return "Ожидаем запрос участника" }
        if !matches { return matchExplanation }
        return ""
    }
    var canInvite: Bool { invitationBlockReason.isEmpty }
    func invite() {
        tick()
        guard canInvite else { return }
        let id = UUID().uuidString; outgoing = id; pendingUntil = clock() + 120
        let request = Wire(type: "INVITE", inviteId: id)
        invitation = request; repeatCount = 0; nextInvite = clock() + 3
        notice = "Приглашение отправлено"; emit(request)
    }
    func respond(_ accept: Bool) {
        tick()
        guard !recovering, active, let id = incoming else { return }
        answerUntil = pendingUntil; incoming = nil; pendingUntil = 0
        if accept && matches { if open(id) { answer("ACCEPT", id) } }
        else { answer("REJECT", id); notice = "Приглашение отклонено" }
    }
    var canSend: Bool { alive && !recovering && chatId != nil && lines.count < 500 }
    @discardableResult func send(_ text: String) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, let id = chatId, !clean.isEmpty, clean.utf16.count <= 2000 else { return false }
        let wire = Wire(type: "CHAT", inviteId: id, text: clean)
        lines.append(ChatLine(id: wire.id, text: "Я: \(clean)", status: "Ожидает подтверждения", outgoing: true))
        let original = draft; draft = ""
        guard save() else { lines.removeLast(); draft = original; return false }
        pending[wire.id] = wire; attempt(wire.id)
        return true
    }
    func receive(_ data: Data) {
        guard alive, !recovering, data.count <= 16384 else { return }
        guard let m = try? JSONDecoder().decode(Wire.self, from: data) else { notice = "Некорректный пакет отклонён"; return }
        guard m.v == 1 else { notice = "Несовместимая версия"; return }
        guard !m.id.isEmpty, m.id.utf16.count <= 64 else { return }
        // An ACK on the exact deadline cancels its retry before any due work.
        if m.type != "ACK" { tick() }
        guard alive, !recovering else { return }
        if m.type == "CHAT" { deliver(m); return }
        if seen.contains(m.id) {
            if m.type == "INVITE", clock() < answerUntil, let lastAnswer, lastAnswer.inviteId == m.inviteId { emit(lastAnswer) }
            return
        }
        guard seen.count < 2000 else { notice = "Лимит сессии. Перезапустите поиск"; return }; seen.insert(m.id)
        switch m.type {
        case "CARD":
            if remote == nil, let c = m.card, c.valid { if let expectedRemote, !PublicPreview.sameCard(expectedRemote, c) { abort("Карточка изменилась после согласия. Повторите поиск"); return }
                if let memory, let profile = m.profile {
                    guard let verified = memory.identify(profile) else { abort("Не удалось проверить профиль"); return }
                    guard !memory.storage.blocked(verified) else { abort("Этот профиль заблокирован"); return }
                    if profile.extended {
                        guard let makeLink = memory.bookLink, let link = try? makeLink(profile, verified)
                        else { abort("Не удалось проверить данные контакта"); return }
                        pendingBook = link
                    }
                    contact = verified
                }
                remote = c; notice = matches ? "Запросы совместимы" : "Совпадение не подтверждено"
                if let earlyInvite {
                    self.earlyInvite = nil
                    receiveInvitation(earlyInvite.id, until: earlyInvite.until)
                }
            }
        case "SAVE", "SAVE_OK", "FIND", "FIND_STOP": socialPacket(m)
        case "INVITE":
            if let id = m.inviteId, !id.isEmpty, id.utf16.count <= 64 {
                let remaining = m.remainingMs ?? 120_000
                guard (1...120_000).contains(remaining) else { return }
                receiveInvitation(id, until: clock() + TimeInterval(remaining) / 1000)
            }
        case "ACCEPT":
            if active, matches, let id = outgoing, m.inviteId == id { outgoing = nil; pendingUntil = 0; open(id) }
        case "REJECT":
            if let id = outgoing, m.inviteId == id { outgoing = nil; pendingUntil = 0; notice = "Приглашение отклонено" }
        case "ACK":
            if let chatId, m.inviteId == chatId, let id = m.replyTo, pending[id] != nil, retries[id] != nil,
               let j = lines.firstIndex(where: { $0.id == id && $0.outgoing }) {
                // A repeated ID may have been acknowledged by an older
                // attempt. Only unambiguous single sends inform the estimate.
                if lines[j].attempts == 1, let since = awaitingAckSince[id] {
                    bleAckWait = max(12, min(24, 2 * (clock() - since) + 1))
                }
                peerInChat = true; answerRepeats = 2
                queued[id] = nil; awaitingAckSince[id] = nil
                pending[id] = nil; retryAt[id] = nil; retries[id] = nil
                lines[j].status = "Доставлено"; dirty = true; save()
            }
            tick()
        default: break
        }
    }
}
