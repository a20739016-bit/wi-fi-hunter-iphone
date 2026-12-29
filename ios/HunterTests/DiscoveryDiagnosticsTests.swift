import XCTest
@testable import Hunter

final class DiscoveryDiagnosticsTests: XCTestCase {
    func testAutomaticBluetoothGuidanceForBothStartupOrders() {
        for firstRole in [DiscoveryDiagnostics.Event.scanning, .published] {
            let d = DiscoveryDiagnostics(clock: { 0 })
            d.begin(bluetoothOnly: true)
            d.record(.starting)
            d.record(firstRole)
            d.record(.active)
            XCTAssertTrue(d.report.contains("автоматически по Bluetooth"))
            XCTAssertFalse(d.report.contains("Android"))
            XCTAssertFalse(d.report.contains("Wi-Fi"))
            XCTAssertNil(d.pairProgress)
            XCTAssertNil(d.counts[.localConsent])
            d.begin()
            XCTAssertFalse(d.report.contains("автоматически по Bluetooth"))
            XCTAssertTrue(d.report.contains("Wi-Fi"))
        }
    }

    func testPairProgressOnlyReportsCompletedSteps() {
        let d = DiscoveryDiagnostics(clock: { 0 })
        d.begin(bluetoothOnly: true)
        d.record(.bleProbe)
        XCTAssertNil(d.pairProgress)
        d.record(.signal)
        XCTAssertTrue(d.pairProgress?.contains("Сигнал") == true)
        d.record(.subscribed)
        d.record(.bleOutbound)
        XCTAssertTrue(d.pairProgress?.contains("ещё не получена") == true)
        d.record(.blePreviewReceived)
        XCTAssertTrue(d.pairProgress?.contains("Согласуем") == true)
        d.record(.bleRouteSelected)
        d.record(.found)
        d.record(.accepted)
        XCTAssertNil(d.pairProgress)
        XCTAssertNil(d.counts[.connected])
        d.begin(bluetoothOnly: true)
        XCTAssertNil(d.pairProgress)
        XCTAssertNil(d.counts[.bleOutbound])
    }

    func testSubscriptionRetryReportsTheCurrentPhaseWithoutImplyingConsent() {
        let d = DiscoveryDiagnostics(clock: { 0 })
        d.begin(bluetoothOnly: true)
        d.record(.bleConnected)
        d.record(.bleService)
        d.record(.bleSubscriptionFailed)
        XCTAssertTrue(d.discoverySummary.contains("не удалась"))
        d.record(.bleServiceRediscovery)
        XCTAssertTrue(d.discoverySummary.contains("повторно"))
        d.record(.bleService)
        XCTAssertTrue(d.discoverySummary.contains("пока не подтверждена"))
        XCTAssertNil(d.counts[.subscribed])
        XCTAssertNil(d.counts[.localConsent])
        d.record(.subscribed)
        XCTAssertTrue(d.discoverySummary.contains("карточка ещё не получена"))
        d.begin(bluetoothOnly: true)
        XCTAssertFalse(d.discoverySummary.contains("повторно"))
        XCTAssertNil(d.counts[.bleSubscriptionFailed])
    }

    func testForegroundAfterSleepGivesFilteredScanAFreshSilentWindow() {
        var h = StreetScanHealth(start: 0)
        h.returnedToForeground(at: 300)
        XCTAssertEqual(h.step(300.25, scanning: true, hasLinks: false), .wait)
        XCTAssertEqual(h.step(319.9, scanning: true, hasLinks: false), .wait)
        XCTAssertEqual(h.step(320, scanning: true, hasLinks: false), .restart)
        XCTAssertEqual(h.step(370, scanning: true, hasLinks: false), .wait)
    }

    func testForegroundCallbackCancelsRestartWithoutReplenishingFailedAttempts() {
        var h = StreetScanHealth(start: 0)
        XCTAssertEqual(h.step(2, scanning: false, hasLinks: false), .restart)
        h.returnedToForeground(at: 120)
        XCTAssertEqual(h.step(121, scanning: false, hasLinks: false), .wait)
        XCTAssertEqual(h.step(122, scanning: false, hasLinks: false), .restart)
        XCTAssertEqual(h.step(127, scanning: false, hasLinks: false), .failed)
        h.returnedToForeground(at: 200)
        XCTAssertTrue(h.signal(scanning: true))
        XCTAssertEqual(h.step(221, scanning: true, hasLinks: false), .wait)
    }

