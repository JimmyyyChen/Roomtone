import AVFoundation
import Foundation
import Synchronization

// The live voice path. The direct voice always reaches the room at full level; echo and
// reverb are separate returns mixed in beside it, so adding effects never thins the voice.
//
//   each mic → its own buffer → cleanup → compressor → limiter → gate ─┐
//   (up to four, one lane each)                                        ├→ mix → stereo double → EQ ─┬──→ voice bus → out
//                                                              ├→ echo   → return ↗
//                                                              └→ reverb → return ↗
//
// Each return is Effect amount × that effect's level, so Effect amount turns the whole sound up or down.
final class HostAudio {
    static let micGain: Float = 4

    /// One lane per mic number, so a phone on a bumpy connection never stalls the others.
    let lanes = (0..<RoomWelcome.maxMics).map { _ in MicLane() }
    private let engine = AVAudioEngine()
    private let widener = VocalWidener()
    private let vocalEQ = AVAudioUnitEQ(numberOfBands: 4)
    private let echo = AVAudioUnitDelay()
    private let reverb = AVAudioUnitReverb()
    private let echoReturn = AVAudioMixerNode()
    private let reverbReturn = AVAudioMixerNode()
    private let voiceBus = AVAudioMixerNode()
    private let source: AVAudioSourceNode
    private var preset = VoicePreset.ktv
    private var effectAmount = MixerControl.effect.defaultLevel
    private var echoLevel = MixerControl.echo.defaultLevel
    private var reverbLevel = MixerControl.reverb.defaultLevel

    init() {
        let lanes = self.lanes
        let widener = self.widener
        let format = AVAudioFormat(standardFormatWithSampleRate: RoomPacket.sampleRate, channels: 2)!
        // With several mics singing at once, each comes down a little so together they don't crowd the mix.
        var blend: Float = 1
        source = AVAudioSourceNode(format: format) { isSilence, _, frameCount, audio in
            let buffers = UnsafeMutableAudioBufferListPointer(audio)
            guard let output = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return 0 }
            let frames = Int(frameCount)
            output.update(repeating: 0, count: frames)
            var receiving = 0
            for lane in lanes where lane.ring.enabled.load(ordering: .acquiring) { receiving += 1 }
            var singing = 0
            for lane in lanes {
                // Every lane runs, so one that went quiet lets its buffer go and resets.
                guard lane.render(frames, gated: receiving > 1) else { continue }
                if lane.singing { singing += 1 }
                let count = min(frames, MicLane.maxFrames)
                for index in 0..<count { output[index] += lane.buffer[index] }
            }
            if receiving > 1 || blend < 1 {
                let wanted = 1 / Float(max(1, singing)).squareRoot()
                for index in 0..<frames {
                    blend += 0.0004 * (wanted - blend)
                    output[index] = Self.limit(output[index] * blend)
                }
            }
            let right = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
            let hasSignal = widener.process(output, right, count: frames)
            for buffer in buffers.dropFirst(2) {
                buffer.mData?.assumingMemoryBound(to: Float.self).update(from: output, count: frames)
            }
            isSilence.pointee = ObjCBool(!hasSignal)
            return 0
        }

        let bands = vocalEQ.bands
        bands[0].filterType = .highPass
        bands[0].frequency = 95
        bands[1].filterType = .parametric
        bands[1].frequency = 350
        bands[1].bandwidth = 1.3
        bands[2].filterType = .parametric
        bands[2].frequency = 3000
        bands[2].bandwidth = 1.8
        bands[3].filterType = .highShelf
        bands[3].frequency = 10_000
        for band in bands { band.bypass = false }

        echo.wetDryMix = 100
        reverb.wetDryMix = 100

