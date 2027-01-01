import SwiftUI

struct ConversationView: View {
    @ObservedObject var model: NearbyModel
    let chat: Session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func bubble(_ line: ChatLine) -> some View {
        let tint = line.outgoing ? HunterStyle.cyan : HunterStyle.lilac
        let prefix = line.outgoing ? "Я: " : "Собеседник: "
        let body = line.text.hasPrefix(prefix) ? String(line.text.dropFirst(prefix.count)) : line.text
        return HStack {
            if line.outgoing { Spacer(minLength: 32) }
            VStack(alignment: .leading, spacing: 6) {
                Text(body).textSelection(.enabled).foregroundColor(.white)
                    .accessibilityLabel(line.text)
                HStack(spacing: 5) {
                    if line.outgoing {
                        Image(systemName: line.status == "Доставлено" ? "checkmark.circle.fill" : "clock")
                            .accessibilityHidden(true)
                    }
                    Text(line.status + (line.attempts > 1 ? " · попыток \(line.attempts)" : ""))
                }.foregroundColor(tint).font(.caption)
                if chat.canRetry(line.id) {
                    Button("Повторить") {
                        chat.retryMessage(line.id)
                        model.objectWillChange.send()
                    }.buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 15).padding(.vertical, 11)
            .background(line.outgoing ? HunterStyle.pine : HunterStyle.panel,
                        in: RoundedRectangle(cornerRadius: 19, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous)
                .stroke(tint.opacity(0.20)).allowsHitTesting(false))
            if !line.outgoing { Spacer(minLength: 32) }
        }
    }

    private var socialActions: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button { model.saveFromChat() } label: {
                    Text(chat.saveTitle).frame(maxWidth: .infinity, minHeight: 34)
                }.disabled(chat.bookSaved || chat.saving)
                Button {
                    chat.findEachOther(); model.objectWillChange.send()
                } label: {
                    Text(chat.findTitle).frame(maxWidth: .infinity, minHeight: 34)
                }
            }.font(.footnote.weight(.semibold)).buttonStyle(.bordered)
            if chat.findWaiting || chat.findAsked {
                Text("Общий цвет на обоих экранах до 45 секунд. Без звука и координат.")
                    .font(.caption).foregroundColor(HunterStyle.muted)
            } else if !chat.bookSaved {
                Text("При добавлении вы делитесь псевдонимом и ключом профиля. Чат сохраняется по взаимному согласию.")
                    .font(.caption).foregroundColor(HunterStyle.muted)
            }
        }.disabled(chat.recovering || !model.connected || model.session !== chat).padding(.horizontal)
    }
    private func signal(_ index: Int) -> some View {
        let colors = [Color(red:0.26,green:0.96,blue:0.76), Color(red:0.28,green:0.78,blue:1),
                      Color(red:0.76,green:0.68,blue:1), Color(red:1,green:0.71,blue:0.60)]
        let names = ["●  Мята","◆  Небо","★  Сирень","▲  Персик"]
        return Button {
            chat.findEachOther(); model.objectWillChange.send()
        } label: {
            VStack(spacing: 20) {
                Text(names[index]).font(.largeTitle.bold())
                Text("Нажмите, чтобы скрыть").font(.headline)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .foregroundColor(HunterStyle.night).background(colors[index], in: RoundedRectangle(cornerRadius: 22))
        }.buttonStyle(.plain).padding(.horizontal)
    }
    var body: some View {
        NavigationView {
            VStack {
                Text(chat.recovering ? "Восстанавливаем Bluetooth… Черновик остаётся в чате." : chat.notice)
                    .font(.footnote.weight(.medium)).foregroundColor(HunterStyle.cyan)
                    .multilineTextAlignment(.center).padding(.horizontal)
                if !model.checkingPair && chat.chatId != nil { socialActions }
                ScrollViewReader { reader in
                    List(chat.lines) { line in
                        bubble(line).id(line.id)
                            .listRowBackground(Color.clear).listRowSeparator(.hidden)
                    }.listStyle(.plain).scrollContentBackground(.hidden)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: chat.lines.count)
                    .onAppear {
                        if let last = chat.lines.last { reader.scrollTo(last.id, anchor: .bottom) }
                    }.onChange(of: chat.lines.count) { _ in
                        if let last = chat.lines.last { reader.scrollTo(last.id, anchor: .bottom) }
                    }
                }.overlay { if let index = chat.findIndex { signal(index) } }
                Text(chat.lines.count >= 500 ? "Лимит чата — 500 сообщений. Новые сообщения недоступны." :
                    "Доставлено означает получение приложением. Прочтение не отслеживается.")
                    .font(.caption).foregroundColor(HunterStyle.muted).padding(.horizontal)
                HStack {
                    TextField("Сообщение", text: Binding(get: { chat.draft }, set: { value in
                        guard model.connected, model.session === chat, chat.chatId != nil else { return }
                        if value.utf16.count <= 2000 { chat.draft = value; model.objectWillChange.send() }
                    }), axis: .vertical).lineLimit(1...4).padding(13)
                        .background(HunterStyle.panel, in: RoundedRectangle(cornerRadius: 18))
                    Button {
                        guard model.connected, model.session === chat else { return }
                        model.send(chat.draft)
                    } label: {
                        Image(systemName: "arrow.up").font(.title3.bold())
                            .foregroundColor(HunterStyle.night).frame(width: 46, height: 46)
                            .background(HunterStyle.shine, in: Circle())
                            .opacity(chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
                    }.buttonStyle(HunterPress()).accessibilityLabel("Отправить")
                        .disabled(!chat.canSend || chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding().disabled(!model.connected || chat.chatId == nil || model.session !== chat)
            }.background(HunterBackdrop())
                .navigationTitle(chat.remote?.topic ?? "Чат").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Назад") { dismiss() } } }
        }.onDisappear { chat.saveDraft() }
    }
}

struct HistoryView: View {
    let storage: ChatArchive
    @Environment(\.dismiss) private var dismiss
    @State private var keys: [String] = []
    @State private var error = ""
    private func reload() {
        let saved = storage.ids("json")
        keys = saved + storage.ids("blocked").filter { !saved.contains($0) }
    }
    var body: some View {
        NavigationView {
            List {
                if !error.isEmpty { Text(error).foregroundColor(.red) }
                Text("Локальная история и блокировки. Контакты и сообщения через интернет находятся в «Записной книге».")
                    .font(.footnote).foregroundColor(HunterStyle.muted)
                if keys.isEmpty { Text("Здесь появятся сохранённые чаты. Для повторной отправки подключитесь и примите новое приглашение.") }
                ForEach(keys, id: \.self) { key in
                    let blocked = storage.blocked(key)
                    let saved = try? storage.load(key)
                    NavigationLink {
                        HistoryDetail(storage: storage, key: key, saved: saved, blocked: blocked) { failed in
                            error = failed ? "Не удалось изменить запись" : ""
                            reload()
                        }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(saved?.topic ?? "Профиль")
                            Text((blocked ? "Заблокирован · " : "Чат · ") + key.prefix(10)).font(.caption)
                        }
                    }
                }
            }.navigationTitle("Мои чаты")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
                .onAppear { reload() }
        }.navigationViewStyle(.stack)
    }
}

struct SavedHistoryLines: View {
    let saved: SavedChat
    var body: some View {
        if !saved.draft.isEmpty { Text("Черновик · \(saved.draft)").textSelection(.enabled) }
        ForEach(saved.lines) { row in
            VStack(alignment: .leading, spacing: 4) {
                Text(row.text).textSelection(.enabled)
                Text(row.status).font(.caption).foregroundColor(HunterStyle.muted)
            }
        }
        if saved.lines.isEmpty && saved.draft.isEmpty {
            Text("Сообщений пока нет").foregroundColor(HunterStyle.muted)
        }
    }
}

private struct HistoryDetail: View {
    let storage: ChatArchive
    let key: String
    let saved: SavedChat?
    let blocked: Bool
    let finished: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false
    @State private var blocking = false
    private func change(_ work: () throws -> Void) {
        do { try work(); finished(false) } catch { finished(true) }
        dismiss()
    }
    var body: some View {
        List {
            if let saved {
                SavedHistoryLines(saved: saved)
            } else { Text("Переписка отсутствует или недоступна") }
            Button(blocked ? "Разблокировать" : "Заблокировать") {
                if blocked { change { try storage.remove(key, blocked: true) } }
                else { blocking = true }
            }
            .confirmationDialog("Заблокировать профиль и удалить контакт с интернет-перепиской на этом устройстве? Разблокировка их не восстановит.",
                                isPresented: $blocking, titleVisibility: .visible) {
                Button("Заблокировать", role: .destructive) { change { try storage.block(key) } }
                Button("Отмена", role: .cancel) {}
            }
            Button("Удалить чат", role: .destructive) { deleting = true }
        }.navigationTitle("Профиль · " + key.prefix(10))
            .confirmationDialog("Удалить локальный чат и черновик с этого устройства? Записная книга и блокировка не изменятся.", isPresented: $deleting, titleVisibility: .visible) {
                Button("Удалить", role: .destructive) { change { try storage.remove(key) } }
            }
    }
}
