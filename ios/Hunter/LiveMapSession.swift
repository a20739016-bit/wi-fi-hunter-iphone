import UIKit
import Combine

/// View-only subscriptions stop with the screen. Grants belong to BackgroundSharing.
@MainActor final class LiveMapSession: NSObject, ObservableObject {
    @Published private(set) var listening = Set<String>()
    @Published private(set) var sharing = [String:Int64]()
    @Published private(set) var spots = [String:LiveSpot]()
    @Published private(set) var now = bookNow()
    @Published private(set) var status = "Выберите, чьи отметки получать"
    @Published private(set) var gpsStatus = "Ваша геопозиция не передаётся"

    private let storage: ChatArchive
    private var running = true
    private var timer: Task<Void,Never>?
    private var subscription: Task<Void,Never>?
    private var generation = UUID()
    private var tracks = [String:LiveTrack]()
    private let viewer = LiveViewer()
    private var liveState = Set<AnyCancellable>()
    private var milliseconds: Int64 { Int64(Date().timeIntervalSince1970*1000) }
    private var uptime: Int64 { Int64(ProcessInfo.processInfo.systemUptime*1000) }
    private var active: Bool { running && UIApplication.shared.applicationState == .active }

    init(storage: ChatArchive) {
        self.storage = storage
        super.init()
        let service = BackgroundSharing.shared
        service.$sharing.sink { [weak self] value in self?.sharing = value }.store(in: &liveState)
        service.$gpsStatus.sink { [weak self] value in self?.gpsStatus = value }.store(in: &liveState)
        timer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                guard let self, self.running else { return }
                self.tick()
            }
        }
    }

    private func read(_ peer: String) -> BookContact? {
        guard var c = try? storage.book.find(peer), !storage.blocked(peer) else { return nil }
        c.events.removeAll()
        return c
    }
    private func exists(_ peer: String) -> Bool {
        !storage.blocked(peer) && FileManager.default.fileExists(
            atPath: storage.directory.appendingPathComponent(peer + ".book").path)
    }
    func listen(_ peer: String, enabled: Bool) {
        guard running, enabled != listening.contains(peer) else { return }
        if enabled {
            guard active, read(peer) != nil else { status = "Контакт недоступен"; return }
            guard listening.count < 10 else { status = "Можно получать до 10 контактов"; return }
            listening.insert(peer)
            tracks[peer] = LiveTrack()
        } else {
            listening.remove(peer)
            tracks[peer] = nil
            spots[peer] = nil
        }
        subscribe()
    }
    private func subscribe() {
        viewer.reset()
        subscription?.cancel()
        generation = UUID()
        let token = generation
        let people = listening.compactMap { read($0) }
        guard !people.isEmpty else { status = "Выберите, чьи отметки получать"; return }
        status = "Подключаемся…"
        subscription = Task { @MainActor [weak self] in
            var delay: UInt64 = 2
            while !Task.isCancelled {
                guard self?.generation == token, self?.running == true else { return }
                do {
                    try await LiveRelay.stream(contacts: people, ready: { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self, self.generation == token, self.running else { return }
                            self.viewer.ready(people)
                            self.status = "На связи. Ждём обновлений от выбранных контактов"
                        }
                    }, receive: { [weak self] peer,event in
                        Task { @MainActor [weak self] in
                            guard let self, self.generation == token, self.active,
                                  self.listening.contains(peer), self.exists(peer),
                                  let match = people.first(where: { $0.peer == peer }),
                                  self.read(peer)?.secret == match.secret else { return }
                            self.viewer.incoming(peer,event)
                            let t = self.milliseconds, up = self.uptime
                            if self.tracks[peer]?.accept(event,t,up) == true {
                                let point = self.tracks[peer]?.spot(t,up)
                                self.spots[peer] = point
                            }
                        }
                    })
                } catch { if Task.isCancelled { return } }
                guard !Task.isCancelled, self?.generation == token else { return }
                self?.viewer.reset()
                self?.status = "Связь прервалась. Повторяем подключение…"
                do { try await Task.sleep(nanoseconds:delay*1_000_000_000) } catch { return }
                delay = min(30,delay*2)
            }
        }
    }

    func share(_ peer: String) {
        guard active else { return }
        BackgroundSharing.shared.share(peer,storage:storage)
    }
    func stopSharing(_ peer: String) { BackgroundSharing.shared.stopSharing(peer) }
    func stopAllSharing() { BackgroundSharing.shared.stopAllSharing() }
    private func tick() {
        guard running else { return }
        let ms = milliseconds, up = uptime
        if now != ms/1000 { now = ms/1000 }
        for peer in Array(listening) {
            if !exists(peer) { listen(peer,enabled:false); continue }
            let point = tracks[peer]?.spot(ms,up)
            if point != spots[peer] { spots[peer] = point }
        }
    }
    func close() {
        guard running else { return }
        running = false
        timer?.cancel()
        generation = UUID()
        viewer.reset()
        subscription?.cancel()
        subscription = nil
        liveState.removeAll()
        listening.removeAll()
        tracks.removeAll()
        spots.removeAll()
    }
}
