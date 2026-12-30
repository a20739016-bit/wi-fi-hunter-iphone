import Foundation
import CryptoKit

/// Runs against a shared, independent wire transcript before the iPhone build.
@main
enum StreetCheck {
    static func main() throws {
        // Check the production startup deadlines before running the native
        // link transcript. Timings are synthetic and do not require a radio.
        for stagger in [0.0, 1.5, 3.0] {
            for otherStart in [-60.0, 0, 2.5, 5, 60] {
                var plan = StreetAutomaticDiscovery(start: 0, stagger: stagger)
                let first = max(0, otherStart) + 0.5
                let fallback = plan.deadline
                plan.connecting(at: first)
                plan.connecting(at: first + 1)
                precondition(plan.deadline == (first < fallback ? 9 : fallback))
                precondition(plan.remaining(at: 0, background: true, scannerUnavailable: false) == 0)
                precondition(plan.remaining(at: 0, background: false, scannerUnavailable: true) == 0)
                precondition(plan.remaining(at: 9, background: false, scannerUnavailable: false) == 0)
                plan.openingFailed(at: first + 0.5)
                plan.connecting(at: first + 0.75)
                precondition(plan.deadline == fallback)
            }
        }
        print("PASS automatic BLE startup - 15 simulated schedules, bounded fallback, background and scanner failure")
        for l in [0.0, 1.5, 3.0] {
            for r in [0.0, 1.5, 3.0] {
                var left = StreetAutomaticDiscovery(start: 0, stagger: l)
                var right = StreetAutomaticDiscovery(start: 0, stagger: r)
                let first = min(left.deadline, right.deadline)
                left.connecting(at: first + 0.25)
                right.connecting(at: first + 0.25)
                precondition(min(left.deadline, right.deadline) == first)
                left.openingFailed(at: 5)
                right.openingFailed(at: 5)
                precondition(max(left.deadline, right.deadline) <= 4.5)
            }
        }
        print("PASS iPhone pair - 9 simultaneous schedules, advertising recovered after a failed opening")
        let lines = try String(contentsOfFile: "StreetFixture.txt", encoding: .utf8).split(separator: "\n")
        var fields: [String: String] = [:]
        for line in lines where line.first != "#" {
            let pair = line.split(separator: " ")
            fields[String(pair[0])] = String(pair[1])
        }
        func value(_ key: String) -> Data { Data(base64Encoded: fields[key]!)! }
        let receiver = StreetFrames()
        var sent: [Data] = []
        let link = StreetLink(publicData: value("iCard")) { frame in
            do {
                if let packet = try receiver.accept(frame) { sent.append(packet) }
                return true
            } catch { return false }
        }
        try link.setTestKey(value("fixtureI"))
        var seen = Data()
        var received = Data()
        var connected = 0
        var proposals = 0
        var closed = 0
        link.onPreview = { seen = $0 }
        link.onEstablished = { connected += 1 }
        link.onProposal = { proposals += 1 }
        link.onData = { received = $0 }
        link.onClosed = { _ in closed += 1 }
        func feed(_ name: String) { StreetFrames.split(value(name)).forEach { link.receive($0) } }
        func expect(_ name: String) {
            precondition(!sent.isEmpty && sent.removeFirst() == value(name), "Mismatch in \(name)")
        }

        link.start()
        precondition(!link.supportsSelection && !link.choose())
        feed("aCommit")
        precondition(!link.supportsSelection)
        expect("iHello")
        feed("aHello")
        expect("iReady")
        precondition(seen.isEmpty && !link.sendData(value("iText")))
        feed("aReady")
        precondition(seen == value("aCard") && link.code == fields["code"])
        link.propose()
        expect("iPropose")
        feed("aPropose")
        precondition(proposals == 0)
        feed("aApprove")
        precondition(connected == 0 && !link.sendData(value("iText")))
        link.approve()
        expect("iApprove")
        precondition(connected == 1 && link.sendData(value("iText")))
        expect("iData")
        feed("aData")
        precondition(received == value("aText") && closed == 0 && sent.isEmpty)
        guard let peripheralTicket = link.takeResume() else { preconditionFailure("Missing peripheral ticket") }
        link.decline()
        precondition(closed == 1 && !link.sendData(value("iText")))
        print("PASS StreetLink Swift CryptoKit - shared BLE transcript, code, double consent, bidirectional UTF-8, close")
        let centralTicket = try checkCentral(fields)
        print("PASS StreetLink Swift central - shared Android fixture, commitment, transcript and six-digit code")
        try checkResume(centralTicket, peripheralTicket)
        print("PASS BLE resume - shared fixture UUID, fresh keys, both proof packets, chat and stop")
        queued(centralFirst: true, selection: true, decline: false)
        queued(centralFirst: false, selection: true, decline: false)
        queued(centralFirst: true, selection: false, decline: true)
        queued(centralFirst: false, selection: false, decline: false)
        print("PASS Swift to Swift queued - warm start, both consent orders, route selection, decline, RSSI and 16 KiB")
        synchronous()
        print("PASS Swift to Swift synchronous - reentrant READY and first payload")
        for side in [true, false] { reverseAfterLoss(firstPeripheral: side) }
        print("PASS Swift to Swift alternate stream - two simultaneous routes, lost first selection, consent and bidirectional payloads")
        backgroundPreview(deferred: false)
        backgroundPreview(deferred: true)
        backgroundPreview(deferred: true, acceptAfterUnlock: true)
        print("PASS Swift background preview - coalesced wake after 100 s, bounded reply, no implicit consent, foreground expiry")
        for side in [true, false] { coldLockedEncounter(firstPeripheral: side) }
        print("PASS Swift both locked - one observation, delayed first exchange, route selection and bounded startup")
    }

