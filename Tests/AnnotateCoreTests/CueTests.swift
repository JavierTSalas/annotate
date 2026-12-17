import XCTest
@testable import AnnotateCore

/// The audio cues, checked by their figures. No test plays a sound.
final class CueTests: XCTestCase {
    /// Each cue, made one time for all the tests.
    static let sounds: [Cue: CueSound] = {
        var all: [Cue: CueSound] = [:]
        for cue in Cue.allCases { all[cue] = CueSynth.render(cue) }
        return all
    }()

    static let analyses: [Cue: CueAnalysis] = {
        var all: [Cue: CueAnalysis] = [:]
        for (cue, sound) in sounds { all[cue] = CueAnalysis.of(sound) }
        return all
    }()

    /// The cues that are matched in level. The moment tick is quieter on purpose.
    static let main: [Cue] = [.start, .stop, .newWords, .error, .done]

    private func sound(_ cue: Cue) -> CueSound { Self.sounds[cue]! }
    private func analysis(_ cue: Cue) -> CueAnalysis { Self.analyses[cue]! }

    // MARK: Helpers

    /// The power of one frequency in a part of a sound: the Goertzel filter on the mono sum.
    private func power(of sound: CueSound, hz: Double, from: Int, to: Int) -> Double {
        let coefficient = 2 * cos(2 * Double.pi * hz / sound.sampleRate)
        var last = 0.0
        var beforeLast = 0.0
        for index in from..<to {
            let sample = Double(sound.left[index] + sound.right[index]) / 2
            let next = sample + coefficient * last - beforeLast
            beforeLast = last
            last = next
        }
        return last * last + beforeLast * beforeLast - coefficient * last * beforeLast
    }

    /// The frequency from 200 to 2000 Hz with the most power in a part of a sound: a search
    /// in steps of 9 Hz, then in steps of 1 Hz near the best. A part of 90 ms or more has a
    /// peak wider than 9 Hz, so the coarse search cannot step over it.
    private func dominantHz(_ cue: Cue, fromMs: Double, toMs: Double) -> Double {
        let sound = sound(cue)
        let from = Int(fromMs * sound.sampleRate / 1_000)
        let to = min(sound.left.count, Int(toMs * sound.sampleRate / 1_000))
        func strongest(_ candidates: StrideThrough<Double>) -> Double {
            var best = 0.0
            var bestPower = -1.0
            for hz in candidates {
                let value = power(of: sound, hz: hz, from: from, to: to)
                if value > bestPower {
                    bestPower = value
                    best = hz
                }
            }
            return best
        }
        let coarse = strongest(stride(from: 200.0, through: 2_000, by: 9))
        return strongest(stride(from: max(200, coarse - 9), through: min(2_000, coarse + 9), by: 1))
    }

    private func decibels(_ amplitude: Double) -> Double { 20 * log10(amplitude) }

    private func peak(_ samples: [Float]) -> Double {
        var peak = 0.0
        for sample in samples { peak = max(peak, abs(Double(sample))) }
        return peak
    }

    private func read16(_ data: Data, _ offset: Int) -> Int {
        Int(data[offset]) | Int(data[offset + 1]) << 8
    }

    private func read32(_ data: Data, _ offset: Int) -> Int {
        read16(data, offset) | read16(data, offset + 2) << 16
    }

    private func text(_ data: Data, _ offset: Int) -> String {
        String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
    }

