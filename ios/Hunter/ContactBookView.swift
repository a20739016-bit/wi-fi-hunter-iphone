#if os(iOS) && canImport(SwiftUI) && canImport(CryptoKit)
import SwiftUI
import UIKit
import Foundation

private func bookDate(_ seconds: Int64) -> String {
    Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date: .abbreviated, time: .shortened)
}

private func bookTrim(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines)
}

// Remove stale place labels even when the network is off and the list stays open.
private func waitForPlaceExpiry(_ until: Int64?) async -> Bool {
    guard let until else { return false }
    let remaining = Double(until) - Date().timeIntervalSince1970
    do {
        try await Task.sleep(nanoseconds: UInt64(max(0.05, min(3900,remaining + 0.05)) * 1_000_000_000))
        return !Task.isCancelled
    } catch { return false }
}

struct SavedContactHint: View {
    let storage: ChatArchive
    let peer: String
    @State private var saved = false
    var body: some View {
        Text(saved ? "Контакт сохранён. Откройте «Чаты» → «Записная книга»." :
            "Локальный чат сохранён. Для интернет-обмена нужны совместимые версии приложения на обоих устройствах.")
            .font(.footnote).foregroundColor(saved ? HunterStyle.cyan : HunterStyle.muted)
            .onAppear { saved = (try? storage.book.find(peer)) != nil }
    }
}

struct BookProfileSettings: View {
    @ObservedObject var model: NearbyModel
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Toggle(isOn: $model.remember) {
                Label("Сохранять контакт и чат", systemImage: "person.crop.circle.badge.plus")
                    .font(.subheadline.weight(.semibold))
            }.tint(HunterStyle.teal)
            if model.remember {
                TextField("Мой псевдоним · Участник", text: Binding(
                    get: { model.profileNickname },
                    set: { if $0.utf16.count <= 32 { model.profileNickname = $0 } }
                )).textFieldStyle(.roundedBorder).autocorrectionDisabled()
                Text("После сверки кода собеседник получит ваш псевдоним и постоянный открытый ключ. Контакт сохранится после принятия приглашения в чат, если оба включили эту опцию. При проверке двух телефонов контакты не сохраняются.")
                    .font(.footnote).foregroundColor(HunterStyle.muted)
            } else {
                Text("Чтобы сохранить друг друга, включите эту опцию на обоих телефонах до подключения.")
                    .font(.footnote).foregroundColor(HunterStyle.muted)
            }
            DisclosureGroup("История встреч") {
                Toggle("Сохранять найденные карточки на 30 дней", isOn: $model.keepEncounterHistory)
                    .tint(HunterStyle.teal).padding(.top, 6)
                Text("Только на этом устройстве, без координат. Очистить можно в «Чаты» → «Записная книга» → «Встречи».")
                    .font(.footnote).foregroundColor(HunterStyle.muted)
            }.font(.subheadline)
        }.padding(12)
            .background(HunterStyle.night.opacity(0.65), in: RoundedRectangle(cornerRadius: 16))
    }
}

// Keep this archive separate from discovery results. Neither a name nor a
// matching topic identifies the owner of another public card.
struct ContactBookView: View {
    @ObservedObject var model: NearbyModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var contacts: [BookContact] = []
    @State private var encounters: [BookEncounter] = []
    @State private var query = ""
    @State private var showingEncounters = false
    @State private var clearing = false
    @State private var confirmMap = false
    @State private var showingMap = false
    @State private var bookError = ""

