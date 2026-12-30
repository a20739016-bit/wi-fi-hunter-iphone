#if os(iOS)
import SwiftUI
import UIKit

let hunterProfileOrigin = "https://wifi-hunter-console-59.stripylabel6.chatgpt.site"

/// Independent of the discovery profile, saved contacts and location sharing.
@MainActor final class DeveloperProfile: ObservableObject {
    static let shared = DeveloperProfile()
    struct Draft: Codable {
        var nick = "", phone = "", first = "", middle = "", interests = ""
    }
    private struct Access: Codable {
        let origin: String
        let id: String
        let token: String
    }
    private struct Local: Codable {
        var firstDay = 0, lastDay = 0, activeDays = 0, lastPost = 0
        var prompted = false, submitted = false, activity = false, deleting = false
        var access: Access?
        var draft = Draft()
    }
    private struct Problem: Error {
        let text: String
        init(_ text: String) { self.text = text }
    }
    @Published private var local = Local()
    @Published private(set) var busy = false
    @Published private(set) var ready = false
    @Published private(set) var note = ""
    @Published var draft = Draft()
    @Published var address = hunterProfileOrigin
    @Published var consent = false
    @Published var activity = false
    var linked: Bool { local.access != nil }
    var deleting: Bool { local.deleting }
    var days: Int { local.activeDays }
    private var day: Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let today = calendar.startOfDay(for: Date())
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: Date(timeIntervalSince1970: 0)), to: today).day ?? 0
    }
    private var version: String { Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "0.32.0" }
    private func file() throws -> URL {
        let root = try FileManager.default.url(for:.applicationSupportDirectory, in:.userDomainMask,
                                                appropriateFor:nil, create:true)
        var folder = root.appendingPathComponent("OptionalSurvey", isDirectory:true)
        try FileManager.default.createDirectory(at:folder, withIntermediateDirectories:true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        return folder.appendingPathComponent("profile.v1")
    }
    private func save() throws {
        do {
            try JSONEncoder().encode(local).write(to:file(), options:[.atomic,.completeFileProtection])
        } catch { throw Problem("Не удалось сохранить изменения. Разблокируйте телефон и повторите.") }
    }
    func opened() {
        guard UIApplication.shared.applicationState == .active, UIApplication.shared.isProtectedDataAvailable else { return }
        do {
            if !ready {
                let path = try file()
                if FileManager.default.fileExists(atPath:path.path) {
                    local = try JSONDecoder().decode(Local.self, from:Data(contentsOf:path))
                }
                draft = local.draft
                address = local.access?.origin ?? hunterProfileOrigin
                consent = local.submitted && !deleting
                activity = local.activity && !deleting
                ready = true
            }
            let today = day
            guard today > 0 else { return }
            if local.firstDay == 0 { local.firstDay = today }
            if today > local.lastDay {
                local.lastDay = today
                local.activeDays += 1
                try save()
            }
            guard !busy, local.submitted, local.activity, !deleting, consent, activity,
                  let access = local.access, today > local.lastPost else { return }
            // Record the attempt first, including days when the server is unreachable.
            local.lastPost = today
            try save()
            busy = true
            let count = days
            Task { @MainActor in
                defer { busy = false }
                do {
                    _ = try await request(access.origin, "/api/activity", "POST", access.token,
                                          ["active_days":count,"platform":"ios","version":version])
                } catch { note = "Счётчик не обновлён на сервере. Анкета осталась на телефоне." }
            }
        } catch { note = "Анкету не удалось открыть. Данные не отправлены." }
    }
    func takePrompt() -> Bool {
        guard ready, !linked, !local.prompted, local.firstDay > 0,
              (14...21).contains(day - local.firstDay) else { return false }
        local.prompted = true
        do { try save(); return true } catch { return false }
    }
    func pauseCounting() {
        activity = false
        guard local.activity else { return }
        local.activity = false
        do {
            try save()
            note = "Отправка счётчика остановлена. Обновите анкету, чтобы изменить согласие на сервере."
        } catch { note = "Не удалось сохранить отказ. Разблокируйте телефон и повторите." }
    }
    private func trim(_ text: String) -> String { text.trimmingCharacters(in:.whitespacesAndNewlines) }
    private func origin(_ input: String) throws -> String {
        let value = trim(input)
        guard value.utf8.count <= 310,
              value.range(of:#"^https://[a-zA-Z0-9.-]+(:[0-9]{1,5})?/?$"#,options:.regularExpression) != nil,
              let parts = URLComponents(string:value), let host = parts.host, !host.isEmpty,
              host.split(separator:".",omittingEmptySubsequences:false).allSatisfy({
                  !$0.isEmpty && $0.count <= 63 && $0.first != "-" && $0.last != "-"
              }), (1...65535).contains(parts.port ?? 443),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/" else {
            throw Problem("Укажите только адрес HTTPS без пути, например https://server.example")
        }
        return value.hasSuffix("/") ? String(value.dropLast()) : value
    }
    private func request(_ base: String, _ path: String, _ method: String,
                         _ token: String?, _ body: [String:Any]? = nil) async throws -> Data {
        guard let url = URL(string:(try origin(base)) + path) else { throw Problem("Проверьте адрес сервера.") }
        var req = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:15)
        req.httpMethod = method
        if let token {
            if let host = url.host, "https://" + host.lowercased() == hunterProfileOrigin, (url.port ?? 443) == 443 {
                req.setValue(token,forHTTPHeaderField:"X-Hunter-Token")
            } else {
                req.setValue("Bearer " + token,forHTTPHeaderField:"Authorization")
            }
        }
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject:body)
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 25
        let client = URLSession(configuration:config,delegate:BookRelay.NoRedirect(),delegateQueue:nil)
        defer { client.invalidateAndCancel() }
        let (bytes,response) = try await client.bytes(for:req)
        guard let http = response as? HTTPURLResponse else { throw Problem("Сервер не ответил.") }
        if method == "DELETE", http.statusCode == 401 { return Data() }
        guard (200...299).contains(http.statusCode) else {
            throw Problem(path == "/api/enroll" ? "Не удалось подключиться. Проверьте адрес и одноразовый код." :
                          "Сервер не подтвердил операцию. Данные на телефоне сохранены.")
        }
        guard path == "/api/enroll" else { return Data() }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 8192 else { throw Problem("Неверный ответ сервера.") }
            data.append(byte)
        }
        return data
    }
    private func payload() throws -> [String:Any] {
        let names = [trim(draft.nick),trim(draft.first),trim(draft.middle)]
        let phone = trim(draft.phone)
        let tags = draft.interests.split(separator:",").map { trim(String($0)) }.filter { !$0.isEmpty }
        guard names.allSatisfy({ $0.unicodeScalars.count <= 64 }) else {
            throw Problem("Для имени, отчества и псевдонима допускается до 64 символов на поле.")
        }
        guard phone.isEmpty || phone.range(of:#"^\+[1-9][0-9]{7,14}$"#,options:.regularExpression) != nil else {
            throw Problem("Укажите + и от 8 до 15 цифр без пробелов или оставьте телефон пустым.")
        }
        guard tags.count <= 10, tags.allSatisfy({ $0.unicodeScalars.count <= 40 }) else {
            throw Problem("Укажите до 10 интересов через запятую, до 40 символов каждый.")
        }
        var result: [String:Any] = ["nick":names[0],"phone":phone,"first_name":names[1],
            "patronymic":names[2],"interests":tags,"profile_consent":true,"activity_consent":activity,
            "platform":"ios","version":version]
        if activity { result["active_days"] = days }
        return result
    }
    func submit(_ code: String) async {
        guard ready, !busy, consent, !deleting else { return }
        busy = true
        defer { busy = false }
        do {
            let body = try payload()
            let base = try origin(local.access?.origin ?? address)
            let once = trim(code).uppercased()
            if !linked, once.range(of:#"^[A-Z0-9]{12}$"#,options:.regularExpression) == nil {
                throw Problem("Код состоит из 12 латинских букв и цифр.")
            }
            local.draft = draft
            local.prompted = true
            try save()
            if !linked {
                let data = try await request(base,"/api/enroll","POST",nil,["code":once])
                guard let result = try JSONSerialization.jsonObject(with:data) as? [String:Any],
                      let id = (result["id"] as? String) ?? (result["id"] as? Int).map({ String($0) }),
                      (1...256).contains(id.utf8.count), let token = result["token"] as? String,
                      (1...2048).contains(token.utf8.count),
                      token.utf8.allSatisfy({ (33...126).contains($0) }) else {
                    throw Problem("Сервер не подтвердил регистрацию.")
                }
                local.access = Access(origin:base,id:id,token:token)
                address = base
            }
            guard let access = local.access else { return }
            // Persist enrollment even if the following PUT fails. The code is single-use.
            try save()
            _ = try await request(access.origin,"/api/me","PUT",access.token,body)
            local.submitted = true
            local.activity = activity
            if activity { local.lastPost = day }
            try save()
            note = "Сервер подтвердил сохранение анкеты."
        } catch let error as Problem { note = error.text }
        catch { note = "Нет подтверждения от сервера. Проверьте интернет и повторите." }
    }
    func revoke() async {
        guard ready, !busy, let access = local.access else { return }
        busy = true
        defer { busy = false }
        consent = false
        activity = false
        local.activity = false
        local.deleting = true
        do {
            try save()
            _ = try await request(access.origin,"/api/me","DELETE",access.token)
            local.access = nil
            local.deleting = false
            local.submitted = false
            local.draft = Draft()
            draft = Draft()
            address = hunterProfileOrigin
            try save()
            note = "Доступ прекращён. Анкета и ключ удалены с телефона."
        } catch { note = "Удаление не подтверждено. Отправка остановлена. Повторите отзыв при подключении." }
    }
}

