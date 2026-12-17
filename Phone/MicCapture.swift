import AVFAudio
import Foundation

final class MicCapture {
    let ring = AudioRing()
    let framesPerPacket: Int
    /// Rung from the audio thread each time new sound is in the ring, so it goes out right away.
    let arrived: DispatchSourceUserDataAdd
    private let engine = AVAudioEngine()
    private let sink: AVAudioSinkNode
    private var active = false

    init(sendQueue: DispatchQueue) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement)
        try session.setPreferredSampleRate(RoomPacket.sampleRate)
        try session.setPreferredIOBufferDuration(0.005)
        try session.setActive(true)

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        // 5 ms of sound per packet.
        let frameCount = Int((format.sampleRate / 200).rounded())
        guard format.channelCount > 0, format.commonFormat == .pcmFormatFloat32,
              frameCount > 0, frameCount <= 1920 else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw CaptureError.inputUnavailable
        }
        framesPerPacket = frameCount
        let arrived = DispatchSource.makeUserDataAddSource(queue: sendQueue)
        self.arrived = arrived
        let stride = format.isInterleaved ? Int(format.channelCount) : 1
        sink = AVAudioSinkNode { [ring] _, frames, input in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let samples = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return 0 }
            ring.write(samples, count: Int(frames), sampleStride: stride)
            // Lock-free: wakes the send queue without waiting on it.
            arrived.add(data: 1)
            return 0
        }
        engine.attach(sink)
        engine.connect(input, to: sink, format: format)

        do {
            try engine.start()
            active = true
        } catch {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw error
        }
    }

    deinit { stop() }

    func stop() {
        guard active else { return }
        active = false
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    enum CaptureError: LocalizedError {
        case inputUnavailable
        var errorDescription: String? { tr("無法使用 iPhone 的麥克風。", "The iPhone microphone is unavailable.") }
    }
}