    private var filteredContacts: [BookContact] {
        let term = bookTrim(query)
        return contacts.filter {
            term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) || $0.topic.localizedCaseInsensitiveContains(term) ||
            $0.place(outgoing: false)?.text.localizedCaseInsensitiveContains(term) == true
        }
    }
    private var nextExpiry: Int64? {
        contacts.compactMap { $0.events.last(where: { !$0.outgoing && $0.kind == "place" })?.until }.min()
    }
    private var filteredEncounters: [BookEncounter] {
        let term = bookTrim(query)
        return encounters.filter {
            term.isEmpty || $0.topic.localizedCaseInsensitiveContains(term) ||
            HunterStyle.labels[HunterStyle.index($0.category)].localizedCaseInsensitiveContains(term)
        }
    }

    private func reload() {
        guard phase == .active else { return }
        do {
            contacts = try model.storage.book.contacts().filter { !model.storage.blocked($0.peer) }
            encounters = try model.storage.book.encounters()
            bookError = ""
        } catch {
            contacts = []
            encounters = []
            bookError = "Не удалось открыть записную книгу. Разблокируйте устройство и повторите попытку."
        }
    }
    private func clear() {
        do {
            try model.storage.book.clearEncounters()
            model.bookChanged()
            reload()
        } catch { bookError = "Не удалось очистить встречи." }
    }

    private var mapEntry: some View {
        Button { confirmMap = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "map.fill").font(.title2).foregroundColor(HunterStyle.night)
                    .frame(width: 44, height: 44).background(HunterStyle.shine, in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text("Карта контактов").font(.headline)
                    Text("Через интернет · приём и показ включаются отдельно")
                        .font(.footnote).foregroundColor(HunterStyle.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold())
            }.padding(.vertical, 4)
        }.alert("Открыть карту контактов?", isPresented: $confirmMap) {
            Button("Разрешить и открыть") { if phase == .active { showingMap = true } }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Apple Maps увидит IP-адрес и запрошенную область карты. Включение приёма отправит выбранному контакту зашифрованный запрос просмотра без ваших координат. ntfy.sh видит IP-адрес, канал и время. Возможны задержки из-за лимитов сервиса.\n\nПросмотр не запрашивает GPS и работает только на открытой карте. Показ своего места включается отдельно для каждого. Если вы его включили, он продолжится в фоне и после закрытия карты.")
        }
    }

    private var peopleSection: some View {
        Section {
            if filteredContacts.isEmpty {
                if contacts.isEmpty {
                    Label("Как сохранить контакт", systemImage: "person.crop.circle.badge.plus").font(.headline)
                    Text("Перед обычным поиском оба включите «Сохранять контакт и чат» на радаре. Сверьте коды, подключитесь и примите приглашение в чат.")
                        .font(.subheadline).foregroundColor(HunterStyle.muted)
                } else { Text("Нет контактов по этому запросу") }
            }
            ForEach(filteredContacts, id: \.peer) { contact in
                NavigationLink(value: contact.peer) {
                    HStack(spacing: 12) {
                        Text(String(contact.name.prefix(1)).uppercased())
                            .font(.title3.bold()).foregroundColor(HunterStyle.night)
                            .frame(width: 44, height: 44).background(HunterStyle.shine, in: Circle())
                        VStack(alignment: .leading, spacing: 5) {
                            Text(contact.name).font(.headline)
                            Text(contact.topic).font(.subheadline).lineLimit(2)
                            Text(bookDate(contact.at)).font(.caption).foregroundColor(HunterStyle.muted)
                            if let place = contact.place(outgoing: false) {
                                Label(place.text, systemImage: "mappin.circle.fill")
                                    .font(.subheadline).foregroundColor(HunterStyle.teal)
                                Text("Указано вручную · до \(bookDate(place.until))").font(.caption)
                            }
                        }
                    }.padding(.vertical, 4)
                }
            }
        } header: {
            Text("Сохранённые контакты · \(contacts.count)")
        } footer: {
            Text("Открытие книги не запускает обмен через интернет. Подтверждение относится к ключу профиля. Псевдоним выбирает сам человек.")
        }
    }
    @ViewBuilder private var encountersSection: some View {
        Section {
            Toggle("Сохранять найденные карточки на 30 дней", isOn: $model.keepEncounterHistory)
                .tint(HunterStyle.teal)
            Button("Очистить встречи", role: .destructive) { clearing = true }
                .disabled(encounters.isEmpty)
        } footer: {
            Text("Здесь хранятся публичные запросы без координат и привязки к контактам. По карточке нельзя установить личность или написать человеку. Отключение записи не удаляет прежние встречи.")
        }
        Section {
            if !model.encounterWarning.isEmpty {
                Text(model.encounterWarning).foregroundColor(HunterStyle.amber)
            }
            if filteredEncounters.isEmpty {
                Text(encounters.isEmpty ? "Пока нет сохранённых встреч" : "Нет встреч по этому запросу")
            }
            ForEach(filteredEncounters, id: \.id) { entry in
                let i = HunterStyle.index(entry.category)
                VStack(alignment: .leading, spacing: 5) {
                    Label(HunterStyle.labels[i], systemImage: HunterStyle.symbols[i])
                        .font(.caption.bold()).foregroundColor(HunterStyle.colors[i])
                    Text(entry.topic).font(.headline)
                    Text(bookDate(entry.at)).font(.caption).foregroundColor(HunterStyle.muted)
                }.padding(.vertical, 3)
            }
        } header: { Text("Публичные карточки · \(encounters.count)") }
    }
    var body: some View {
        NavigationStack {
            List {
                Picker("Раздел", selection: $showingEncounters) {
                    Text("Контакты").tag(false)
                    Text("Встречи").tag(true)
                }.pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                if !bookError.isEmpty { Text(bookError).foregroundColor(HunterStyle.amber) }
                if showingEncounters { encountersSection } else {
                    mapEntry
                    peopleSection
                }
            }.scrollContentBackground(.hidden).background(HunterBackdrop())
                .navigationTitle("Записная книга")
                .searchable(text: $query, prompt: showingEncounters ? "Тема или категория" : "Имя, тема или место")
                .task(id: nextExpiry) { if await waitForPlaceExpiry(nextExpiry) { reload() } }
                .navigationDestination(for: String.self) { peer in
                    BookContactDetail(model: model, peer: peer).id(peer)
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
                .onAppear { reload() }
                .onChange(of: model.bookRevision) { _ in reload() }
                .onChange(of: model.session?.chatId) { _ in reload() }
                .onChange(of: phase) { if $0 == .active { reload() } }
                .onChange(of: showingEncounters) { _ in query = "" }
                .confirmationDialog("Удалить все сохранённые встречи с этого устройства? Контакты и чаты останутся.",
                                    isPresented: $clearing, titleVisibility: .visible) {
                    Button("Очистить", role: .destructive) { clear() }
                    Button("Отмена", role: .cancel) {}
                }
        }.tint(HunterStyle.cyan)
            .safeAreaInset(edge: .top, spacing: 0) { BackgroundSharingBar(storage: model.storage) }
            .opacity(phase == .active ? 1 : 0)
            .background(HunterStyle.night.ignoresSafeArea())
            .fullScreenCover(isPresented: $showingMap, onDismiss: reload) {
                LiveMapView(storage: model.storage)
            }
    }
}