    /// The FNV-1a hash of some bytes, as 16 hex digits.
    private func hash(_ data: Data) -> String {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data {
            value ^= UInt64(byte)
            value = value &* 0x0000_0100_0000_01b3
        }
        let hex = String(value, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }

    // MARK: Each cue

    func testEachCueHasItsLength() {
        let ranges: [Cue: ClosedRange<Int>] = [
            .start: 240...400, .stop: 300...450, .moment: 50...149,
            .newWords: 100...299, .error: 150...399, .done: 300...649,
        ]
        for cue in Cue.allCases {
            let sound = sound(cue)
            let range = ranges[cue]!
            XCTAssertTrue(range.contains(sound.durationMs), "\(cue): \(sound.durationMs) ms")
            XCTAssertEqual(sound.sampleRate, 48_000)
            XCTAssertEqual(sound.left.count, sound.right.count, "\(cue)")
            XCTAssertEqual(sound.left.count, sound.durationMs * 48, "\(cue)")
            XCTAssertEqual(analysis(cue).durationMs, sound.durationMs)
            XCTAssertTrue(CueSynth.durationRangeMs(cue).contains(sound.durationMs), "\(cue)")
        }
        XCTAssertGreaterThan(sound(.stop).durationMs, sound(.start).durationMs, "The stop cue has the longer tail")
    }

    func testThePeakIsAtMinus12AndTheMomentTickIsAtMinus18() {
        for cue in Self.main {
            XCTAssertEqual(analysis(cue).peakDBFS, -12, accuracy: 0.3, "\(cue)")
            XCTAssertEqual(CueSynth.targetPeakDBFS(cue), -12)
        }
        XCTAssertEqual(analysis(.moment).peakDBFS, -18, accuracy: 0.3)
        XCTAssertEqual(CueSynth.targetPeakDBFS(.moment), -18)
    }

    func testEachCueStartsAndEndsAtZeroWithNoClick() {
        for cue in Cue.allCases {
            let sound = sound(cue)
            let a = analysis(cue)
            XCTAssertEqual(sound.left.first, 0, "\(cue)")
            XCTAssertEqual(sound.right.first, 0, "\(cue)")
            XCTAssertEqual(sound.left.last, 0, "\(cue)")
            XCTAssertEqual(sound.right.last, 0, "\(cue)")
            XCTAssertTrue(a.startsAtZero && a.endsAtZero, "\(cue)")
            // The first 5 samples and the last millisecond are under -60 dBFS: the sound has no step at its ends.
            let count = sound.left.count
            XCTAssertLessThan(peak(Array(sound.left[0..<5])), 0.001, "\(cue) starts with a step")
            XCTAssertLessThan(peak(Array(sound.right[0..<5])), 0.001, "\(cue) starts with a step")
            XCTAssertLessThan(peak(Array(sound.left[(count - 48)..<count])), 0.001, "\(cue) ends with a step")
            XCTAssertLessThan(peak(Array(sound.right[(count - 48)..<count])), 0.001, "\(cue) ends with a step")
        }
    }

    func testNoCueHasADCOffsetAndNoCueClips() {
        for cue in Cue.allCases {
            let a = analysis(cue)
            XCTAssertLessThan(abs(a.dcOffset), 1e-4, "\(cue)")
            XCTAssertFalse(a.clipped, "\(cue)")
            XCTAssertEqual(a.problems(for: cue), [], "\(cue)")
        }
    }

    func testTheCentroidIsInTheRangeOfTheNotes() {
        // From the lowest note of the cue to 2 times its highest note.
        let ranges: [Cue: ClosedRange<Double>] = [
            .start: 587...1_760, .stop: 587...1_760, .moment: 1_174...2_350,
            .newWords: 1_760...3_520, .error: 293...740, .done: 587...1_760,
        ]
        for cue in Cue.allCases {
            let hz = analysis(cue).centroidHz
            XCTAssertTrue(ranges[cue]!.contains(hz), "\(cue): \(hz) Hz")
        }
        XCTAssertLessThan(analysis(.error).centroidHz, analysis(.start).centroidHz, "The error cue is darker")
        XCTAssertGreaterThan(analysis(.newWords).centroidHz, analysis(.start).centroidHz, "The grace note is brighter")
    }

    func testTheMainCuesAreMatchedInLoudness() {
        var levels: [Double] = []
        for cue in Self.main { levels.append(analysis(cue).rmsDBFS) }
        let spread = levels.max()! - levels.min()!
        XCTAssertLessThan(spread, 3, "\(levels)")
        XCTAssertLessThan(analysis(.moment).rmsDBFS, levels.min()! - 3, "The moment tick is the quiet one")
    }

    func testRenderGivesTheSameSamplesEachTime() {
        for cue in Cue.allCases {
            let again = CueSynth.render(cue)
            XCTAssertEqual(again, sound(cue), "\(cue)")
            XCTAssertEqual(CueSynth.wav(cue), CueSynth.wav(again), "\(cue)")
        }
    }

    /// The same bytes on each machine. The figures are from Linux; a Mac must give the same.
    func testTheBytesOfEachCueAreTheKnownBytes() {
        let known: [Cue: String] = [
            .start: "a344bff1e0ca8741", .stop: "b9c2094a320a2702", .moment: "57f3ad1c5119bd21",
            .newWords: "6b02c01e7e697a2e", .error: "8292129b34b4110b", .done: "fb76f916245ac404",
        ]
        for cue in Cue.allCases {
            XCTAssertEqual(hash(CueSynth.wav(sound(cue))), known[cue],
                           "The bytes of \(cue) changed. After a change on purpose, put the new figure here.")
        }
    }

    // MARK: The notes

    func testStartRisesAndStopIsItsMirror() {
        let d5 = 587.33
        let a5 = 880.0
        XCTAssertEqual(dominantHz(.start, fromMs: 0, toMs: 90), d5, accuracy: 15)
        XCTAssertEqual(dominantHz(.start, fromMs: 170, toMs: 340), a5, accuracy: 15)
        XCTAssertEqual(dominantHz(.stop, fromMs: 0, toMs: 100), a5, accuracy: 15)
        XCTAssertEqual(dominantHz(.stop, fromMs: 215, toMs: 430), d5, accuracy: 15)
        XCTAssertLessThan(dominantHz(.start, fromMs: 0, toMs: 90), dominantHz(.start, fromMs: 170, toMs: 340))
        XCTAssertGreaterThan(dominantHz(.stop, fromMs: 0, toMs: 100), dominantHz(.stop, fromMs: 215, toMs: 430))
    }

    func testDoneRisesThroughTheChordOfD() {
        XCTAssertEqual(dominantHz(.done, fromMs: 0, toMs: 90), 587.33, accuracy: 15)
        XCTAssertEqual(dominantHz(.done, fromMs: 100, toMs: 185), 739.99, accuracy: 15)
        XCTAssertEqual(dominantHz(.done, fromMs: 300, toMs: 600), 880, accuracy: 15)
    }

    func testTheErrorCueFallsAndTheSingleNotesAreHigh() {
        XCTAssertEqual(dominantHz(.error, fromMs: 0, toMs: 120), 369.99, accuracy: 15)
        XCTAssertEqual(dominantHz(.error, fromMs: 190, toMs: 380), 293.66, accuracy: 15)
        XCTAssertEqual(dominantHz(.newWords, fromMs: 0, toMs: 270), 1_760, accuracy: 15)
        XCTAssertEqual(dominantHz(.moment, fromMs: 0, toMs: 120), 1_174.66, accuracy: 15)
    }

    func testLeftAndRightDifferALittleAndTheMonoSumIsSafe() {
        for cue in Cue.allCases {
            let sound = sound(cue)
            XCTAssertNotEqual(sound.left, sound.right, "\(cue) has a room")
            var mono: [Float] = []
            var side: [Float] = []
            for index in 0..<sound.left.count {
                mono.append((sound.left[index] + sound.right[index]) / 2)
                side.append((sound.left[index] - sound.right[index]) / 2)
            }
            let stereoPeak = max(peak(sound.left), peak(sound.right))
            let loss = decibels(stereoPeak) - decibels(peak(mono))
            XCTAssertLessThan(loss, 3, "\(cue) loses \(loss) dB in mono")
            // The room is gentle: what differs between the sides is 12 dB or more below the sound.
            XCTAssertLessThan(decibels(peak(side)), decibels(stereoPeak) - 12, "\(cue)")
        }
    }

    // MARK: The file

    func testTheWAVHasACorrectHeaderAndItsDataHasTheRightLength() {
        for cue in Cue.allCases {
            let sound = sound(cue)
            let data = CueSynth.wav(cue)
            let frames = sound.left.count
            XCTAssertEqual(data.count, 44 + frames * 4, "\(cue)")
            XCTAssertEqual(text(data, 0), "RIFF")
            XCTAssertEqual(read32(data, 4), data.count - 8, "\(cue)")
            XCTAssertEqual(text(data, 8), "WAVE")
            XCTAssertEqual(text(data, 12), "fmt ")
            XCTAssertEqual(read32(data, 16), 16)
            XCTAssertEqual(read16(data, 20), 1, "PCM")
            XCTAssertEqual(read16(data, 22), 2, "2 channels")
            XCTAssertEqual(read32(data, 24), 48_000)
            XCTAssertEqual(read32(data, 28), 48_000 * 4)
            XCTAssertEqual(read16(data, 32), 4)
            XCTAssertEqual(read16(data, 34), 16, "16 bits")
            XCTAssertEqual(text(data, 36), "data")
            XCTAssertEqual(read32(data, 40), frames * 4, "\(cue)")
            // The loudest frame is in the file as it is in the samples, left first.
            var loudest = 0
            for index in 0..<frames where abs(sound.left[index]) > abs(sound.left[loudest]) { loudest = index }
            let left = Int16(truncatingIfNeeded: read16(data, 44 + loudest * 4))
            let right = Int16(truncatingIfNeeded: read16(data, 46 + loudest * 4))
            XCTAssertEqual(left, CueSynth.pcm16(sound.left[loudest]), "\(cue)")
            XCTAssertEqual(right, CueSynth.pcm16(sound.right[loudest]), "\(cue)")
            XCTAssertEqual(Array(data.suffix(4)), [0, 0, 0, 0], "\(cue) ends at zero")
        }
    }

    func testASampleOverFullScaleStopsAtFullScale() {
        XCTAssertEqual(CueSynth.pcm16(0), 0)
        XCTAssertEqual(CueSynth.pcm16(1), 32_767)
        XCTAssertEqual(CueSynth.pcm16(-1), -32_767)
        XCTAssertEqual(CueSynth.pcm16(1.5), 32_767)
        XCTAssertEqual(CueSynth.pcm16(-1.5), -32_767)
        XCTAssertEqual(CueSynth.pcm16(0.5), 16_384)
    }

    func testTheFileNamesAreUnique() {
        let names = Cue.allCases.map(CueSynth.fileName)
        XCTAssertEqual(Set(names).count, Cue.allCases.count)
        XCTAssertEqual(names, ["annotate-start.wav", "annotate-stop.wav", "annotate-moment.wav",
                               "annotate-new-words.wav", "annotate-error.wav", "annotate-done.wav"])
    }

    func testTheFilesAreWrittenAsTheyAreMade() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-cues-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for cue in Cue.allCases {
            let url = folder.appendingPathComponent(CueSynth.fileName(cue))
            let data = CueSynth.wav(sound(cue))
            try data.write(to: url)
            XCTAssertEqual(try Data(contentsOf: url), data, "\(cue)")
        }
    }

