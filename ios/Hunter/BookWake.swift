#if os(iOS) && canImport(CryptoKit)
import UIKit
import CryptoKit
import SwiftUI

/// Separate signing key for each saved relationship. Only the public part
/// is sent to the contact. No developer token or APNs private key is embedded.
@MainActor enum BookWake {
    struct State: Codable {
        let since: Int64
        let channel: String
        let key: String
        var route: String?
        var last: Int64 = 0
        var lastID: String?
        var receiving = false
    }
    private static func file(_ c: BookContact, _ disk: ChatArchive) -> URL {
        disk.directory.appendingPathComponent(c.peer + ".book-wake")
    }
    static func state(_ c: BookContact, _ disk: ChatArchive, create: Bool = false) throws -> State {
        guard UIApplication.shared.isProtectedDataAvailable,
              let saved = try disk.book.find(c.peer), saved.secret == c.secret, saved.since == c.since,
              saved.selfId == c.selfId else { throw BookFailure.missing }
        let url = file(c,disk)
        let tag = try BookRelay.topic(secret:c.secret)
        if FileManager.default.fileExists(atPath:url.path) {
            let item = try JSONDecoder().decode(State.self,from:Data(contentsOf:url))
            if item.channel == tag, item.since == c.since { return item }
        }
        guard create else { throw BookFailure.missing }
        let initial = State(since:c.since,channel:tag,key:try AppleWebPush.makeKey())
        try write(initial,c,disk)
        return initial
    }
    static func write(_ item: State, _ c: BookContact, _ disk: ChatArchive) throws {
        try disk.write(JSONEncoder().encode(item),to:file(c,disk))
    }
    static func key(_ c: BookContact, _ disk: ChatArchive) throws -> String {
        try AppleWebPush.publicKey(state(c,disk,create:true).key)
    }
    static func enroll(_ event: BookEvent, _ c: BookContact, _ disk: ChatArchive) throws {
        var item = try state(c,disk,create:true)
        guard event.kind == "push", !event.outgoing, event.at >= item.last,
              event.at > item.last || event.id == item.lastID || event.text == "-" else { throw BookFailure.invalid }
        if event.text != "-" {
            let publicKey = try AppleWebPush.publicKey(item.key)
            guard AppleWebPush.valid(event.text,publicKey:publicKey) else { throw BookFailure.invalid }
        }
        item.route = event.text == "-" ? nil : event.text
        item.last = event.at
        item.lastID = event.id
        try write(item,c,disk)
    }
    static func alert(_ e: BookEvent, _ c: BookContact, _ disk: ChatArchive) async throws {
        let item = try state(c,disk)
        guard e.kind == "text", e.outgoing, e.at >= bookNow()-86_400, let route = item.route,
              let current = try disk.book.find(c.peer), current.pending.contains(e.id),
              current.events.contains(e), !Task.isCancelled else { return }
        let box = try BookRelay.seal(secret:c.secret,sender:c.selfId,event:e)
        try await AppleWebPush.send(route,key:item.key,envelope:box)
    }
    /// A deep link is untrusted. It can only import an authenticated incoming text
    /// into a contact for which the owner enabled this receiver. Never starts a chat.
    static func open(_ url: URL, storage: ChatArchive) {
        guard url.absoluteString.utf8.count < 13_000, url.scheme == "wifihunter", url.host == "inbox",
              url.user == nil, url.password == nil, url.port == nil,
              let params = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems,
              params.count == 1, params[0].name == "d", let packet = params[0].value,
              packet.hasPrefix("wh1."), packet.utf8.count <= 4096,
              UIApplication.shared.isProtectedDataAvailable else { return }
        for peer in storage.ids("book-wake") {
            guard let c = try? storage.book.find(peer), let item = try? state(c,storage), item.receiving,
                  let e = BookWire.decode(packet, contact:c, now:bookNow()), e.kind == "text", !e.outgoing else { continue }
            do {
                try storage.book.merge(peer,events:[e])
                guard try storage.book.find(peer)?.events.contains(e) == true else { return }
                if let exchange = BookChats.shared.sessions[peer] { exchange.imported(e) }
                BookChats.shared.importedPeer = peer
            } catch { return }
            return
        }
    }
}

@MainActor struct BookAlertSetup: View {
    @ObservedObject var exchange: BookExchange
    @State private var subscription = ""
    @State private var checkBusy = false
    @Environment(\.openURL) private var openURL
    private let page = "https://a20739016-bit.github.io/wi-fi-hunter-iphone/"
    var body: some View {
        DisclosureGroup("Оповещения при блокировке") {
            Text("Когда iOS приостанавливает приложение, обычное соединение прерывается. Для iOS 16.4 и новее доступен отдельный способ через веб-приложение на экране «Домой». Apple получит зашифрованный пакет, адрес подписки и время. В уведомлении нет текста сообщения.")
                .font(.footnote)
            Button(checkBusy ? "Проверка…" : "1. Открыть страницу в Safari") {
                checkBusy = true
                Task { @MainActor in
                    defer { checkBusy = false }
                    guard let manifest = URL(string:page+"manifest.webmanifest"), let url = URL(string:page) else { return }
                    do {
                        let client = URLSession(configuration:.ephemeral,delegate:BookRelay.NoRedirect(),delegateQueue:nil)
                        defer { client.invalidateAndCancel() }
                        let (data,reply) = try await client.data(from:manifest)
                        guard (reply as? HTTPURLResponse)?.statusCode == 200, data.count < 32_768,
                              let item = try JSONSerialization.jsonObject(with:data) as? [String:Any],
                              item["display"] as? String == "standalone" else { throw BookFailure.invalid }
                        openURL(url)
                    } catch { exchange.alertNote = "Страница оповещений пока недоступна. Приостановленный iPhone получит очередь при следующем подключении." }
                }
            }.disabled(checkBusy)
            Text("Добавьте страницу на экран «Домой». Оставьте чат собеседника подключённым. Скопируйте его открытый ключ и вставьте в веб-приложение.").font(.footnote)
            Button(exchange.remoteKey == nil ? "2. Запросить открытый ключ" : "2. Скопировать открытый ключ") {
                if let key = exchange.remoteKey {
                    UIPasteboard.general.setItems([["public.utf8-plain-text":key]],options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(600)])
                    exchange.alertNote = "Открытый ключ скопирован."
                } else { exchange.requestKey() }
            }
            Text("3. Разрешите уведомления в веб-приложении, скопируйте подписку и вставьте сюда. Только этот собеседник сможет отправлять уведомления. Не публикуйте код подписки.").font(.footnote)
            SecureField("Код подписки",text:$subscription).autocorrectionDisabled().textInputAutocapitalization(.never)
            Button("Передать подписку этому контакту") {
                exchange.configure(subscription.trimmingCharacters(in:.whitespacesAndNewlines))
                subscription = ""
            }.disabled(subscription.isEmpty || subscription.utf8.count > 1600)
            Button("Отключить веб-оповещения",role:.destructive) {
                exchange.configure("-")
                subscription = ""
            }
            Text("Для полной отмены отключите подписку и в веб-приложении. Остановка обычного чата или блокировка контакта не отключает подписку у Apple.").font(.caption)
            if !exchange.alertNote.isEmpty { Text(exchange.alertNote).font(.footnote).foregroundColor(HunterStyle.amber) }
        }.buttonStyle(.borderless)
    }
}
#endif