        engine.attach(source)
        engine.attach(vocalEQ)
        engine.attach(echo)
        engine.attach(reverb)
        engine.attach(echoReturn)
        engine.attach(reverbReturn)
        engine.attach(voiceBus)
        engine.connect(source, to: vocalEQ, format: format)
        engine.connect(vocalEQ, to: [
            AVAudioConnectionPoint(node: voiceBus, bus: 0),
            AVAudioConnectionPoint(node: echo, bus: 0),
            AVAudioConnectionPoint(node: reverb, bus: 0),
        ], fromBus: 0, format: format)
        engine.connect(echo, to: echoReturn, format: format)
        engine.connect(echoReturn, to: voiceBus, fromBus: 0, toBus: 1, format: format)
        engine.connect(reverb, to: reverbReturn, format: format)
        engine.connect(reverbReturn, to: voiceBus, fromBus: 0, toBus: 2, format: format)
        engine.connect(voiceBus, to: engine.mainMixerNode, format: format)
        setVolume(MixerControl.mic.defaultLevel)
        setPreset(preset)
    }

    func start() throws {
        if !engine.isRunning {
            Self.useSmallOutputBuffer(engine)
            try engine.start()
        }
    }

    /// Asks the speakers for 128-frame buffers (about 2.7 ms) instead of the usual 512, so the voice comes out sooner.
    private static func useSmallOutputBuffer(_ engine: AVAudioEngine) {
        guard let unit = engine.outputNode.audioUnit else { return }
        var frames: UInt32 = 128
        AudioUnitSetProperty(unit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0,
                             &frames, UInt32(MemoryLayout<UInt32>.size))
    }

    var isRunning: Bool { engine.isRunning }

    static func amplify(_ sample: Float) -> Float {
        limit(sample * micGain)
    }

    // Rounds off strong peaks smoothly. Samples below 0.5 pass unchanged.
    static func limit(_ sample: Float) -> Float {
        let magnitude = abs(sample)
        guard magnitude > 0.5 else { return sample }
        let excess = magnitude - 0.5
        let limited = 0.5 + excess / (1 + 2.5 * excess)
        return sample < 0 ? -limited : limited
    }

    func setVolume(_ value: Double) {
        voiceBus.outputVolume = Float(value)
    }

    func setVocalNoiseReduction(_ value: Double) {
        for lane in lanes { lane.noise.setStrength(value) }
    }

    func setEffectAmount(_ value: Double) {
        effectAmount = min(max(value, 0), 1)
        updateReturns()
    }

    func setEchoMix(_ value: Double) {
        echoLevel = min(max(value, 0), 1)
        updateReturns()
    }

    func setReverbMix(_ value: Double) {
        reverbLevel = min(max(value, 0), 1)
        updateReturns()
    }

    func setPreset(_ preset: VoicePreset) {
        self.preset = preset
        let sound = preset.sound
        reverb.loadFactoryPreset(sound.reverb)
        reverb.wetDryMix = 100
        echo.delayTime = sound.echoTime
        echo.feedback = sound.echoFeedback
        echo.lowPassCutoff = sound.echoLowPass
        let bands = vocalEQ.bands
        bands[1].gain = sound.boxDB
        bands[2].gain = sound.presenceDB
        bands[3].gain = sound.airDB
        widener.setAmount(sound.width)
        updateReturns()
    }

    private func updateReturns() {
        echoReturn.outputVolume = Float(effectAmount * echoLevel)
        reverbReturn.outputVolume = Float(effectAmount * reverbLevel)
    }
}

// What each sound does to the voice. How much echo and reverb it starts with is in VoicePreset.
extension VoicePreset {
    struct Sound {
        let reverb: AVAudioUnitReverbPreset
        let echoTime: TimeInterval
        let echoFeedback: Float // Percent.
        let echoLowPass: Float // Hz.
        let boxDB: Float // 350 Hz.
        let presenceDB: Float // 3 kHz.
        let airDB: Float // 10 kHz and up.
        let width: Float // Level of the stereo double.
    }

    var sound: Sound {
        switch self {
        case .ktv:
            Sound(reverb: .mediumHall, echoTime: 0.185, echoFeedback: 32, echoLowPass: 4300,
                  boxDB: -2.5, presenceDB: 1.5, airDB: 0, width: 0.22)
        case .studio:
            Sound(reverb: .plate, echoTime: 0.11, echoFeedback: 12, echoLowPass: 6000,
                  boxDB: -3, presenceDB: 2.5, airDB: 3, width: 0.12)
        case .concert:
            Sound(reverb: .largeHall, echoTime: 0.26, echoFeedback: 38, echoLowPass: 3800,
                  boxDB: -2, presenceDB: 2, airDB: 1.5, width: 0.32)
        case .shower:
            Sound(reverb: .smallRoom, echoTime: 0.06, echoFeedback: 18, echoLowPass: 5000,
                  boxDB: 1, presenceDB: 1, airDB: 2, width: 0.15)
        case .church:
            Sound(reverb: .cathedral, echoTime: 0.34, echoFeedback: 30, echoLowPass: 3000,
                  boxDB: -2, presenceDB: 1, airDB: 1, width: 0.3)
        }
    }
}

// Evens out the boosted mic level before the peak limiter, so loud notes keep their tone
// instead of being flattened by the limiter. Only the render thread uses an instance.
struct VocalCompressor {
    static let thresholdDB: Float = -12
    static let ratio: Float = 3
    static let kneeDB: Float = 6
    static let makeupDB: Float = 2

