import Accelerate
import AnnotateCore
import AVFoundation
import Foundation

/// How one audio track is cleaned up after a recording.
///
/// Every step keeps the sample count and the timing: nothing is cut, moved
/// or stretched, so transcript times, moments and the video stay in sync.
/// The high-pass filter is the only step with a phase shift, and it is below
/// 2 ms under 150 Hz and below 0.1 ms above 1 kHz.
public struct AudioPolishSettings: Sendable, Equatable {
    /// Cuts rumble, desk knocks and DC below this. 0 turns it off.
    public var highPassHz: Double
    /// Lowers steady noise (fans, hum, room tone) between and under words.
    public var noiseReduction: Bool
    /// The most that noise reduction takes away, in dB. -18 is gentle: it
    /// leaves no "underwater" sound.
    public var noiseFloorDb: Float
    /// Evens out a voice that gets quieter or louder over minutes (leaning
    /// back, turning away). Slow, so words keep their own dynamics.
    public var leveler: Bool
    public var levelerMaxBoostDb: Double
    public var levelerMaxCutDb: Double
    /// Loudness of the whole track after the steps above, in LUFS.
    public var targetLUFS: Double
    /// The most gain that loudness normalization adds, in dB.
    public var maxGainDb: Double
    /// Highest sample level. -1.5 dBFS, as `SoftLimiter.ceiling`.
    public var ceiling: Float

    public init(highPassHz: Double, noiseReduction: Bool, noiseFloorDb: Float = -18, leveler: Bool,
                levelerMaxBoostDb: Double = 9, levelerMaxCutDb: Double = 6, targetLUFS: Double,
                maxGainDb: Double, ceiling: Float = 0.84) {
        self.highPassHz = highPassHz
        self.noiseReduction = noiseReduction
        self.noiseFloorDb = noiseFloorDb
        self.leveler = leveler
        self.levelerMaxBoostDb = levelerMaxBoostDb
        self.levelerMaxCutDb = levelerMaxCutDb
        self.targetLUFS = targetLUFS
        self.maxGainDb = maxGainDb
        self.ceiling = ceiling
    }

    /// The person's own voice: the full chain. -19 LUFS in one channel plays
    /// as loud as -16 LUFS in stereo, the level of spoken podcasts.
    public static let microphone = AudioPolishSettings(highPassHz: 80, noiseReduction: true, leveler: true,
                                                       targetLUFS: -19, maxGainDb: 24)
    /// Other people and the sound of apps. Meeting apps already clean their
    /// audio, and it can hold music, so only rumble and level.
    public static let system = AudioPolishSettings(highPassHz: 30, noiseReduction: false, leveler: false,
                                                   targetLUFS: -16, maxGainDb: 12)

    public static func `for`(_ source: AudioTrack.Source) -> AudioPolishSettings {
        source == .microphone ? .microphone : .system
    }
}

// MARK: - Filters

/// A second-order Butterworth high-pass filter, one per channel.
struct HighPass {
    private var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    private var z1: [Double], z2: [Double]
    let enabled: Bool

    init(cutoff: Double, sampleRate: Double, channels: Int) {
        z1 = Array(repeating: 0, count: channels)
        z2 = Array(repeating: 0, count: channels)
        enabled = cutoff > 0
        guard enabled else { return }
        let w0 = 2 * Double.pi * cutoff / sampleRate
        let alpha = sin(w0) / (2 * 0.5.squareRoot())
        let a0 = 1 + alpha
        let c = cos(w0)
        b0 = (1 + c) / 2 / a0
        b1 = -(1 + c) / a0
        b2 = (1 + c) / 2 / a0
        a1 = -2 * c / a0
        a2 = (1 - alpha) / a0
    }

    mutating func process(_ x: inout [Float], channel: Int) {
        guard enabled else { return }
        var s1 = z1[channel], s2 = z2[channel]
        for i in x.indices {
            let input = Double(x[i])
            let y = b0 * input + s1
            s1 = b1 * input - a1 * y + s2
            s2 = b2 * input - a2 * y
            x[i] = Float(y)
        }
        z1[channel] = s1
        z2[channel] = s2
    }
}

/// The K-weighting of ITU-R BS.1770 at 48 kHz, for loudness.
struct KWeighting {
    private var z: [[Double]]