    // MARK: Settings

    func testEachCueHasItsLabelAndTheMomentTickIsOffByDefault() {
        let labels = Cue.allCases.map(CueSynth.label)
        XCTAssertEqual(labels, ["Recording starts", "Recording stops", "Moment saved", "New words", "Problem", "All done"])
        XCTAssertEqual(Cue.allCases.filter(CueSynth.onByDefault), [.start, .stop, .newWords, .error, .done])
        XCTAssertEqual(Cue.allCases.map(\.rawValue), ["start", "stop", "moment", "new_words", "error", "done"])
    }

    // MARK: The measures

    func testTheAnalysisGivesTheFiguresOfAKnownSine() {
        // 1 kHz at half of full scale for 500 ms: peak -6.02 dBFS, RMS -9.03 dBFS.
        var samples: [Float] = []
        for index in 0..<24_000 {
            samples.append(Float(0.5 * sin(2 * Double.pi * 1_000 * Double(index) / 48_000)))
        }
        let a = CueAnalysis.of(CueSound(sampleRate: 48_000, left: samples, right: samples))
        XCTAssertEqual(a.durationMs, 500)
        XCTAssertEqual(a.peakDBFS, -6.02, accuracy: 0.01)
        XCTAssertEqual(a.rmsDBFS, -9.03, accuracy: 0.01)
        XCTAssertEqual(a.dcOffset, 0, accuracy: 1e-6)
        XCTAssertEqual(a.centroidHz, 1_000, accuracy: 5)
        XCTAssertTrue(a.startsAtZero)
        XCTAssertFalse(a.endsAtZero)
        XCTAssertFalse(a.clipped)
    }

