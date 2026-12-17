import Foundation

/// The figures of one cue sound. They let a test and the CLI check a cue with no ear.
public struct CueAnalysis: Sendable, Equatable {
    public var durationMs: Int
    /// The highest sample of the two channels, in dB below full scale.
    public var peakDBFS: Double
    /// The loudness: the RMS level of the loudest 100 ms of the sound, in dBFS.
    /// The power of the two channels is averaged. A sound shorter than 100 ms counts as a whole.
    public var rmsDBFS: Double
    /// The mean of the samples of one channel. Of the two channels, it is the mean that is farther from zero.
    public var dcOffset: Double
    /// The center of the power spectrum of the mono sum, from 20 Hz up. A dark sound has a low figure.
    public var centroidHz: Double
    public var startsAtZero: Bool
    public var endsAtZero: Bool
    /// A sample is at full scale or over it.
    public var clipped: Bool

    /// The level that stands for silence, in place of minus infinity.
    public static let silenceDBFS = -200.0
    /// The length of the loudness window.
    public static let loudnessWindowMs = 100.0
    /// The peak can be this far from its target, in dB.
    public static let peakToleranceDB = 0.3
    /// The mean of a channel must stay below this.
    public static let dcLimit = 1e-4

    public static func of(_ sound: CueSound) -> CueAnalysis {
        let frames = min(sound.left.count, sound.right.count)
        var peak = 0.0
        var leftSum = 0.0
        var rightSum = 0.0
        var clipped = false
        var power = [Double](repeating: 0, count: frames)
        var mono = [Double](repeating: 0, count: frames)
        for index in 0..<frames {
            let l = Double(sound.left[index])
            let r = Double(sound.right[index])
            peak = max(peak, max(abs(l), abs(r)))
            if abs(l) >= 1 || abs(r) >= 1 { clipped = true }
            leftSum += l
            rightSum += r
            power[index] = (l * l + r * r) / 2
            mono[index] = (l + r) / 2
        }
        let leftMean = frames > 0 ? leftSum / Double(frames) : 0
        let rightMean = frames > 0 ? rightSum / Double(frames) : 0
        let window = Int((loudnessWindowMs * sound.sampleRate / 1_000).rounded())
        let loudest = loudestMean(power, window: window)
        let startsAtZero = sound.left.first == 0 && sound.right.first == 0
        let endsAtZero = sound.left.last == 0 && sound.right.last == 0
        return CueAnalysis(durationMs: sound.durationMs,
                           peakDBFS: decibels(amplitude: peak),
                           rmsDBFS: decibels(amplitude: loudest.squareRoot()),
                           dcOffset: abs(leftMean) >= abs(rightMean) ? leftMean : rightMean,
                           centroidHz: centroid(mono, sampleRate: sound.sampleRate),
                           startsAtZero: startsAtZero, endsAtZero: endsAtZero, clipped: clipped)
    }

    /// What is wrong with the sound as this cue. An empty list means that the cue is good.
    public func problems(for cue: Cue) -> [String] {
        var list: [String] = []
        let range = CueSynth.durationRangeMs(cue)
        if !range.contains(durationMs) {
            list.append("The length is \(durationMs) ms. It must be \(range.lowerBound) to \(range.upperBound) ms.")
        }
        let target = CueSynth.targetPeakDBFS(cue)
        if abs(peakDBFS - target) > Self.peakToleranceDB {
            list.append("The peak is \(Self.oneDecimal(peakDBFS)) dBFS. It must be \(Self.oneDecimal(target)) dBFS.")
        }
        if !startsAtZero { list.append("The first sample is not zero.") }
        if !endsAtZero { list.append("The last sample is not zero.") }
        if abs(dcOffset) >= Self.dcLimit { list.append("The sound has a DC offset.") }
        if clipped { list.append("The sound clips.") }
        return list
    }

    /// A number with one decimal and a point, in each locale.
    public static func oneDecimal(_ value: Double) -> String {
        let tenths = Int((abs(value) * 10).rounded())
        let sign = value < 0 && tenths > 0 ? "-" : ""
        return "\(sign)\(tenths / 10).\(tenths % 10)"
    }

    // MARK: The measures

    static func decibels(amplitude: Double) -> Double {
        guard amplitude > 0 else { return silenceDBFS }
        return max(silenceDBFS, 20 * log10(amplitude))
    }

    /// The highest mean of `window` values in a row.
    static func loudestMean(_ values: [Double], window: Int) -> Double {
        guard !values.isEmpty else { return 0 }
        let width = max(1, min(window, values.count))
        var sum = 0.0
        for index in 0..<width { sum += values[index] }
        var best = sum
        var index = width
        while index < values.count {
            sum += values[index] - values[index - width]
            best = max(best, sum)
            index += 1
        }
        return max(0, best) / Double(width)
    }

    /// The center of the power spectrum: the sum of frequency times power, divided by the sum of the power.
    static func centroid(_ samples: [Double], sampleRate: Double) -> Double {
        let spectrum = powerSpectrum(samples)
        guard spectrum.count > 1 else { return 0 }
        let binHz = sampleRate / Double((spectrum.count - 1) * 2)
        var weighted = 0.0
        var total = 0.0
        for bin in 1..<spectrum.count {
            let hz = Double(bin) * binHz
            if hz < 20 { continue }
            weighted += hz * spectrum[bin]
            total += spectrum[bin]
        }
        return total > 0 ? weighted / total : 0
    }

    /// The power of each frequency bin from 0 Hz to half the sample rate.
    /// The samples get zeros at the end up to a power of 2.
    static func powerSpectrum(_ samples: [Double]) -> [Double] {
        guard samples.count > 1 else { return [] }
        var size = 2
        while size < samples.count { size *= 2 }
        var re = [Double](repeating: 0, count: size)
        var im = [Double](repeating: 0, count: size)
        for index in 0..<samples.count { re[index] = samples[index] }
        transform(&re, &im)
        var power = [Double](repeating: 0, count: size / 2 + 1)
        for bin in 0...(size / 2) {
            power[bin] = re[bin] * re[bin] + im[bin] * im[bin]
        }
        return power
    }

    /// A fast Fourier transform in place. The count must be a power of 2.
    static func transform(_ re: inout [Double], _ im: inout [Double]) {
        let size = re.count
        var swap = 0
        for index in 0..<(size - 1) {
            if index < swap {
                re.swapAt(index, swap)
                im.swapAt(index, swap)
            }
            var bit = size / 2
            while bit >= 1 && swap >= bit {
                swap -= bit
                bit /= 2
            }
            swap += bit
        }
        var length = 2
        while length <= size {
            let half = length / 2
            let angle = -2 * CueMath.pi / Double(length)
            let stepRe = CueMath.cosine(angle)
            let stepIm = CueMath.sine(angle)
            var start = 0
            while start < size {
                var turnRe = 1.0
                var turnIm = 0.0
                for offset in 0..<half {
                    let a = start + offset
                    let b = a + half
                    let partRe = re[b] * turnRe - im[b] * turnIm
                    let partIm = re[b] * turnIm + im[b] * turnRe
                    re[b] = re[a] - partRe
                    im[b] = im[a] - partIm
                    re[a] += partRe
                    im[a] += partIm
                    let nextRe = turnRe * stepRe - turnIm * stepIm
                    turnIm = turnRe * stepIm + turnIm * stepRe
                    turnRe = nextRe
                }
                start += length
            }
            length *= 2
        }
    }
}