    func testWakeAllowsQueuedServiceCallbackWithoutForcingARegistrationRetry() {
        var service = StreetServiceRegistration()
        service.begin(at: 0)
        service.returnedToForeground(at: 100)
        XCTAssertEqual(service.step(101), .wait)
        XCTAssertEqual(service.step(101.5, result: true), .registered)
        service.returnedToForeground(at: 150)
        XCTAssertEqual(service.step(190), .wait)
    }

    func testWakeDoesNotDoubleStartOrDiscardAdvertisingRetryBudget() {
        var publication = StreetPublicationHealth(start: 0)
        XCTAssertEqual(publication.step(5, advertising: false, hasLinks: true), .restart)
        publication.returnedToForeground(at: 200)
        XCTAssertEqual(publication.step(201, advertising: false, hasLinks: true), .wait)
        XCTAssertEqual(publication.step(202, advertising: false, hasLinks: true), .restart)
        XCTAssertEqual(publication.step(207, advertising: false, hasLinks: true), .paused)
        XCTAssertEqual(publication.step(208, advertising: true, hasLinks: true), .resumed)
    }

    func testBackgroundWakeAloneIsNeitherAMatchNorConsent() {
        let d = DiscoveryDiagnostics(clock: { 0 })
        d.begin(bluetoothOnly: true)
        d.record(.starting)
        d.record(.active)
        let before = d.stage
        d.record(.bleBackground)
        d.record(.bleBackgroundDiscovery)
        d.record(.bleForeground)
        XCTAssertEqual(before, d.stage)
        XCTAssertNil(d.counts[.found])
        XCTAssertNil(d.counts[.localConsent])
        XCTAssertTrue(d.report.contains("bleBackgroundDiscovery: 1"))
        XCTAssertFalse(d.report.contains("держите оба приложения на экране"))
    }
    func testRegistrationDoesNotDependOnScannerOrAdvertisingCallbacks() {
        var service = StreetServiceRegistration()
        XCTAssertEqual(service.step(100), .wait)
        service.begin(at: 100)
        XCTAssertEqual(service.step(111.9), .wait)
        XCTAssertEqual(service.step(112), .retry)
        // A late callback from the first service cannot advertise it.
        XCTAssertEqual(service.step(113, result: true), .wait)
        service.begin(at: 114)
        XCTAssertEqual(service.step(115, result: true), .registered)
        XCTAssertEqual(service.step(115, result: true), .wait)
        XCTAssertEqual(service.step(500), .wait)
    }

    func testServiceTimeoutAndRegistrationErrorShareOneRetryBudget() {
        for errorFirst in [true, false] {
            var service = StreetServiceRegistration()
            service.begin(at: 0)
            XCTAssertEqual(service.step(12, result: errorFirst ? false : nil), .retry)
            service.begin(at: 14)
            XCTAssertEqual(service.step(26, result: errorFirst ? nil : false), .failed)
            XCTAssertEqual(service.step(30), .wait)
        }
    }

    func testEarlyRegistrationFailureAndConcurrentSearchDiagnostics() {
        var service = StreetServiceRegistration()
        service.begin(at: 1)
        XCTAssertEqual(service.step(2, result: false), .retry)
        let d = DiscoveryDiagnostics(clock: { 0 })
        d.begin(bluetoothOnly: true)
        d.record(.starting)
        d.record(.active)
        let stage = d.stage
        d.record(.bleServiceRetry)
        d.record(.bleServiceRegistered)
        XCTAssertEqual(d.stage, stage)
        XCTAssertTrue(d.report.contains("bleServiceRetry: 1"))
        XCTAssertNil(d.counts[.subscribed])
        XCTAssertNil(d.counts[.found])
    }

    func testLostLastLinkRearmsOneSilentScanCheck() {
        var h = StreetScanHealth(start: 0)
        XCTAssertTrue(h.signal(scanning: true))
        h.lostLastLink(at: 60)
        XCTAssertFalse(h.signal(scanning: false)) // delayed callback from the previous scan
        XCTAssertEqual(h.step(79.9, scanning: true, hasLinks: false), .wait)
        XCTAssertEqual(h.step(80, scanning: true, hasLinks: false), .restart)
        XCTAssertEqual(h.step(120, scanning: true, hasLinks: false), .wait)
    }

    func testFreshAdvertisementAfterDisconnectionCancelsSilentRestart() {
        var h = StreetScanHealth(start: 0)
        XCTAssertTrue(h.signal(scanning: true))
        h.lostLastLink(at: 2)
        XCTAssertFalse(h.signal(scanning: true)) // first signal is reported once per scan
        XCTAssertEqual(h.step(24, scanning: true, hasLinks: false), .wait)
        h.lostLastLink(at: 25)
        XCTAssertEqual(h.step(46, scanning: true, hasLinks: true), .wait)
    }