// One instance per visible conversation. Nothing is scheduled by the list,
// by a nearby match, or by granting local contact storage permission.
@MainActor
private final class BookExchange: ObservableObject {
    @Published private(set) var contact: BookContact?
    @Published private(set) var archive: SavedChat?
    @Published private(set) var allowed = false
    @Published private(set) var busy = false
    @Published var note = ""
    @Published var message = ""
    @Published var placeDraft = ""
    private var operation: Task<Void, Never>?
    private var generation = UUID()

    func load(_ storage: ChatArchive, _ peer: String) {
        do {
            guard !storage.blocked(peer), let current = try storage.book.find(peer) else {
                stop()
                contact = nil
                archive = nil
                note = "Контакт больше недоступен."
                return
            }
            if let previous = contact, previous.secret != current.secret { stop() }
            contact = current
            archive = try storage.load(peer)
        } catch { note = "Не удалось открыть сохранённые данные." }
    }

    func allow() {
        guard contact != nil, UIApplication.shared.applicationState == .active else { return }
        allowed = true
        note = ""
    }

    func stop() {
        generation = UUID()
        operation?.cancel()
        operation = nil
        busy = false
        allowed = false
    }

    func send(_ kind: String, _ text: String, storage: ChatArchive) {
        guard allowed, !busy else { return }
        do {
            let event = try BookEvent.create(kind: kind, text: bookTrim(text))
            exchange(storage: storage, event: event)
        } catch { note = "Проверьте длину и содержимое текста." }
    }