    private let attack = Self.smoothing(seconds: 0.004)
    private let release = Self.smoothing(seconds: 0.14)
    // The level detector ignores rumble below about 120 Hz.
    private let detectorLowCut = 1 / (1 + 2 * Float.pi * 120 / Float(RoomPacket.sampleRate))
    private var envelope: Float = 0
    private var lastInput: Float = 0
    private var lowCut: Float = 0

    static func gainDB(atLevelDB level: Float) -> Float {
        let over = level - thresholdDB
        let slope = 1 / ratio - 1
        let reduction: Float
        if 2 * over <= -kneeDB {
            reduction = 0
        } else if 2 * over >= kneeDB {
            reduction = slope * over
        } else {
            let into = over + kneeDB / 2
            reduction = slope * into * into / (2 * kneeDB)
        }
        return reduction + makeupDB
    }

    mutating func process(_ sample: Float) -> Float {
        lowCut = detectorLowCut * (lowCut + sample - lastInput)
        lastInput = sample
        let level = abs(lowCut)
        envelope += (level > envelope ? attack : release) * (level - envelope)
        let levelDB = 20 * log10(max(envelope, 1e-5))
        return sample * pow(10, Self.gainDB(atLevelDB: levelDB) / 20)
    }

    mutating func reset() {
        envelope = 0
        lastInput = 0
        lowCut = 0
    }

    private static func smoothing(seconds: Float) -> Float {
        1 - exp(-1 / (seconds * Float(RoomPacket.sampleRate)))
    }
}

// Adds two quiet copies of the voice, about 14 and 21 ms late and drifting by a few cents,
// one on each side. The voice itself stays centered; the copies make it sound wider.
// Only the render thread processes audio; the amount is shared with the mixer UI.
final class VocalWidener: @unchecked Sendable {
    private static let size = 2048
    private static let mask = size - 1
    private static let sampleRate = Float(RoomPacket.sampleRate)
    private static let leftDelay = 0.014 * sampleRate
    private static let rightDelay = 0.021 * sampleRate
    private static let drift = 0.0016 * sampleRate
    private static let leftStep = 2 * Float.pi * 0.43 / sampleRate
    private static let rightStep = 2 * Float.pi * 0.37 / sampleRate

    private let amountPermille = Atomic<Int>(0)
    private let history: UnsafeMutablePointer<Float>
    private var written = 0
    private var leftPhase: Float = 0
    private var rightPhase: Float = 1.7
    private var level: Float = 0

    init() {
        history = .allocate(capacity: Self.size)
        history.initialize(repeating: 0, count: Self.size)
    }

    deinit {
        history.deinitialize(count: Self.size)
        history.deallocate()
    }

    func setAmount(_ value: Float) {
        let bounded = value.isFinite ? min(max(value, 0), 1) : 0
        amountPermille.store(Int((bounded * 1000).rounded()), ordering: .relaxed)
    }

    // Reads the mono voice from left and writes the stereo result in place.
    // Returns whether any output sample is nonzero.
    func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, count: Int) -> Bool {
        let target = Float(amountPermille.load(ordering: .relaxed)) / 1000
        var hasSignal = false
        for index in 0..<count {
            let voice = left[index]
            written = (written + 1) & Self.mask
            history[written] = voice
            level += 0.0005 * (target - level)
            let leftCopy = read(Self.leftDelay + Self.drift * sin(leftPhase))
            let rightCopy = read(Self.rightDelay + Self.drift * sin(rightPhase))
            leftPhase += Self.leftStep
            if leftPhase > 2 * .pi { leftPhase -= 2 * .pi }
            rightPhase += Self.rightStep
            if rightPhase > 2 * .pi { rightPhase -= 2 * .pi }
            if let right {
                left[index] = voice + level * leftCopy
                right[index] = voice + level * rightCopy
                hasSignal = hasSignal || left[index] != 0 || right[index] != 0
            } else {
                left[index] = voice + level * 0.5 * (leftCopy + rightCopy)
                hasSignal = hasSignal || left[index] != 0
            }
        }
        return hasSignal
    }

    private func read(_ delay: Float) -> Float {
        let whole = Int(delay)
        let fraction = delay - Float(whole)
        let newer = history[(written - whole) & Self.mask]
        let older = history[(written - whole - 1) & Self.mask]
        return newer + fraction * (older - newer)
    }
}