    func testAnEmptySoundIsSilence() {
        let a = CueAnalysis.of(CueSound(sampleRate: 48_000, left: [], right: []))
        XCTAssertEqual(a.durationMs, 0)
        XCTAssertEqual(a.peakDBFS, CueAnalysis.silenceDBFS)
        XCTAssertEqual(a.rmsDBFS, CueAnalysis.silenceDBFS)
        XCTAssertEqual(a.centroidHz, 0)
        XCTAssertFalse(a.startsAtZero)
        XCTAssertFalse(a.clipped)
    }

    func testASoundWithFaultsGetsEachProblem() {
        // 300 ms of a constant at full scale: too loud, an offset, a clip, and a step at each end.
        let samples = [Float](repeating: 1, count: 14_400)
        let a = CueAnalysis.of(CueSound(sampleRate: 48_000, left: samples, right: samples))
        XCTAssertTrue(a.clipped)
        XCTAssertEqual(a.dcOffset, 1, accuracy: 1e-6)
        XCTAssertEqual(a.problems(for: .start), [
            "The peak is 0.0 dBFS. It must be -12.0 dBFS.",
            "The first sample is not zero.",
            "The last sample is not zero.",
            "The sound has a DC offset.",
            "The sound clips.",
        ])
        XCTAssertEqual(a.problems(for: .moment).first, "The length is 300 ms. It must be 60 to 150 ms.")
    }