    func exchange(storage: ChatArchive, event: BookEvent? = nil) {
        guard allowed, !busy, let current = contact,
              UIApplication.shared.applicationState == .active else { return }
        let token = generation
        let peer = current.peer
        busy = true
        operation = Task { @MainActor [weak self] in
            guard let self, self.allowed, token == self.generation, !Task.isCancelled else { return }
            defer {
                if self.generation == token {
                    self.busy = false
                    self.operation = nil
                }
            }
            do {
                guard UIApplication.shared.applicationState == .active,
                      !storage.blocked(peer), try storage.book.find(peer)?.secret == current.secret else {
                    self.stop()
                    self.note = "Интернет-обмен остановлен."
                    return
                }
                let events: [BookEvent]
                if let event {
                    try await BookRelay.publish(secret: current.secret, sender: current.selfId, event: event)
                    events = [event]
                } else {
                    events = try await BookRelay.fetch(secret: current.secret, peer: peer)
                }
                guard !Task.isCancelled, self.allowed, self.generation == token,
                      UIApplication.shared.applicationState == .active else { return }
                guard !storage.blocked(peer), try storage.book.find(peer)?.secret == current.secret else {
                    self.stop()
                    self.contact = nil
                    self.note = "Контакт изменился. Откройте его заново."
                    return
                }
                do {
                    if !events.isEmpty { try storage.book.merge(peer, events: events) }
                    self.contact = try storage.book.find(peer)
                } catch {
                    self.note = event == nil ? "Не удалось сохранить обновление." :
                        "Сервис принял данные, но сохранить их на этом устройстве не удалось."
                    return
                }
                switch event?.kind {
                case "text":
                    self.message = ""
                    self.note = "Сервис принял сообщение. Доставка собеседнику не подтверждена."
                case "place":
                    self.placeDraft = ""
                    self.note = "Место отправлено выбранному контакту на один час."
                case "clear":
                    self.note = "Команда отправлена. Место исчезнет у собеседника после обновления."
                default:
                    self.note = "Обновлено в " + Date().formatted(date: .omitted, time: .shortened)
                }
            } catch {
                guard !Task.isCancelled, self.generation == token else { return }
                self.note = event == nil ? "Обновление не удалось. Проверьте интернет." :
                    "Отправка не подтверждена. Проверьте интернет и обновите диалог."
            }
        }
    }
}

@MainActor
private struct BookContactDetail: View {
    let peer: String
    @ObservedObject var model: NearbyModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @StateObject private var exchange = BookExchange()
    @State private var rename = ""
    @State private var prompt: Prompt?
    @State private var visible = false

    init(model: NearbyModel, peer: String) {
        self.model = model
        self.peer = peer
    }

    private enum Prompt: Identifiable {
        case consent, block, delete, share(String), stopPlace, map(BookEvent)
        var id: String {
            switch self {
            case .consent: return "consent"
            case .block: return "block"
            case .delete: return "delete"
            case .share: return "share"
            case .stopPlace: return "stopPlace"
            case .map(let event): return event.id
            }
        }
    }
    private var activeChat: Bool { model.connected && model.session?.contact == peer }
    private var canPoll: Bool { visible && phase == .active && exchange.allowed }
    private var nextExpiry: Int64? {
        exchange.contact?.events.filter { $0.kind == "place" }.map(\.until).min()
    }
    private func changeName() {
        let next = bookTrim(rename)
        guard !next.isEmpty, next.utf16.count <= 32 else { return }
        do {
            try model.storage.book.rename(peer, name: next)
            exchange.load(model.storage, peer)
            model.bookChanged()
            rename = ""
            exchange.note = "Имя изменено только на этом устройстве."
        } catch { exchange.note = "Не удалось изменить имя." }
    }
    private func remove(block: Bool) {
        guard block || !activeChat else { return }
        exchange.stop()
        do {
            if block && activeChat {
                model.blockCurrent()
                guard model.storage.blocked(peer) else {
                    exchange.note = "Не удалось заблокировать контакт."
                    return
                }
            } else if block { try model.storage.block(peer) }
            else { try model.storage.book.delete(peer) }
            model.bookChanged()
            dismiss()
        } catch { exchange.note = "Не удалось изменить запись." }
    }

    private func openPlace(_ event: BookEvent) {
        guard phase == .active, visible, let current = exchange.contact?.place(outgoing: false),
              current.id == event.id, current.text == event.text else {
            exchange.note = "Указанное место уже неактуально."
            return
        }
        var link = URLComponents()
        link.scheme = "https"
        link.host = "maps.apple.com"
        link.path = "/"
        link.queryItems = [URLQueryItem(name: "q", value: current.text)]
        if let url = link.url { openURL(url) }
    }