@MainActor struct DeveloperProfileEntry: View {
    @ObservedObject private var profile = DeveloperProfile.shared
    @State private var code = ""
    @State private var expanded = false
    @State private var prompt = false
    @State private var confirmDelete = false
    @Environment(\.scenePhase) private var phase
    private var fields: some View {
        VStack(alignment:.leading,spacing:10) {
            if profile.linked {
                Text(profile.address).font(.footnote.weight(.semibold)).foregroundColor(HunterStyle.cyan)
            } else {
                TextField("https://server.example",text:$profile.address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Text("Адрес можно изменить. Запросите код через «Подключить устройство» у администратора выбранного сервера.").font(.footnote)
                SecureField("Одноразовый код из 12 знаков",text:$code)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
            }
            Text("Любое поле ниже можно оставить пустым.").font(.footnote)
            TextField("Псевдоним",text:$profile.draft.nick)
            TextField("Имя",text:$profile.draft.first)
            TextField("Отчество",text:$profile.draft.middle)
            TextField("Телефон с кодом страны (+…)",text:$profile.draft.phone).keyboardType(.phonePad)
            TextField("Интересы через запятую",text:$profile.draft.interests,axis:.vertical).lineLimit(1...4)
        }.textFieldStyle(.roundedBorder)
    }
    private var permissions: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("Администратор указанного сервера увидит заполненные поля, согласия, платформу iOS и версию приложения. Вводите адрес только доверенного сервера. Анкета не читает телефон, контакты, переписку и координаты.")
                .font(.footnote).foregroundColor(HunterStyle.muted)
            Toggle("Согласен передать анкету на этот сервер",isOn:$profile.consent)
                .onChange(of:profile.consent) { if !$0 { profile.pauseCounting() } }
            Toggle("Передавать число активных дней",isOn:$profile.activity)
                .disabled(!profile.consent)
                .onChange(of:profile.activity) { if !$0 { profile.pauseCounting() } }
            Text("На этом телефоне \(profile.days) дн. с открытиями. При отдельном согласии передадим общее число с анкетой и при открытии не чаще раза в день. Даты не отправляются.")
                .font(.footnote).foregroundColor(HunterStyle.muted)
            Button(profile.linked ? "Обновить анкету" : "Передать анкету") {
                let value = code
                code = ""
                Task { await profile.submit(value) }
            }.buttonStyle(.borderedProminent).tint(HunterStyle.teal).disabled(!profile.consent)
        }.font(.subheadline)
    }
    var body: some View {
        DisclosureGroup(isExpanded:$expanded) {
            VStack(alignment:.leading,spacing:12) {
                if !profile.deleting { fields; permissions }
                if profile.linked {
                    Button(profile.deleting ? "Повторить отзыв" : "Отозвать согласие и удалить анкету",role:.destructive) {
                        confirmDelete = true
                    }
                    .alert("Запросить удаление анкеты с сервера?",isPresented:$confirmDelete) {
                        Button("Удалить",role:.destructive) { Task { await profile.revoke() } }
                        Button("Отмена",role:.cancel) {}
                    } message: { Text("Отправка счётчика прекратится. Чаты и контакты останутся на телефоне.") }
                }
                if profile.busy { ProgressView() }
                if !profile.note.isEmpty { Text(profile.note).font(.footnote).foregroundColor(HunterStyle.amber) }
            }.padding(.top,10).disabled(profile.busy || !profile.ready).opacity(phase == .active ? 1 : 0)
        } label: {
            VStack(alignment:.leading,spacing:4) {
                Label("Моя анкета",systemImage:"person.text.rectangle").font(.headline)
                if prompt && !expanded {
                    Text("Хотите рассказать о своих интересах? Это по желанию.").font(.footnote).foregroundColor(HunterStyle.cyan)
                }
            }
        }
        .onAppear { profile.opened(); prompt = profile.takePrompt() }
        .onChange(of:expanded) { if $0 { prompt = false } else { code = "" } }
        .onDisappear { code = "" }
    }
}
#endif