    init(channels: Int) { z = Array(repeating: [0, 0, 0, 0], count: channels) }

    /// Sum of squares of the K-weighted samples.
    mutating func sumOfSquares(_ x: [Float], channel: Int) -> Double {
        let (b0, b1, b2, a1, a2) = (1.53512485958697, -2.69169618940638, 1.19839281085285,
                                    -1.69065929318241, 0.73248077421585)
        let (c0, c1, c2, d1, d2) = (1.0, -2.0, 1.0, -1.99004745483398, 0.99007225036621)
        var s = z[channel]
        var sum = 0.0
        for v in x {
            let input = Double(v)
            let y = b0 * input + s[0]
            s[0] = b1 * input - a1 * y + s[1]
            s[1] = b2 * input - a2 * y
            let k = c0 * y + s[2]
            s[2] = c1 * y - d1 * k + s[3]
            s[3] = c2 * y - d2 * k
            sum += k * k
        }
        z[channel] = s
        return sum
    }
}

// MARK: - Spectrum

/// A real FFT of a fixed size with a square-root Hann window, for
/// overlap-add at a hop of a quarter of the size.
final class WindowedFFT {
    let size: Int
    let bins: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    let window: [Float]
    private var real: [Float]
    private var imag: [Float]

    init(size: Int) {
        self.size = size
        bins = size / 2 + 1
        log2n = vDSP_Length(log2(Double(size)).rounded())
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        // Periodic Hann, square root: analysis times synthesis is Hann, and
        // Hann at a hop of size/4 sums to 2.
        window = (0..<size).map { i in Float(sin(Double.pi * Double(i) / Double(size))) }
        real = Array(repeating: 0, count: size / 2)
        imag = Array(repeating: 0, count: size / 2)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// The packed spectrum of a windowed frame: re[0] is DC, im[0] is Nyquist.
    func forward(_ frame: UnsafePointer<Float>, re: inout [Float], im: inout [Float]) {
        var windowed = [Float](repeating: 0, count: size)
        vDSP_vmul(frame, 1, window, 1, &windowed, 1, vDSP_Length(size))
        re.withUnsafeMutableBufferPointer { r in
            im.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                windowed.withUnsafeBufferPointer { w in
                    w.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: size / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(size / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
            }
        }
    }

    /// The windowed frame of a packed spectrum, scaled so that forward then
    /// inverse then overlap-add at a hop of size/4 gives back the input.
    func inverse(re: inout [Float], im: inout [Float], into out: inout [Float]) {
        re.withUnsafeMutableBufferPointer { r in
            im.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
                out.withUnsafeMutableBufferPointer { o in
                    o.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: size / 2) {
                        vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(size / 2))
                    }
                }
            }
        }
        // zrip forward scales by 2 and inverse by size; the windows sum to 2.
        var scale = 1 / Float(4 * size)
        vDSP_vsmul(out, 1, &scale, &out, 1, vDSP_Length(size))
        vDSP_vmul(out, 1, window, 1, &out, 1, vDSP_Length(size))
    }

    /// Power of each of the `bins` bins of a packed spectrum.
    func power(re: [Float], im: [Float], into p: inout [Float]) {
        p[0] = re[0] * re[0]
        p[bins - 1] = im[0] * im[0]
        for k in 1..<(bins - 1) { p[k] = re[k] * re[k] + im[k] * im[k] }
    }
}

/// Gentle, steady-noise reduction: a Wiener gain from a noise estimate that
/// follows the quietest moments of the last seconds (minimum statistics).
///
/// Works on a stream. Output lags input by `latency` samples; the caller
/// drops them. Channels share one gain, so a stereo image does not move.
final class SpectralDenoiser {
    static let frameSize = 1024
    static let hop = 256
    var latency: Int { Self.frameSize - Self.hop }

    private let fft = WindowedFFT(size: SpectralDenoiser.frameSize)
    private let channels: Int
    private let floorGain: Float
    private var input: [[Float]]
    private var output: [[Float]]
    private var smoothed: [Float]
    private var prior: [Float]
    // Minimum statistics: 8 sub-windows of 0.5 s make a window of 4 s.
    private let subLength: Int
    private var subMin: [Float]
    private var subMins: [[Float]]
    private var subCount = 0
    private var noise: [Float]

