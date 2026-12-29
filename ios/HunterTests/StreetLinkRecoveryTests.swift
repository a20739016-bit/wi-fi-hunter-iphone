#if canImport(CryptoKit)
import Foundation
import XCTest
@testable import Hunter

final class StreetLinkRecoveryTests: XCTestCase {
    private final class Pair {
        private final class Pipe {
            var toPeripheral: [Data] = []
            var toCentral: [Data] = []
        }

        private let pipe: Pipe
        let central: StreetLink
        let peripheral: StreetLink
        var previews = 0
        var established = 0
        var received: [Data] = []
        var closed: [String] = []

        init(_ left: StreetLink.Resume? = nil, _ right: StreetLink.Resume? = nil) {
            let pipe = Pipe()
            self.pipe = pipe
            central = StreetLink(publicData: Data([0]), isPeripheral: false, resume: left) {
                pipe.toPeripheral.append($0)
                return true
            }
            peripheral = StreetLink(publicData: Data([0]), isPeripheral: true, resume: right) {
                pipe.toCentral.append($0)
                return true
            }
            for link in [central, peripheral] {
                link.onPreview = { [weak self] _ in self?.previews += 1 }
                link.onEstablished = { [weak self] in self?.established += 1 }
                link.onData = { [weak self] in self?.received.append($0) }
                link.onClosed = { [weak self] in self?.closed.append($0) }
            }
            peripheral.start()
            central.start()
            flush()
        }

        func flush() {
            while !pipe.toPeripheral.isEmpty || !pipe.toCentral.isEmpty {
                while !pipe.toPeripheral.isEmpty { peripheral.receive(pipe.toPeripheral.removeFirst()) }
                while !pipe.toCentral.isEmpty { central.receive(pipe.toCentral.removeFirst()) }
            }
        }

        func approve() throws -> (StreetLink.Resume, StreetLink.Resume) {
            XCTAssertEqual(previews, 2)
            XCTAssertEqual(central.code, peripheral.code)
            central.propose()
            central.approve()
            flush()
            XCTAssertEqual(established, 0)
            XCTAssertNil(central.takeResume())
            XCTAssertNil(peripheral.takeResume())
            peripheral.approve()
            flush()
            XCTAssertEqual(established, 2)
            let left = try XCTUnwrap(central.takeResume())
            let right = try XCTUnwrap(peripheral.takeResume())
            XCTAssertEqual(left.service, right.service)
            XCTAssertNil(central.takeResume())
            central.dispose()
            peripheral.dispose()
            return (left, right)
        }
    }

    func testFreshLinksRestoreTheSamePairWithoutPublishingSearchCards() throws {
        let (left, right) = try Pair().approve()
        for _ in 0..<2 {
            let restored = Pair(left, right)
            XCTAssertEqual(restored.previews, 0)
            XCTAssertEqual(restored.established, 2)
            XCTAssertTrue(restored.closed.isEmpty)
            let first = Data("Кофе? ☕".utf8)
            let second = Data("Да!".utf8)
            XCTAssertTrue(restored.central.sendData(first))
            XCTAssertTrue(restored.peripheral.sendData(second))
            restored.flush()
            XCTAssertEqual(restored.received, [first, second])
            restored.central.dispose()
            restored.peripheral.dispose()
        }
    }

    func testMismatchedCredentialsDoNotOpenChatOrInvalidateTheRealPair() throws {
        let (left, right) = try Pair().approve()
        let (_, other) = try Pair().approve()
        let wrong = Pair(left, other)
        XCTAssertEqual(wrong.previews, 0)
        XCTAssertEqual(wrong.established, 0)
        XCTAssertEqual(wrong.closed.count, 2)
        XCTAssertFalse(wrong.central.sendData(Data([1])))
        XCTAssertFalse(wrong.peripheral.sendData(Data([2])))
        XCTAssertEqual(Pair(left, right).established, 2)
    }

    func testMissingOrClearedCredentialCannotAuthorizeSession() throws {
        let (left, right) = try Pair().approve()
        let unsupported = Pair(left, nil)
        XCTAssertEqual(unsupported.established, 0)
        XCTAssertFalse(unsupported.central.sendData(Data([1])))
        left.clear()
        let expired = Pair(left, right)
        XCTAssertEqual(expired.established, 0)
        XCTAssertFalse(expired.peripheral.sendData(Data([1])))
    }

    func testStopIsTerminalEvenForAnAlreadyRestoredLink() throws {
        let (left, right) = try Pair().approve()
        let restored = Pair(left, right)
        XCTAssertEqual(restored.established, 2)
        restored.central.decline()
        restored.flush()
        XCTAssertEqual(restored.closed.count, 2)
        XCTAssertFalse(restored.peripheral.canRetry)
        XCTAssertFalse(restored.peripheral.sendData(Data([1])))
        left.clear()
        right.clear()
        XCTAssertEqual(Pair(left, right).established, 0)
    }
}
#endif
