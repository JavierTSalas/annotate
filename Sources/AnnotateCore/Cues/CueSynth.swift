import Foundation

/// Makes the audio cues from numbers. It plays no sound and reads no file.
///
/// The voice is a soft mallet on a felt bar: sine partials that each decay at
/// their own rate, one short partial out of tune for the touch of the mallet,
/// and a small room of 6 quiet early reflections. All cues are in D major.
///
/// The result is the same on each machine and on each run: there is no random
/// number, no clock and no system math library in the path. See `CueMath`.
public enum CueSynth {
    public static let sampleRate: Double = 48_000

    // MARK: The cues

    /// The samples of a cue. The same cue gives the same samples each time, on each platform.
    public static func render(_ cue: Cue) -> CueSound {
        let score = score(cue)
        let count = sampleCount(ms: score.lengthMs)
        var left = [Double](repeating: 0, count: count)
        var right = [Double](repeating: 0, count: count)
        var center = [Double](repeating: 0, count: count)
        for note in score.notes {
            let voice = voice(note, attackMs: score.attackMs, count: count)
            mix(voice, into: &left, gain: 1 - panDepth * note.pan)
            mix(voice, into: &right, gain: 1 + panDepth * note.pan)
            mix(voice, into: &center, gain: 1)
        }
        let room = lowPass(center, hz: roomToneHz)
        addTaps(leftTaps, of: room, to: &left)
        addTaps(rightTaps, of: room, to: &right)
        fadeOut(&left, ms: score.fadeMs)
        fadeOut(&right, ms: score.fadeMs)
        removeOffset(&left)
        removeOffset(&right)
        setPeak(&left, &right, decibels: score.peakDBFS)
        if count > 0 {
            left[0] = 0
            right[0] = 0
            left[count - 1] = 0
            right[count - 1] = 0
        }
        let toFloat: (Double) -> Float = { Float($0) }
        return CueSound(sampleRate: sampleRate, left: left.map(toFloat), right: right.map(toFloat))
    }

    /// The cue as a WAV file: RIFF WAVE, 48 kHz, 16-bit PCM, stereo.
    public static func wav(_ cue: Cue) -> Data {
        wav(render(cue))
    }

    /// The file name of a cue: "annotate-start.wav", "annotate-new-words.wav".
    public static func fileName(_ cue: Cue) -> String {
        let name = cue.rawValue.replacingOccurrences(of: "_", with: "-")
        return "annotate-\(name).wav"
    }

    /// The name of a cue in Settings.
    public static func label(_ cue: Cue) -> String {
        switch cue {
        case .start: return "Recording starts"
        case .stop: return "Recording stops"
        case .moment: return "Moment saved"
        case .newWords: return "New words"
        case .error: return "Problem"
        case .done: return "All done"
        }
    }

    /// The moment tick is off until the person switches it on. The other cues are on.
    public static func onByDefault(_ cue: Cue) -> Bool {
        cue != .moment
    }

    /// The peak level of a cue in dBFS: -18 for the moment tick, -12 for the others.
    public static func targetPeakDBFS(_ cue: Cue) -> Double {
        cue == .moment ? -18 : -12
    }

    /// The lengths that a cue can have, in milliseconds.
    public static func durationRangeMs(_ cue: Cue) -> ClosedRange<Int> {
        switch cue {
        case .start: return 240...400
        case .stop: return 300...450
        case .moment: return 60...150
        case .newWords: return 120...300
        case .error: return 200...400
        case .done: return 350...650
        }
    }

    // MARK: WAV

    /// A sound as a WAV file: RIFF WAVE, 16-bit PCM, stereo, left sample first.
    public static func wav(_ sound: CueSound) -> Data {
        let frames = min(sound.left.count, sound.right.count)
        let dataBytes = frames * 4
        let rate = UInt32(sound.sampleRate.rounded())
        var data = Data()
        data.reserveCapacity(44 + dataBytes)
        data.append(contentsOf: Array("RIFF".utf8))
        append32(UInt32(36 + dataBytes), to: &data)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        append32(16, to: &data)
        append16(1, to: &data)          // PCM
        append16(2, to: &data)          // channels
        append32(rate, to: &data)
        append32(rate * 4, to: &data)   // bytes for each second
        append16(4, to: &data)          // bytes for each frame
        append16(16, to: &data)         // bits for each sample
        data.append(contentsOf: Array("data".utf8))
        append32(UInt32(dataBytes), to: &data)
        for index in 0..<frames {
            append16(UInt16(bitPattern: pcm16(sound.left[index])), to: &data)
            append16(UInt16(bitPattern: pcm16(sound.right[index])), to: &data)
        }
        return data
    }

    /// A sample as a 16-bit number. A value over full scale stops at full scale.
    static func pcm16(_ sample: Float) -> Int16 {
        let scaled = (Double(sample) * 32_767).rounded()
        if scaled >= 32_767 { return 32_767 }
        if scaled <= -32_767 { return -32_767 }
        return Int16(scaled)
    }

