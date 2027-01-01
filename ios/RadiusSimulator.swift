#if targetEnvironment(simulator)
import UIKit
import CoreLocation

// Copied into a temporary simulator project only. Never compiled into the IPA.
// The launcher provides a random private-to-this-test topic, not a user account.
@MainActor
final class RadiusSimulator {
    private static var started = false
    private enum Problem: Error { case invalid }
    private let model: NearbyModel
    private let marker: String
    private let stage: String
    private let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private var partner: RadiusExchange?
    private var session: Session?
    private var approved = false
    private var invited = false
    private var failed = false
    private var step = "startup"

    private init(_ model: NearbyModel, _ marker: String, _ stage: String) {
        self.model = model; self.marker = marker; self.stage = stage
    }

    static func begin(_ model: NearbyModel) {
        let env = ProcessInfo.processInfo.environment
        guard !started, let label = env["HUNTER_QA_LABEL"],
              label.range(of:"^qa[0-9a-f]{16}$",options:.regularExpression) != nil,
              let phase = env["HUNTER_QA_STAGE"], ["publish","resume","cancel"].contains(phase) else { return }
        started = true
        let test = RadiusSimulator(model, label, phase)
        Task { await test.run() }
    }

    private func signal(_ value: String) {
        // Signals are fixed QA strings. No logging of coordinates, credentials or message contents.
        try? Data(value.utf8).write(to: folder.appendingPathComponent("qa-" + stage), options:.atomic)
    }

