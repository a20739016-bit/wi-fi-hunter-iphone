import SwiftUI
import UIKit

@main
struct HunterApp: App {
    @StateObject private var model = NearbyModel()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .preferredColorScheme(.dark)
                .onAppear { DeveloperProfile.shared.opened(); model.resumeRadius() }
                .onOpenURL { url in
                    if url.scheme?.lowercased() != "wifihunter" || url.host?.lowercased() != "radar" {
                        BookWake.open(url, storage:model.storage)
                    }
                }
                .onChange(of: phase) { value in
                    if value == .active { DeveloperProfile.shared.opened() }
                    model.discoverySceneActive(value == .active, background: value == .background)
                }
        }
    }
}
private let ocean = HunterStyle.night
private let lagoon = HunterStyle.teal
private let mint = HunterStyle.cyan

private struct Panel<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment:.leading,spacing:13,content:content)
            .frame(maxWidth:.infinity,alignment:.leading).padding(16)
            .background(HunterStyle.panel, in: RoundedRectangle(cornerRadius: 23, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 23, style: .continuous)
                .stroke(Color.white.opacity(0.09), lineWidth: 1).allowsHitTesting(false))
    }
}

private struct RadarAutoStatus: View {
    let title: String
    let myMotion: Bool
    let peerMotion: Bool
    let hasSector: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var glow: Color { hasSector ? HunterStyle.amber : mint }

