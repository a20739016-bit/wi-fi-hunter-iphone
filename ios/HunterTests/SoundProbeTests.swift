import XCTest
import Foundation
@testable import Hunter

final class SoundProbeTests: XCTestCase {
    private let block = 1024

    /// A deterministic, windowed test burst with independent low-level microphone noise.
    /// Both the leading silence and the symbol boundaries can split a tap buffer.
    private func signal(_ code: Int, _ rate: Double, _ start: Int,
                        _ leftGain: Double, _ rightGain: Double,
                        noise: Double = 0.0005) -> ([Float], [Float]) {
        let frequencies = ProbePattern.tones(code)
        XCTAssertEqual(frequencies.count, 12)
        let chip = Int((rate * 0.010).rounded())
        let fade = Int((rate * 0.0015).rounded())
        let length = ((start + chip * 12 + block - 1) / block + 1) * block
        var left = [Float](repeating: 0, count: length)
        var right = left
        var state: Int64 = 18347
        func jitter() -> Double {
            state = (state * 16807) % 2147483647
            return noise * (Double(state) / 1073741824 - 1)
        }
        for i in 0..<length {
            let at = i - start
            var value = 0.0
            if at >= 0 && at < chip * 12 {
                let j = at % chip
                let edge = min(j, chip - 1 - j)
                let u = min(1.0, Double(edge) / Double(fade))
                let window = 0.5 * (1 - cos(Double.pi * u))
                let phase = 2 * Double.pi * frequencies[at / chip] * Double(j) / rate
                value = 0.1 * window * sin(phase)
            }
            left[i] = Float(leftGain * value + jitter())
            right[i] = Float(rightGain * value + jitter())
        }
        return (left, right)
    }

    private func decisions(_ code: Int, _ rate: Double, _ audio: ([Float], [Float])) -> [Int] {
        let detector = StereoProbe(code)
        let (left, right) = audio
        XCTAssertEqual(left.count, right.count)
        XCTAssertEqual(left.count % block, 0)
        var result = [Int]()
        for i in stride(from: 0, to: left.count, by: block) {
            let frames = i..<(i + block)
            let stamp = 80 + Double(i + block - 1) / rate
            if let decision = detector.consume(Array(left[frames]), Array(right[frames]), rate, stamp) {
                result.append(decision)
            }
        }
        return result
    }

    func testStereoLeftAndRightAtBothHardwareRates() {
        for rate in [44100.0, 48000.0] {
            for (code, offset) in [(72341, 37), (145233918, 781), (2147483646, 1927)] {
                let left = signal(code, rate, offset, 1, 0.4)
                let right = signal(code, rate, offset, 0.4, 1)
                XCTAssertEqual(decisions(code, rate, left), [-1], "left \(rate) Hz, offset \(offset)")
                XCTAssertEqual(decisions(code, rate, right), [1], "right \(rate) Hz, offset \(offset)")
            }
        }
    }

    func testBalancedDuplicatedMonoAndDeadChannelAreAmbiguous() {
        for rate in [44100.0, 48000.0] {
            let balanced = signal(567891, rate, 902, 1, 1)
            XCTAssertEqual(decisions(567891, rate, balanced), [0])
            XCTAssertEqual(decisions(567891, rate, (balanced.0, balanced.0)), [0])
            let dead = [Float](repeating: 0, count: balanced.0.count)
            XCTAssertEqual(decisions(567891, rate, (balanced.0, dead)), [0])
            XCTAssertEqual(decisions(567891, rate, (dead, balanced.1)), [0])
        }
    }

    func testSilenceNoiseAndAnotherCodeDoNotCountAsDetections() {
        let expected = 982617
        let other = 13579246
        XCTAssertNotEqual(ProbePattern.tones(expected), ProbePattern.tones(other))
        for rate in [44100.0, 48000.0] {
            let silence = signal(expected, rate, 219, 0, 0, noise: 0)
            XCTAssertTrue(decisions(expected, rate, silence).isEmpty)
            XCTAssertTrue(decisions(expected, rate, signal(expected, rate, 17, 0, 0)).isEmpty)
            XCTAssertTrue(decisions(expected, rate, signal(other, rate, 701, 1, 0.37)).isEmpty)
        }
    }