    private func require(_ value: Bool) throws {
        if !value { throw Problem.invalid }
    }
    private func awaitStep(_ name: String, _ seconds: Double = 60, until done: () -> Bool) async throws {
        step = name
        signal("WAIT " + name)
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !done() {
            if failed || ProcessInfo.processInfo.systemUptime >= deadline { throw Problem.invalid }
            partner?.channel?.tick()
            session?.tick()
            if let other = partner, let chat = session, !invited {
                if other.initiator && chat.canInvite {
                    invited = true; chat.invite()
                } else if !other.initiator && chat.incoming != nil {
                    invited = true; chat.respond(true)
                }
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    private func run() async {
        do {
            try await awaitStep("foreground", 35) { self.model.running || UIApplication.shared.applicationState == .active }
            switch stage {
            case "publish": try await publish()
            case "resume": try await resume()
            default:
                if model.running { model.stop() }
                try await awaitStep("remove", 35) { RadiusTicket.read() == nil && !self.model.leavingWatch }
            }
            signal("PASS")
        } catch {
            partner?.stop()
            if model.running { model.stop() }
            signal("FAIL " + step)
        }
    }

    private func publish() async throws {
        step = "permissions"
        let access = CLLocationManager().authorizationStatus
        try require(access == .authorizedAlways || access == .authorizedWhenInUse)
        try require(!model.running && RadiusTicket.read() == nil)
        let now = Int64(Date().timeIntervalSince1970 / 60)
        // Bounded synthetic publication even if the CI worker is interrupted.
        let request = ConfirmedRequest(topicId:"custom", customTopic:marker, timeMode:"window",
                                       timeStart:now - 1, timeEnd:now + 45, budgetMode:"unspecified")
        let card = Card(category:"social", action:"together", topic:request.summary("social",offset:0),
                        createdAtMinutes:now, utcOffsetMinutes:0, confirmed:request)
        try require(card.valid && request.issues("social",now:now).isEmpty)
        model.internet = true
        model.radius = 10000
        model.radiusBackground = true
        model.topic = marker
        model.confirmedCard = card
        model.publicDisclosure = true
        model.start()
        try await awaitStep("publication") { !self.model.running || (self.model.watchReady && self.model.ready) }
        guard model.running, let saved = RadiusTicket.read() else { throw Problem.invalid }
        try require(model.searchCountdown == nil && !model.connected && model.session == nil &&
                    !model.bellReady && !model.watchAlerts && saved.radius == 10000 && !saved.ending)
        let nowLive = Int64(Date().timeIntervalSince1970 / 60)
        guard let item = PublicPreview.decode(saved.card,now:nowLive) else { throw Problem.invalid }
        // A synthetic obsolete registration tests recovery on restart. It has no push endpoint.
        try RadiusStorage.put(Data(RadiusTicket.random().utf8), name:"bell")
        // Keep only the public nonce in the simulator for comparison on the next launch.
        try Data(String(item.nonce).utf8).write(to:folder.appendingPathComponent("qa-card"),options:.atomic)
    }

    private func resume() async throws {
        try await awaitStep("cold-resume") { self.model.running && self.model.watchReady && self.model.ready }
        try await awaitStep("revoked-alert") { !self.model.bellReady && RadiusStorage.bell == nil }
        try require(!model.watchAlerts && model.watchReady)
        let access = CLLocationManager().authorizationStatus
        try require(access != .authorizedAlways && access != .authorizedWhenInUse)
        guard let saved = RadiusTicket.read(), let card = model.confirmedCard else { throw Problem.invalid }
        let now = Int64(Date().timeIntervalSince1970 / 60)
        guard let first = PublicPreview.decode(RadiusTicket.display(saved.card,now),now:now) else { throw Problem.invalid }
        let nonce = try String(contentsOf:folder.appendingPathComponent("qa-card"),encoding:.utf8)
        try require(nonce == String(first.nonce) && card.confirmed?.customTopic == marker &&
                    model.radius == 10000 && model.watching && model.searchCountdown == nil &&
                    !model.connected && model.session == nil && !saved.ending)
        let label = PublicPreview.create(card, now:now)
        let wire = try label.encode(now:now)
        let other = RadiusExchange(publication:wire, latE4:0, lonE4:10880, radius:10000)
        partner = other
        other.onFailure = { [weak self] _ in self?.failed = true }
        other.onPair = { [weak self] row in
            let minute = Int64(Date().timeIntervalSince1970 / 60)
            guard let self, self.approved, let preview = PublicPreview.decode(row.display(minute),now:minute),
                  preview.nonce == first.nonce, PublicPreview.sameCard(card,preview.card) else { return false }
            let consent = ConnectionConsent(local:card, preview:preview)
            return consent.approve() && consent.canEstablish()
        }
        other.onConnected = { [weak self] _, link in
            guard let self else { return }
            let chat = Session(local:card, expectedRemote:card) { [weak self] bytes in
                if !link.sendData(bytes) { self?.failed = true }
            }
            self.session = chat
            chat.start()
        }
        other.onData = { [weak self] bytes in self?.session?.receive(bytes) }
        other.start()
        try await awaitStep("match") {
            self.model.results.people.contains { $0.preview?.nonce == label.nonce && self.model.canCompare($0.id) }
        }
        guard let found = model.results.people.first(where: { $0.preview?.nonce == label.nonce }) else { throw Problem.invalid }
        try require(!found.selectedOnline && !found.wantsChat && !model.connected && found.radiusMeters == 10000)
        signal("MATCH")
        try await Task.sleep(nanoseconds: 3_000_000_000)
        model.connectResult(found.id)
        try await awaitStep("one-consent") {
            other.cards.contains { $0.data == saved.card && $0.wants }
        }
        guard let invite = other.cards.first(where: { $0.data == saved.card && $0.wants }) else { throw Problem.invalid }
        try require(model.session == nil && !model.connected && !other.paired && session == nil)
        approved = true
        other.choose(invite.id)
        try await awaitStep("two-consents", 90) {
            self.model.session?.chatId != nil && self.model.session?.chatId == self.session?.chatId
        }
        try require(model.connected && !model.watchReady && RadiusTicket.read() == nil)
        model.send("Привет с iPhone")
        try await awaitStep("delivery-a") {
            self.session?.lines.first?.text == "Собеседник: Привет с iPhone" &&
                self.session?.lines.first?.status == "Получено" &&
                self.model.session?.lines.first?.status == "Доставлено"
        }
        try require(session?.send("Получено") == true)
        try await awaitStep("delivery-b") {
            self.model.session?.lines.last?.text == "Собеседник: Получено" &&
                self.model.session?.lines.last?.status == "Получено" &&
                self.session?.lines.last?.status == "Доставлено"
        }
        try require(session?.lines.count == 2 && model.session?.lines.count == 2)
        signal("CHAT")
        try await Task.sleep(nanoseconds: 3_000_000_000)
        other.stop()
        model.stop()
        try await Task.sleep(nanoseconds: 2_000_000_000)
        try require(!model.running && !model.leavingWatch && RadiusTicket.read() == nil)
    }
}
#endif
