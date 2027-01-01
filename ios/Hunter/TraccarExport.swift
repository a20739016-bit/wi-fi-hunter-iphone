//
// Copyright 2016 - 2021 Anton Tananaev (anton@traccar.org)
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//
// Modified for WI FI Hunter from TraccarClient/ProtocolFormatter.swift.
// Limit the OsmAnd payload to five fields in a one-shot HTTPS POST body.

#if os(iOS)
import SwiftUI
import UIKit
import CoreLocation
import Foundation

private let hunterOsmAnd = hunterProfileOrigin + "/osmand"
private let hunterPointNotice = "Только администратор WI FI охотника увидит ваши координаты в кабинете в течение 15 минут. Точка не добавляется в анкету."

private struct TraccarDestination: Identifiable {
    let id = UUID()
    let url: URL
    let device: String
    let cloud: Bool
    var disclosure: String {
        cloud ? hunterPointNotice : "Администратор вашего сервера Traccar увидит координаты и может их сохранить."
    }

    init?(_ address: String, _ key: String) {
        let value = address.trimmingCharacters(in:.whitespacesAndNewlines)
        let identifier = key.trimmingCharacters(in:.whitespacesAndNewlines)
        guard identifier.range(of:#"^[A-Za-z0-9_-]{1,64}$"#, options:.regularExpression) != nil,
              value.utf8.count <= 512,
              value.range(of:#"^https://[a-zA-Z0-9.-]+(:[0-9]{1,5})?(/[a-zA-Z0-9._~/-]*)?$"#,
                          options:.regularExpression) != nil,
              let parts = URLComponents(string:value), parts.scheme == "https",
              let host = parts.host, !host.isEmpty,
              host.split(separator:".",omittingEmptySubsequences:false).allSatisfy({
                  !$0.isEmpty && $0.count <= 63 && $0.first != "-" && $0.last != "-"
              }), (1...65535).contains(parts.port ?? 443),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.split(separator:"/").allSatisfy({ $0 != "." && $0 != ".." }),
              let endpoint = parts.url else { return nil }
        let builtIn = "https://" + host.lowercased() == hunterProfileOrigin && (parts.port ?? 443) == 443 && parts.path == "/osmand"
        if builtIn {
            guard key == identifier, key.utf8.count == 16,
                  key.range(of:#"^[A-Z0-9]{16}$"#,options:.regularExpression) != nil else { return nil }
        }
        cloud = builtIn
        url = endpoint
        device = identifier
    }

    func request(_ fix: CLLocation) -> URLRequest? {
        let age = Date().timeIntervalSince(fix.timestamp)
        guard (0.0...60.0).contains(age), CLLocationCoordinate2DIsValid(fix.coordinate),
              fix.horizontalAccuracy.isFinite, fix.horizontalAccuracy >= 0 else { return nil }
        // The restricted ID and numeric values are safe form components.
        var body = "id=\(device)&timestamp=\(Int(fix.timestamp.timeIntervalSince1970))&"
        let locale = Locale(identifier:"en_US_POSIX")
        body += String(format:"lat=%.06f&", locale:locale, fix.coordinate.latitude)
        body += String(format:"lon=%.06f&", locale:locale, fix.coordinate.longitude)
        body += String(format:"accuracy=%.02f", locale:locale, fix.horizontalAccuracy)
        var post = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:15)
        post.httpMethod = "POST"
        post.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        post.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        post.httpBody = Data(body.utf8)
        return post
    }
}

@MainActor private final class TraccarSender: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    // Core Location calls this delegate on the run loop that created the
    // manager. Creation and delegate use stay on the main actor.
    @Published private(set) var busy = false
    @Published var note = ""
    private var manager: CLLocationManager?
    private var pending: TraccarDestination?
    private var timer: Task<Void,Never>?
    private var job: Task<Void,Never>?
    private var active: Bool { UIApplication.shared.applicationState == .active }