    /// - Parameter profile: the noise of the whole track (from the analysis
    ///   pass), so the first seconds start from a good estimate.
    init(channels: Int, sampleRate: Double, floorDb: Float, profile: [Float]?) {
        self.channels = channels
        floorGain = pow(10, floorDb / 20)
        let bins = fft.bins
        // Frames before the stream starts read silence.
        input = Array(repeating: Array(repeating: 0, count: Self.frameSize - Self.hop), count: channels)
        output = Array(repeating: Array(repeating: 0, count: Self.frameSize), count: channels)
        smoothed = Array(repeating: 0, count: bins)
        prior = Array(repeating: 0, count: bins)
        subLength = max(1, Int(0.5 * sampleRate) / Self.hop)
        let start = profile ?? Array(repeating: Float.greatestFiniteMagnitude, count: bins)
        noise = start
        subMin = Array(repeating: .greatestFiniteMagnitude, count: bins)
        subMins = Array(repeating: start.map { $0 / Self.bias }, count: 8)
    }

    /// Minimum statistics run low: the noise is about twice its minimum.
    static let bias: Float = 2

    /// Feeds samples. Returns the samples that are done, `latency` behind.
    func process(_ block: [[Float]]) -> [[Float]] {
        var done: [[Float]] = Array(repeating: [], count: channels)
        for c in 0..<channels { input[c] += block[c] }
        let n = Self.frameSize, h = Self.hop, bins = fft.bins
        var re = [[Float]](repeating: [Float](repeating: 0, count: n / 2), count: channels)
        var im = re
        var p = [Float](repeating: 0, count: bins)
        var sum = [Float](repeating: 0, count: bins)
        var gain = [Float](repeating: 0, count: bins)
        var frame = [Float](repeating: 0, count: n)
        var position = 0
        while input[0].count - position >= n {
            for k in 0..<bins { sum[k] = 0 }
            for c in 0..<channels {
                input[c].withUnsafeBufferPointer { fft.forward($0.baseAddress! + position, re: &re[c], im: &im[c]) }
                fft.power(re: re[c], im: im[c], into: &p)
                vDSP_vadd(sum, 1, p, 1, &sum, 1, vDSP_Length(bins))
            }
            track(sum)
            // Wiener gain on a decision-directed a priori SNR.
            for k in 0..<bins {
                let post = sum[k] / max(noise[k], 1e-20)
                let snr = 0.98 * prior[k] + 0.02 * max(post - 1, 0)
                var g = snr / (snr + 1)
                if !g.isFinite { g = 1 }
                gain[k] = max(g, floorGain)
                prior[k] = gain[k] * gain[k] * post
            }
            // A little smoothing across bins against tonal artifacts.
            var g0 = gain[0]
            for k in 1..<(bins - 1) {
                let g1 = gain[k]
                gain[k] = (g0 + g1 + gain[k + 1]) / 3
                g0 = g1
            }
            for c in 0..<channels {
                re[c][0] *= gain[0]
                im[c][0] *= gain[bins - 1]
                for k in 1..<(bins - 1) {
                    re[c][k] *= gain[k]
                    im[c][k] *= gain[k]
                }
                fft.inverse(re: &re[c], im: &im[c], into: &frame)
                vDSP_vadd(output[c], 1, frame, 1, &output[c], 1, vDSP_Length(n))
                done[c] += output[c][0..<h]
                output[c].removeFirst(h)
                output[c] += repeatElement(0, count: h)
            }
            position += h
        }
        for c in 0..<channels { input[c].removeFirst(position) }
        return done
    }

    private func track(_ p: [Float]) {
        for k in p.indices {
            smoothed[k] = 0.7 * smoothed[k] + 0.3 * p[k]
            if smoothed[k] < subMin[k] { subMin[k] = smoothed[k] }
        }
        subCount += 1
        if subCount >= subLength {
            subMins.removeFirst()
            subMins.append(subMin)
            subCount = 0
            for k in p.indices { subMin[k] = .greatestFiniteMagnitude }
        }
        for k in p.indices {
            var m = subMin[k]
            for s in subMins where s[k] < m { m = s[k] }
            noise[k] = m * Self.bias
        }
    }
}