    func testInvalidAudioAndGapsDoNotJoinPartsOfABurst() {
        let detector = StereoProbe(1009)
        let bad = [Float](repeating: .nan, count: 6144)
        XCTAssertNil(detector.consume(bad, bad, 48000, 1))
        XCTAssertNil(detector.consume([1], [], 48000, 2))
        XCTAssertNil(detector.consume([0], [0], 8000, 3))
        XCTAssertNil(detector.consume([0], [0], .nan, 4))
        XCTAssertNil(detector.consume([0], [0], 48000, .infinity))
        let oversized = [Float](repeating: 0, count: 16385)
        XCTAssertNil(detector.consume(oversized, oversized, 48000, 5))
        let (l, r) = signal(1009, 48000, 0, 1, 0.4)
        XCTAssertNil(detector.consume(Array(l[0..<3072]), Array(r[0..<3072]), 48000, 10.0))
        XCTAssertNil(detector.consume(Array(l[3072..<6144]), Array(r[3072..<6144]), 48000, 10.4))
    }

    func testSinkArmsOnFirstBlockAndReturnsOneMatchingDecision() throws {
        let sink = ProbeSink()
        let silence = [Float](repeating: 0, count: block)
        sink.prepare(3019, 60)
        XCTAssertNil(sink.accept(silence, silence, 48000, 59.98))
        let ready = try XCTUnwrap(sink.accept(silence, silence, 48000, 60.02))
        XCTAssertEqual(ready.id, 3019)
        XCTAssertNil(ready.side)
        let (l, r) = signal(3019, 48000, 719, 0.4, 1)
        var detections = 0
        for i in stride(from: 0, to: l.count, by: block) {
            let span = i..<(i + block)
            let stamp = 60.02 + Double(i + block) / 48000
            if let hit = sink.accept(Array(l[span]), Array(r[span]), 48000, stamp) {
                XCTAssertEqual(hit.id, 3019)
                XCTAssertEqual(hit.side, 1)
                detections += 1
            }
        }
        XCTAssertEqual(detections, 1)
        XCTAssertNil(sink.accept(l, r, 48000, 60.4))
        sink.prepare(2042, 64)
        XCTAssertNil(sink.accept(silence, silence, 48000, 66.2))
    }

    private func attempt(_ probe: SoundProbe, _ seq: Int, _ code: Int, _ t: Double,
                         _ side: Int, _ heading: Double?, _ expectedHeading: Int) {
        XCTAssertEqual(probe.offer("H,\(seq),\(code)", t), code)
        XCTAssertEqual(probe.arm(code, t + 0.1), "R,\(seq),\(code)")
        XCTAssertEqual(probe.detect(code, side, heading, t + 0.4),
                       "D,\(seq),\(code),\(side),\(expectedHeading)")
    }

    func testTwoAttemptsSwitchingSidesAndBalancedSignal() {
        let probe = SoundProbe()
        attempt(probe, 1, 1201, 10, -1, nil, -1)
        XCTAssertEqual(probe.count(10.5), 1)
        XCTAssertNil(probe.side(10.5))
        attempt(probe, 2, 1202, 12, -1, -45, 3150)
        XCTAssertEqual(probe.count(12.5), 2)
        XCTAssertEqual(probe.side(12.5), -1)
        attempt(probe, 3, 1203, 14, 1, 370, 100)
        XCTAssertEqual(probe.count(14.5), 1)
        XCTAssertNil(probe.side(14.5))
        attempt(probe, 4, 1204, 16, 1, .nan, -1)
        XCTAssertEqual(probe.side(16.5), 1)
        attempt(probe, 5, 1205, 18, 0, 0, 0)
        XCTAssertEqual(probe.count(18.5), 0)
        XCTAssertNil(probe.side(18.5))
    }