    private static func append16(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8(value >> 8))
    }

    private static func append32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8(value >> 24))
    }

    // MARK: The scores

    /// One strike of the mallet.
    struct Note: Sendable {
        var hz: Double
        /// When the note starts, from the start of the cue.
        var atMs: Double
        var gain: Double
        /// The time in which the fundamental falls to 37 %. The upper partials fall faster.
        var decayMs: Double
        /// The level of the partials 2, 3 and 4. 1 is the normal voice, less is darker.
        var brightness: Double
        /// The level of the touch of the mallet.
        var touch: Double
        /// -1 is left, 1 is right. The step is small: see `panDepth`.
        var pan: Double
    }

    /// The notes of one cue, and its length and level.
    struct Score: Sendable {
        var lengthMs: Double
        /// The time of the last fade to zero.
        var fadeMs: Double
        /// The rise time of each note.
        var attackMs: Double
        var peakDBFS: Double
        var notes: [Note]
    }

    static let d4 = 293.66
    static let fSharp4 = 369.99
    static let d5 = 587.33
    static let fSharp5 = 739.99
    static let a5 = 880.0
    static let d6 = 1_174.66
    static let a6 = 1_760.0

    static func score(_ cue: Cue) -> Score {
        let peak = targetPeakDBFS(cue)
        switch cue {
        case .start:
            let low = Note(hz: d5, atMs: 0, gain: 0.80, decayMs: 80, brightness: 1, touch: 1, pan: -0.4)
            let high = Note(hz: a5, atMs: 105, gain: 1, decayMs: 95, brightness: 1, touch: 1, pan: 0.4)
            return Score(lengthMs: 340, fadeMs: 70, attackMs: 4, peakDBFS: peak, notes: [low, high])
        case .stop:
            let high = Note(hz: a5, atMs: 0, gain: 0.85, decayMs: 80, brightness: 1, touch: 1, pan: 0.4)
            let low = Note(hz: d5, atMs: 115, gain: 1, decayMs: 110, brightness: 1, touch: 1, pan: -0.4)
            return Score(lengthMs: 430, fadeMs: 110, attackMs: 4, peakDBFS: peak, notes: [high, low])
        case .moment:
            let tick = Note(hz: d6, atMs: 0, gain: 1, decayMs: 22, brightness: 0.6, touch: 0.8, pan: 0)
            return Score(lengthMs: 120, fadeMs: 40, attackMs: 4, peakDBFS: peak, notes: [tick])
        case .newWords:
            let grace = Note(hz: a6, atMs: 0, gain: 1, decayMs: 70, brightness: 0.7, touch: 0.8, pan: 0)
            return Score(lengthMs: 270, fadeMs: 80, attackMs: 4, peakDBFS: peak, notes: [grace])
        case .error:
            // Darker and shorter than the others: few upper partials, a slow rise, a fast decay.
            let first = Note(hz: fSharp4, atMs: 0, gain: 0.9, decayMs: 62, brightness: 0.4, touch: 0.4, pan: 0.3)
            let second = Note(hz: d4, atMs: 125, gain: 1, decayMs: 72, brightness: 0.4, touch: 0.4, pan: -0.3)
            return Score(lengthMs: 380, fadeMs: 90, attackMs: 6, peakDBFS: peak, notes: [first, second])
        case .done:
            let first = Note(hz: d5, atMs: 0, gain: 0.80, decayMs: 85, brightness: 1, touch: 1, pan: -0.5)
            let second = Note(hz: fSharp5, atMs: 95, gain: 0.88, decayMs: 85, brightness: 1, touch: 1, pan: 0)
            let third = Note(hz: a5, atMs: 190, gain: 1, decayMs: 130, brightness: 1, touch: 1, pan: 0.5)
            return Score(lengthMs: 600, fadeMs: 140, attackMs: 4, peakDBFS: peak, notes: [first, second, third])
        }
    }

    // MARK: The voice

    /// One sine of the voice: a multiple of the note, its level, and its decay as a part of the decay of the note.
    struct Partial: Sendable {
        var ratio: Double
        var level: Double
        var decay: Double
        /// The brightness of the note sets the level of this partial.
        var upper: Bool
    }

    static let partials: [Partial] = [
        Partial(ratio: 1, level: 1, decay: 1, upper: false),
        Partial(ratio: 2, level: 0.30, decay: 0.55, upper: true),
        Partial(ratio: 3, level: 0.11, decay: 0.36, upper: true),
        Partial(ratio: 4, level: 0.035, decay: 0.24, upper: true),
    ]

    /// The touch of the mallet: a little above the 5th partial, and gone in 10 ms.
    static let touchRatio = 5.04
    static let touchLevel = 0.09
    static let touchDecayMs = 10.0

    /// How far a note moves to one side: 8 % of its level at most.
    static let panDepth = 0.08

    /// The room: early reflections as delay in milliseconds and level. The two sides differ by a few milliseconds.
    static let leftTaps: [(ms: Double, level: Double)] = [(17.3, 0.085), (29.1, 0.055), (43.7, 0.035)]
    static let rightTaps: [(ms: Double, level: Double)] = [(19.9, 0.085), (26.3, 0.055), (47.9, 0.035)]
    /// The walls of the room are soft: the reflections lose their highs above this frequency.
    static let roomToneHz = 3_200.0

    static func sampleCount(ms: Double) -> Int {
        Int((ms * sampleRate / 1_000).rounded())
    }

    /// One note in a buffer of `count` samples. The note starts at zero and rises on a raised cosine.
    static func voice(_ note: Note, attackMs: Double, count: Int) -> [Double] {
        var out = [Double](repeating: 0, count: count)
        let start = sampleCount(ms: note.atMs)
        guard start < count else { return out }
        for partial in partials {
            let level = partial.upper ? partial.level * note.brightness : partial.level
            addSine(hz: note.hz * partial.ratio, level: level, decayMs: note.decayMs * partial.decay, from: start, to: &out)
        }
        addSine(hz: note.hz * touchRatio, level: touchLevel * note.touch, decayMs: touchDecayMs, from: start, to: &out)
        let attack = max(1, sampleCount(ms: attackMs))
        var index = 0
        while index < count - start {
            var rise = 1.0
            if index < attack {
                let part = Double(index) / Double(attack)
                rise = 0.5 - 0.5 * CueMath.cosine(CueMath.pi * part)
            }
            out[start + index] *= rise * note.gain
            index += 1
        }
        return out
    }

    /// Adds a sine that decays, from the sample `from` to the end.
    static func addSine(hz: Double, level: Double, decayMs: Double, from: Int, to out: inout [Double]) {
        guard level != 0, hz < sampleRate / 2 else { return }
        let decaySamples = decayMs * sampleRate / 1_000
        let step = CueMath.exponential(-1 / decaySamples)
        let turnsForSample = hz / sampleRate
        var envelope = level
        var index = 0
        while from + index < out.count {
            let turns = turnsForSample * Double(index)
            let part = turns - turns.rounded()
            out[from + index] += envelope * CueMath.sine(2 * CueMath.pi * part)
            envelope *= step
            index += 1
        }
    }

    static func mix(_ source: [Double], into target: inout [Double], gain: Double) {
        for index in 0..<min(source.count, target.count) {
            target[index] += source[index] * gain
        }
    }

    /// A low-pass filter with one pole.
    static func lowPass(_ input: [Double], hz: Double) -> [Double] {
        let amount = 1 - CueMath.exponential(-2 * CueMath.pi * hz / sampleRate)
        var out = input
        var state = 0.0
        for index in 0..<input.count {
            state += amount * (input[index] - state)
            out[index] = state
        }
        return out
    }

    static func addTaps(_ taps: [(ms: Double, level: Double)], of source: [Double], to target: inout [Double]) {
        for tap in taps {
            let delay = sampleCount(ms: tap.ms)
            var index = delay
            while index < target.count {
                target[index] += tap.level * source[index - delay]
                index += 1
            }
        }
    }

    /// Brings the last part of the sound to zero on a raised cosine, so that the end has no click.
    static func fadeOut(_ samples: inout [Double], ms: Double) {
        let length = min(samples.count, sampleCount(ms: ms))
        guard length > 0 else { return }
        let first = samples.count - length
        for index in 0..<length {
            let part = Double(index + 1) / Double(length)
            samples[first + index] *= 0.5 + 0.5 * CueMath.cosine(CueMath.pi * part)
        }
    }

    /// Makes the mean of the samples zero. It takes the mean away on a slow arch,
    /// zero at the two ends, so that the start and the end stay at zero.
    static func removeOffset(_ samples: inout [Double]) {
        let count = samples.count
        guard count > 2 else { return }
        var arch = [Double](repeating: 0, count: count)
        var archSum = 0.0
        var sum = 0.0
        for index in 0..<count {
            let part = Double(index) / Double(count - 1)
            let value = 0.5 - 0.5 * CueMath.cosine(2 * CueMath.pi * part)
            arch[index] = value
            archSum += value
            sum += samples[index]
        }
        guard archSum > 0 else { return }
        let scale = sum / archSum
        for index in 0..<count {
            samples[index] -= scale * arch[index]
        }
    }

    /// Scales the two channels by one factor, so that the highest sample is at the level.
    static func setPeak(_ left: inout [Double], _ right: inout [Double], decibels: Double) {
        var peak = 0.0
        for value in left { peak = max(peak, abs(value)) }
        for value in right { peak = max(peak, abs(value)) }
        guard peak > 0 else { return }
        let scale = CueMath.gain(decibels: decibels) / peak
        for index in 0..<left.count { left[index] *= scale }
        for index in 0..<right.count { right[index] *= scale }
    }
}