/// A look-ahead peak limiter: no sample goes above the ceiling, and the gain
/// moves over milliseconds, not per sample, so it does not distort.
final class PeakLimiter {
    let lookahead: Int
    private let averageWidth: Int
    /// Samples it holds back before it gives them out. Output sample k is input sample k.
    var latency: Int { lookahead + averageWidth / 2 }
    private let ceiling: Float
    private let release: Float
    private let channels: Int
    private var delay: [[Float]]
    /// need[i] is the gain that sample `needBase + i` needs.
    private var need: [Float] = []
    private var needBase = 0
    private var minQueue: [(index: Int, value: Float)] = []
    private var minHead = 0
    private var minimums: [Float] = []
    private var minimumsHead = 0
    private var average: Float = 0
    private var released: Float = 1
    private var inIndex = 0

    init(channels: Int, sampleRate: Double, ceiling: Float) {
        self.channels = channels
        self.ceiling = ceiling
        lookahead = max(4, Int(0.005 * sampleRate))
        averageWidth = lookahead / 2
        release = 1 - exp(-1 / Float(0.08 * sampleRate))
        delay = Array(repeating: [], count: channels)
    }

    /// Feeds samples. Returns the samples that are done, `latency` behind.
    func process(_ block: [[Float]]) -> [[Float]] {
        let count = block[0].count
        for c in 0..<channels { delay[c] += block[c] }
        var gains: [Float] = []
        gains.reserveCapacity(count)
        for i in 0..<count {
            var peak: Float = 0
            for c in 0..<channels { peak = max(peak, abs(block[c][i])) }
            let v = min(1, ceiling / max(peak, 1e-9))
            need.append(v)
            let t = inIndex
            inIndex += 1
            // Minimum of need over [center - L, center + L].
            while minQueue.count > minHead, minQueue[minQueue.count - 1].value >= v { minQueue.removeLast() }
            minQueue.append((t, v))
            let center = t - lookahead
            while minQueue[minHead].index < center - lookahead { minHead += 1 }
            guard center >= 0 else { continue }
            // Average of the last minimums: the gain bends over a few ms.
            let m = minQueue[minHead].value
            minimums.append(m)
            average += m
            if minimums.count - minimumsHead > averageWidth {
                average -= minimums[minimumsHead]
                minimumsHead += 1
            }
            let d = center - averageWidth / 2
            guard d >= 0 else { continue }
            let smooth = average / Float(minimums.count - minimumsHead)
            released = min(smooth, released + (1 - released) * release)
            gains.append(min(released, need[d - needBase]))
        }
        if minHead > 4096 { minQueue.removeFirst(minHead); minHead = 0 }
        if minimumsHead > 4096 { minimums.removeFirst(minimumsHead); minimumsHead = 0 }
        let keepFrom = max(0, inIndex - 4 * lookahead - needBase)
        if keepFrom > 4096 { need.removeFirst(keepFrom); needBase += keepFrom }
        var out = [[Float]](repeating: [], count: channels)
        let ready = gains.count
        for c in 0..<channels {
            var part = Array(delay[c][0..<ready])
            vDSP_vmul(part, 1, gains, 1, &part, 1, vDSP_Length(ready))
            out[c] = part
            delay[c].removeFirst(ready)
        }
        return out
    }
}

// MARK: - Analysis

/// What the first pass learns about a track: its level over time, its
/// loudness and its noise.
struct PolishAnalysis: Sendable {
    static let frame = 2_400  // 50 ms at 48 kHz
    static let block = 4_800  // 100 ms
    var frameEnergy: [Float] = []
    var blockLoudness: [Double] = []
    var noiseProfile: [Float]?
    var peak: Float = 0
    var frames: Int64 = 0

    var isSilent: Bool { peak < 1e-6 }
}

final class PolishAnalyzer {
    private let channels: Int
    private var highPass: HighPass
    private var kWeight: KWeighting
    private var pending: [[Float]]
    private(set) var analysis = PolishAnalysis()
    private let wantsNoise: Bool
    private let fft = WindowedFFT(size: SpectralDenoiser.frameSize)
    private var spectrumMins: [[Float]] = []
    private var windowMin: [Float]
    private var windowFrames = 0

    init(channels: Int, sampleRate: Double, settings: AudioPolishSettings) {
        self.channels = channels
        highPass = HighPass(cutoff: settings.highPassHz, sampleRate: sampleRate, channels: channels)
        kWeight = KWeighting(channels: channels)
        pending = Array(repeating: [], count: channels)
        wantsNoise = settings.noiseReduction
        windowMin = Array(repeating: .greatestFiniteMagnitude, count: fft.bins)
    }