    func testTheMathOfTheSynthAgreesWithTheSystemMath() {
        var x = -40.0
        while x <= 40 {
            XCTAssertEqual(CueMath.sine(x), sin(x), accuracy: 1e-12, "sine of \(x)")
            XCTAssertEqual(CueMath.cosine(x), cos(x), accuracy: 1e-12, "cosine of \(x)")
            x += 0.37
        }
        var y = -30.0
        while y <= 2 {
            let expected = exp(y)
            XCTAssertEqual(CueMath.exponential(y), expected, accuracy: expected * 1e-11, "e to the power \(y)")
            y += 0.23
        }
        XCTAssertEqual(CueMath.gain(decibels: -12), pow(10, -12.0 / 20), accuracy: 1e-12)
        XCTAssertEqual(CueMath.gain(decibels: 0), 1)
        XCTAssertEqual(CueMath.sine(0), 0)
    }

    func testTheNumbersOfTheTableHaveOneDecimal() {
        XCTAssertEqual(CueAnalysis.oneDecimal(-12.04), "-12.0")
        XCTAssertEqual(CueAnalysis.oneDecimal(-19.96), "-20.0")
        XCTAssertEqual(CueAnalysis.oneDecimal(-0.04), "0.0")
        XCTAssertEqual(CueAnalysis.oneDecimal(3.25), "3.3")
    }
}
