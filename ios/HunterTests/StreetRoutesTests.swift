import XCTest
@testable import Hunter
import Foundation

final class StreetRoutesTests: XCTestCase {
    func testAndroidAlreadyAdvertisingGetsOneBoundedOutgoingWindow() {
        var plan = StreetAutomaticDiscovery(start: 100, stagger: 0)
        XCTAssertEqual(plan.deadline, 101.5)
        plan.connecting(at: 100.5)
        XCTAssertEqual(plan.remaining(at: 103, background: false, scannerUnavailable: false), 6)
        for t in 104...120 { plan.connecting(at: Double(t)) }
        XCTAssertEqual(plan.deadline, 109)
        XCTAssertEqual(plan.remaining(at: 109, background: false, scannerUnavailable: false), 0)
    }

    func testLaterPeerCannotReopenTheStartupWindow() {
        var plan = StreetAutomaticDiscovery(start: 10, stagger: 3)
        XCTAssertEqual(plan.deadline, 14.5)
        plan.connecting(at: 14.5)
        plan.connecting(at: 45)
        XCTAssertEqual(plan.deadline, 14.5)
        XCTAssertEqual(plan.remaining(at: 45, background: false, scannerUnavailable: false), 0)
    }

    func testTwoScanningPhonesCannotWaitForeverForAnAdvertiser() {
        let earlier = StreetAutomaticDiscovery(start: 1, stagger: 0)
        var other = StreetAutomaticDiscovery(start: 1, stagger: 3)
        XCTAssertEqual(earlier.remaining(at: 4, background: false, scannerUnavailable: false), 0)
        other.connecting(at: 4.5)
        XCTAssertEqual(other.remaining(at: 10, background: false, scannerUnavailable: false), 0)
    }

    func testFailedFirstAttemptReturnsToOriginalPublicationTimeOnlyOnce() {
        var plan = StreetAutomaticDiscovery(start: 40, stagger: 0)
        plan.connecting(at: 40.1)
        XCTAssertEqual(plan.deadline, 49)
        plan.openingFailed(at: 40.5)
        plan.connecting(at: 41)
        XCTAssertEqual(plan.remaining(at: 41, background: false, scannerUnavailable: false), 0.5)
        XCTAssertEqual(plan.remaining(at: 41.5, background: false, scannerUnavailable: false), 0)
    }

    func testFailedAttemptPublishesImmediatelyIfFirstDeadlinePassed() {
        var plan = StreetAutomaticDiscovery(start: 10, stagger: 3)
        plan.connecting(at: 11)
        plan.openingFailed(at: 15)
        XCTAssertEqual(plan.remaining(at: 15, background: false, scannerUnavailable: false), 0)
        plan.connecting(at: 16)
        XCTAssertEqual(plan.remaining(at: 16, background: false, scannerUnavailable: false), 0)
    }

    func testTwoPhonesWithIdenticalPublicationTimesChooseOnePath() {
        let left = StreetRoutes(-4), right = StreetRoutes(7)
        let simultaneous = StreetAutomaticDiscovery(start: 0, stagger: 0.5)
        XCTAssertEqual(simultaneous.deadline, 2)
        XCTAssertEqual(left.preview("c1", 7, b, true, 2), .choose)
        XCTAssertEqual(right.preview("c2", -4, a, true, 2), .wait)
        XCTAssertEqual(left.preview("p2", 7, b, true, 2), .wait)
        XCTAssertEqual(right.preview("p1", -4, a, true, 2), .wait)
        XCTAssertNil(left.card("c1"))
        XCTAssertNil(right.card("p1"))
        XCTAssertEqual(right.choice("p1"), .confirm)
        XCTAssertEqual(left.choice("c1"), .show)
        XCTAssertEqual(left.card("c1"), b)
        XCTAssertEqual(right.card("p1"), a)
        XCTAssertNil(left.card("p2"))
        XCTAssertNil(right.card("c2"))
    }

    func testBackgroundOrScannerFailureAlwaysPublishesImmediately() {
        var plan = StreetAutomaticDiscovery(start: 0)
        for time in [0.0, 1.0, 3.0] {
            XCTAssertEqual(plan.remaining(at: time, background: true, scannerUnavailable: false), 0)
            XCTAssertEqual(plan.remaining(at: time, background: false, scannerUnavailable: true), 0)
            plan.connecting(at: time)
        }
    }