    private func confirmation(_ action: Prompt) -> Alert {
        let cancel = Alert.Button.cancel(Text("Отмена"))
        let name = exchange.contact?.name ?? "Контакт"
        switch action {
        case .consent:
            return Alert(title: Text("Разрешить интернет-обмен?"),
                         message: Text("Контакт «\(name)». Через ntfy.sh передаются зашифрованные данные. Сервис видит IP-адрес, время и канал. Сообщения могут пропасть. Обновление каждые 20 секунд, пока открыт этот диалог. При выходе разрешение сбрасывается."),
                         primaryButton: .default(Text("Разрешить до выхода")) { exchange.allow() },
                         secondaryButton: cancel)
        case .share(let place):
            return Alert(title: Text("Показать место на час?"),
                         message: Text("Только контакт «\(name)» получит «\(place)». GPS не используется. Возможны снимки экрана."),
                         primaryButton: .default(Text("Показать на час")) {
                             exchange.send("place", place, storage: model.storage)
                         }, secondaryButton: cancel)
        case .stopPlace:
            return Alert(title: Text("Скрыть текст места встречи?"),
                         message: Text("Собеседник увидит изменение при обновлении. Это не гарантирует удаление с сервера или со снимков экрана. Передача координат на карте управляется отдельно."),
                         primaryButton: .default(Text("Остановить")) {
                             exchange.send("clear", "", storage: model.storage)
                         }, secondaryButton: cancel)
        case .map(let event):
            return Alert(title: Text("Открыть в Картах?"),
                         message: Text("Приложению «Карты» будет передано место «\(event.text)»."),
                         primaryButton: .default(Text("Открыть")) { openPlace(event) }, secondaryButton: cancel)
        case .block:
            return Alert(title: Text("Заблокировать профиль?"),
                         message: Text("Связь с этим профилем закроется. Контакт и интернет-переписка удалятся здесь. Разблокировка доступна в «Мои чаты и блокировки»."),
                         primaryButton: .destructive(Text("Заблокировать")) { remove(block: true) },
                         secondaryButton: cancel)
        case .delete:
            return Alert(title: Text("Удалить контакт?"),
                         message: Text("Контакт и интернет-переписка удалятся с этого устройства. Архив локального чата останется отдельно. Отправленные данные у собеседника сохранятся."),
                         primaryButton: .destructive(Text("Удалить")) { remove(block: false) },
                         secondaryButton: cancel)
        }
    }