    func testPublicationRetriesAreBoundedIfStartupNeverCompletes() {
        var h = StreetPublicationHealth(start: 10)
        XCTAssertEqual(h.step(14.9, advertising: false, hasLinks: false), .wait)
        XCTAssertEqual(h.step(15, advertising: false, hasLinks: false), .restart)
        XCTAssertEqual(h.step(19.9, advertising: false, hasLinks: false), .wait)
        XCTAssertEqual(h.step(20, advertising: false, hasLinks: false), .restart)
        XCTAssertEqual(h.step(25, advertising: false, hasLinks: false), .failed)
    }

    func testLockedStartupRetriesOnlyConfirmedAdvertisingErrorsWithoutTimer() {
        var h = StreetPublicationHealth(start: 0)
        XCTAssertEqual(h.step(60, advertising: false, hasLinks: false, background: true), .wait)
        h.recordStartupFailure()
        XCTAssertEqual(h.step(60, advertising: false, hasLinks: false, background: true), .restart)
        XCTAssertEqual(h.step(80, advertising: false, hasLinks: false, background: true), .wait)
        h.recordStartupFailure()
        XCTAssertEqual(h.step(80, advertising: false, hasLinks: false, background: true), .restart)
        h.recordStartupFailure()
        XCTAssertEqual(h.step(80, advertising: false, hasLinks: false, background: true), .failed)
        XCTAssertEqual(h.step(81, advertising: false, hasLinks: false, background: true), .wait)
    }

    func testAdvertisingErrorJustBeforeLockUsesExistingWatchdogBudget() {
        var h = StreetPublicationHealth(start: 0)
        h.recordStartupFailure()
        XCTAssertEqual(h.step(1, advertising: false, hasLinks: false), .wait)
        XCTAssertEqual(h.step(2, advertising: false, hasLinks: false, background: true), .restart)
        h.returnedToForeground(at: 100)
        XCTAssertEqual(h.step(101, advertising: false, hasLinks: false), .wait)
        XCTAssertEqual(h.step(102, advertising: false, hasLinks: false), .restart)
        h.recordStartupFailure()
        XCTAssertEqual(h.step(103, advertising: false, hasLinks: false, background: true), .failed)
    }

    func testConfirmedAdvertisingCancelsStaleErrorAndPreservesLivePublication() {
        var h = StreetPublicationHealth(start: 0)
        h.recordStartupFailure()
        XCTAssertEqual(h.step(1, advertising: true, hasLinks: false, background: true), .wait)
        XCTAssertEqual(h.step(15, advertising: false, hasLinks: false, background: true), .wait)
        h.recordStartupFailure()
        XCTAssertEqual(h.step(16, advertising: false, hasLinks: false, background: true), .restart)
        XCTAssertEqual(h.step(17, advertising: true, hasLinks: true, background: true), .resumed)
        XCTAssertEqual(h.step(18, advertising: true, hasLinks: true), .wait)
        XCTAssertEqual(h.step(22, advertising: false, hasLinks: true), .restart)
    }

    func testPublicationRestartsIndependentlyAndKeepsSubscribers() {
        var h = StreetPublicationHealth(start: 0)
        XCTAssertEqual(h.step(60, advertising: true, hasLinks: true), .wait)
        XCTAssertEqual(h.step(61, advertising: false, hasLinks: true), .restart)
        XCTAssertEqual(h.step(66, advertising: false, hasLinks: true), .restart)
        XCTAssertEqual(h.step(71, advertising: false, hasLinks: true), .paused)
        XCTAssertEqual(h.step(80, advertising: false, hasLinks: true), .wait)
        XCTAssertEqual(h.step(81, advertising: true, hasLinks: true), .resumed)
        XCTAssertEqual(h.step(82, advertising: true, hasLinks: false), .wait)
        XCTAssertEqual(h.step(83, advertising: false, hasLinks: false), .wait)
        XCTAssertEqual(h.step(86, advertising: false, hasLinks: false), .restart)
    }

    func testPausedPublicationFailsOnlyOnceLastLinkIsGone() {
        var h = StreetPublicationHealth(start: 0)
        XCTAssertEqual(h.step(5, advertising: false, hasLinks: true), .restart)
        XCTAssertEqual(h.step(10, advertising: false, hasLinks: true), .restart)
        XCTAssertEqual(h.step(15, advertising: false, hasLinks: true), .paused)
        XCTAssertEqual(h.step(16, advertising: false, hasLinks: false), .failed)
    }