    func testFirstPublicProbeCanSeeAPeerBeforeFallbackAndRetainsCooldown() {
        var probe = StreetForegroundProbe()
        probe.arm(at: 20, startingSearch: true)
        XCTAssertFalse(probe.observe(21.9, foreground: true, publicSearch: true, idle: true))
        XCTAssertTrue(probe.observe(22, foreground: true, publicSearch: true, idle: true))
        XCTAssertFalse(probe.observe(23, foreground: true, publicSearch: true, idle: false))
        probe.arm(at: 24, startingSearch: true)
        XCTAssertFalse(probe.observe(26, foreground: true, publicSearch: true, idle: true))
        XCTAssertTrue(probe.observe(82, foreground: true, publicSearch: true, idle: true))
    }

    let a = Data([1]), b = Data([2])

    func testForegroundProbeIsBoundedAndCannotRunDuringPrivateRecovery() {
        var probe = StreetForegroundProbe()
        probe.arm(at: 100)
        func running(_ t: TimeInterval) -> Bool {
            probe.observe(t, foreground: true, publicSearch: true, idle: true)
        }
        XCTAssertFalse(running(107.99))
        XCTAssertTrue(running(108))
        XCTAssertTrue(running(115.99))
        XCTAssertFalse(running(116))
        XCTAssertFalse(running(167.99))
        XCTAssertTrue(running(168))
        XCTAssertFalse(probe.observe(169, foreground: false, publicSearch: true, idle: true))
        probe.arm(at: 175)
        XCTAssertFalse(running(183))
        XCTAssertTrue(running(228))
        XCTAssertFalse(probe.observe(229, foreground: true, publicSearch: false, idle: true))
        XCTAssertFalse(probe.observe(300, foreground: true, publicSearch: false, idle: true))
        XCTAssertFalse(probe.observe(310, foreground: true, publicSearch: true, idle: false))
        XCTAssertFalse(running(317.99))
        XCTAssertTrue(running(318))
    }

    func testProbeRequiresTheExactServiceBeforeRetainingAPeer() {
        let target = UUID(), unrelated = UUID()
        XCTAssertFalse(StreetForegroundProbe.matches(target, advertised: nil, overflow: nil, serviceData: nil))
        XCTAssertFalse(StreetForegroundProbe.matches(target, advertised: [unrelated], overflow: [unrelated],
                                                     serviceData: [unrelated: Data(target.uuidString.utf8)]))
        XCTAssertTrue(StreetForegroundProbe.matches(target, advertised: [unrelated, target], overflow: nil, serviceData: nil))
        XCTAssertTrue(StreetForegroundProbe.matches(target, advertised: nil, overflow: [target], serviceData: nil))
        XCTAssertTrue(StreetForegroundProbe.matches(target, advertised: nil, overflow: nil, serviceData: [target: Data()]))
    }

    func testSingleForegroundSignalRetriesOneEarlyConnectionFailureWithBackoff() {
        var window = StreetAttemptWindow(first: 0, jitter: 0)
        window.observe(0)
        window.attempted(0)
        window.deferUntil(0.5, delay: 2, earlyBackgroundFailure: true, waitingForDisconnect: true)
        XCTAssertFalse(window.ready(2.5))
        XCTAssertTrue(window.disconnected(2.6))
        XCTAssertTrue(window.ready(2.6))
        window.attempted(2.6)
        window.deferUntil(3, delay: 2, earlyBackgroundFailure: true)
        XCTAssertFalse(window.ready(5))
        window.observe(5.1)
        XCTAssertTrue(window.ready(5.1))
        window.attempted(5.1)
        window.deferUntil(5.2, delay: 2, earlyBackgroundFailure: true)
        XCTAssertFalse(window.ready(7.19))
        XCTAssertTrue(window.ready(7.2))
        XCTAssertFalse(window.ready(11.2))
    }