/// One mic's way in: its own buffer that holds as little as its Wi‑Fi allows (at least 10 ms, more after a gap,
/// less again after a calm stretch), its own cleanup and compressor, and a gate that turns it down while it's
/// quiet and another mic is singing, so two phones don't pick up the room twice.
/// The ring and the noise reducer's strength are shared; everything else belongs to the render thread.
final class MicLane: @unchecked Sendable {
    static let maxFrames = 4096
    let ring = AudioRing()
    let noise = VocalNoiseReducer()
    /// This lane's sound for the current render pass.
    let buffer = UnsafeMutablePointer<Float>.allocate(capacity: MicLane.maxFrames)
    /// Someone is singing into this mic, give or take half a second.
    private(set) var singing = false

    private static let packet = RoomPacket.voiceSamples
    private static let fade = 64
    private let held = UnsafeMutablePointer<Float>.allocate(capacity: MicLane.fade)
    private var compressor = VocalCompressor()
    private var primed = false
    private var wasReceiving = false
    private var target = MicLane.packet * 3
    private var lowest = Int.max
    private var heard = 0
    private var calm = 0
    private var trim = 0
    private var rising = 0
    private var level: Float = 0
    private var gate: Float = 1
    private static let levelFall = exp(-1 / (0.45 * Float(RoomPacket.sampleRate)))
    private static let gateStep: Float = 1 / (0.03 * Float(RoomPacket.sampleRate))

    init() {
        buffer.initialize(repeating: 0, count: Self.maxFrames)
        held.initialize(repeating: 0, count: Self.fade)
    }

    /// Fills `buffer` with this mic's next `frames`. False when it has nothing to add.
    func render(_ requested: Int, gated: Bool) -> Bool {
        let frames = min(requested, Self.maxFrames)
        let packet = Self.packet, fade = Self.fade
        let receiving = ring.enabled.load(ordering: .acquiring)
        if !receiving {
            ring.discard(ring.available)
            primed = false
            trim = 0
            if wasReceiving {
                noise.reset()
                compressor.reset()
                level = 0
                gate = 1
                singing = false
            }
            wasReceiving = false
            return false
        }
        wasReceiving = true
        if !primed, ring.available >= target {
            primed = true
            rising = fade
        }
        // More than three packets past the target: drop back to it.
        if ring.available > target + packet * 3 { trim = max(trim, ring.available - target) }
        if primed { lowest = min(lowest, ring.available) }
        var read = 0
        if primed {
            if trim > fade, ring.available >= trim + frames {
                // Skip ahead, crossfading from where it was into where it lands.
                _ = ring.read(into: held, count: fade)
                ring.discard(trim - fade)
                read = ring.read(into: buffer, count: frames)
                let blend = min(fade, read)
                for index in 0..<blend {
                    let weight = Float(index + 1) / Float(blend + 1)
                    buffer[index] = held[index] * (1 - weight) + buffer[index] * weight
                }
                trim = 0
            } else {
                if trim <= fade { trim = 0 }
                read = ring.read(into: buffer, count: frames)
            }
        }
        if rising > 0 {
            // Fade in after a start or a gap.
            let count = min(rising, read)
            for index in 0..<count { buffer[index] *= Float(fade - rising + index + 1) / Float(fade) }
            rising -= count
        }
        if read < frames {
            // Ran dry: fade out what's left instead of cutting to silence.
            let tail = min(32, read)
            for index in 0..<tail { buffer[read - tail + index] *= Float(tail - index) / Float(tail + 1) }
            buffer.advanced(by: read).update(repeating: 0, count: frames - read)
            if primed {
                // The Wi‑Fi is bumpier than the target allowed for.
                target = min(target + packet * 2, packet * 8)
                calm = 0
            }
            primed = false
        }
        heard += frames
        if heard >= Int(RoomPacket.sampleRate / 2) {
            // Every half second: if sound never dipped below the target, the extra is only delay.
            let keep = max(frames + packet / 2, target)
            if lowest != .max, lowest > keep + fade { trim = max(trim, lowest - keep) }
            calm += 1
            if calm >= 20 {
                target = max(packet * 2, target - packet / 2)
                calm = 0
            }
            heard = 0
            lowest = .max
        }
        _ = noise.process(buffer, count: frames)
        for index in 0..<frames {
            let sample = HostAudio.limit(compressor.process(buffer[index] * HostAudio.micGain))
            level = max(abs(sample), level * Self.levelFall)
            // Quiet while another mic is on: down to about a quarter, smoothly.
            let wanted: Float = !gated || level > 0.03 ? 1 : 0.25
            gate += max(-Self.gateStep, min(Self.gateStep, wanted - gate))
            buffer[index] = sample * gate
        }
        singing = level > 0.03
        return true
    }
}