    func add(_ block: [[Float]]) {
        guard let first = block.first, !first.isEmpty else { return }
        analysis.frames += Int64(first.count)
        for c in 0..<channels {
            var x = block[c]
            highPass.process(&x, channel: c)
            pending[c] += x
        }
        let unit = PolishAnalysis.block
        while pending[0].count >= unit { take(unit) }
    }

    func finish() -> PolishAnalysis {
        if pending[0].count > 0 { take(pending[0].count) }
        if wantsNoise, !spectrumMins.isEmpty {
            let bins = fft.bins
            var profile = [Float](repeating: 0, count: bins)
            for k in 0..<bins {
                let values = spectrumMins.map { $0[k] }.sorted()
                profile[k] = values[values.count / 2] * SpectralDenoiser.bias
            }
            analysis.noiseProfile = profile
        }
        return analysis
    }

    private func take(_ count: Int) {
        var k = 0.0
        var halves: [Float] = [0, 0]
        for c in 0..<channels {
            let x = Array(pending[c][0..<count])
            k += kWeight.sumOfSquares(x, channel: c)
            let mid = min(count, PolishAnalysis.frame)
            for (h, range) in [(0, 0..<mid), (1, mid..<count)] where !range.isEmpty {
                var s: Float = 0
                x[range].withUnsafeBufferPointer { vDSP_svesq($0.baseAddress!, 1, &s, vDSP_Length($0.count)) }
                halves[h] += s / Float(range.count)
            }
            var m: Float = 0
            vDSP_maxmgv(x, 1, &m, vDSP_Length(count))
            analysis.peak = max(analysis.peak, m)
            if wantsNoise, c == 0 { noiseFrames(x) }
            pending[c].removeFirst(count)
        }
        analysis.blockLoudness.append(k / Double(count))
        analysis.frameEnergy.append(halves[0] / Float(channels))
        if count > PolishAnalysis.frame { analysis.frameEnergy.append(halves[1] / Float(channels)) }
    }

    /// Minimum power of each bin in windows of 4 s; their median is the noise.
    private func noiseFrames(_ x: [Float]) {
        let n = SpectralDenoiser.frameSize
        var re = [Float](repeating: 0, count: n / 2), im = re
        var p = [Float](repeating: 0, count: fft.bins)
        var start = 0
        while start + n <= x.count {
            x.withUnsafeBufferPointer { fft.forward($0.baseAddress! + start, re: &re, im: &im) }
            fft.power(re: re, im: im, into: &p)
            // The denoiser measures the sum over channels.
            if channels > 1 { vDSP_vsmul(p, 1, [Float(channels)], &p, 1, vDSP_Length(p.count)) }
            vDSP_vmin(windowMin, 1, p, 1, &windowMin, 1, vDSP_Length(p.count))
            start += n
            windowFrames += 1
            if windowFrames >= 4 * 48_000 / n {
                spectrumMins.append(windowMin)
                windowMin = Array(repeating: .greatestFiniteMagnitude, count: fft.bins)
                windowFrames = 0
            }
        }
    }
}

/// The gain over time that the leveler and loudness normalization give a
/// track, one value for each 50 ms, from the first pass.
struct PolishGain {
    var frameGainsDb: [Float]
    var lufsBefore: Double
    var lufsAfter: Double

    static let silenceLUFS = -70.0

    static func plan(_ a: PolishAnalysis, settings: AudioPolishSettings) -> PolishGain {
        let count = a.frameEnergy.count
        guard count > 0, !a.isSilent else { return PolishGain(frameGainsDb: [], lufsBefore: silenceLUFS, lufsAfter: silenceLUFS) }
        var gains = [Float](repeating: 0, count: count)
        if settings.leveler { gains = level(a.frameEnergy, settings: settings) }
        let before = integratedLoudness(a.blockLoudness, gainsDb: nil)
        let leveled = integratedLoudness(a.blockLoudness, gainsDb: gains)
        guard leveled > silenceLUFS else { return PolishGain(frameGainsDb: [], lufsBefore: before, lufsAfter: before) }
        let offset = Float(min(settings.maxGainDb, settings.targetLUFS - leveled))
        for i in gains.indices { gains[i] += offset }
        return PolishGain(frameGainsDb: gains, lufsBefore: before, lufsAfter: leveled + Double(offset))
    }