    func testInvalidatedServiceCanBeRediscoveredOnlyOnceBeforeSubscription() {
        let cached = NSObject(), fresh = NSObject()
        var path = StreetServicePath<NSObject>()
        XCTAssertEqual(path.invalidate([cached], opened: false), .ignore)
        path.current = cached
        XCTAssertEqual(path.invalidate([fresh, cached], opened: false), .rediscover)
        XCTAssertNil(path.current)
        XCTAssertEqual(path.invalidate([cached], opened: false), .ignore)
        path.current = fresh
        XCTAssertEqual(path.invalidate([cached], opened: false), .ignore)
        XCTAssertTrue(path.current === fresh)
        XCTAssertEqual(path.invalidate([fresh], opened: false), .close)
        XCTAssertNil(path.current)
    }

    func testDelayedInvalidationCannotReplaceAnOpenSession() {
        let previous = NSObject(), current = NSObject()
        var path = StreetServicePath<NSObject>()
        path.current = current
        XCTAssertEqual(path.invalidate([previous], opened: true), .ignore)
        XCTAssertTrue(path.current === current)
        XCTAssertEqual(path.invalidate([current], opened: true), .close)
        XCTAssertNil(path.current)
    }

    func testQueuedChoiceCanArriveAfterFirstWakeTickInEitherRole() {
        for timerFirst in [false, true] {
            for local: Int64 in [-1, 1] {
                let routes = StreetRoutes(local)
                XCTAssertEqual(routes.preview("gatt", 0, a, true, 0), local < 0 ? .choose : .wait)
                routes.setBackground(true, at: 1)
                if timerFirst { XCTAssertTrue(routes.expired(90).isEmpty) }
                routes.setBackground(false, at: 90.1)
                XCTAssertTrue(routes.expired(90.2).isEmpty)
                XCTAssertNil(routes.card("gatt"))
                XCTAssertEqual(routes.choice("gatt"), local < 0 ? .show : .confirm)
                XCTAssertEqual(routes.card("gatt"), a)
                XCTAssertTrue(routes.expired(100).isEmpty)
            }
        }
    }

    func testWakeGraceDoesNotAccumulateAndStandbyKeepsItsOwnDeadline() {
        let routes = StreetRoutes(-1)
        XCTAssertEqual(routes.preview("first", 0, a, true, 0), .choose)
        XCTAssertEqual(routes.preview("backup", 0, a, true, 0), .wait)
        routes.setBackground(true, at: 1)
        XCTAssertTrue(routes.expired(40).isEmpty)
        routes.setBackground(false, at: 40.2)
        routes.setBackground(true, at: 41)
        routes.setBackground(false, at: 41.5)
        XCTAssertTrue(routes.expired(41.9).isEmpty)
        XCTAssertEqual(routes.expired(42), ["first"])
        XCTAssertEqual(routes.remove("first", now: 42), "backup")
        XCTAssertTrue(routes.expired(56.9).isEmpty)
        XCTAssertEqual(routes.expired(57), ["backup"])
    }

    func testForegroundGraceEndsTwoSecondsAfterUnlockEvenWithoutAnAck() {
        let routes = StreetRoutes(1)
        XCTAssertEqual(routes.preview("waiting", 0, b, true, 0), .wait)
        routes.setBackground(true, at: 2)
        routes.setBackground(false, at: 50)
        XCTAssertTrue(routes.expired(51.9).isEmpty)
        XCTAssertEqual(routes.expired(52), ["waiting"])
        XCTAssertNil(routes.card("waiting"))
    }

    func testBackgroundDiscoveryDoesNotDependOnAnotherSignalOrScheduledTick() {
        var w = StreetAttemptWindow(first: 10, jitter: 1.5)
        XCTAssertFalse(w.ready(10, background: true))
        w.observe(10)
        XCTAssertFalse(w.ready(10))
        XCTAssertTrue(w.ready(10, background: true))
        XCTAssertTrue(w.ready(10.2, background: true))
        XCTAssertFalse(w.ready(17, background: true))
    }

