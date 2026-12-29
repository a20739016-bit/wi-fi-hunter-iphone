import XCTest
import Foundation
@testable import Hunter

final class StreetFramesTests: XCTestCase {
    private func bytes(_ n: Int) -> Data {
        Data((0..<n).map { UInt8(truncatingIfNeeded: $0) })
    }

    // Independent wire vectors shared with StreetFramesTest.kt.
    func testCrossPlatformWireVectors() throws {
        let decoder = StreetFrames()
        let tiny = Data([0, 0, 0, 1, 255])
        XCTAssertEqual(StreetFrames.split(Data([255])), [tiny])
        XCTAssertEqual(try decoder.accept(tiny), Data([255]))
        let expected = [
            Data([0, 0, 0, 33, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]),
            Data([0, 1, 0, 33, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31]),
            Data([0, 2, 0, 33, 32])
        ]
        XCTAssertEqual(StreetFrames.split(bytes(33)), expected)
        XCTAssertNil(try decoder.accept(expected[0]))
        XCTAssertNil(try decoder.accept(expected[1]))
        XCTAssertEqual(try decoder.accept(expected[2]), bytes(33))
        let largest = StreetFrames.split(bytes(16_450))
        XCTAssertEqual(largest.count, 1_029)
        XCTAssertEqual(largest[256].prefix(4), Data([1, 0, 0x40, 0x42]))
        XCTAssertEqual(largest.last, Data([4, 4, 0x40, 0x42, 0x40, 0x41]))
    }

    func testRoundTripsBoundariesOnOneStream() throws {
        XCTAssertTrue(StreetFrames.split(Data()).isEmpty)
        XCTAssertTrue(StreetFrames.split(bytes(16_451)).isEmpty)
        let decoder = StreetFrames()
        for size in [1, 15, 16, 17, 31, 32, 33, 127, 128, 255, 256, 4097, 16_448, 16_449, 16_450] {
            let message = bytes(size)
            let frames = StreetFrames.split(message)
            XCTAssertEqual(frames.count, (size + 15) / 16)
            for (i, frame) in frames.enumerated() {
                XCTAssertEqual(frame.count, 4 + min(16, size - i * 16))
                let result = try decoder.accept(frame)
                if i == frames.count - 1 { XCTAssertEqual(result, message) }
                else { XCTAssertNil(result) }
            }
        }
    }

    func testBadHeadersLengthsAndSequenceResetTheDecoder() throws {
        let decoder = StreetFrames()
        let valid = StreetFrames.split(bytes(33))
        func invalid(_ frame: Data) throws {
            XCTAssertThrowsError(try decoder.accept(frame)) { error in
                XCTAssertTrue(error is StreetFrames.Failure)
            }
            XCTAssertEqual(try decoder.accept(Data([0, 0, 0, 1, 0])), bytes(1))
        }
        for size in 0...4 { try invalid(bytes(size)) }
        try invalid(Data(count: 21))
        try invalid(Data([0, 0, 0, 0, 1]))
        try invalid(Data([0, 0, 0, 1, 1, 2]))
        try invalid(Data([0, 0, 0x40, 0x43]) + bytes(16))
        try invalid(Data([255, 255, 0, 1, 0]))
        try invalid(valid[0].prefix(19))
        try invalid(valid[1])
        for bad in [valid[0], valid[2], StreetFrames.split(bytes(34))[1], valid[1].prefix(18)] {
            XCTAssertNil(try decoder.accept(valid[0]))
            try invalid(bad)
            try invalid(valid[1])
        }
        XCTAssertNil(try decoder.accept(valid[0]))
        XCTAssertNil(try decoder.accept(valid[1]))
        try invalid(valid[2] + Data([0]))
    }

    func testPeersHaveSeparateStateAndNonzeroDataIndicesWork() throws {
        let a = StreetFrames(), b = StreetFrames()
        let message = (Data([255]) + bytes(17)).dropFirst()
        let frames = StreetFrames.split(message)
        XCTAssertNil(try a.accept((Data([255]) + frames[0]).dropFirst()))
        XCTAssertEqual(try b.accept(StreetFrames.split(bytes(5))[0]), bytes(5))
        XCTAssertEqual(try a.accept((Data([255]) + frames[1]).dropFirst()), bytes(17))
    }
}
