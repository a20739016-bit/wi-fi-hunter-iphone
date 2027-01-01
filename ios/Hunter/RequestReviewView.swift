import SwiftUI

struct RequestReviewView: View {
    @ObservedObject var model: NearbyModel
    @State var draft: RequestDraft
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step = 0
    @State private var slot = ""
    @State private var error = ""
    @State private var customMode = false
    @State private var showDetails = false
    @State private var showOptional = false
    @State private var enteringPrice = false
    @State private var initialized = false

    private var category: String { draft.source.category }
    private var action: String { draft.source.action }
    private var categoryIndex: Int { HunterStyle.index(category) }
    private var role: String { RequestGuide.role(category, action) }
    private var timeLast: Bool { RequestGuide.timeLast(category) }
    private var options: [String] { RequestGuide.choices(draft.topicId, category) }
    private var concepts: [Concept] { SemanticCatalog.concepts.filter { $0.category == category } }
    private var tintColor: Color { scheme == .dark ? HunterStyle.cyan : HunterStyle.teal }
    private var value: ConfirmedRequest { draft.selection() }
    private var topic: String { value.label(category) }
    private var hasAmount: Bool { !["unresolved", "unspecified", "free"].contains(draft.budgetMode) }
    private var exclusions: String {
        concepts.filter { draft.exclusions.contains($0.id) }.map { $0.label }.joined(separator: ", ")
    }
    private var question: String {
        switch step {
        case 0: return RequestGuide.first(category, action)
        case 1: return RequestGuide.second(draft.topicId, category, action)
        default: return RequestGuide.third(draft.topicId, category, action)
        }
    }

    private static let topicSymbols = [
        "coffee": "cup.and.saucer.fill", "tea": "leaf.fill", "english": "globe",
        "technology": "cpu", "books": "books.vertical.fill", "master": "hammer.fill",
        "computer_repair": "wrench.and.screwdriver.fill", "computer_setup": "desktopcomputer",
        "photo": "camera.fill", "cleaning": "sparkles", "english_lesson": "graduationcap.fill",
        "usb_c": "cable.connector", "powerbank": "battery.100", "bicycle": "bicycle",
        "laptop": "laptopcomputer", "book": "book.fill", "event_assistant": "person.2.fill",
        "courier": "shippingbox.fill", "developer": "chevron.left.forwardslash.chevron.right",
        "designer": "paintpalette.fill", "waiter": "fork.knife", "running": "figure.run",
        "walking": "figure.walk", "chess": "square.grid.3x3.fill", "boardgames": "die.face.5.fill",
        "volleyball": "volleyball.fill", "pubg": "gamecontroller.fill", "custom": "pencil"
    ]
    private var topicSymbol: String {
        Self.topicSymbols[draft.topicId] ?? HunterStyle.symbols[categoryIndex]
    }