    func testBothLockedSingleDiscoveryCanRetryOneEarlyFailureWithoutTick() {
        for jitter in [0.0, 1.5] {
            var w = StreetAttemptWindow(first: 300, jitter: jitter)
            XCTAssertNil(w.connectionDelay(300, background: true))
            w.observe(300)
            XCTAssertEqual(w.connectionDelay(300, background: true), 0)
            w.attempted(300)
            w.deferUntil(300.5, delay: 2, earlyBackgroundFailure: true)
            XCTAssertEqual(w.connectionDelay(300.5, background: true), 2)
            XCTAssertNil(w.connectionDelay(300.5, background: false))
            XCTAssertEqual(w.seen, 300)
            w.attempted(300.5)
            // Even another failure well within six seconds cannot loop.
            w.deferUntil(302.6, delay: 2, earlyBackgroundFailure: true)
            XCTAssertNil(w.connectionDelay(302.6, background: true))
            XCTAssertFalse(w.ready(305, background: true))
            w.observe(309)
            XCTAssertTrue(w.ready(309, background: true))
        }
    }

    func testDelayedBackgroundRetryCannotRefreshAnOldSignal() {
        var w = StreetAttemptWindow(first: 20, jitter: 0)
        w.observe(20)
        w.attempted(20)
        w.deferUntil(24.1, delay: 2, earlyBackgroundFailure: true)
        XCTAssertNil(w.connectionDelay(24.1, background: true))
        XCTAssertFalse(w.ready(26.1, background: true))
        w.observe(30)
        w.attempted(30)
        w.deferUntil(31, delay: 2) // Actual link loss still requires fresh discovery.
        XCTAssertNil(w.connectionDelay(31, background: true))
        XCTAssertFalse(w.ready(33, background: true))
    }

    func testTransientServiceFailureWaitsForCancelAndUsesRemainingDelayOnlyOnce() {
        var w = StreetAttemptWindow(first: 0, jitter: 0)
        w.observe(0)
        w.attempted(0)
        w.deferUntil(0.5, delay: 2, earlyBackgroundFailure: true, waitingForDisconnect: true)
        XCTAssertNil(w.connectionDelay(0.75, background: true))
        XCTAssertTrue(w.disconnected(1))
        XCTAssertFalse(w.disconnected(1))
        XCTAssertEqual(w.connectionDelay(1, background: true), 1.5)
        w.attempted(1)
        w.deferUntil(2.75, delay: 2, earlyBackgroundFailure: true, waitingForDisconnect: true)
        XCTAssertFalse(w.disconnected(3))
        XCTAssertNil(w.connectionDelay(3, background: true))
    }

    func testLateCancellationCannotRestartOrExtendOriginalSixSecondWindow() {
        var w = StreetAttemptWindow(first: 10, jitter: 0)
        w.observe(10)
        w.attempted(10)
        w.deferUntil(10.5, delay: 2, earlyBackgroundFailure: true, waitingForDisconnect: true)
        XCTAssertFalse(w.ready(12.5))
        XCTAssertNil(w.connectionDelay(13, background: true))
        var inTime = w
        XCTAssertTrue(inTime.disconnected(14))
        XCTAssertEqual(inTime.connectionDelay(14, background: true), 0)
        var newSignal = w
        newSignal.observe(15)
        XCTAssertFalse(newSignal.disconnected(16.1))
        XCTAssertFalse(w.disconnected(16.1))
        XCTAssertNil(w.connectionDelay(16.1, background: true))
    }

    func testRejectionAndPeripheralReplacementIgnoreOldDisconnect() {
        var w = StreetAttemptWindow(first: 0, jitter: 0)
        w.observe(0)
        w.attempted(0)
        var rejected = w
        rejected.deferUntil(0.5, delay: 2, earlyBackgroundFailure: false, waitingForDisconnect: true)
        XCTAssertFalse(rejected.disconnected(1))
        XCTAssertNil(rejected.connectionDelay(3, background: true))
        w.deferUntil(0.5, delay: 2, earlyBackgroundFailure: true, waitingForDisconnect: true)
        w.replacedPeripheral()
        w.observe(1)
        XCTAssertFalse(w.disconnected(1.1))
        XCTAssertEqual(w.connectionDelay(1, background: true), 1.5)
    }