    func testSilentScanRestartAndFirstSignal() {
        var h = StreetScanHealth(start: 2)
        XCTAssertEqual(h.step(21.9, scanning: true, hasLinks: false), .wait)
        XCTAssertEqual(h.step(22, scanning: true, hasLinks: false), .restart)
        XCTAssertEqual(h.step(45, scanning: true, hasLinks: false), .wait)
        XCTAssertTrue(h.signal(scanning: true))
        XCTAssertFalse(h.signal(scanning: true))
        XCTAssertEqual(h.step(55, scanning: true, hasLinks: false), .wait)
    }
    func testWorkingScanAndOpenLinksAreLeftAlone() {
        var h = StreetScanHealth(start: 0)
        XCTAssertTrue(h.signal(scanning: true))
        XCTAssertEqual(h.step(30, scanning: true, hasLinks: false), .wait)
        XCTAssertEqual(h.step(40, scanning: true, hasLinks: true), .wait)
        XCTAssertEqual(h.step(42, scanning: false, hasLinks: false), .restart)
        XCTAssertEqual(h.step(43, scanning: false, hasLinks: false), .wait)
        XCTAssertEqual(h.step(47, scanning: false, hasLinks: false), .restart)
        XCTAssertEqual(h.step(52, scanning: false, hasLinks: false), .failed)
    }
    func testStoppedScannerRestartsAlongsideAnExistingCard() {
        var h = StreetScanHealth(start: 0)
        XCTAssertTrue(h.signal(scanning: true))
        XCTAssertEqual(h.step(10, scanning: false, hasLinks: true), .restart)
        XCTAssertEqual(h.step(12, scanning: false, hasLinks: true), .wait)
        XCTAssertEqual(h.step(15, scanning: false, hasLinks: true), .restart)
        XCTAssertEqual(h.step(20, scanning: false, hasLinks: true), .paused)
        XCTAssertEqual(h.step(21, scanning: false, hasLinks: true), .wait)
        XCTAssertEqual(h.step(22, scanning: false, hasLinks: false), .failed)
    }
    func testAdvertisementBetweenWatchdogTicksRestoresBothRetriesWithoutRapidRestarts() {
        var h = StreetScanHealth(start: 0)
        XCTAssertTrue(h.signal(scanning: true))
        XCTAssertEqual(h.step(2, scanning: false, hasLinks: false), .restart)
        XCTAssertEqual(h.step(7, scanning: false, hasLinks: false), .restart)
        // The second restart saw a real peer, then scanning stopped again before t=12.
        // A duplicate signal should still count as recovery without logging it twice.
        XCTAssertFalse(h.signal(scanning: true))
        XCTAssertEqual(h.step(8, scanning: false, hasLinks: false), .wait)
        XCTAssertEqual(h.step(12, scanning: false, hasLinks: false), .restart)
        XCTAssertEqual(h.step(17, scanning: false, hasLinks: false), .restart)
        XCTAssertEqual(h.step(22, scanning: false, hasLinks: false), .failed)
    }
    func testDelayedAdvertisementsCannotExtendStoppedScanRetries() {
        var h = StreetScanHealth(start: 0)
        XCTAssertEqual(h.step(2, scanning: false, hasLinks: true), .restart)
        XCTAssertTrue(h.signal(scanning: false))
        XCTAssertEqual(h.step(7, scanning: false, hasLinks: true), .restart)
        XCTAssertFalse(h.signal(scanning: false))
        XCTAssertEqual(h.step(12, scanning: false, hasLinks: true), .paused)
        XCTAssertFalse(h.signal(scanning: false))
        XCTAssertEqual(h.step(17, scanning: false, hasLinks: true), .wait)
        XCTAssertEqual(h.step(18, scanning: false, hasLinks: false), .failed)
    }
    func testResumedScannerKeepsTheTransportAndRestoresRetryBudget() {
        var h = StreetScanHealth(start: 0)
        XCTAssertEqual(h.step(20, scanning: true, hasLinks: true), .wait)
        XCTAssertEqual(h.step(21, scanning: false, hasLinks: true), .restart)
        XCTAssertEqual(h.step(26, scanning: false, hasLinks: true), .restart)
        XCTAssertEqual(h.step(31, scanning: false, hasLinks: true), .paused)
        XCTAssertEqual(h.step(32, scanning: true, hasLinks: true), .resumed)
        XCTAssertEqual(h.step(33, scanning: true, hasLinks: true), .wait)
        XCTAssertEqual(h.step(39, scanning: false, hasLinks: true), .restart)
    }
    func testBluetoothProgressDoesNotCountAConnectionAsACard() {
        let d = DiscoveryDiagnostics(clock: { 0 })
        d.begin(bluetoothOnly: true)
        d.record(.signal)
        XCTAssertTrue(d.discoverySummary.contains("Сигнал"))
        d.record(.bleConnected)
        XCTAssertTrue(d.discoverySummary.contains("Устройство ответило"))
        d.record(.bleService)
        XCTAssertTrue(d.discoverySummary.contains("Подписка"))
        d.record(.subscribed)
        XCTAssertTrue(d.discoverySummary.contains("карточка ещё не получена"))
        XCTAssertNil(d.counts[.found])
        XCTAssertFalse(d.report.contains("Wi-Fi"))
    }

