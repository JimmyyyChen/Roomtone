import Synchronization

// The input and analysis buffers are owned by the 48 kHz render thread.
// Only the strength is shared with the mixer UI.
final class VocalNoiseReducer: @unchecked Sendable {
    private static let clickWindow = 48
    private static let clickContext = 24
    private static let clickHop = 24
    static let latencyFrames = clickWindow + clickContext
    private static let bufferMask = 255

    private static let decimation = 8
    private static let voicingWindow = 96
    private static let voicingHop = 48
    private static let longestPeriod = 88
    private static let tailHold = 30 // 240 ms

    private let strengthPercent = Atomic<Int>(Int(MixerControl.noiseReduction.defaultPercent))
    private var input = [Float](repeating: 0, count: VocalNoiseReducer.bufferMask + 1)
    private var repaired = [Float](repeating: 0, count: VocalNoiseReducer.bufferMask + 1)
    private var repairMix = [Float](repeating: 0, count: VocalNoiseReducer.bufferMask + 1)
    private var framesWritten = 0

    private var voicingHistory = [Float](repeating: 0, count: VocalNoiseReducer.bufferMask + 1)
    private var analysisFrames = 0
    private var averageSum: Float = 0
    private var averageCount = 0
    private var priorAverage: Float = 0
    private var filteredAverage: Float = 0
    private var recentVoiceLevel: Float = 0.035
    private var tailHops = 0
    private var breathLikelihood: Float = 0
    private var peakEnvelope: Float = 0
    private var gain: Float = 1

    func setStrength(_ value: Double) {
        let bounded = value.isFinite ? min(max(value, 0), 1) : 0
        strengthPercent.store(Int((bounded * 100).rounded()), ordering: .relaxed)
    }

    // The counters invalidate the old samples without clearing buffers on the audio thread.
    func reset() {
        framesWritten = 0
        analysisFrames = 0
        averageSum = 0
        averageCount = 0
        priorAverage = 0
        filteredAverage = 0
        recentVoiceLevel = 0.035
        tailHops = 0
        breathLikelihood = 0
        peakEnvelope = 0
        gain = 1
    }

    func process(_ samples: UnsafeMutablePointer<Float>, count: Int) -> Bool {
        let strength = Float(strengthPercent.load(ordering: .relaxed)) / 100
        var hasSignal = false
        for index in 0..<count {
            let sample = repairClick(on: samples[index], strength: strength)
            observe(sample)
            peakEnvelope = max(abs(sample), peakEnvelope * 0.997)
            // Give an arriving syllable priority over the previous quiet interval.
            let likelihood = peakEnvelope > max(0.018, recentVoiceLevel * 2.2) ? 0 : breathLikelihood
            let target = 1 - 0.64 * strength * likelihood
            let speed: Float = target > gain ? 0.007 : 0.00065
            gain += speed * (target - gain)
            let cleaned = strength == 0 ? sample : sample * gain
            samples[index] = cleaned
            hasSignal = hasSignal || cleaned != 0
        }
        return hasSignal
    }

    private func repairClick(on sample: Float, strength: Float) -> Float {
        let slot = framesWritten & Self.bufferMask
        input[slot] = sample
        repaired[slot] = sample
        repairMix[slot] = 0
        framesWritten += 1

        let windowSize = Self.clickWindow + 2 * Self.clickContext
        if strength > 0, framesWritten >= windowSize, framesWritten % Self.clickHop == 0 {
            repairIsolatedTransient(at: framesWritten - Self.latencyFrames, strength: strength)
        }
        guard framesWritten > Self.latencyFrames else { return 0 }
        return repaired[(framesWritten - Self.latencyFrames - 1) & Self.bufferMask]
    }

    private struct WindowEnergy {
        var power: Float = 0
        var highFrequencyPower: Float = 0
        var peak: Float = 0
    }

    private func measure(from start: Int, count: Int) -> WindowEnergy {
        var result = WindowEnergy()
        var previous = input[start & Self.bufferMask]
        for offset in 0..<count {
            let value = input[(start + offset) & Self.bufferMask]
            let difference = value - previous
            result.power += value * value
            result.highFrequencyPower += difference * difference
            result.peak = max(result.peak, abs(value))
            previous = value
        }
        result.power /= Float(count)
        result.highFrequencyPower /= Float(count - 1)
        return result
    }