    private static func coldLockedEncounter(firstPeripheral: Bool) {
        // No devices for five minutes. A single filtered observation on
        // either side is all the background connection policy may receive.
        var window = StreetAttemptWindow(first: 300, jitter: 1.5)
        precondition(window.connectionDelay(300, background: true) == nil)
        window.observe(300)
        precondition(window.connectionDelay(300, background: true) == 0)
        window.attempted(300)
        window.deferUntil(301, delay: 2, earlyBackgroundFailure: true)
        precondition(window.connectionDelay(301, background: true) == 2)
        var ab: [Data] = [], ba: [Data] = []
        let a = StreetLink(publicData: Data([1]), isPeripheral: firstPeripheral, supportsSelection: true) {
            ab.append($0); return true
        }
        let b = StreetLink(publicData: Data([2]), isPeripheral: !firstPeripheral, supportsSelection: true) {
            ba.append($0); return true
        }
        let left = StreetRoutes(-1), right = StreetRoutes(1)
        a.onPreview = { [weak a] card in
            precondition(left.preview("p", 1, card, true, 335) == .choose)
            precondition(a?.choose() == true)
        }
        b.onPreview = { card in precondition(right.preview("p", -1, card, true, 335) == .wait) }
        b.onChoice = { [weak b] in
            precondition(right.choice("p") == .confirm)
            precondition(b?.choose() == true)
        }
        a.onChoice = { precondition(left.choice("p") == .show) }
        for endpoint in [a, b] {
            endpoint.testTime = 303
            endpoint.setDiscoveryBackground(true)
            endpoint.onClosed = { preconditionFailure($0) }
            endpoint.onEstablished = { preconditionFailure("Unexpected consent") }
            endpoint.start()
            endpoint.testTime = 335
        }
        // No timers, no additional advertisements. Process only BLE frames.
        var rounds = 0
        while !ab.isEmpty || !ba.isEmpty {
            rounds += 1
            precondition(rounds < 16)
            let sent = ab
            ab.removeAll()
            sent.forEach { b.receive($0) }
            let received = ba
            ba.removeAll()
            received.forEach { a.receive($0) }
        }
        precondition(left.card("p") == Data([2]) && right.card("p") == Data([1]))
        precondition(!a.sendData(Data([42])) && !b.sendData(Data([42])))
        // Neither the foreground limit nor the bounded lock grace is a
        // sliding timeout. A repeatedly locked, silent peer still expires.
        let silent = StreetLink(publicData: Data([1])) { _ in true }
        silent.testTime = 0
        silent.setDiscoveryBackground(firstPeripheral)
        silent.start()
        if firstPeripheral {
            silent.testTime = 59
            silent.setDiscoveryBackground(false)
            silent.setDiscoveryBackground(true)
        }
        silent.testTime = firstPeripheral ? 60 : 25
        silent.tick()
        precondition(silent.canRetry)
    }