    func send(_ destination: TraccarDestination) {
        guard active, !busy else { return }
        cancel()
        let gps = CLLocationManager()
        manager = gps
        gps.delegate = self
        switch gps.authorizationStatus {
        case .notDetermined:
            note = "После выдачи разрешения подтвердите отправку ещё раз."
            gps.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            pending = destination
            busy = true
            note = "Получаем вашу геопозицию…"
            gps.desiredAccuracy = kCLLocationAccuracyBest
            gps.requestLocation()
            timer = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds:25_000_000_000) } catch { return }
                self?.failed()
            }
        default:
            note = "Разрешите геопозицию при использовании приложения в настройках iPhone."
        }
    }
    private func releaseLocation() {
        timer?.cancel()
        timer = nil
        manager?.delegate = nil
        manager?.stopUpdatingLocation()
        manager = nil
        pending = nil
    }
    func cancel() {
        releaseLocation()
        job?.cancel()
        job = nil
        if busy { note = "Операция прервана. Подтверждения сервера нет." }
        busy = false
    }
    private func failed() {
        cancel()
        note = "Нет свежей точки. Ничего не отправлено."
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if manager === self.manager, pending != nil { failed() }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === self.manager, let destination = pending else { return }
        guard active, manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse,
              let point = locations.last, destination.request(point) != nil else { failed(); return }
        releaseLocation()
        note = "Отправляем одну точку…"
        job = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            guard self.active, let req = destination.request(point) else { self.failed(); return }
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForResource = 20
            let client = URLSession(configuration:config,delegate:BookRelay.NoRedirect(),delegateQueue:nil)
            defer {
                client.invalidateAndCancel()
                if !Task.isCancelled { self.busy = false; self.job = nil }
            }
            do {
                let (_, response) = try await client.bytes(for:req)
                guard !Task.isCancelled else { return }
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    self.note = "Сервер подтвердил приём одной точки."
                } else { self.note = "Сервер не подтвердил приём. Проверьте адрес OsmAnd и ID." }
            } catch {
                if !Task.isCancelled { self.note = "Нет подтверждения от сервера. Автоповтора не будет." }
            }
        }
    }
}

@MainActor struct TraccarExport: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @StateObject private var sender = TraccarSender()
    @State private var address = hunterOsmAnd
    @State private var device = ""
    @State private var proposed: TraccarDestination?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://server.example/osmand",text:$address)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Код из 16 знаков или ID в Traccar",text:$device)
                        .keyboardType(.asciiCapable).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("Приёмник OsmAnd") }
                footer: {
                    Text("По умолчанию выбран совместимый приёмник WI FI охотника. Введите код из раздела «Разовая точка» в кабинете. Нужны 16 заглавных латинских букв или цифр без пробелов.\n\nДля своего Traccar замените адрес на приёмник OsmAnd и введите ID устройства.")
                }.disabled(sender.busy)
                Section {
                    Text("Сервер увидит введённый код или ID, координаты вашего iPhone, время замера, точность и IP-адрес. Имя, контакты и чужие точки не передаются.")
                        .font(.subheadline)
                    Button {
                        guard let target = TraccarDestination(address,device) else {
                            sender.note = "Проверьте HTTPS-адрес и одноразовый код или ID устройства."
                            return
                        }
                        proposed = target
                    } label: { Label("Отправить одну точку",systemImage:"location.fill") }
                        .disabled(sender.busy || phase != .active)
                    if sender.busy { ProgressView() }
                    if !sender.note.isEmpty { Text(sender.note).font(.footnote).foregroundColor(HunterStyle.amber) }
                } footer: {
                    Text("Только по подтверждению. Фоновая отправка в Traccar не включается. Данные формы и точка на устройстве не сохраняются.")
                }
            }
            .scrollContentBackground(.hidden).background(HunterBackdrop())
            .navigationTitle("Моя точка в Traccar").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) {
                Button("Закрыть") { sender.cancel(); dismiss() }
            } }
            .alert(item:$proposed) { target in
                Alert(title:Text("Передать свою геопозицию один раз?"),
                      message:Text("\(target.url.absoluteString)\n\n\(target.disclosure)\n\nСервер получит введённый код или ID, ваши координаты, время и точность замера."),
                      primaryButton:.default(Text("Передать")) { if phase == .active { sender.send(target) } },
                      secondaryButton:.cancel(Text("Отмена")))
            }
        }.tint(HunterStyle.cyan).opacity(phase == .active ? 1 : 0)
        .onChange(of:phase) { value in
            if value != .active {
                proposed = nil
                if sender.busy { sender.cancel() }
            }
        }
        .onDisappear { sender.cancel(); address = hunterOsmAnd; device = ""; proposed = nil }
    }
}
#endif
