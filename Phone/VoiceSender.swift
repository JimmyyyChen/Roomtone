import CryptoKit
import Foundation
import Network
import Synchronization

final class VoiceSequence: Sendable {
    let counter = Atomic<UInt32>(0)
}

// Owned by one audio-send queue. The render thread only writes to AudioRing.
final class VoiceSender: @unchecked Sendable {
    private let connection: NWConnection
    private let key: SymmetricKey
    private let session: UInt64
    private var input: [Float]
    private var packet = [Int16](repeating: 0, count: RoomPacket.samplesPerPacket)
    private let sequence: VoiceSequence
    private var lastMeter = 0.0

    init(connection: NWConnection, key: SymmetricKey, session: UInt64, inputCount: Int, sequence: VoiceSequence) {
        self.connection = connection
        self.key = key
        self.session = session
        self.sequence = sequence
        input = .init(repeating: 0, count: inputCount)
    }

    func drain(_ ring: AudioRing) -> Double? {
        let inputCount = input.count
        if ring.available > inputCount * 4 {
            ring.discard(ring.available - inputCount * 2)
        }
        var peak: Float = 0
        var sent = false
        while ring.available >= inputCount {
            _ = input.withUnsafeMutableBufferPointer { buffer in
                ring.read(into: buffer.baseAddress!, count: inputCount)
            }
            let step = Double(inputCount) / Double(packet.count)
            for index in packet.indices {
                let position = Double(index) * step
                let first = Int(position)
                let fraction = Float(position - Double(first))
                let value = input[first] + fraction * (input[min(first + 1, inputCount - 1)] - input[first])
                let sample = value.isFinite ? min(max(value, -1), 1) : 0
                peak = max(peak, abs(sample))
                packet[index] = Int16(sample * Float(Int16.max))
            }
            let number = sequence.counter.wrappingAdd(1, ordering: .relaxed).newValue
            if let data = RoomPacket(.voice, session: session, sequence: number, samples: packet).seal(with: key) {
                connection.send(content: data, completion: .idempotent)
            }
            sent = true
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard sent, now - lastMeter >= 0.08 else { return nil }
        lastMeter = now
        return Double(peak)
    }
}