    private var signal: some View {
        let pulse = !reduceMotion && (hasSector || myMotion || peerMotion)
        return TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !pulse)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let phase = time.truncatingRemainder(dividingBy: 1.8) / 1.8
            ZStack {
                if pulse {
                    Circle().stroke(glow.opacity(0.7 * (1 - phase)), lineWidth: 1.5)
                        .scaleEffect(CGFloat(0.72 + 0.28 * phase))
                }
                Circle().fill(glow.opacity(0.14)).frame(width: 31, height: 31)
                Image(systemName: hasSector ? "scope" : "dot.radiowaves.left.and.right")
                    .font(.system(size: 17, weight: .semibold)).foregroundColor(glow)
            }
        }
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
    }

    private func participant(_ name: String, moving: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: moving ? "figure.walk" : "person.fill").accessibilityHidden(true)
            Text(name)
        }
        .font(.caption.weight(.semibold))
        .foregroundColor(moving ? ocean : Color.white.opacity(0.84))
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(moving ? mint : Color.white.opacity(0.10), in: Capsule())
    }

    var body: some View {
        let you = participant(myMotion ? "Вы идёте" : "Вы", moving: myMotion)
        let peer = participant(peerMotion ? "Собеседник идёт" : "Собеседник", moving: peerMotion)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                signal
                Text(title).font(.subheadline.bold()).foregroundColor(glow)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { you; peer }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 6) { you; peer }
            }
            .padding(.horizontal, 3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.top, 5).padding(.bottom, 12)
        .background(LinearGradient(colors: [ocean, HunterStyle.pine], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

struct ContentView: View {
    @ObservedObject var model: NearbyModel
    @Namespace private var navigationMotion
    @State private var showingHistory = false
    @State private var showingBook = false
    @State private var showingLicenses = false
    @State private var tab = 0
    @State private var picked: SearchPerson?
    @State private var expandedRequest = false
    @State private var confirmMeeting = false
    @State private var confirmGeo = false
    @State private var confirmPairCheck = false
    @State private var confirmContactBlock = false
    @State private var displayedCode: String?
    // Present from a single host. A sheet covering another participant must
    // finish dismissing before the incoming code can be shown on the radar.
    private func showCodeAfterSheet() {
        guard picked == nil, !model.showingResults, !model.showingReview, !model.showingChat,
              !showingBook, !showingHistory, !showingLicenses else { return }
        displayedCode = model.verificationCode
    }
    private func verificationChanged(_ code: String?) {
        displayedCode = nil
        guard code != nil else { return }
        tab = 0
        confirmMeeting = false
        confirmGeo = false
        confirmContactBlock = false
        if picked != nil || model.showingResults || model.showingReview || model.showingChat ||
            showingBook || showingHistory || showingLicenses {
            picked = nil
            model.showingResults = false
            model.showingReview = false
            model.showingChat = false
            showingBook = false
            showingHistory = false
            showingLicenses = false
        } else {
            showCodeAfterSheet()
        }
    }
    @Environment(\.scenePhase) private var phase
    private var radarVisible: Bool {
        guard phase == .active, tab == 0, model.connected else { return false }
        if picked != nil || confirmMeeting || confirmGeo || model.verificationCode != nil { return false }
        return !model.showingChat && !model.showingReview && !model.showingResults &&
            !showingBook && !showingHistory && !showingLicenses
    }
    private func openCard(_ p: SearchPerson) {
        picked = p
    }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var accent: Color { scheme == .dark ? mint : lagoon }
    private let tabs = ["Радар","Люди","Чаты","Контакты","Ещё"]
    private let icons = ["dot.radiowaves.left.and.right","person.2","bubble.left.and.bubble.right","person.crop.rectangle.stack","slider.horizontal.3"]
    private func metric(_ title: String, _ value: Int, _ color: Color) -> some View {
        VStack(spacing:3) {
            Text(String(value)).font(.system(size:23,weight:.bold,design:.rounded)).monospacedDigit()
                .foregroundColor(color).id(value)
                .transition(reduceMotion ? .identity : .scale(scale: 0.75).combined(with: .opacity))
            Text(title).font(.caption.weight(.medium)).foregroundColor(HunterStyle.muted)
        }.frame(maxWidth:.infinity).accessibilityElement(children:.combine)
            .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.7), value: value)
    }
    private var scanState: some View {
        let onAir = model.running && !model.connected
        return HStack(spacing: 6) {
            if onAir && !reduceMotion {
                ProgressView().controlSize(.small).tint(mint)
            } else {
                Circle().fill(model.connected || onAir ? mint : .white.opacity(0.6)).frame(width: 6, height: 6)
            }
            if model.waitingForNetwork {
                Text("Ждём сеть")
            } else if model.watching && model.watchReady && onAir {
                Text("В фоне").accessibilityLabel("Фоновый поиск активен")
            } else if let time = model.searchCountdown {
                Text("Поиск · \(time)").monospacedDigit()
                    .accessibilityLabel("Поиск активен, осталось \(time)")
            } else {
                Text(model.phaseLabel)
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundColor(model.running ? mint : .white.opacity(0.84))
        .padding(.vertical, 7).padding(.horizontal, 10)
        .background(.white.opacity(0.09), in: Capsule())
    }

    private func scanNote(_ data: DashboardSnapshot) -> String {
        if model.waitingForNetwork { return "Восстанавливаем связь с сервером…" }
        if model.refreshing { return "Обновляем поиск рядом…" }
        if !model.ready { return "Запускаем поиск рядом…" }
        if model.byRadius {
            if !data.matches.isEmpty { return "Расстояния от места запуска · угол условный" }
            return model.watching && model.watchReady ? "Сервер ищет, можно заблокировать экран" : "Ищем в пределах выбранного радиуса"
        }
        if !data.matches.isEmpty {
            let measured = data.matches.prefix(4).contains { data.infos[$0.id]?.meters != nil }
            return measured ? "К центру — ближе · угол неизвестен" : "Ждём сигнал Bluetooth · позиции условны"
        }
        return data.nearby == 0 ? "Ищем людей с похожими запросами…" : "Пока нет подходящих запросов"
    }

    private func geoStatus(_ ready: Bool) -> some View {
        Label(ready ? "0° — верх экрана · по часовой стрелке" : "Держите телефон экраном вверх",
              systemImage: ready ? "location.north.fill" : "iphone")
            .font(.footnote.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundColor(ready ? mint : .white)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(ocean.opacity(0.65), in: Capsule())
            .padding(.vertical, 8)
    }

    private func banner(_ data: DashboardSnapshot, _ spots: [HunterSpot]) -> some View {
        let measurement = model.connected ? model.meet.reading : nil
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image("HunterMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)
                Text("WI FI охотник").font(.system(.headline, design: .rounded).bold())
                    .lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 2)
                scanState
            }.padding(.horizontal, 16).padding(.top, 10)
            HunterRadar(active: model.ready || model.connected, spots: spots,
                        reading: measurement, connected: model.connected,
                        counterpart: model.counterpart, select: openCard)
            if model.connected {
                Text(measurement?.summary ?? (model.meet.geoAllowed ? "360° · направление неизвестно" : "Нет замера · положение условное"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(measurement?.hunterAccent ?? mint)
                    .multilineTextAlignment(.center)
                    .monospacedDigit().padding(.horizontal, 10)
            } else if model.running {
                Text(scanNote(data)).font(.caption.weight(.medium)).foregroundColor(mint)
                    .multilineTextAlignment(.center).padding(.horizontal, 8)
            } else {
                Text("Кого хотите найти рядом?")
                    .font(.system(.title2, design: .rounded).bold())
                    .multilineTextAlignment(.center).padding(.horizontal, 12)
                Text("Выберите занятие и ответьте на три вопроса")
                    .font(.subheadline).foregroundColor(HunterStyle.muted)
                    .multilineTextAlignment(.center).padding(.horizontal, 12).padding(.top, 5).padding(.bottom, 18)
            }
            if model.meet.geoAllowed {
                geoStatus(measurement?.source == "G")
            } else if model.running {
                HStack(spacing: 0) {
                    metric("Рядом", model.connected ? 1 : data.nearby, HunterStyle.sky)
                    Divider().overlay(Color.white.opacity(0.2)).frame(height: 30)
                    metric("Подходят", model.connected ? 1 : data.matches.count, mint)
                    Divider().overlay(Color.white.opacity(0.2)).frame(height: 30)
                    metric("На связи", model.connected ? 1 : 0, HunterStyle.lilac)
                }.padding(.vertical, 10).background(ocean.opacity(0.55), in: RoundedRectangle(cornerRadius: 17))
                    .padding(12)
            }
        }
        .foregroundColor(.white)
        .background(LinearGradient(colors: [HunterStyle.panel, ocean, HunterStyle.pine], startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 26))
        .overlay(RoundedRectangle(cornerRadius: 26).stroke(HunterStyle.sky.opacity(0.20)).allowsHitTesting(false))
        .padding(.horizontal, 12)
    }
    private func primary(_ text: String, action: @escaping () -> Void) -> some View {
        Button(action:action) {
            HStack { Text(text).font(.headline); Image(systemName:"arrow.right") }
                .frame(maxWidth:.infinity,minHeight:36)
        }.buttonStyle(HunterAction())
    }
    private var categories: some View {
        HStack(alignment:.top,spacing:1) {
            ForEach(0..<5,id:\.self) { i in
                let selected = model.category == HunterStyle.ids[i]
                let color = HunterStyle.colors[i]
                Button {
                    model.category = HunterStyle.ids[i]
                    if i == 0 || i == 4 { model.action = "together" }
                    else if model.action == "together" { model.action = "need" }
                } label: {
                    VStack(spacing:7) {
                        Image(systemName:HunterStyle.symbols[i]).font(.system(size:19,weight:.semibold))
                            .foregroundColor(selected ? ocean : color).frame(width:44,height:44)
                            .background(selected ? color : color.opacity(0.11),in:RoundedRectangle(cornerRadius:15))
                            .shadow(color: color.opacity(selected ? 0.3 : 0), radius: 8)
                            .scaleEffect(selected && !reduceMotion ? 1.09 : 1)
                        Text(HunterStyle.labels[i]).font(.caption.weight(selected ? .bold : .medium))
                            .lineLimit(1).minimumScaleFactor(0.7).foregroundColor(selected ? color : HunterStyle.muted)
                    }.frame(maxWidth:.infinity)
                }.buttonStyle(HunterPress()).accessibilityAddTraits(selected ? .isSelected : [])
                    .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.65), value: selected)
            }
        }
    }
    private var alertSetupButton: some View {
        Button { model.showBellSetup = true } label: {
            Label(model.bellReady ? "Уведомления · проверить" : "Подключить уведомления",
                  systemImage:model.bellReady ? "bell.badge.fill" : "bell")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth:.infinity, minHeight:44)
        }.buttonStyle(.bordered).tint(accent)
    }
    private var radiusChoice: some View {
        VStack(alignment: .leading, spacing: 9) {
            Toggle(isOn: $model.internet) {
                Label("Интернет · поиск до 10 км", systemImage: "globe.europe.africa.fill")
                    .font(.subheadline.bold()).foregroundColor(accent)
            }.tint(lagoon)
            if model.internet {
                Picker("Радиус", selection: $model.radius) {
                    ForEach(RadiusExchange.radii, id: \.self) { meters in
                        Text(RadiusExchange.label(meters)).tag(meters)
                    }
                }.pickerStyle(.segmented)
                Text("Оба включают интернет-поиск. Действует меньший радиус. Геопозиция запрашивается один раз.")
                    .font(.footnote).foregroundColor(HunterStyle.muted)
                Toggle("Искать при блокировке", isOn:$model.radiusBackground)
                    .font(.subheadline.bold()).tint(lagoon)
                if model.radiusBackground {
                    Text("Без лимита 15 минут. Поиск идёт от места запуска до «Стоп», взаимного выбора или конца указанного времени.")
                        .font(.footnote).foregroundColor(HunterStyle.muted)
                    alertSetupButton
                    if !model.bellReady {
                        Text("Без подключения совпадения будут видны при возврате в приложение.")
                            .font(.footnote).foregroundColor(.orange)
                    }
                }
            } else if model.bluetoothOnly {
                Toggle("Узнавать знакомых по Bluetooth", isOn: $model.recognizeContacts)
                    .font(.subheadline).tint(lagoon)
                if model.recognizeContacts {
                    Text("Если оба включили, отмечаем до 64 недавних контактов. Имя остаётся на вашем телефоне.")
                        .font(.footnote).foregroundColor(HunterStyle.muted)
                }
            }
        }
        .padding(12)
        .background(HunterStyle.sky.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
    }
    private var transportChoice: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle("Только Bluetooth", isOn: $model.bluetoothOnly)
                .font(.subheadline.weight(.semibold))
                .tint(lagoon)
            Text(model.bluetoothOnly
                ? "Два iPhone, два Android или iPhone и Android. Запустите поиск на обоих телефонах в любом порядке. Канал Bluetooth выбирается автоматически. Wi-Fi и интернет не нужны. Публичные карточки видны до согласия. Для подключения сверьте код, для чата примите приглашение."
                : "Nearby · Для этого режима выключите «Только Bluetooth» на обоих телефонах и подключитесь к общей сети Wi-Fi.")
                .font(.footnote).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.bluetoothOnly {
                Toggle("Фоновый поиск · до 15 минут", isOn: $model.backgroundSearch)
                    .font(.subheadline.weight(.semibold)).tint(lagoon)
                if model.backgroundSearch {
                    Text("После запуска запрос виден рядом даже при блокировке. iOS может замедлить поиск. Чтобы завершить раньше, откройте радар и нажмите «Стоп». При сворачивании сверка кода и чат закрываются.")
                        .font(.footnote).foregroundColor(.secondary)
                    Toggle("Уведомления о совпадении и подключении", isOn: Binding(
                        get: { model.searchAlerts }, set: { model.setSearchAlerts($0) }))
                        .font(.subheadline).tint(lagoon)
                    Text(model.alertsDenied
                         ? "Уведомления отключены в настройках iPhone. Поиск работает и без них."
                         : "Без текста запроса и имени. Для сверки кода откройте приложение в течение 2 минут.")
                        .font(.footnote).foregroundColor(.secondary)
                } else {
                    Text("При блокировке или сворачивании поиск остановится.")
                        .font(.footnote).foregroundColor(.secondary)
                }
            }
        }
    }

    private var pairCheck: some View {
        Button {
            confirmPairCheck = true
        } label: {
            Label("Проверить два телефона", systemImage: "iphone.radiowaves.left.and.right")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.bordered)
        .alert("Опубликовать «Проверка связи»?", isPresented: $confirmPairCheck) {
            Button("Опубликовать и искать") { model.publishPairCheck() }
            Button("Отмена", role: .cancel) {}
        } message: {
            let mode = model.backgroundEnabled
                ? "Карточка видна и при блокировке. Завершить проверку можно кнопкой «Стоп»."
                : "При сворачивании приложения поиск остановится."
            Text("На обоих телефонах нажмите «Опубликовать и искать» в любом порядке. Поиск идёт автоматически по Bluetooth без Wi-Fi и интернета.\n\nДо 15 минут люди рядом смогут видеть тестовую карточку и оценивать расстояние по Bluetooth. " + mode + " Ваш обычный запрос останется на телефоне. Подключение и чат требуют согласия.")
        }
    }

    private var editor: some View {
        Panel {
            HStack {
                Text("Ваш запрос").font(.title3.bold())
                Spacer()
                if ["social","activities"].contains(model.category) {
                    Text("Вместе").font(.subheadline).foregroundColor(.secondary)
                } else {
                    Picker("Намерение",selection:$model.action) {
                        Text(RequestGuide.role(model.category,"need")).tag("need")
                        Text(RequestGuide.role(model.category,"offer")).tag("offer")
                    }.pickerStyle(.menu)
                }
            }
            categories
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundColor(HunterStyle.sky)
                TextField("Напишите запрос или выберите тему", text:$model.topic,axis:.vertical)
                    .lineLimit(1...4).font(.subheadline)
            }.padding(14).background(ocean.opacity(0.7),in:RoundedRectangle(cornerRadius:14))
            if model.leavingWatch {
                Label("Ждём удаления запроса на сервере. Пока нет связи, запрос может быть виден.",systemImage:"clock")
                    .font(.footnote).foregroundColor(.orange)
                Button("Повторить остановку") { model.retryRadiusStop() }
            }
            radiusChoice
            BookProfileSettings(model: model)
            if let card = model.confirmedCard {
                Label("Запрос подтверждён",systemImage:"checkmark.circle.fill").foregroundColor(accent)
                Text(card.topic).font(.subheadline)
                Button("Изменить условия") { model.prepareReview() }
                Toggle(model.internet ? model.radiusConsent : "Разрешаю людям рядом видеть запрос и оценивать расстояние по Bluetooth",isOn:$model.publicDisclosure)
                primary("Начать поиск") { model.start() }.disabled(!model.publicDisclosure)
            } else {
                primary("Проверить запрос · 3 шага") { model.prepareReview() }
            }
            if !model.internet {
            pairCheck
            if model.needsBluetoothSettings, let settings = URL(string: UIApplication.openSettingsURLString) {
                Button {
                    UIApplication.shared.open(settings)
                } label: {
                    Label("Разрешить Bluetooth в настройках iPhone", systemImage: "gearshape")
                        .font(.subheadline)
                }
            }
            DisclosureGroup {
                transportChoice.padding(.top, 8)
            } label: {
                Label(model.bluetoothOnly ? "Bluetooth · без интернета" : "Nearby · общая сеть Wi-Fi",
                      systemImage: model.bluetoothOnly ? "antenna.radiowaves.left.and.right" : "wifi")
                    .font(.subheadline.weight(.semibold))
            }
            if model.backgroundEnabled {
                Text("Фоновый поиск включён · до 15 минут, в том числе при блокировке.")
                    .font(.footnote).foregroundColor(HunterStyle.muted)
            }
            if !model.bluetoothOnly {
                Text("Поиск и публикация идут одновременно. Условия видны до подключения.").font(.footnote).foregroundColor(.secondary)
            }
            }
            DisclosureGroup("Сохранённый запрос") {
                VStack(alignment:.leading,spacing:14) {
                    Button("Сохранить запрос на устройстве") { model.saveRequest() }
                    Button("Восстановить") { model.restoreRequest() }
                    Button("Удалить сохранённый запрос",role:.destructive) { model.removeRequest() }
                }.padding(.top,8)
            }.font(.subheadline)
        }
    }
    private func shortRequest(_ card: Card) -> String {
        let topic = card.confirmed?.label(card.category) ?? card.topic
        if let mode = card.confirmed?.details?.mode, !mode.isEmpty {
            return topic + " · " + mode
        }
        return topic
    }

    private var live: some View {
        let card = model.resultLocal
        let i = HunterStyle.index(card.category)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Button {
                    expandedRequest.toggle()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: HunterStyle.symbols[i]).foregroundColor(accent)
                            .frame(width: 36, height: 36)
                            .background(accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 3) {
                            Label("Ваш запрос", systemImage: expandedRequest ? "chevron.up" : "chevron.down")
                                .font(.caption).foregroundColor(.secondary)
                            Text(shortRequest(card)).font(.subheadline.weight(.semibold)).lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle()).multilineTextAlignment(.leading)
                }.buttonStyle(.plain)
                if !model.connected && model.verificationCode == nil {
                    Button {
                        model.stop()
                        model.prepareReview()
                    } label: {
                        Image(systemName: "pencil").font(.headline)
                            .frame(width: 44, height: 44)
                            .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
                    }
                    .accessibilityLabel("Остановить поиск и изменить запрос")
                }
                Button { model.stop() } label: {
                    Text("Стоп").font(.subheadline.weight(.semibold))
                        .frame(minWidth: 56, minHeight: 44)
                        .background(Color.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 13))
                }.tint(.red).accessibilityLabel("Остановить поиск или закрыть связь")
            }
            if model.watching && !model.connected {
                Label(model.watchReady ? "Ищем от места запуска · до " + model.radiusText : "Дождитесь подключения к серверу",systemImage:"moon.stars")
                    .font(.subheadline.weight(.medium)).foregroundColor(accent)
                if model.watchReady {
                    Text("До «Стоп», взаимного выбора или конца указанного времени. При блокировке отправленная заявка на чат снимается.")
                        .font(.footnote).foregroundColor(HunterStyle.muted)
                    if !model.watchAlerts {
                        Text(model.bellReady ? "Подключаем уведомления к этому запросу. Пока нет подтверждения." : "Без уведомлений новые совпадения будут видны при возврате в приложение.")
                            .font(.footnote).foregroundColor(.orange)
                    }
                    alertSetupButton
                }
            }
            if expandedRequest {
                Text(card.topic).font(.footnote).foregroundColor(.secondary)
            }
        }
        .padding(9)
        .background(HunterStyle.panel, in: RoundedRectangle(cornerRadius: 18))
    }

    private func personCard(_ spot: HunterSpot) -> some View {
        let person = spot.person
        let card = person.preview?.card
        let trend = spot.info.trend.isEmpty || spot.info.meters == nil ? "" : " · " + spot.info.trend
        return Panel {
            Button {
                openCard(person)
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 11) {
                        HunterAvatar(kind: HunterStyle.animal(person)).frame(width: 46, height: 46)
                            .padding(3).overlay(Circle().stroke(HunterStyle.shine, lineWidth: 1.5))
                            .shadow(color: HunterStyle.sky.opacity(0.22), radius: 8)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(person.displayName).font(.headline)
                            Label(spot.info.distance + trend, systemImage: person.radiusMeters == nil ? "waveform" : "globe")
                                .font(.subheadline.weight(.medium)).foregroundColor(trend.isEmpty ? .secondary : accent)
                                .monospacedDigit()
                        }
                        Spacer(minLength: 2)
                        Text("\(spot.info.percent)%")
                            .font(.system(.headline, design: .rounded).bold()).monospacedDigit()
                            .foregroundColor(accent)
                            .padding(.vertical, 6).padding(.horizontal, 10)
                            .background(accent.opacity(0.11), in: Capsule())
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundColor(.secondary)
                    }
                    if let card {
                        Text(RequestGuide.role(card.category, card.action) + " · " + shortRequest(card))
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading).contentShape(Rectangle())
            }
            .buttonStyle(HunterPress())
            .accessibilityHint("Открыть запрос и условия совпадения")
            if person.radiusMeters != nil {
                Text(person.selectedOnline ? "Приглашение отправлено. Ждём ответа." :
                     person.wantsChat ? "Вас приглашают в чат" : "Интернет · точная позиция скрыта")
                    .font(.footnote.weight(.semibold)).foregroundColor(accent)
            }
            primary(person.connectTitle) {
                model.connectResult(person.id)
                tab = 0
            }.disabled(!model.canCompare(person.id))
        }
    }

    private func visibleSpots(_ data: DashboardSnapshot) -> [HunterSpot] {
        guard model.ready && tab <= 1 else { return [] }
        return data.matches.prefix(tab == 1 ? 50 : 4).compactMap { person in
            guard let info = data.infos[person.id] else { return nil }
            return HunterSpot(person: person, info: info, slot: data.slots[person.id] ?? -1)
        }
    }

    @ViewBuilder private func people(_ data: DashboardSnapshot, _ spots: [HunterSpot]) -> some View {
        HStack {
            Text("Совпадения").font(.title3.bold())
            Spacer()
            Button("Все карточки") { model.showingResults = true }.font(.subheadline.weight(.medium))
        }.padding(.horizontal, 4)
        if spots.isEmpty {
            Panel {
                Text(data.nearby == 0
                    ? model.waitingHint
                    : (data.sameRoleHint ?? "Телефоны рядом обнаружены. Откройте «Все карточки», чтобы сравнить условия."))
                    .foregroundColor(.secondary)
            }
        }
        ForEach(spots) { spot in
            personCard(spot).transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .bottom)))
        }
        .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.85), value: spots.map(\.id))
        if tab == 0 && data.matches.count > spots.count {
            Button("Все совпадения · \(data.matches.count)") { tab = 1 }
                .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
        }
        if !spots.isEmpty {
            Text(model.byRadius ? "Расстояние показано диапазоном от места запуска поиска. Направление условное. Личность не проверена." : "Расстояние оценивается по уровню Bluetooth. Люди и стены влияют на сигнал. «— м» означает, что замера пока нет. Нажмите на карточку, чтобы сравнить ответы.")
                .font(.footnote).foregroundColor(.secondary)
        }
    }
    @ViewBuilder private var conversation: some View {
        if model.connected, let s = model.session {
            Panel {
                Text(s.remote?.topic ?? "Обмен запросами").font(.headline)
                Text(s.recovering ? "Восстанавливаем Bluetooth…" : s.notice)
                if s.chatId != nil {
                    primary("Открыть чат") { model.showingChat = true }
                    if let key = s.contact { SavedContactHint(storage: model.storage, peer: key) }
                } else if s.incoming != nil && !s.recovering {
                    primary("Принять приглашение") { model.respond(true) }
                    Button("Отклонить приглашение", role: .destructive) { model.respond(false) }
                } else if s.canInvite {
                    primary("Пригласить в чат") { model.invite() }
                } else if !s.invitationBlockReason.isEmpty {
                    Text(s.invitationBlockReason).font(.footnote)
                }
                if s.contact != nil {
                    Button("Заблокировать профиль и закрыть связь", role: .destructive) { confirmContactBlock = true }
                        .confirmationDialog("Закрыть связь и заблокировать профиль? Контакт и его интернет-переписка удалятся с устройства.",
                                            isPresented: $confirmContactBlock, titleVisibility: .visible) {
                            Button("Заблокировать", role: .destructive) { model.blockCurrent() }
                            Button("Отмена", role: .cancel) {}
                        }
                }
            }
        }
    }
    private var geographicChoice: some View {
        Group {
            Button { confirmGeo = true } label: {
                Label("360° с геопозицией", systemImage: "location.north.circle.fill")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent).tint(lagoon)
            .buttonBorderShape(.roundedRectangle(radius: 14))
            .alert("Поделиться точной геопозицией?", isPresented: $confirmGeo) {
                Button("Разрешить на 2 минуты") { model.beginMeeting(geoEnabled: true) }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Только после согласия обоих участников телефоны будут передавать друг другу точную геопозицию по локальной связи до 2 минут. Приложение не сохраняет координаты. Закройте радар, чтобы приостановить обмен. Кнопка «Остановить измерение» завершит его.")
            }
            Text("Для улицы. Оба участника разрешают точную геопозицию. Держите телефон горизонтально, экраном вверх.")
                .font(.footnote).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var radarChoices: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !model.bluetoothOnly && !model.checkingPair { geographicChoice }
            Button { confirmMeeting = true } label: {
                Label("Без GPS", systemImage: "dot.radiowaves.left.and.right")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.bordered).tint(accent).buttonBorderShape(.roundedRectangle(radius: 14))
            .alert("Включить радар без GPS?", isPresented: $confirmMeeting) {
                Button("Разрешить на 2 минуты") { model.beginMeeting() }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("После согласия обоих участников телефоны на 2 минуты начнут обмениваться оценкой расстояния и смещениями от начала замера. Координаты не передаются. Замер можно остановить в любой момент.")
            }
            Text("Bluetooth и движение. В помещении направление может остаться неизвестным.")
                .font(.footnote).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var meeting: some View {
        if !model.byRadius, model.connected, model.session?.remote != nil {
            Panel {
                if let title = model.meet.autoTitle {
                    RadarAutoStatus(title: title, myMotion: model.meet.myMotion,
                                    peerMotion: model.meet.peerMotion, hasSector: model.meet.hasSector)
                }
                Text(model.meet.message)
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                if model.meet.canTune { Button("Калибровать на 1 м") { model.meet.calibrate() } }
                if model.meet.enabled {
                    Button("Остановить измерение",role:.destructive) { model.meet.stop() }
                } else {
                    radarChoices
                }
            }
        }
    }
    private var tools: some View {
        Panel {
            bookEntry
            if !model.running {
                Button { showingHistory = true } label: { Label("Мои чаты и блокировки", systemImage: "bubble.left.and.bubble.right") }
            }
            DeveloperProfileEntry()
            DisclosureGroup("Диагностика поиска") {
                Text(model.diagnosticReport).font(.caption).textSelection(.enabled)
                Button("Скопировать отчёт") { UIPasteboard.general.string = model.diagnosticReport }
            }
            if !model.lastReport.isEmpty {
                DisclosureGroup("Последняя жалоба на устройстве") {
                    Text(model.lastReport).textSelection(.enabled)
                    Text("Черновик не передан в сеть").font(.caption)
                    Button("Удалить черновик жалобы", role: .destructive) { model.deleteReport() }
                }
            }
            Button("Лицензии компонентов") { showingLicenses = true }.font(.footnote)
        }
    }
    private var bookEntry: some View {
        Button { showingBook = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "person.2.fill")
                    .font(.title2).foregroundColor(HunterStyle.cyan)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Записная книга").font(.headline).foregroundColor(.white)
                    Text("Контакты, встречи и переписка").font(.caption).foregroundColor(HunterStyle.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundColor(HunterStyle.muted)
            }.padding(.vertical, 6).contentShape(Rectangle())
        }.buttonStyle(HunterPress())
    }
    private var navigation: some View {
        HStack(spacing:0) {
            ForEach(0..<5,id:\.self) { i in
                let selected = showingBook ? i == 3 : tab == i
                Button {
                    if i == 3 { showingBook = true }
                    else { withAnimation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.78)) { tab = i } }
                } label: {
                    VStack(spacing:3) {
                        Image(systemName:icons[i]).font(.system(size:20,weight:.medium))
                            .frame(width:54,height:32)
                            .background {
                                if selected {
                                    Capsule().fill(mint.opacity(0.16))
                                        .matchedGeometryEffect(id: "destination", in: navigationMotion)
                                }
                            }
                            .overlay(alignment:.topTrailing) {
                                if i == 2 && (model.session?.incoming != nil || model.session?.saveOffered == true || model.session?.findAsked == true) {
                                    Circle().fill(.red).frame(width:9,height:9)
                                }
                            }
                        Text(tabs[i]).font(.caption.weight(selected ? .bold : .medium)).lineLimit(1).minimumScaleFactor(0.65)
                    }.foregroundColor(selected ? accent : HunterStyle.muted)
                        .frame(maxWidth:.infinity).contentShape(Rectangle())
                }.buttonStyle(HunterPress()).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.padding(.vertical,8).background(ocean.opacity(0.97))
            .overlay(alignment: .top) { Rectangle().fill(HunterStyle.shine).frame(height: 1).opacity(0.22) }
    }
    private var goBack: some View {
        Panel {
            Text(model.running ? "Вернитесь к текущему поиску или подключению." : "Подтвердите запрос и начните поиск, чтобы увидеть людей рядом.")
                .foregroundColor(.secondary)
            primary("На радар") { tab = 0 }
        }
    }
    var body: some View {
        let snapshot = model.dashboard
        let spots = visibleSpots(snapshot)
        ScrollView {
            VStack(spacing: model.running ? 9 : 13) {
                if tab == 0 { banner(snapshot, spots) }
                VStack(alignment:.leading,spacing: model.running ? 9 : 13) {
                    if tab != 0 { Text(tabs[tab]).font(.largeTitle.bold()).padding(.top,8) }
                    if tab == 0 || tab == 1 {
                        if model.status != "Остановлено" && model.status != "Ожидаем подтверждение запуска от Nearby…" {
                            Text(model.status).font(.subheadline).foregroundColor(.secondary).padding(.horizontal,4)
                        }
                        if model.offerRefresh {
                            Panel {
                                Text(model.discoveryHelp).font(.subheadline)
                                Button { model.refreshDiscovery() } label: {
                                    Label("Обновить поиск", systemImage: "arrow.clockwise")
                                }.buttonStyle(.bordered)
                            }
                        }
                    }
                    if tab == 0 {
                        if model.running {
                            meeting
                            conversation
                            live
                            if model.ready { people(snapshot, spots) }
                        } else { editor }
                    } else if tab == 1 {
                        if model.ready { people(snapshot, spots) }
                        else {
                            goBack
                            if !model.results.people.isEmpty {
                                Button("Все карточки") { model.showingResults = true }
                            }
                        }
                    } else if tab == 2 {
                        Panel { bookEntry }
                        if model.connected { conversation }
                        else {
                            Panel {
                                Text("Активных чатов нет").font(.headline)
                                Text("Сначала сверяете код, затем отправляете или принимаете приглашение в чат.").foregroundColor(.secondary)
                                Button("На радар") { tab = 0 }
                            }
                        }
                        if !model.running {
                            Button { showingHistory = true } label: { Label("Мои чаты и блокировки",systemImage:"clock.arrow.circlepath") }
                        }
                    } else {
                        tools
                        Panel {
                            Text("О радаре").font(.headline)
                            Text("В центре радара — вы. Нажмите на аватар, чтобы открыть карточку. На радаре видны до четырёх совпадений, остальные во вкладке «Люди». Чем ближе метка к центру, тем меньше оценка расстояния по Bluetooth. Сторона экрана выбрана условно. Процент показывает сходство запросов. Bluetooth и обычный поиск действуют до 15 минут. В интернет-поиске можно включить «Искать при блокировке». Сервер ищет от исходной точки до «Стоп», взаимного выбора или конца указанного времени. Остановите его перед удалением приложения.").font(.subheadline).foregroundColor(.secondary)
                            Text("Когда оба участника включат радар без GPS, телефоны на 2 минуты начнут обмениваться расстоянием и смещениями от начала замера. Оставьте вкладку «Радар» открытой. Радар автоматически сравнит движение обоих участников.").font(.subheadline).foregroundColor(.secondary)
                            Text("Режим «360° с геопозицией» доступен через Nearby при выключенном переключателе «Только Bluetooth». Оба участника разрешают передачу точной геопозиции друг другу до 2 минут. При недостаточной точности стрелка скрывается.").font(.subheadline).foregroundColor(.secondary)
                            Text("Жёлтый сектор показывает примерное направление по движению или последнюю оценку. Знак вопроса на аватаре означает, что направление неизвестно. Следите за дорогой.").font(.subheadline).foregroundColor(.secondary)
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,14)
            }.padding(.vertical,10)
        }.id(tab * 3 + (model.connected ? 2 : model.running ? 1 : 0))
        .safeAreaInset(edge:.top, spacing:0) { VStack(spacing:0) { BackgroundSharingBar(storage: model.storage); BookChatBar() } }
        .safeAreaInset(edge:.bottom, spacing:0) { navigation }
        .onAppear { model.meet.setRadarVisible(radarVisible) }
        .onChange(of: radarVisible) { visible in model.meet.setRadarVisible(visible) }
        .onDisappear { model.meet.setRadarVisible(false) }
        .onChange(of: model.verificationCode) { verificationChanged($0) }
        .onChange(of:model.connected) { connected in if connected { tab = 0; picked = nil; model.showingResults = false } }
        .onChange(of: model.running) { running in
            tab = 0
            expandedRequest = false
            if !running { confirmMeeting = false; confirmGeo = false; confirmContactBlock = false; picked = nil }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(HunterBackdrop())
        .tint(accent)
        .onOpenURL { url in
            guard url.scheme?.lowercased() == "wifihunter", url.host?.lowercased() == "radar" else { return }
            tab = 0
            model.showBellSetup = false
            model.resumeRadius()
        }
        .sheet(isPresented:$model.showBellSetup) { RadiusBellPanel(model:model) }
        .sheet(isPresented: $model.showingReview, onDismiss: showCodeAfterSheet) { if let draft = model.draft { RequestReviewView(model: model, draft: draft) } }
        .sheet(isPresented: $showingBook, onDismiss: showCodeAfterSheet) { ContactBookView(model: model) }
        .sheet(isPresented: $showingHistory, onDismiss: showCodeAfterSheet) { HistoryView(storage: model.storage) }
        .sheet(isPresented: $model.showingChat, onDismiss: showCodeAfterSheet) { if let chat = model.session { ConversationView(model: model, chat: chat) } }
        .sheet(isPresented: $showingLicenses, onDismiss: showCodeAfterSheet) { ThirdPartyLicensesView() }
        .sheet(item: $picked, onDismiss: showCodeAfterSheet) { person in SearchResultsView(model: model, focus: person) }
        .sheet(isPresented: $model.showingResults, onDismiss: showCodeAfterSheet) { SearchResultsView(model: model) }
        .alert("Согласие на подключение", isPresented: Binding(get: {
            displayedCode != nil && displayedCode == model.verificationCode
        }, set: { if !$0 { displayedCode = nil } })) {
            Button("Код совпадает, согласен") { model.confirm(true) }
            Button("Отмена", role: .cancel) { model.confirm(false) }
        } message: {
            Text("\(model.connectionSummary)\n\nКод: \(model.verificationCode ?? "")\nСверьте код на обоих устройствах. Для чата понадобится отдельное приглашение.")
        }
    }
}

private struct RadiusBellPanel: View {
    @ObservedObject var model: NearbyModel
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading, spacing:18) {
                    Image(systemName:"bell.badge.fill").font(.largeTitle).foregroundColor(.mint)
                    Text("Совпадения на iPhone").font(.title2.bold())
                    Text("На заблокированном экране появится сигнал о совпадении или приглашении. В нём нет имени, темы и геопозиции. Чат открывается только по взаимному выбору.")
                        .foregroundColor(.secondary)
                    if model.bellReady {
                        Label("Уведомления подключены", systemImage:"checkmark.circle.fill").foregroundColor(.mint)
                        if model.watchReady {
                            Text(model.watchAlerts ? "Этот запрос получает уведомления." : "Ждём подтверждения для текущего запроса.")
                                .foregroundColor(model.watchAlerts ? .secondary : .orange)
                        }
                        Button("Проверить уведомления") { model.configureBell("test") }
                            .buttonStyle(.borderedProminent).tint(.teal).disabled(model.bellBusy)
                        Button("Отключить уведомления", role:.destructive) { model.configureBell("unlink") }
                            .disabled(model.bellBusy)
                    } else {
                        Text("Подключить один раз · iOS 16.4+").font(.headline)
                        Text("1. Откройте страницу в Safari. Нажмите «Поделиться» → «На экран Домой». Оставьте включённым «Открывать как веб-приложение».")
                        Link(destination: RadiusExchange.alertsURL) {
                            Label("Открыть «Совпадения»",systemImage:"safari")
                        }.buttonStyle(.borderedProminent).tint(.teal)
                        Text(RadiusExchange.alertsURL.absoluteString).font(.caption).textSelection(.enabled).foregroundColor(.secondary)
                        Text("2. Запустите «Совпадения» с экрана «Домой». Разрешите уведомления и скопируйте код.")
                        Text("3. Вернитесь сюда и вставьте код. Он действует 10 минут. Никому его не передавайте.")
                        SecureField("Одноразовый код",text:$code)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .textFieldStyle(.roundedBorder)
                        Button("Подключить") { model.configureBell("bind",code:code); code = "" }
                            .buttonStyle(.borderedProminent).tint(.teal)
                            .disabled(model.bellBusy || code.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    }
                    if !model.bellMessage.isEmpty {
                        Text(model.bellMessage).font(.callout.weight(.medium)).foregroundColor(.mint)
                    }
                    Text("Не удаляйте значок «Совпадения». Отключение уведомлений не завершает поиск. Для этого нажмите «Стоп» на радаре и дождитесь подтверждения.")
                        .font(.footnote).foregroundColor(.secondary)
                }.frame(maxWidth:.infinity, alignment:.leading).padding(20)
            }
            .navigationTitle("Уведомления").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Готово") { dismiss() } } }
        }
    }
}