    private static func backgroundPreview(deferred: Bool, acceptAfterUnlock: Bool = false) {
        var down: [Data] = [], up: [Data] = []
        let a = StreetLink(publicData: Data([1]), isPeripheral: false) { down.append($0); return true }
        let b = StreetLink(publicData: Data([2])) { up.append($0); return true }
        var closed = 0, previews = 0
        for endpoint in [a, b] {
            endpoint.testTime = 0
            endpoint.onClosed = { _ in closed += 1 }
            endpoint.onEstablished = { preconditionFailure("Unapproved session") }
            endpoint.onPreview = { _ in previews += 1 }
        }
        func drain() {
            var rounds = 0
            while !down.isEmpty || !up.isEmpty {
                rounds += 1
                precondition(rounds < 16)
                let sent = down
                down.removeAll()
                sent.forEach { b.receive($0) }
                let received = up
                up.removeAll()
                received.forEach { a.receive($0) }
            }
        }
        b.setDiscoveryBackground(true)
        b.start()
        a.start()
        drain()
        precondition(closed == 0 && previews == 2 && a.code == b.code)
        // The sender clock only moves 11 seconds. The receiver has had no
        // execution time for 100 seconds and wakes on this callback alone.
        b.testTime = 100
        a.testTime = 11
        a.tick()
        precondition(down.count == 2)
        down.forEach { b.receive($0) }
        down.removeAll()
        precondition(up.count == 2 && closed == 0)
        drain()
        a.testTime = 22
        b.testTime = 101
        a.tick()
        down.forEach { b.receive($0) }
        down.removeAll()
        precondition(up.isEmpty && !b.sendData(Data([42])))
        if deferred {
            var requests = 0
            b.onProposal = { requests += 1 }
            // A stale UI callback after locking must not start a negotiation
            // or approve one, even if the foreground sender already approved.
            b.propose()
            precondition(up.isEmpty)
            a.propose()
            a.approve()
            drain()
            precondition(requests == 1 && b.pendingProposalIsLive)
            b.approve()
            precondition(up.isEmpty && b.pendingProposalIsLive)
            // Only the foreground sender gets timer ticks. The receiver
            // replies to authenticated callbacks while waiting for unlock.
            for i in 1...8 {
                a.testTime = 22 + Double(i * 11)
                b.testTime = 101 + Double(i * 11)
                a.tick()
                drain()
                precondition(closed == 0 && b.pendingProposalIsLive && !b.sendData(Data([42])))
            }
            b.setDiscoveryBackground(false)
            precondition(requests == 1 && b.pendingProposalIsLive)
            if acceptAfterUnlock {
                var opened = 0, delivered = 0
                a.onEstablished = { opened += 1 }
                b.onEstablished = { opened += 1 }
                a.onData = { precondition($0 == Data([41])); delivered += 1 }
                b.onData = { precondition($0 == Data([42])); delivered += 1 }
                precondition(!a.sendData(Data([42])) && !b.sendData(Data([41])))
                b.approve()
                drain()
                precondition(opened == 2 && closed == 0)
                precondition(a.sendData(Data([42])) && b.sendData(Data([41])))
                drain()
                precondition(delivered == 2 && closed == 0)
                return
            }
            b.testTime = 249
            precondition(!b.pendingProposalIsLive)
            b.tick()
            precondition(closed == 1)
            return
        }
        // A sleep without any callback must neither transmit while the app
        // sleeps nor keep a stale channel alive forever after unlock.
        b.testTime = 201
        b.tick()
        precondition(up.isEmpty && closed == 0)
        b.setDiscoveryBackground(false)
        b.tick()
        precondition(up.count == 2 && closed == 0)
        b.testTime = 216
        b.tick()
        precondition(closed == 1 && b.canRetry)
    }

