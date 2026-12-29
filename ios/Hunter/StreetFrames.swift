import Foundation

/// One FIFO per live peer. Snapshot the tail after emitting CHAT, so later
/// RSSI, heartbeats or another CHAT cannot move this message's finish line.
/// A local write completion is not an application-level acknowledgement.
final class StreetWriteProgress {
    private var submitted: UInt64 = 0
    private(set) var completed: UInt64 = 0

    func enqueue() { submitted += 1 }
    func advance() { if completed < submitted { completed += 1 } }

    func capture() -> () -> Bool {
        let target = submitted
        return { [weak self] in
            guard let self else { return false }
            return self.completed >= target
        }
    }
}

/// One decoder per peer and ordered GATT stream. Discard it on disconnection.
/// Wire format: [zero-based index: u16 BE][message bytes: u16 BE][payload].
/// Every non-final chunk is exactly 16 bytes, for a 20-byte ATT value.
final class StreetFrames {
    enum Failure: Error { case invalidFrame }
    private static let header = 4
    private static let chunk = 16
    private static let maxMessage = 16_450

    static func split(_ message: Data) -> [Data] {
        let size = message.count
        guard (1...maxMessage).contains(size) else { return [] }
        var frames: [Data] = []
        frames.reserveCapacity((size + chunk - 1) / chunk)
        for offset in stride(from: 0, to: size, by: chunk) {
            let index = offset / chunk
            let count = min(chunk, size - offset)
            var frame = Data([UInt8(index >> 8), UInt8(index & 255),
                              UInt8(size >> 8), UInt8(size & 255)])
            let start = message.startIndex + offset
            frame.append(contentsOf: message[start..<(start + count)])
            frames.append(frame)
        }
        return frames
    }

    private var pending = Data()
    private var expectedSize = 0

    func accept(_ frame: Data) throws -> Data? {
        guard frame.count > Self.header, frame.count <= Self.header + Self.chunk else {
            return try reject()
        }
        let start = frame.startIndex
        let index = Int(frame[start]) << 8 | Int(frame[start + 1])
        let size = Int(frame[start + 2]) << 8 | Int(frame[start + 3])
        let offset = index * Self.chunk
        guard (1...Self.maxMessage).contains(size), offset == pending.count, offset < size,
              expectedSize == 0 || expectedSize == size,
              frame.count == Self.header + min(Self.chunk, size - offset) else {
            return try reject()
        }
        if pending.isEmpty {
            expectedSize = size
            pending.reserveCapacity(size)
        }
        pending.append(contentsOf: frame.dropFirst(Self.header))
        guard pending.count == size else { return nil }
        let message = pending
        pending = Data()
        expectedSize = 0
        return message
    }

    private func reject() throws -> Data? {
        pending = Data()
        expectedSize = 0
        throw Failure.invalidFrame
    }
}