    func testWaitingOnlyCountsForegroundTime() {
        var wait = DiscoveryWait(now: 100, active: true)
        wait.setActive(false, now: 112)
        wait.setActive(false, now: 117)
        XCTAssertEqual(wait.elapsed(320), 12)
        wait.setActive(true, now: 351)
        wait.setActive(true, now: 352)
        XCTAssertEqual(wait.elapsed(354), 15)
        XCTAssertEqual(wait.elapsed(429), 90)
    }

    func testStartingInactiveAndPausingRefresh() {
        var wait = DiscoveryWait(now: 3, active: false)
        XCTAssertEqual(wait.elapsed(99), 0)
        wait.setActive(true, now: 100)
        let trigger = wait.elapsed(135)
        wait.setActive(false, now: 138)
        wait.setActive(true, now: 450)
        XCTAssertEqual(wait.elapsed(451) - trigger, 4)
        XCTAssertEqual(wait.elapsed(477) - trigger, 30)
    }

    func testRefreshHistoryAndFailures() {
        let d = DiscoveryDiagnostics(clock: { 0 })
        d.begin()
        d.record(.starting)
        d.record(.inactive)
        d.record(.resumed)
        d.record(.active)
        XCTAssertEqual(d.stage, "Nearby подтвердил запуск")
        d.record(.autoRefresh)
        d.record(.refreshed)
        XCTAssertEqual(d.stage, "Поиск обновлён")
        d.record(.manualRefresh)
        d.record(.refreshTimeout)
        d.record(.stopped)
        XCTAssertEqual(d.stage, "Не удалось обновить поиск")
        XCTAssertEqual(d.counts[.autoRefresh], 1)
        XCTAssertEqual(d.counts[.manualRefresh], 1)
        d.begin()
        XCTAssertNil(d.counts[.refreshTimeout])
    }

    func testSummaryDistinguishesDiscoveryFromMatching() {
        let d = DiscoveryDiagnostics(clock: { 0 })
        d.begin()
        XCTAssertTrue(d.discoverySummary.contains("не получено"))
        d.record(.found)
        d.reject(.expired)
        XCTAssertTrue(d.discoverySummary.contains("не прошли проверку"))
        d.record(.accepted)
        d.record(.noMatch)
        XCTAssertTrue(d.discoverySummary.contains("намерения"))
        d.record(.match)
        XCTAssertTrue(d.discoverySummary.contains("подходящие карточки"))
    }
    func testLateSuccessDoesNotRegressConnection() {
        let d = DiscoveryDiagnostics(clock: { 0 })
        d.begin(); d.record(.starting)
        XCTAssertEqual(d.stage, "Ожидаем ответ Nearby")
        d.record(.active); XCTAssertEqual(d.stage, "Nearby подтвердил запуск")
        d.record(.connecting); d.record(.active)
        XCTAssertEqual(d.stage, "Ожидаем согласие на подключение")
        d.record(.connected); d.record(.active)
        XCTAssertEqual(d.stage, "Соединение подтверждено")
    }
    func testBoundedLogAndReset() {
        let d = DiscoveryDiagnostics(clock: { 1 })
        d.begin()
        for _ in 0..<100 { d.record(.found) }
        XCTAssertEqual(d.events.count, 64); XCTAssertEqual(d.counts[.found], 100)
        d.record(.startFailed, code: 123); d.record(.stopped)
        XCTAssertEqual(d.stage, "Ошибка запуска Nearby")
        XCTAssertTrue(d.report.contains("code=123"))
        d.begin()
        XCTAssertNil(d.counts[.found]); XCTAssertFalse(d.report.contains("code=123"))
    }

    func testRejectionCountsResetWithoutCardText() {
        let d = DiscoveryDiagnostics(clock: { 0 })
        d.begin(); d.reject(.expired); d.reject(.expired)
        XCTAssertEqual(d.counts[.rejected], 2)
        XCTAssertEqual(d.reasons[.expired], 2)
        XCTAssertTrue(d.report.contains("expired: 2"))
        d.begin()
        XCTAssertTrue(d.reasons.isEmpty)
    }
}
