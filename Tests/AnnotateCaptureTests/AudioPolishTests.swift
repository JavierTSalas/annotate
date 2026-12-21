import AnnotateCore
import AVFoundation
import XCTest
@testable import AnnotateCapture

/// A reader over samples in memory, in blocks of varying size.
private final class ArrayReader: PCMReading {
    let channels: Int
    private let samples: [[Float]]
    private var position = 0
    private var turn = 0
    private let sizes = [1024, 4096, 333, 16_384, 1, 7_000]

    init(_ samples: [[Float]]) {
        self.samples = samples
        channels = samples.count
    }

    func read() throws -> [[Float]]? {
        guard position < samples[0].count else { return nil }
        let n = min(sizes[turn % sizes.count], samples[0].count - position)
        turn += 1
        defer { position += n }
        return samples.map { Array($0[position..<(position + n)]) }
    }
}

final class AudioPolishTests: XCTestCase {
    /// Speech-like bursts over a steady hiss, with a click at known places.
    private func signal(seconds: Double, seed: UInt64 = 7) -> (samples: [Float], clicks: [Int]) {
        var rng = SplitMix(seed: seed)
        let n = Int(seconds * 48_000)
        var x = [Float](repeating: 0, count: n)
        for i in 0..<n { x[i] = 0.003 * (Float(rng.next() % 2000) / 1000 - 1) }
        var clicks: [Int] = []
        var t = 24_000
        while t + 30_000 < n {
            // A 300 ms tone burst with a slow envelope, then a click.
            for i in 0..<14_400 {
                let env = sin(Float.pi * Float(i) / 14_400)
                x[t + i] += 0.05 * env * sin(2 * Float.pi * 220 * Float(i) / 48_000)
            }
            x[t + 20_000] += 0.6
            clicks.append(t + 20_000)
            t += 48_000
        }
        return (x, clicks)
    }

    private func run(_ samples: [[Float]], settings: AudioPolishSettings) throws -> [[Float]] {
        let analyzer = PolishAnalyzer(channels: samples.count, sampleRate: 48_000, settings: settings)
        let first = ArrayReader(samples)
        while let block = try first.read() { analyzer.add(block) }
        let chain = PolishChain(reader: ArrayReader(samples), sampleRate: 48_000, settings: settings,
                                analysis: analyzer.finish())
        var out = [[Float]](repeating: [], count: samples.count)
        while let block = try chain.next() { for c in out.indices { out[c] += block[c] } }
        return out
    }

    func testChainKeepsLengthAndTiming() throws {
        let (x, clicks) = signal(seconds: 20)
        let out = try run([x], settings: .microphone)
        XCTAssertEqual(out[0].count, x.count)
        for click in clicks {
            // The click is the loudest sample near where it was.
            let lo = click - 2_000, hi = click + 2_000
            let window = out[0][lo..<hi].map(abs)
            let at = lo + window.firstIndex(of: window.max()!)!
            XCTAssertLessThanOrEqual(abs(at - click), 2, "click at \(click) moved to \(at)")
        }
        XCTAssertLessThanOrEqual(out[0].map(abs).max()!, AudioPolishSettings.microphone.ceiling + 1e-4)
    }

    func testStereoKeepsLength() throws {
        let (x, _) = signal(seconds: 6)
        let out = try run([x, x.map { $0 * 0.5 }], settings: .system)
        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(out[0].count, x.count)
        XCTAssertEqual(out[1].count, x.count)
    }

    func testSilenceStaysSilent() throws {
        let out = try run([[Float](repeating: 0, count: 100_000)], settings: .microphone)
        XCTAssertEqual(out[0].count, 100_000)
        XCTAssertEqual(out[0].map(abs).max(), 0)
    }

    func testNoiseReductionLowersHissNotTone() throws {
        let (x, _) = signal(seconds: 20)
        var settings = AudioPolishSettings.microphone
        settings.leveler = false
        let out = try run([x], settings: settings)
        func rms(_ v: ArraySlice<Float>) -> Float { (v.map { $0 * $0 }.reduce(0, +) / Float(v.count)).squareRoot() }
        // Hiss alone: between bursts. Tone: the middle of a burst.
        let hissBefore = rms(x[(10 * 48_000 + 40_000)..<(10 * 48_000 + 46_000)])
        let hissAfter = rms(out[0][(10 * 48_000 + 40_000)..<(10 * 48_000 + 46_000)])
        let toneBefore = rms(x[(10 * 48_000 + 5_000)..<(10 * 48_000 + 9_000)])
        let toneAfter = rms(out[0][(10 * 48_000 + 5_000)..<(10 * 48_000 + 9_000)])
        // Loudness moves both by the same gain: compare the hiss to the tone.
        let hiss = 20 * log10(hissAfter / hissBefore), tone = 20 * log10(toneAfter / toneBefore)
        XCTAssertLessThan(hiss - tone, -6, "hiss \(hiss) dB, tone \(tone) dB")
    }

    func testFFTRoundTripIsIdentity() {
        let n = SpectralDenoiser.frameSize
        let fft = WindowedFFT(size: n)
        var rng = SplitMix(seed: 3)
        let x = (0..<(n * 8)).map { _ in Float(rng.next() % 2000) / 1000 - 1 }
        var out = [Float](repeating: 0, count: x.count + n)
        var re = [Float](repeating: 0, count: n / 2), im = re
        var frame = [Float](repeating: 0, count: n)
        var start = 0
        while start + n <= x.count {
            x.withUnsafeBufferPointer { fft.forward($0.baseAddress! + start, re: &re, im: &im) }
            fft.inverse(re: &re, im: &im, into: &frame)
            for i in 0..<n { out[start + i] += frame[i] }
            start += SpectralDenoiser.hop
        }
        for i in (n)..<(x.count - n) { XCTAssertEqual(out[i], x[i], accuracy: 1e-4) }
    }

    func testLoudnessOfFullScaleSine() {
        // A 997 Hz sine at -20 dBFS reads about -23 LUFS in one channel.
        let n = 48_000 * 4
        let amplitude = Float(pow(10, -20.0 / 20) * 2.0.squareRoot())
        var k = KWeighting(channels: 1)
        var blocks: [Double] = []
        let x = (0..<n).map { amplitude * sin(2 * Float.pi * 997 * Float($0) / 48_000) }
        var i = 0
        while i + 4_800 <= n {
            blocks.append(k.sumOfSquares(Array(x[i..<(i + 4_800)]), channel: 0) / 4_800)
            i += 4_800
        }
        XCTAssertEqual(PolishGain.integratedLoudness(blocks, gainsDb: nil), -20.0, accuracy: 0.3)
    }
}

private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