    private func repairIsolatedTransient(at start: Int, strength: Float) {
        let middle = measure(from: start, count: Self.clickWindow)
        guard middle.peak > 0.012, middle.highFrequencyPower > middle.power * 0.30 else { return }
        let end = start + Self.clickWindow
        let before = measure(from: start - Self.clickContext, count: Self.clickContext)
        let after = measure(from: end, count: Self.clickContext)
        let nearbyHighs = max(before.highFrequencyPower, after.highFrequencyPower, 0.00000020)
        guard middle.highFrequencyPower > 8 * nearbyHighs,
              middle.power > 3 * max(before.power, after.power),
              middle.peak > 1.8 * max(before.peak, after.peak) else { return }

        // Feather the repair at both edges. Overlapping windows use the stronger repair once.
        let left = input[(start - 1) & Self.bufferMask]
        let right = input[end & Self.bufferMask]
        for index in 0..<Self.clickWindow {
            let slot = (start + index) & Self.bufferMask
            let distanceFromEdge = min(index + 1, Self.clickWindow - index)
            let mix = 0.84 * strength * min(1, Float(distanceFromEdge) / 7)
            guard mix > repairMix[slot] else { continue }
            let fraction = Float(index + 1) / Float(Self.clickWindow + 1)
            let interpolated = left + fraction * (right - left)
            repaired[slot] = input[slot] + mix * (interpolated - input[slot])
            repairMix[slot] = mix
        }
    }

    private func observe(_ sample: Float) {
        averageSum += sample
        averageCount += 1
        guard averageCount == Self.decimation else { return }
        let average = averageSum / Float(Self.decimation)
        averageSum = 0
        averageCount = 0
        filteredAverage = average - priorAverage + 0.96 * filteredAverage
        priorAverage = average
        voicingHistory[analysisFrames & Self.bufferMask] = filteredAverage
        analysisFrames += 1
        if analysisFrames >= Self.voicingWindow + Self.longestPeriod,
           analysisFrames % Self.voicingHop == 0 {
            updateBreathLikelihood()
        }
    }

    private func updateBreathLikelihood() {
        let start = analysisFrames - Self.voicingWindow
        var power: Float = 0
        for index in start..<analysisFrames {
            let sample = voicingHistory[index & Self.bufferMask]
            power += sample * sample
        }
        let level = (power / Float(Self.voicingWindow)).squareRoot()
        let periodicity = level > 0.00025 ? bestPeriodicity(from: start, power: power) : 0
        if periodicity >= 0.55 {
            tailHops = Self.tailHold
            recentVoiceLevel = max(level, recentVoiceLevel * 0.985)
            breathLikelihood = 0
        } else if tailHops > 0 {
            tailHops -= 1
            breathLikelihood = 0
        } else {
            recentVoiceLevel = max(0.018, recentVoiceLevel * 0.998)
            let ceiling = max(0.020, recentVoiceLevel * 0.82)
            let quietness = min(max((ceiling - level) / (ceiling * 0.58), 0), 1)
            let noiseWeight = min(max((0.55 - periodicity) / 0.38, 0), 1)
            breathLikelihood = level > 0.00025 ? quietness * noiseWeight : 0
        }
    }

    private func bestPeriodicity(from start: Int, power: Float) -> Float {
        // Compare overlapping periods at 6 kHz, low enough to check live without a spectral buffer.
        var strongest: Float = 0
        for lag in 5...Self.longestPeriod {
            var product: Float = 0
            var priorPower: Float = 0
            for index in start..<analysisFrames {
                let current = voicingHistory[index & Self.bufferMask]
                let prior = voicingHistory[(index - lag) & Self.bufferMask]
                product += current * prior
                priorPower += prior * prior
            }
            if product > 0, priorPower > 0 {
                strongest = max(strongest, product * product / (power * priorPower))
                if strongest >= 0.55 { return strongest }
            }
        }
        return strongest
    }
}