    /// Gain per sample at absolute position `n`, by linear interpolation
    /// between the centers of the 50 ms frames.
    func linearGain(at n: Int64) -> Float {
        guard !frameGainsDb.isEmpty else { return 1 }
        let f = (Double(n) + 0.5) / Double(PolishAnalysis.frame) - 0.5
        let i = Int(f.rounded(.down))
        let t = Float(f - Double(i))
        let a = frameGainsDb[max(0, min(frameGainsDb.count - 1, i))]
        let b = frameGainsDb[max(0, min(frameGainsDb.count - 1, i + 1))]
        return pow(10, (a + (b - a) * t) / 20)
    }

    /// The leveler: the level of speech in 3 s windows, pulled toward the
    /// median level of the track. Pauses keep the gain of the speech around
    /// them, so the noise between words does not rise.
    static func level(_ energy: [Float], settings: AudioPolishSettings) -> [Float] {
        let m = energy.count
        let db = energy.map { 10 * log10(max($0, 1e-12)) }
        let sorted = db.sorted()
        let gate = sorted[Int(Double(m - 1) * 0.3)] + 10
        let speech = db.map { $0 > gate }
        let window = 60
        var levels = [Float?](repeating: nil, count: m)
        var num: Float = 0, den = 0
        // Centered window sums.
        var prefixE = [Double](repeating: 0, count: m + 1), prefixS = [Int](repeating: 0, count: m + 1)
        for i in 0..<m {
            prefixE[i + 1] = prefixE[i] + (speech[i] ? Double(energy[i]) : 0)
            prefixS[i + 1] = prefixS[i] + (speech[i] ? 1 : 0)
        }
        for i in 0..<m {
            let lo = max(0, i - window / 2), hi = min(m, i + window / 2)
            den = prefixS[hi] - prefixS[lo]
            num = Float(prefixE[hi] - prefixE[lo])
            if Double(den) > 0.05 * Double(hi - lo) { levels[i] = 10 * log10(max(num / Float(den), 1e-12)) }
        }
        let known = levels.compactMap { $0 }.sorted()
        guard !known.isEmpty else { return Array(repeating: 0, count: m) }
        let target = known[known.count / 2]
        var gains = [Float](repeating: 0, count: m)
        var lastIndex: Int?
        for i in 0..<m {
            guard let l = levels[i] else { continue }
            let g = Float(min(settings.levelerMaxBoostDb, max(-settings.levelerMaxCutDb, Double(target - l))))
            gains[i] = g
            if let last = lastIndex, i - last > 1 {
                let from = gains[last]
                for j in (last + 1)..<i { gains[j] = from + (g - from) * Float(j - last) / Float(i - last) }
            } else if lastIndex == nil {
                for j in 0..<i { gains[j] = g }
            }
            lastIndex = i
        }
        if let last = lastIndex { for j in (last + 1)..<m { gains[j] = gains[last] } }
        // Two moving averages of 2 s: smooth and centered, so no delay.
        return movingAverage(movingAverage(gains, 40), 40)
    }

    static func movingAverage(_ x: [Float], _ width: Int) -> [Float] {
        let n = x.count
        var prefix = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { prefix[i + 1] = prefix[i] + Double(x[i]) }
        return (0..<n).map { i in
            let lo = max(0, i - width / 2), hi = min(n, i + width - width / 2)
            return Float((prefix[hi] - prefix[lo]) / Double(hi - lo))
        }
    }

