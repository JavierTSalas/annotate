import Foundation

/// Finds the parts of a track that hold sound.
///
/// A meeting track can be exact zeros for minutes and then hold one short
/// sentence. A recognizer that reads the whole file can lose that sentence.
/// The transcriber therefore cuts the file at long silences and reads each
/// part with sound on its own.
public enum SpeechRegions {
    /// - Parameters:
    ///   - envelope: RMS level per frame.
    ///   - frameMs: length of one frame.
    ///   - threshold: a frame at or above this level holds sound.
    ///   - minGapSeconds: silences shorter than this stay inside a region.
    ///   - padSeconds: added before and after each region.
    /// - Returns: regions in seconds from the start of the file, in order.
    public static func find(envelope: [Float], frameMs: Int, threshold: Float = 0.002,
                            minGapSeconds: Double = 10, padSeconds: Double = 0.5) -> [ClosedRange<Double>] {
        guard frameMs > 0, !envelope.isEmpty else { return [] }
        let frame = Double(frameMs) / 1000
        let total = Double(envelope.count) * frame
        var regions: [ClosedRange<Double>] = []
        var runStart: Int?
        var lastLoud = 0
        for (i, level) in envelope.enumerated() where level >= threshold {
            if let start = runStart, Double(i - lastLoud - 1) * frame >= minGapSeconds {
                regions.append(Double(start) * frame...Double(lastLoud + 1) * frame)
                runStart = i
            } else if runStart == nil {
                runStart = i
            }
            lastLoud = i
        }
        if let start = runStart { regions.append(Double(start) * frame...Double(lastLoud + 1) * frame) }
        return regions.map { max(0, $0.lowerBound - padSeconds)...min(total, $0.upperBound + padSeconds) }
    }

    /// True when reading the regions alone skips a long silence. Otherwise
    /// the whole file is read in one pass.
    public static func worthSplitting(_ regions: [ClosedRange<Double>], durationSeconds: Double,
                                      minGapSeconds: Double = 10) -> Bool {
        guard let first = regions.first, let last = regions.last else { return false }
        return regions.count > 1 || first.lowerBound >= minGapSeconds
            || durationSeconds - last.upperBound >= minGapSeconds
    }

    /// Moves recognizer times from a cut part back to the time of the file.
    public static func shift(_ phrases: [RecognizedPhrase], by seconds: Double) -> [RecognizedPhrase] {
        phrases.map { p in
            RecognizedPhrase(text: p.text, start: p.start + seconds, end: p.end + seconds,
                             tokens: p.tokens.map { RecognizedToken(text: $0.text, start: $0.start + seconds,
                                                                    end: $0.end + seconds) })
        }
    }
}