    func testMalformedMessagesAndDuplicateResponses() {
        let p = SoundProbe()
        for bad in ["", "H", "H,1", "H,1,", "H,0,9", "H,-2,9", "H,100001,7",
                    "H,1,0", "H,1,-1", "H,1,2147483647", "H,1,24,1", "H,a,2",
                    "H,1,abc", "H,1," + String(repeating: "0", count: 36) + "7",
                    "X", "R,1,7", "D,1,7,1,0"] {
            XCTAssertNil(p.offer(bad, 10), bad)
        }
        XCTAssertNil(p.offer("H,1,7", .nan))
        XCTAssertEqual(p.offer("H,1,7", 10), 7)
        XCTAssertNil(p.detect(7, 1, nil, 10.1))
        XCTAssertNil(p.arm(8, 10.1))
        XCTAssertNil(p.arm(7, 9.9))
        XCTAssertEqual(p.arm(7, 10.1), "R,1,7")
        XCTAssertNil(p.arm(7, 10.2))
        XCTAssertNil(p.detect(8, 1, nil, 10.3))
        XCTAssertNil(p.detect(7, 2, nil, 10.3))
        XCTAssertNil(p.detect(7, -2, nil, 10.3))
        XCTAssertNil(p.detect(7, 1, nil, .infinity))
        XCTAssertEqual(p.detect(7, 1, 90, 10.4), "D,1,7,1,900")
        XCTAssertNil(p.detect(7, 1, 90, 10.5))
        XCTAssertEqual(p.count(10.5), 1)
        XCTAssertNil(p.offer("H,2,8", 11.99))
        XCTAssertNil(p.offer("H,1,8", 12))
        XCTAssertNil(p.offer("H,2,7", 12))
        XCTAssertNil(p.side(12))
    }

    func testDeadlinesAndMissedAttemptsBreakConfirmation() {
        let p = SoundProbe()
        attempt(p, 1, 11, 0, 1, nil, -1)
        XCTAssertEqual(p.offer("H,2,12", 2), 12)
        XCTAssertNil(p.arm(12, 3.16))
        XCTAssertEqual(p.offer("H,3,13", 4), 13)
        XCTAssertEqual(p.hits, 0)
        XCTAssertEqual(p.arm(13, 4.2), "R,3,13")
        XCTAssertNil(p.detect(13, 1, 0, 6.16))
        attempt(p, 4, 14, 6.5, 1, nil, -1)
        XCTAssertNil(p.side(7))
        attempt(p, 5, 15, 8.5, 1, nil, -1)
        XCTAssertEqual(p.side(9), 1)
        XCTAssertNil(p.side(13.1))
        XCTAssertEqual(p.count(13.1), 0)
        attempt(p, 6, 16, 14, 1, nil, -1)
        XCTAssertEqual(p.count(14.5), 1)
        XCTAssertNil(p.side(14.5))
    }

    func testS5ExchangeAndWithdrawalOverVerifiedLink() throws {
        let phone = RadarLink()
        let speaker = RadarLink()
        let p = SoundProbe()
        speaker.begin(1, "A")
        phone.receive(speaker.frame(1), 1)
        XCTAssertNil(speaker.packet("S5", Data("H,1,88".utf8), 1))
        phone.begin(2, "I")
        speaker.receive(phone.frame(2), 2)
        phone.receive(speaker.frame(2), 2)
        func send(_ line: String, _ from: RadarLink, _ to: RadarLink, _ time: Double) throws -> String {
            let data = try XCTUnwrap(from.packet("S5", Data(line.utf8), time))
            let wire = String(decoding: data, as: UTF8.self)
            XCTAssertNil(from.decode(wire, time))
            let packet = try XCTUnwrap(to.decode(wire, time))
            XCTAssertEqual(packet.0, "S5")
            return String(decoding: packet.1, as: UTF8.self)
        }
        for i in 1...2 {
            let t = Double(i * 2)
            let offer = try send("H,\(i),\(87+i)", speaker, phone, t)
            let n = try XCTUnwrap(p.offer(offer, t))
            let ready = try XCTUnwrap(p.arm(n, t+0.1))
            XCTAssertEqual(try send(ready, phone, speaker, t+0.1), "R,\(i),\(n)")
            let reply = try XCTUnwrap(p.detect(n, -1, 180, t+0.5))
            XCTAssertEqual(try send(reply, phone, speaker, t+0.5), "D,\(i),\(n),-1,1800")
        }
        XCTAssertEqual(p.side(4.6), -1)
        let close = try send("X", speaker, phone, 4.7)
        XCTAssertEqual(close, "X")
        // MeetingRadar handles X outside the H parser and calls clear on its receiver.
        if close == "X" { p.clear() }
        XCTAssertEqual(p.hits, 0)
        XCTAssertNil(p.side(4.7))
        XCTAssertNil(p.offer("H,2,89", 6))
        XCTAssertEqual(p.offer("H,3,90", 6), 90)
        XCTAssertNotNil(p.arm(90, 6.1))
        p.clear()
        XCTAssertNil(p.detect(90, -1, 180, 6.2))
        speaker.disable()
        phone.receive(speaker.frame(6.3), 6.3)
        XCTAssertNil(phone.packet("S5", Data("R,3,90".utf8), 6.4))
    }
}