    func testBackgroundDoesNotBypassBackoffOrFreshSignalRequirement() {
        var w = StreetAttemptWindow(first: 0, jitter: 1.5)
        w.observe(0)
        w.attempted(0)
        w.deferUntil(11, delay: 4)
        XCTAssertFalse(w.ready(15, background: true))
        XCTAssertNil(w.connectionDelay(12, background: true))
        w.observe(13)
        XCTAssertFalse(w.ready(13, background: true))
        XCTAssertNil(w.connectionDelay(13, background: false))
        XCTAssertEqual(w.connectionDelay(13, background: true), 2)
        XCTAssertTrue(w.ready(15, background: true))
        XCTAssertEqual(w.connectionDelay(15, background: true), 0)
        XCTAssertFalse(w.ready(20, background: true))
        w.deferUntil(21, delay: 30)
        w.observe(22)
        XCTAssertNil(w.connectionDelay(22, background: true))
    }
    func testRepeatedSignalsKeepInitialDeadlineAndAllowBothRoles() {
        var first = StreetAttemptWindow(first: 0.5, jitter: 0)
        var second = StreetAttemptWindow(first: 0.5, jitter: 1.5)
        XCTAssertFalse(first.ready(0.5))
        for t in [0.5, 0.9, 1.5, 1.999] {
            first.observe(t)
            second.observe(t)
            XCTAssertTrue(first.ready(t))
            XCTAssertFalse(second.ready(t))
        }
        first.attempted(1.0)
        XCTAssertTrue(second.ready(2))
        XCTAssertLessThan(second.lastAttempt, first.lastAttempt)
        XCTAssertFalse(second.ready(8))
    }

    func testLossRequiresFreshAdvertisementEvenAfterDeadline() {
        var window = StreetAttemptWindow(first: 1, jitter: 0)
        window.observe(1)
        window.deferUntil(2, delay: 2.5)
        XCTAssertFalse(window.ready(4.6))
        window.observe(4.7)
        XCTAssertTrue(window.ready(4.7))
        XCTAssertFalse(window.ready(11))
    }

    func testDelayedChoiceDoesNotReplaceSelectedOwner() {
        let routes = StreetRoutes(-4)
        XCTAssertEqual(routes.preview("first", 9, a, true, 0), .choose)
        XCTAssertEqual(routes.preview("late", 9, a, true, 1), .wait)
        XCTAssertEqual(routes.choice("late"), .discard)
        XCTAssertEqual(routes.duplicateOwner("late"), "first")
        XCTAssertNil(routes.duplicateOwner("first"))
        XCTAssertEqual(routes.choice("first"), .show)
    }
    func testAlternateDirectionRecoversAfterLossForEarlyAndLateDuplicates() {
        for late in [true, false] {
            for local: Int64 in [-7, 7] {
                let r = StreetRoutes(local)
                var gate = StreetCandidateGate()
                let initial: StreetRoutes.Step = local < 0 ? .choose : .wait
                let selected: StreetRoutes.Step = local < 0 ? .show : .confirm
                XCTAssertEqual(r.preview("peripheral", 0, b, true, 0), initial)
                if !late { XCTAssertEqual(r.preview("central", 0, b, true, 1), .wait) }
                XCTAssertEqual(r.choice("peripheral"), selected)
                if late { XCTAssertEqual(r.preview("central", 0, b, true, 2), .discard) }
                else { XCTAssertEqual(r.redundant("peripheral"), ["central"]) }
                XCTAssertNil(r.duplicateOwner("peripheral", 0))
                XCTAssertNil(r.duplicateOwner("central", 99))
                gate.dismiss(duplicateOf: r.duplicateOwner("central", 0))
                XCTAssertNil(r.remove("central"))
                XCTAssertFalse(gate.retire("unrelated", retry: true))
                XCTAssertTrue(gate.blocked)
                XCTAssertNil(r.remove("peripheral"))
                XCTAssertTrue(gate.retire("peripheral", retry: true))
                XCTAssertFalse(gate.blocked)
                XCTAssertEqual(r.preview("reverse", 0, b, true, 4), initial)
                XCTAssertNil(r.card("reverse"))
                XCTAssertEqual(r.choice("reverse"), selected)
                XCTAssertEqual(r.card("reverse"), b)
            }
        }
    }