    /// Integrated loudness of BS.1770 (400 ms blocks, 75 % overlap, absolute
    /// and relative gates) from 100 ms mean squares of K-weighted samples.
    static func integratedLoudness(_ blocks: [Double], gainsDb: [Float]?) -> Double {
        var pieces = blocks
        if let gainsDb {
            for i in pieces.indices {
                let a = gainsDb[min(gainsDb.count - 1, 2 * i)]
                let b = gainsDb[min(gainsDb.count - 1, 2 * i + 1)]
                pieces[i] *= Double(pow(10, (a + b) / 20))
            }
        }
        guard pieces.count >= 4 else {
            let mean = pieces.reduce(0, +) / Double(max(1, pieces.count))
            return mean > 0 ? -0.691 + 10 * log10(mean) : silenceLUFS
        }
        var squares: [Double] = []
        for i in 0...(pieces.count - 4) { squares.append((pieces[i] + pieces[i + 1] + pieces[i + 2] + pieces[i + 3]) / 4) }
        let loud = { (z: Double) in -0.691 + 10 * log10(max(z, 1e-20)) }
        let absolute = squares.filter { loud($0) > -70 }
        guard !absolute.isEmpty else { return silenceLUFS }
        let relative = loud(absolute.reduce(0, +) / Double(absolute.count)) - 10
        let gated = absolute.filter { loud($0) > relative }
        guard !gated.isEmpty else { return silenceLUFS }
        return loud(gated.reduce(0, +) / Double(gated.count))
    }
}

// MARK: - The chain

/// Reads PCM from somewhere: a raw sidecar or a track of a recording.
protocol PCMReading: AnyObject {
    var channels: Int { get }
    /// Float samples, one array per channel. Nil at the end.
    func read() throws -> [[Float]]?
}

/// The second pass of one track: high-pass, noise reduction, gain, limiter.
/// Gives exactly as many samples as it reads, at the same positions.
final class PolishChain {
    let channels: Int
    private let reader: PCMReading
    private var highPass: HighPass
    private let denoiser: SpectralDenoiser?
    private let gain: PolishGain
    private let limiter: PeakLimiter
    private let silent: Bool
    private var gainIndex: Int64 = 0
    private var skipDenoise: Int
    private var framesIn: Int64 = 0
    private var framesOut: Int64 = 0
    private var flushed = false

    init(reader: PCMReading, sampleRate: Double, settings: AudioPolishSettings, analysis: PolishAnalysis) {
        self.reader = reader
        channels = reader.channels
        silent = analysis.isSilent
        highPass = HighPass(cutoff: settings.highPassHz, sampleRate: sampleRate, channels: channels)
        denoiser = settings.noiseReduction && !analysis.isSilent
            ? SpectralDenoiser(channels: channels, sampleRate: sampleRate, floorDb: settings.noiseFloorDb,
                               profile: analysis.noiseProfile)
            : nil
        gain = PolishGain.plan(analysis, settings: settings)
        limiter = PeakLimiter(channels: channels, sampleRate: sampleRate, ceiling: settings.ceiling)
        skipDenoise = denoiser?.latency ?? 0
    }

    var plannedGain: PolishGain { gain }

    /// The next polished samples. Nil at the end.
    func next() throws -> [[Float]]? {
        while true {
            var block: [[Float]]
            if let read = try reader.read(), let first = read.first, !first.isEmpty {
                framesIn += Int64(first.count)
                block = read
            } else if !flushed {
                flushed = true
                let tail = (denoiser.map { $0.latency + 2 * SpectralDenoiser.hop } ?? 0) + limiter.latency
                block = Array(repeating: Array(repeating: 0, count: tail), count: channels)
            } else {
                return nil
            }
            if silent {
                // Silence stays exact silence.
                let n = min(Int64(block[0].count), framesIn - framesOut)
                framesOut += n
                if n <= 0 { return nil }
                return Array(repeating: Array(repeating: 0, count: Int(n)), count: channels)
            }
            for c in 0..<channels { highPass.process(&block[c], channel: c) }
            if let denoiser {
                block = denoiser.process(block)
                if skipDenoise > 0 {
                    let drop = min(skipDenoise, block[0].count)
                    for c in 0..<channels { block[c].removeFirst(drop) }
                    skipDenoise -= drop
                }
            }
            let count = block[0].count
            if count > 0 {
                var g = [Float](repeating: 1, count: count)
                for i in 0..<count { g[i] = gain.linearGain(at: gainIndex + Int64(i)) }
                gainIndex += Int64(count)
                for c in 0..<channels { vDSP_vmul(block[c], 1, g, 1, &block[c], 1, vDSP_Length(count)) }
            }
            // The limiter holds back its look-ahead but does not shift samples.
            block = limiter.process(block)
            let keep = Int(min(Int64(block[0].count), framesIn - framesOut))
            if keep < block[0].count { for c in 0..<channels { block[c].removeLast(block[c].count - keep) } }
            framesOut += Int64(keep)
            if keep > 0 { return block }
            if flushed { return nil }
        }
    }
}