    // Both subscriptions exchange cards before the first selection is lost.
    // Exercise the real transport in both role assignments without Core Bluetooth.
    private static func reverseAfterLoss(firstPeripheral: Bool) {
        let left = StreetRoutes(-5), right = StreetRoutes(5)
        var established = 0
        func pair(_ id: String, _ peripheral: Bool) -> (StreetLink, StreetLink, () -> Void) {
            var down: [Data] = [], up: [Data] = []
            let a = StreetLink(publicData: Data([1]), isPeripheral: peripheral, supportsSelection: true) {
                down.append($0)
                return true
            }
            let b = StreetLink(publicData: Data([2]), isPeripheral: !peripheral, supportsSelection: true) {
                up.append($0)
                return true
            }
            func drain() {
                var rounds = 0
                while !down.isEmpty || !up.isEmpty {
                    rounds += 1
                    precondition(rounds < 16)
                    let sent = down
                    down.removeAll()
                    sent.forEach { b.receive($0) }
                    let received = up
                    up.removeAll()
                    received.forEach { a.receive($0) }
                }
            }
            a.onPreview = { data in
                let expected: StreetRoutes.Step = id == "first" ? .choose : .wait
                precondition(left.preview(id, 5, data, true, 0) == expected)
            }
            b.onPreview = { data in precondition(right.preview(id, -5, data, true, 0) == .wait) }
            for link in [a, b] {
                link.onEstablished = { established += 1 }
                link.onClosed = { preconditionFailure($0) }
                link.start()
            }
            drain()
            precondition(a.supportsSelection && b.supportsSelection && a.code == b.code && a.code.count == 6)
            return (a, b, drain)
        }
        let first = pair("first", firstPeripheral)
        let (a, b, drain) = pair("second", !firstPeripheral)
        precondition(first.0.choose()) // lose this stream without delivering the choice
        precondition(left.expired(15) == ["first"])
        precondition(left.remove("first", now: 15) == "second")
        precondition(right.remove("first", now: 15) == nil)
        precondition(left.card("second") == nil && right.card("second") == nil)
        b.onChoice = { [weak b] in
            precondition(right.choice("second") == .confirm)
            precondition(b?.choose() == true)
        }
        a.onChoice = { precondition(left.choice("second") == .show) }
        precondition(a.choose())
        drain()
        precondition(left.card("second") == Data([2]) && right.card("second") == Data([1]))
        a.propose()
        a.approve()
        drain()
        precondition(established == 0 && !a.sendData(Data([1])))
        b.approve()
        drain()
        precondition(established == 2)
        let coffee = Data("кофе".utf8), reply = Data("☕".utf8)
        var incomingA: [Data] = [], incomingB: [Data] = []
        a.onData = { incomingA.append($0) }
        b.onData = { incomingB.append($0) }
        precondition(a.sendData(coffee) && b.sendData(reply))
        drain()
        precondition(incomingA == [reply] && incomingB == [coffee])
    }

    // The central must reproduce Android's PKCS#8 test key and packet order.
    // This exercises CryptoKit directly, without linking the test keys into iOS.
    private static func checkCentral(_ fields: [String: String]) throws -> StreetLink.Resume {
        func value(_ key: String) -> Data { Data(base64Encoded: fields[key]!)! }
        let decoder = StreetFrames()
        var sent: [Data] = []
        let central = StreetLink(publicData: value("aCard"), isPeripheral: false) { frame in
            do {
                if let packet = try decoder.accept(frame) { sent.append(packet) }
                return true
            } catch { return false }
        }
        let key = try P256.KeyAgreement.PrivateKey(derRepresentation: value("fixtureAPK"))
        precondition(key.publicKey.derRepresentation == value("fixtureAPub"))
        try central.setTestKey(key.rawRepresentation)
        var seen = Data()
        var connected = 0
        var data = Data()
        central.onPreview = { seen = $0 }
        central.onEstablished = { connected += 1 }
        central.onData = { data = $0 }
        central.onProposal = { preconditionFailure("Crossed proposals are not new invitations") }
        central.onClosed = { reason in preconditionFailure(reason) }
        func feed(_ name: String) { StreetFrames.split(value(name)).forEach { central.receive($0) } }
        func expect(_ name: String) {
            precondition(!sent.isEmpty && sent.removeFirst() == value(name), "Mismatch in \(name)")
        }
        central.start()
        expect("aCommit")
        feed("iHello")
        expect("aHello")
        expect("aReady")
        precondition(seen.isEmpty && !central.sendData(value("aText")))
        feed("iReady")
        precondition(seen == value("iCard") && central.code == fields["code"])
        precondition(!central.choose())
        central.propose()
        expect("aPropose")
        feed("iPropose")
        central.approve()
        expect("aApprove")
        precondition(connected == 0 && !central.sendData(value("aText")))
        feed("iApprove")
        precondition(connected == 1 && central.sendData(value("aText")))
        expect("aData")
        feed("iData")
        precondition(data == value("iText") && sent.isEmpty)
        guard let ticket = central.takeResume() else { preconditionFailure("Missing central ticket") }
        return ticket
    }