    func testDismissalSurvivesDisconnectAndReusedOwnerId() {
        for owner: String? in [nil, "chosen"] {
            var gate = StreetCandidateGate()
            gate.dismiss(duplicateOf: owner)
            XCTAssertFalse(gate.retire("chosen", retry: false))
            XCTAssertFalse(gate.retire("chosen", retry: true))
            XCTAssertTrue(gate.blocked)
        }
    }
    func testOpposingLinkCompletionOrdersAndLateDuplicates() {
        for first in ["out", "in"] {
            let other = first == "out" ? "in" : "out"
            let l = StreetRoutes(Int64.min), r = StreetRoutes(Int64.max)
            XCTAssertEqual(r.preview(other, .min, a, true, 0), .wait)
            XCTAssertEqual(l.preview(first, .max, b, true, 0), .choose)
            XCTAssertEqual(l.preview(other, .max, b, true, 0), .wait)
            XCTAssertEqual(r.preview(first, .min, a, true, 0), .wait)
            XCTAssertNil(l.card(first))
            XCTAssertNil(r.card(first))
            XCTAssertEqual(r.choice(first), .confirm)
            XCTAssertEqual(l.choice(first), .show)
            XCTAssertEqual(l.card(first), b)
            XCTAssertEqual(r.card(first), a)
            XCTAssertEqual(l.redundant(first), [other])
            XCTAssertEqual(r.redundant(first), [other])
            XCTAssertNil(r.remove(other))
            XCTAssertNil(l.remove(other))
            XCTAssertEqual(l.preview("late", .max, b, true, 10), .discard)
            XCTAssertEqual(r.preview("late", .min, a, true, 10), .discard)
            XCTAssertEqual(l.expired(900), [])
        }
    }

    func testSimultaneousPathsGetIndependentDeadlines() {
        let left = StreetRoutes(-1), right = StreetRoutes(2)
        XCTAssertEqual(left.preview("first", 2, b, true, 0), .choose)
        XCTAssertEqual(left.preview("other", 2, b, true, 0), .wait)
        XCTAssertEqual(right.preview("other", -1, a, true, 0), .wait)
        XCTAssertEqual(left.expired(15), ["first"])
        XCTAssertEqual(left.remove("first", now: 15), "other")
        XCTAssertTrue(left.expired(29.99).isEmpty)
        XCTAssertTrue(right.expired(29.99).isEmpty)
        XCTAssertEqual(left.expired(30), ["other"])
        XCTAssertEqual(right.expired(35), ["other"])
    }

    func testSingleBluetoothRoleDoesNotClaimBothRoles() {
        let search = DualSearch(nonce: 3)
        search.startedBluetooth(.discovery)
        XCTAssertTrue(search.available && search.searching)
        XCTAssertFalse(search.publishing)
        search.startedBluetooth(.publication)
        XCTAssertTrue(search.publishing)
        search.stop()
        XCTAssertFalse(search.ready)
    }

    func testOneDirectionAndLegacy() {
        let l = StreetRoutes(1), r = StreetRoutes(2)
        XCTAssertEqual(l.preview("p", 2, b, true, 0), .choose)
        XCTAssertEqual(r.preview("c", 1, a, true, 0), .wait)
        XCTAssertEqual(r.choice("c"), .confirm)
        XCTAssertEqual(l.choice("p"), .show)
        XCTAssertEqual(l.preview("legacy", 3, a, false, 0), .show)
        XCTAssertEqual(l.preview("self", 1, a, true, 0), .discard)
        l.keepOnly("p")
        XCTAssertNil(l.card("legacy"))
        XCTAssertEqual(l.card("p"), b)
    }

    func testFallbackBeforeAckAndIndependentTimeout() {
        let l = StreetRoutes(-22)
        XCTAssertEqual(l.preview("c", 0, b, true, 0), .choose)
        XCTAssertEqual(l.preview("p", 0, b, true, 2), .wait)
        XCTAssertEqual(l.expired(14.99), [])
        XCTAssertEqual(l.expired(15), ["c"])
        XCTAssertEqual(l.remove("c"), "p")
        XCTAssertEqual(l.choice("c"), .discard)
        XCTAssertEqual(l.choice("p"), .show)
        XCTAssertNil(l.remove("p"))
        XCTAssertEqual(l.preview("new", 0, b, true, 18), .choose)
    }
}
