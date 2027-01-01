import SwiftUI
import UIKit

struct SearchResultsView: View {
    @ObservedObject var model: NearbyModel
    var focus: SearchPerson? = nil
    @State private var query = ""
    // Both entry points say “Все карточки”. Keep matches ranked first, but
    // do not hide the reason two real phones failed to match.
    @State private var showAll = true
    private var shown: [SearchPerson] {
        if let focus {
            return model.results.people.filter { $0.id == focus.id && $0.preview?.nonce == focus.preview?.nonce }
        }
        return PeerTextFilter.filter(model.results.ordered(local: model.resultLocal, now: Int64(Date().timeIntervalSince1970 / 60), all: showAll, signal: model.proximity.signal), query: query) }
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationView {
            List {
                if let focus {
                    if shown.isEmpty { Text("Карточка устарела. Вернитесь на радар.") }
                    if model.activeResult(focus.id) {
                        Text(model.meet.reading?.summary ?? model.meet.message)
                    }
                } else {
                Section {
                    TextField("Фильтр: участник или текст карточки", text: $query)
                    Toggle("Показать также неподходящие и устаревшие", isOn: $showAll)
                    Button("Сбросить фильтр") { query = "" }
                    Text("Показано \(shown.count) из \(model.results.people.count)")
                    if shown.isEmpty && !model.results.people.isEmpty { Text("Подходящих карточек по фильтру нет. Можно показать остальные и причины несовпадения.") }
                    if model.results.people.count == 50 { Text("При заполнении списка новые совпадения заменяют устаревшие и неподходящие записи.") }
                    Text(model.status)
                    DisclosureGroup("Диагностика поиска") { Text(model.diagnosticReport).font(.caption).textSelection(.enabled); Button("Скопировать отчёт") { UIPasteboard.general.string = model.diagnosticReport } }
                    Text("Совпадения показаны первыми. Номера обозначают устройства. Авторство публичной карточки пока не подтверждено.").font(.caption)
                    if model.running || model.confirmedCard != nil { Text("Ваш запрос: \(model.resultLocal.topic)") }
                    if model.results.people.isEmpty { Text(model.running ? model.waitingHint : "Заполните три ответа и нажмите «Подтвердить и искать».") }
                }
                }
                ForEach(shown) { person in
                    Section(header: HStack(spacing: 10) {
                        HunterAvatar(kind: HunterStyle.animal(person)).frame(width: 38, height: 38)
                            .padding(2).overlay(Circle().stroke(HunterStyle.shine, lineWidth: 1.5))
                        Text(person.displayName).font(.headline).textCase(nil)
                    }) { result(person).listRowBackground(HunterStyle.panel) }
                }
                if model.running {
                    Button("Остановить / закрыть связь", role: .destructive) { model.stop(); dismiss() }
                } else if model.confirmedCard != nil && model.publicDisclosure {
                    Button("Начать поиск") { model.start() }
                }
            }.scrollContentBackground(.hidden).background(HunterBackdrop())
            .navigationTitle(focus?.displayName ?? "Результаты · \(model.results.people.count)/50")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("На главную") { dismiss() } } }
        }
    }
    @ViewBuilder private func result(_ p: SearchPerson) -> some View {
        if let info = model.radarSummary(p) {
            VStack(alignment: .leading, spacing: 9) {
                Label("Совпадение · \(info.percent)%", systemImage: "checkmark.circle.fill")
                    .font(.headline).foregroundColor(HunterStyle.cyan)
                Text(info.detail).font(.subheadline)
                let change = info.meters == nil || info.trend.isEmpty ? "" : " · " + info.trend
                Label(info.distance + change + (model.byRadius ? " · по месту запуска" : " · оценка по Bluetooth"), systemImage: model.byRadius ? "globe" : "antenna.radiowaves.left.and.right")
                    .font(.footnote.weight(.medium)).foregroundColor(.secondary)
            }
            .padding(.vertical, 4)
        }
        Text(model.results.stateLabel(p))
        if p.preview?.fresh(Int64(Date().timeIntervalSince1970 / 60)) == false { Text("Срок публичной карточки истёк").foregroundColor(.secondary) }
        if let remote = p.card ?? p.preview?.card {
            Text(remote.confirmed?.summary(remote.category, offset: remote.utcOffsetMinutes) ?? remote.topic)
            Text("Время карточки в UTC: \(RequestDraft.format(p.receivedAt ?? 0, 0))").font(.caption)
            let report = MatchReport.compare(model.resultLocal, remote, now: Int64(Date().timeIntervalSince1970 / 60))
            detail("Итог", report.overall)
            if let hint = MatchReport.sameRoleHint(model.resultLocal, remote) {
                Text(hint).foregroundColor(.orange)
            } else {
                detail("Тема и намерения", report.topic)
            }
            detail("Время", report.time)
            detail("Бюджет", report.budget)
        } else { Text("Тема, время и бюджет ещё неизвестны — запрос не получен.") }
        if p.state == "discovered", p.preview?.fresh(Int64(Date().timeIntervalSince1970 / 60)) == true {
            Button("Скрыть публикацию") { model.hide(p) }
            Menu("Пожаловаться и скрыть") {
                Text("Локальный черновик заменит прошлый. Отправки нет.")
                ForEach(["Спам","Оскорбление","Недостоверная информация"], id: \.self) { reason in
                    Button(reason) { model.hide(p, reason: reason) }
                }
            }
        }
        Button(p.connectTitle) { model.connectResult(p.id); if model.byRadius { dismiss() } }.disabled(!model.canCompare(p.id))
        Button("Пригласить в чат") { model.inviteResult(p.id) }.disabled(!model.activeResult(p.id) || model.session?.canInvite != true)
        if model.activeResult(p.id), let s = model.session {
            Text(s.recovering ? "Восстанавливаем Bluetooth…" : s.notice)
            if !s.invitationBlockReason.isEmpty { Text(s.invitationBlockReason).font(.caption) }
            if s.incoming != nil && !s.recovering {
                Button("Принять приглашение") { if model.activeResult(p.id) { model.respond(true) } }
                Button("Отклонить приглашение") { if model.activeResult(p.id) { model.respond(false) } }
            }
            if s.contact != nil { Button("Заблокировать профиль", role: .destructive) { model.blockCurrent() } }
            if s.chatId != nil { Button("Перейти в чат") {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now()+0.4) {
                    if model.session === s && s.chatId != nil { model.showingChat = true }
                }
            } }
        }
    }
    private func detail(_ name: String, _ result: MatchResult) -> some View {
        Text("\(name): \(MatchReport.statusLabel(result.status)) — \(result.reason)")
            .foregroundColor(result.status == "no_match" ? .red : result.status == "clarify" ? .orange : .primary)
    }
}