    // Independent wire vectors computed with Python cryptography from StreetFixture.txt,
    // then a fresh test-only P256 pair (32 bytes of 03 and 05) and marker 00.
    private static func checkResume(_ left: StreetLink.Resume, _ right: StreetLink.Resume) throws {
        precondition(left.service == right.service)
        precondition(left.service.uuidString == "1C4D335C-2F36-EB07-639A-CBBB17D6E919")
        var down: [Data] = [], up: [Data] = []
        let a = StreetLink(publicData: Data([0]), isPeripheral: false, resume: left) {
            down.append($0)
            return true
        }
        let b = StreetLink(publicData: Data([0]), isPeripheral: true, resume: right) {
            up.append($0)
            return true
        }
        try a.setTestKey(Data(repeating: 3, count: 32))
        try b.setTestKey(Data(repeating: 5, count: 32))
        var opened = 0, closed = 0
        var messages: [Data] = []
        for endpoint in [a, b] {
            endpoint.onPreview = { _ in preconditionFailure("Recovery must not publish cards") }
            endpoint.onEstablished = { opened += 1 }
            endpoint.onClosed = { _ in closed += 1 }
            endpoint.onData = { messages.append($0) }
        }
        var i = 0, j = 0
        func drain() {
            while i < down.count || j < up.count {
                while i < down.count { b.receive(down[i]); i += 1 }
                while j < up.count { a.receive(up[j]); j += 1 }
            }
        }
        b.start()
        a.start()
        drain()
        precondition(opened == 2 && closed == 0)
        let aProof = StreetFrames.split(Data(base64Encoded: "A2eVmb5tS3PIMZ/lDLGGaHqrMPtbZ7WiAc3inrk4HWjNnEeRrxh5571ja93bUh7l6Hg=")!)
        let bProof = StreetFrames.split(Data(base64Encoded: "A7p2JwiYyuRhhaq+WPFxka3SOAIRSzdgZV8Uo34s3OZJjrhMHzcrL1EkqJ2P7VrQk8M=")!)
        precondition(Array(down.suffix(aProof.count)) == aProof && Array(up.suffix(bProof.count)) == bProof)
        precondition(a.sendData(Data([42])) && b.sendData(Data([43])))
        drain()
        precondition(messages == [Data([42]), Data([43])])
        a.decline()
        drain()
        precondition(closed == 2 && !b.canRetry && !b.sendData(Data([0])))
        left.clear()
        right.clear()
    }