    private func profile(_ contact: BookContact) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label(contact.name, systemImage: "person.crop.circle.badge.checkmark")
                    .font(.title3.bold()).foregroundColor(HunterStyle.cyan)
                Text("Профиль · \(String(contact.peer.prefix(10)))").font(.caption.monospaced())
                Text(contact.topic).font(.subheadline)
                Text(bookDate(contact.at)).font(.caption).foregroundColor(HunterStyle.muted)
            }.padding(.vertical, 4)
            DisclosureGroup("Переименовать на этом устройстве") {
                TextField("Новое имя", text: $rename)
                Button("Сохранить имя") { changeName() }
                    .disabled(bookTrim(rename).isEmpty || rename.utf16.count > 32 || exchange.busy)
            }
        }
    }

    private var online: some View {
        Section {
            if exchange.allowed {
                Button { exchange.exchange(storage: model.storage) } label: {
                    HStack {
                        Label("Обновить", systemImage: "arrow.clockwise")
                        Spacer()
                        if exchange.busy { ProgressView() }
                    }
                }.disabled(exchange.busy)
                Button("Отключить обмен в чате") {
                    exchange.stop()
                    exchange.note = "Обмен в чате выключен. Показ координат на карте управляется отдельно."
                }
            } else {
                Button { prompt = .consent } label: {
                    Label("Написать через интернет", systemImage: "lock.bubble")
                }
                Text("Обмен в этом чате выключен. Для синхронизации оба участника открывают свой диалог и разрешают обмен.")
                    .font(.footnote).foregroundColor(HunterStyle.muted)
            }
            if !exchange.note.isEmpty { Text(exchange.note).font(.footnote).foregroundColor(HunterStyle.amber) }
        } header: { Text("Личная переписка") }
    }

    private func places(_ contact: BookContact) -> some View {
        Section {
            if let received = contact.place(outgoing: false) {
                Label(received.text, systemImage: "mappin.circle.fill")
                Text("Собеседник указал вручную · до \(bookDate(received.until))")
                    .font(.caption).foregroundColor(HunterStyle.muted)
                Button("Открыть карту") { prompt = .map(received) }
            }
            if let sent = contact.place(outgoing: true) {
                Text("Вы указали «\(sent.text)» до \(bookDate(sent.until))")
                if exchange.allowed {
                    Button("Скрыть текст места встречи", role: .destructive) { prompt = .stopPlace }.disabled(exchange.busy)
                } else {
                    Text("Чтобы скрыть текст раньше, включите обмен в чате и отправьте команду остановки.")
                        .font(.caption).foregroundColor(HunterStyle.muted)
                }
            }
            if exchange.allowed {
                TextField("Город или место встречи", text: $exchange.placeDraft)
                    .disabled(exchange.busy)
                Button("Показать этому контакту на 1 час") { prompt = .share(bookTrim(exchange.placeDraft)) }
                    .disabled(exchange.busy || bookTrim(exchange.placeDraft).isEmpty || exchange.placeDraft.utf16.count > 80)
            }
        } header: { Text("Место встречи") }
        footer: { Text("Текст до 80 символов показывается один час без GPS. Скрыть текст можно до удаления контакта. Показ координат на карте управляется отдельно.") }
    }

    private func conversation(_ contact: BookContact) -> some View {
        let messages = contact.events.filter { $0.kind == "text" }
        return Section {
            if exchange.allowed {
                TextField("Сообщение", text: $exchange.message, axis: .vertical)
                    .lineLimit(1...5).disabled(exchange.busy)
                HStack {
                    Text("\(exchange.message.utf16.count) / 512").font(.caption).foregroundColor(HunterStyle.muted)
                    Spacer()
                    Button("Отправить") { exchange.send("text", exchange.message, storage: model.storage) }
                        .disabled(exchange.busy || bookTrim(exchange.message).isEmpty || exchange.message.utf16.count > 512)
                }
            }
            if messages.isEmpty { Text("Интернет-сообщений пока нет").foregroundColor(HunterStyle.muted) }
            ForEach(Array(messages.reversed()), id: \.id) { message in
                VStack(alignment: .leading, spacing: 4) {
                    Text((message.outgoing ? "Вы" : contact.name) + " · " + bookDate(message.at))
                        .font(.caption.weight(.medium)).foregroundColor(message.outgoing ? HunterStyle.cyan : HunterStyle.lilac)
                    Text(message.text).textSelection(.enabled)
                }
            }
        } header: { Text("Сообщения · сначала новые") }
        footer: { Text("Сохранённое сообщение не подтверждает доставку или прочтение.") }
    }

    @ViewBuilder private var manage: some View {
        if let saved = exchange.archive {
            Section {
                DisclosureGroup("Архив чата рядом · \(saved.lines.count)") { SavedHistoryLines(saved: saved) }
            }
        }
        Section {
            Button("Заблокировать профиль", role: .destructive) { prompt = .block }
            Button("Удалить контакт", role: .destructive) { prompt = .delete }.disabled(activeChat || exchange.busy)
            if activeChat { Text("Перед удалением завершите текущее подключение.").font(.caption) }
        }
    }

    var body: some View {
        List {
            if let contact = exchange.contact {
                profile(contact)
                online
                if exchange.allowed || contact.place(outgoing: true) != nil || contact.place(outgoing: false) != nil {
                    places(contact)
                }
                conversation(contact)
                manage
            } else { Text(exchange.note.isEmpty ? "Открываем контакт…" : exchange.note) }
        }
        .scrollContentBackground(.hidden).background(HunterBackdrop())
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Контакт").navigationBarTitleDisplayMode(.inline)
        .alert(item: $prompt) { confirmation($0) }
        .onAppear {
            visible = true
            exchange.load(model.storage, peer)
        }
        .onDisappear {
            visible = false
            exchange.stop()
        }
        .onChange(of: phase) { value in
            if value != .active { prompt = nil; exchange.stop() }
            else if visible { exchange.load(model.storage, peer) }
        }
        .task(id: nextExpiry) {
            if await waitForPlaceExpiry(nextExpiry), visible, phase == .active {
                if case .some(.map(_)) = prompt { prompt = nil }
                exchange.load(model.storage, peer)
            }
        }
        .task(id: canPoll) {
            guard canPoll else { return }
            while !Task.isCancelled && canPoll {
                exchange.exchange(storage: model.storage)
                do { try await Task.sleep(nanoseconds: 20_000_000_000) } catch { return }
            }
        }
    }
}
#endif