    private func answer(_ title: String, _ symbol: String, _ selected: Bool,
                        _ select: @escaping () -> Void) -> some View {
        Button {
            error = ""
            select()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .semibold)).foregroundColor(selected ? HunterStyle.night : HunterStyle.sky)
                    .frame(width: 38, height: 38)
                    .background(selected ? tintColor : HunterStyle.sky.opacity(0.11), in: RoundedRectangle(cornerRadius: 13))
                    .scaleEffect(selected && !reduceMotion ? 1.07 : 1)
                Text(title).font(.body.weight(.medium)).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundColor(selected ? tintColor : .secondary)
                    .rotationEffect(.degrees(selected || reduceMotion ? 0 : -40))
            }
            .padding(.horizontal, 13).padding(.vertical, 11)
            .background(selected ? tintColor.opacity(0.12) : HunterStyle.panel,
                        in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).stroke(selected ? tintColor : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(HunterPress())
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.68), value: selected)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var header: some View {
        VStack(spacing: 10) {
            HStack {
                Button(step == 0 ? "Закрыть" : "Назад") {
                    if step == 0 { dismiss() }
                    else { error = ""; step -= 1 }
                }
                .frame(minHeight: 40)
                Spacer()
                Image("HunterMark").resizable().scaledToFit().frame(width: 28, height: 28)
                    .accessibilityHidden(true)
                Text("Вопрос \(step + 1) из 3").font(.subheadline.bold()).foregroundColor(HunterStyle.muted)
            }
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { i in
                    Capsule().fill(i <= step ? tintColor : HunterStyle.panel).frame(height: 5)
                        .shadow(color: tintColor.opacity(i == step ? 0.55 : 0), radius: 5)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: step)
                }
            }.accessibilityHidden(true)
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(HunterStyle.labels[categoryIndex] + "  ·  " + role,
                  systemImage: HunterStyle.symbols[categoryIndex])
                .font(.subheadline.bold()).foregroundColor(tintColor)
            Text(question).font(.system(.title, design: .rounded).bold()).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if step == 0 {
                if draft.source.topic != "Выбрать тему" {
                    Text("Ваш запрос «\(draft.source.topic)»").font(.subheadline).foregroundColor(.secondary)
                }
            } else {
                Label(step == 1 ? topic : topic + " · " + draft.mode, systemImage: topicSymbol)
                    .font(.subheadline.weight(.medium)).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.bottom, 4)
    }

    private func clearMode() {
        draft.mode = ""
        customMode = false
    }

    private func selectTopic(_ id: String) {
        if id != draft.topicId { clearMode() }
        draft.topicId = id
        draft.exclusions.remove(id)
    }

    private var topics: some View {
        Group {
            ForEach(concepts, id: \.id) { c in
                answer(c.label, Self.topicSymbols[c.id] ?? HunterStyle.symbols[categoryIndex],
                       draft.topicId == c.id) { selectTopic(c.id) }
            }
            answer("Своя тема", "pencil", draft.topicId == "custom") { selectTopic("custom") }
            if draft.topicId == "custom" {
                TextField("Короткое название", text: $draft.customTopic)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: draft.customTopic) { _ in clearMode(); error = "" }
                Text("Для своей темы названия на обоих телефонах должны совпасть.")
                    .font(.footnote).foregroundColor(.secondary)
            }
            if !draft.exclusions.isEmpty {
                Text("Исключено · " + exclusions).font(.footnote).foregroundColor(.secondary)
            }
            DisclosureGroup("Исключения и детали", isExpanded: $showDetails) {
                extraDetails.padding(.top, 10)
            }.padding(.vertical, 9)
        }
    }

    private var extraDetails: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(MatchDetails.labels(category).0, text: $draft.feature)
                .textFieldStyle(.roundedBorder)
            Text("Если заполнить это поле, у собеседника должно быть такое же условие.")
                .font(.footnote).foregroundColor(.secondary)
            Text("Что исключить?").font(.headline)
            ForEach(concepts.filter { $0.id != draft.topicId }, id: \.id) { c in
                Toggle(c.label, isOn: Binding(get: { draft.exclusions.contains(c.id) }, set: { yes in
                    if yes { draft.exclusions.insert(c.id) } else { draft.exclusions.remove(c.id) }
                    error = ""
                }))
                .disabled(draft.exclusions.count >= 5 && !draft.exclusions.contains(c.id))
            }
        }
    }

    private var modes: some View {
        Group {
            ForEach(options, id: \.self) { name in
                answer(name, topicSymbol, !customMode && draft.mode == name) {
                    customMode = false
                    draft.mode = name
                }
            }
            answer(RequestGuide.any, "rectangle.stack", !customMode && draft.mode == RequestGuide.any) {
                customMode = false
                draft.mode = RequestGuide.any
            }
            answer("Свой вариант", "square.and.pencil", customMode) {
                if !customMode { draft.mode = "" }
                customMode = true
            }
            if customMode {
                TextField("Введите свой вариант", text: $draft.mode)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: draft.mode) { _ in error = "" }
                Text("Используйте короткое название, которое другой участник сможет указать так же.")
                    .font(.footnote).foregroundColor(.secondary)
            }
        }
    }

    private var timeZone: TimeZone {
        TimeZone(secondsFromGMT: draft.source.utcOffsetMinutes * 60) ?? .current
    }

    private func dateBinding(_ text: Binding<String>) -> Binding<Date> {
        Binding(get: {
            let minutes = RequestDraft.date(text.wrappedValue, draft.source.utcOffsetMinutes)
                ?? draft.source.createdAtMinutes
            return Date(timeIntervalSince1970: Double(minutes) * 60)
        }, set: { date in
            text.wrappedValue = RequestDraft.format(Int64(date.timeIntervalSince1970 / 60),
                                                   draft.source.utcOffsetMinutes)
            error = ""
        })
    }

    private var laterWindow: Binding<Bool> {
        Binding(get: { !draft.laterFrom.isEmpty || !draft.laterTo.isEmpty }, set: { add in
            let from = RequestDraft.date(draft.endText, draft.source.utcOffsetMinutes)
                ?? draft.source.createdAtMinutes
            draft.laterFrom = add ? RequestDraft.format(from, draft.source.utcOffsetMinutes) : ""
            draft.laterTo = add ? RequestDraft.format(from + 60, draft.source.utcOffsetMinutes) : ""
            error = ""
        })
    }

    private var dateFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            DatePicker("Начало", selection: dateBinding($draft.startText))
            DatePicker("Конец", selection: dateBinding($draft.endText))
            Toggle("Ещё один интервал", isOn: laterWindow)
            if laterWindow.wrappedValue {
                DatePicker("Начало", selection: dateBinding($draft.laterFrom))
                DatePicker("Конец", selection: dateBinding($draft.laterTo))
            }
        }
        .environment(\.timeZone, timeZone)
        .environment(\.locale, Locale(identifier: "ru_RU"))
    }

    private func timeAnswer(_ name: String, _ icon: String, _ key: String) -> some View {
        answer(name, icon, slot == key) {
            slot = key
            if key != "custom" { draft.laterFrom = ""; draft.laterTo = "" }
            if key == "any" { draft.duration = "" }
            draft.pickTime(key)
        }
    }

    private var times: some View {
        Group {
            timeAnswer("Сейчас · ближайший час", "bolt.fill", "now")
            timeAnswer("Сегодня до конца дня", "sun.max.fill", "today")
            timeAnswer("Завтра", "sunrise.fill", "tomorrow")
            timeAnswer("В любое время", "clock", "any")
            timeAnswer("Своё время", "calendar", "custom")
            if slot == "custom" { dateFields }
            if draft.timeMode == "window" {
                TextField("Минимум минут (по желанию)", text: $draft.duration)
                    .textFieldStyle(.roundedBorder).keyboardType(.numberPad)
            }
        }
    }

    private var amountFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Стоимость", selection: $draft.budgetMode) {
                Text("До").tag("max")
                Text("От").tag("min")
                Text("Ровно").tag("exact")
                Text("От и до").tag("range")
            }.pickerStyle(.segmented)
            if ["min", "range", "exact"].contains(draft.budgetMode) {
                TextField(draft.budgetMode == "range" ? "Минимум, ₽" : "Сумма, ₽", text: $draft.minimum)
                    .keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
            }
            if ["max", "range"].contains(draft.budgetMode) {
                TextField("Максимум, ₽", text: $draft.maximum)
                    .keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
            }
            Picker("Единица оплаты", selection: $draft.unit) {
                ForEach(["total", "hour", "shift", "day", "month"], id: \.self) { unit in
                    Text(ConfirmedRequest.unitLabel(unit)).tag(unit)
                }
            }
        }
    }

    private var quickPrices: [String] {
        RequestGuide.prices(draft.topicId, category, action)
    }

    private var prices: some View {
        Group {
            answer("Без условий по оплате", "bubble.left.and.bubble.right", draft.budgetMode == "unspecified") {
                enteringPrice = false
                draft.budgetMode = "unspecified"
            }
            answer("Бесплатно", "gift", draft.budgetMode == "free") {
                enteringPrice = false
                draft.budgetMode = "free"
                draft.unit = "total"
            }
            ForEach(quickPrices, id: \.self) { label in
                answer(label, "tag", !enteringPrice && draft.priceSelected(label)) {
                    draft.pickPrice(label)
                    enteringPrice = false
                }
            }
            answer("Указать сумму", "rublesign.circle", enteringPrice) {
                enteringPrice = true
                if !hasAmount {
                    draft.unit = RequestGuide.priceUnit(draft.topicId, category)
                    draft.budgetMode = action == "offer" ? "exact" : "max"
                }
            }
            if enteringPrice { amountFields }
        }
    }

    private func shortDate(_ minutes: Int64) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.timeZone = timeZone
        f.dateFormat = "d MMM, HH:mm"
        return f.string(from: Date(timeIntervalSince1970: Double(minutes) * 60))
    }

    private var timeLabel: String {
        let v = value
        guard v.timeMode == "window" else {
            return v.timeMode == "any" ? "В любое время" : "Время не указано"
        }
        guard let start = v.timeStart, let end = v.timeEnd else { return "Выберите время" }
        var result = shortDate(start) + " – " + shortDate(end)
        if let more = v.laterStart, let last = v.laterEnd {
            result += "\nили " + shortDate(more) + " – " + shortDate(last)
        }
        if let n = v.details?.minutes, n > 0 { result += "\nМинимум \(n) мин" }
        return result
    }

    private var priceLabel: String {
        let v = value
        if v.budgetMode == "free" { return "Бесплатно" }
        if v.budgetMode == "unspecified" { return "Без условий по оплате" }
        guard let low = v.minKopecks, let high = v.maxKopecks else { return "Укажите сумму" }
        let amount: String
        switch v.budgetMode {
        case "max": amount = "До " + RequestDraft.money(high)
        case "min": amount = "От " + RequestDraft.money(low)
        case "range": amount = RequestDraft.money(low) + "–" + RequestDraft.money(high)
        default: amount = RequestDraft.money(low)
        }
        return amount.replacingOccurrences(of: ".", with: ",") + " ₽"
            + (v.unit == "total" ? "" : " " + ConfirmedRequest.unitLabel(v.unit))
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Что увидят люди рядом", systemImage: "eye").font(.headline)
            Text(role + " · " + topic).font(.body.weight(.medium))
            Text([draft.mode, draft.feature].filter { !$0.isEmpty }.joined(separator: " · "))
            Label(timeLabel, systemImage: "clock")
            Label(priceLabel, systemImage: "rublesign.circle")
            if !draft.exclusions.isEmpty { Label("Исключено · " + exclusions, systemImage: "minus.circle") }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(tintColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
    }

    private var finalStep: some View {
        Group {
            if timeLast { times } else { prices }
            DisclosureGroup(isExpanded: $showOptional) {
                VStack(alignment: .leading, spacing: 10) {
                    if timeLast { prices } else { times }
                }.padding(.top, 10)
            } label: {
                Label(timeLast ? "Уточнить оплату" : "Уточнить время",
                      systemImage: timeLast ? "rublesign.circle" : "clock")
            }.padding(.vertical, 8)
            preview
        }
    }

    private func setUp() {
        guard !initialized else { return }
        initialized = true
        if draft.timeMode == "unresolved" { draft.timeMode = "any" }
        if draft.budgetMode == "unresolved" { draft.budgetMode = "unspecified" }
        slot = draft.timeMode == "window" ? "custom" : "any"
        customMode = !draft.mode.isEmpty && draft.mode != RequestGuide.any && !options.contains(draft.mode)
        showDetails = !draft.feature.isEmpty
        showOptional = timeLast ? draft.budgetMode != "unspecified" : draft.timeMode == "window"
        refreshPrice()
    }

    private func refreshPrice() {
        enteringPrice = hasAmount && !quickPrices.contains(where: { draft.priceSelected($0) })
    }

    private func advance() {
        error = ""
        if step == 0 && draft.topicId.isEmpty {
            error = "Выберите одну из тем или добавьте свою."
            return
        }
        if step == 1 {
            draft.mode = draft.mode.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !draft.mode.isEmpty else {
                error = customMode ? "Напишите свой вариант или выберите готовый." :
                    "Выберите ответ. Если нет предпочтений, нажмите «\(RequestGuide.any)»."
                return
            }
        }
        draft.allowGeneralMaster = draft.topicId == "master"
        if step < 2 {
            // Validate just the visible answers. A price or time can still be corrected on step 3.
            var probe = draft
            probe.reviewed = true
            probe.budgetMode = "unspecified"
            probe.timeMode = "any"
            probe.duration = ""
            if step == 0 { probe.mode = "" }
            if let issue = probe.questions().first {
                error = issue.contains("байт") ? "Сократите тему или дополнительные условия." : issue
                return
            }
            if step == 0 { refreshPrice() }
            step += 1
            return
        }
        draft.reviewed = true
        guard let card = draft.confirm() else {
            let issue = draft.questions().first ?? "Проверьте ответы."
            error = issue.contains("байт") ? "Сократите текст или проверьте длительность." : issue
            showOptional = true
            return
        }
        model.draft = draft
        model.confirmedCard = card
        model.publicDisclosure = true
        model.start()
        if model.running { dismiss() } else { error = model.status }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if !error.isEmpty { Text(error).font(.footnote.weight(.medium)).foregroundColor(.red) }
            if step == 2 {
                Text(model.byRadius ? model.radiusConsent : model.backgroundEnabled
                    ? "Только Bluetooth · До 15 минут люди рядом видят запрос и могут оценить расстояние даже при блокировке. Стоп на радаре завершит поиск. Сверка кода и чат — только на экране, по взаимному согласию."
                    : "До 15 минут люди рядом смогут видеть запрос и оценивать расстояние по Bluetooth. При сворачивании поиск остановится. Чат откроется по взаимному согласию.")
                    .font(.footnote).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: advance) {
                Label(step == 2 ? (model.byRadius ? "Разрешить и искать" : "Подтвердить и искать") : "Далее",
                      systemImage: step == 2 ? "dot.radiowaves.left.and.right" : "arrow.right")
            }
            .buttonStyle(HunterAction())
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    heading
                    if step == 0 { topics }
                    else if step == 1 { modes }
                    else { finalStep }
                }.padding(.vertical, 5)
            }
            .id(step)
            .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(x: 18, y: 0)))
            .scrollDismissesKeyboard(.interactively)
            footer
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .tint(tintColor)
        .background(HunterBackdrop())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.26), value: step)
        .onAppear(perform: setUp)
        .onDisappear { model.draft = draft }
    }
}