    private static func queued(centralFirst: Bool, selection: Bool, decline: Bool) {
        let aCard = Data([0x41])
        let bCard = Data(repeating: 0xbb, count: 131)
        var toPeripheral: [Data] = []
        var toCentral: [Data] = []
        let a = StreetLink(publicData: aCard, isPeripheral: false, supportsSelection: selection) {
            precondition((5...20).contains($0.count))
            toPeripheral.append($0)
            return true
        }
        let b = StreetLink(publicData: bCard, supportsSelection: true) {
            precondition((5...20).contains($0.count))
            toCentral.append($0)
            return true
        }
        func drain() {
            var rounds = 0
            while !toPeripheral.isEmpty || !toCentral.isEmpty {
                rounds += 1
                precondition(rounds < 16)
                let down = toPeripheral
                toPeripheral.removeAll()
                down.forEach { b.receive($0) }
                let up = toCentral
                toCentral.removeAll()
                up.forEach { a.receive($0) }
            }
        }
        func setTime(_ t: TimeInterval) { a.testTime = t; b.testTime = t }
        var previews = 0, opened = 0, closed = 0
        var aInvited = 0, bInvited = 0, aChosen = 0, bChosen = 0
        var signals: [Int] = []
        var inboxA: [Data] = [], inboxB: [Data] = []
        a.onPreview = { precondition($0 == bCard); previews += 1 }
        b.onPreview = { precondition($0 == aCard); previews += 1 }
        a.onChoice = { aChosen += 1 }
        b.onChoice = { bChosen += 1 }
        a.onProposal = { aInvited += 1 }
        b.onProposal = { bInvited += 1 }
        a.onSignal = { _ in preconditionFailure("Unexpected RSSI for central") }
        b.onSignal = { signals.append($0) }
        a.onData = { inboxA.append($0) }
        b.onData = { inboxB.append($0) }
        for endpoint in [a, b] {
            endpoint.onEstablished = { opened += 1 }
            endpoint.onClosed = { _ in closed += 1 }
        }
        setTime(0)
        precondition(a.supportsSelection == selection && !b.supportsSelection)
        a.start()
        precondition(!a.choose() && !b.choose())
        precondition(toPeripheral.count == 3 && toPeripheral[0][4] == (selection ? 9 : 1))
        if centralFirst {
            // A warm connection can deliver all three commit frames before start.
            drain()
            precondition(previews == 0 && closed == 0 && !b.supportsSelection)
        }
        b.start()
        drain()
        precondition(previews == 2 && closed == 0 && a.code.count == 6 && a.code == b.code)
        precondition(b.supportsSelection == selection)
        let first = centralFirst ? a : b
        let second = centralFirst ? b : a
        if selection {
            precondition(first.choose() && !first.choose())
            drain()
            precondition(aChosen + bChosen == 1 && opened == 0)
            precondition(second.choose() && !second.choose())
            drain()
            precondition(aChosen == 1 && bChosen == 1 && aInvited + bInvited == 0)
        } else {
            precondition(!a.choose() && !b.choose())
        }
        a.signal(-128)
        a.signal(0)
        b.signal(-44)
        a.signal(-67)
        setTime(0.449)
        a.signal(-12)
        setTime(0.450)
        a.signal(-127)
        drain()
        precondition(signals == [-67, -127])
        a.approve()
        b.approve()
        drain()
        precondition(opened == 0 && !a.sendData(aCard) && !b.sendData(bCard))
        first.propose()
        drain()
        precondition(aInvited == (centralFirst ? 0 : 1) && bInvited == (centralFirst ? 1 : 0))
        precondition(!first.choose() && !second.choose())
        first.approve()
        drain()
        precondition(opened == 0 && !a.sendData(aCard) && !b.sendData(bCard))
        if decline {
            second.decline()
            drain()
            precondition(closed == 2 && opened == 0 && a.code.isEmpty && b.code.isEmpty)
            precondition(!a.canRetry && !b.canRetry)
            return
        }
        second.approve()
        drain()
        first.approve()
        second.approve()
        precondition(opened == 2 && closed == 0)
        let hello = Data("Привет с iPhone!".utf8)
        let reply = Data("Увидимся в кафе ☕".utf8)
        let largest = Data(repeating: 0xc3, count: 16_384)
        precondition(!a.sendData(Data()) && !b.sendData(largest + Data([1])))
        precondition(a.sendData(hello) && b.sendData(reply) && a.sendData(largest))
        drain()
        precondition(inboxA == [reply] && inboxB == [hello, largest])
        setTime(11)
        a.tick()
        b.tick()
        precondition(toPeripheral.count == 2 && toCentral.count == 2)
        drain()
        a.signal(-1)
        drain()
        precondition(signals == [-67, -127, -1] && closed == 0)
        setTime(71)
        a.tick()
        b.tick()
        precondition(closed == 2 && a.canRetry && b.canRetry && !a.sendData(hello))
    }

    // Immediate response delivery can occur during a write. Neither peer may
    // observe the first data message before it has completed both approvals.
    private static func synchronous() {
        weak var responder: StreetLink?
        let a = StreetLink(publicData: Data([1]), isPeripheral: false) { frame in
            guard let responder else { return false }
            responder.receive(frame)
            return true
        }
        let b = StreetLink(publicData: Data([2])) { [weak a] frame in
            guard let a else { return false }
            a.receive(frame)
            return true
        }
        responder = b
        var events: [String] = []
        a.onClosed = { reason in preconditionFailure(reason) }
        b.onClosed = { reason in preconditionFailure(reason) }
        a.onEstablished = { [weak a] in
            events.append("ready")
            precondition(a?.sendData(Data([4])) == true)
        }
        b.onEstablished = { [weak b] in precondition(b?.sendData(Data([5])) == true) }
        a.onData = { precondition($0 == Data([5])); events.append("received") }
        b.onData = { precondition($0 == Data([4])) }
        b.start()
        a.start()
        precondition(!a.code.isEmpty && a.code == b.code)
        a.propose()
        b.approve()
        a.approve()
        precondition(events == ["ready", "received"])
    }
}
