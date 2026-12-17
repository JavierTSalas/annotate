import AnnotateCore
import ArgumentParser
import Foundation

/// `annotate cues`: the audio cues of the app, as files and as figures.
///
/// The cues come from `CueSynth` in the Core library. No command here plays a sound.
struct CuesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "cues",
        abstract: "Write the audio cues as WAV files, or check their figures. No command plays a sound.",
        discussion: """
        The app has 6 short cues in D major: start, stop, moment, new_words, error and done. \
        They are made from numbers, so each machine gets the same files. \
        These commands write files and print figures only. To hear a cue, use Preview in Settings > Sounds.
        """,
        subcommands: [Export.self, Check.self],
        defaultSubcommand: Check.self)

    struct Export: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Write the 6 cues as WAV files: 48 kHz, 16-bit, stereo. It plays no sound.")
        @Option(help: "The folder for the files. It is made when it is not there.") var out: String

        func run() throws {
            let folder = folderURL(out)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for cue in Cue.allCases {
                let sound = CueSynth.render(cue)
                let analysis = CueAnalysis.of(sound)
                let name = CueSynth.fileName(cue)
                try CueSynth.wav(sound).write(to: folder.appendingPathComponent(name), options: .atomic)
                let ms = pad("\(analysis.durationMs) ms", to: 6, left: true)
                let peak = CueAnalysis.oneDecimal(analysis.peakDBFS)
                print("\(pad(name, to: 24))  \(ms)  \(peak) dBFS")
            }
        }
    }

    struct Check: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Print the figures of each cue: length, peak, loudness, DC offset, spectral centroid. It plays no sound.",
            discussion: "The exit code is 1 when a cue is outside its limits.")
        @Flag(help: "Print JSON.") var json = false

        struct Row: Encodable {
            var cue: String, file: String, label: String, onByDefault: Bool
            var durationMs: Int, peakDbfs: Double, rmsDbfs: Double, dcOffset: Double, centroidHz: Double
            var startsAtZero: Bool, endsAtZero: Bool, clipped: Bool
            var problems: [String]
        }

        func run() throws {
            let rows = Cue.allCases.map(Self.row)
            let good = rows.allSatisfy { $0.problems.isEmpty }
            if json {
                try printJSON(rows)
            } else {
                print("cue        length    peak dBFS  loudness dBFS  DC offset  centroid Hz  zero ends  clipped")
                for row in rows { print(Self.line(row)) }
                for row in rows {
                    for problem in row.problems { print("\(row.cue): \(problem)") }
                }
                print(good ? "All \(rows.count) cues are inside their limits." : "A cue is outside its limits.")
            }
            if !good { throw ExitCode(1) }
        }

        static func row(_ cue: Cue) -> Row {
            let a = CueAnalysis.of(CueSynth.render(cue))
            return Row(cue: cue.rawValue, file: CueSynth.fileName(cue), label: CueSynth.label(cue),
                       onByDefault: CueSynth.onByDefault(cue), durationMs: a.durationMs,
                       peakDbfs: a.peakDBFS, rmsDbfs: a.rmsDBFS, dcOffset: a.dcOffset, centroidHz: a.centroidHz,
                       startsAtZero: a.startsAtZero, endsAtZero: a.endsAtZero, clipped: a.clipped,
                       problems: a.problems(for: cue))
        }

        static func line(_ row: Row) -> String {
            let length = pad("\(row.durationMs) ms", to: 6, left: true)
            let peak = pad(CueAnalysis.oneDecimal(row.peakDbfs), to: 9, left: true)
            let loudness = pad(CueAnalysis.oneDecimal(row.rmsDbfs), to: 13, left: true)
            let offset = pad(abs(row.dcOffset) < CueAnalysis.dcLimit ? "none" : "yes", to: 9, left: true)
            let centroid = pad("\(Int(row.centroidHz.rounded()))", to: 11, left: true)
            let ends = pad(row.startsAtZero && row.endsAtZero ? "yes" : "no", to: 9, left: true)
            let clipped = pad(row.clipped ? "yes" : "no", to: 7, left: true)
            return "\(pad(row.cue, to: 9))  \(length)  \(peak)  \(loudness)  \(offset)  \(centroid)  \(ends)  \(clipped)"
        }
    }
}

/// A text with spaces up to a width, for a column of a table.
private func pad(_ text: String, to width: Int, left: Bool = false) -> String {
    let spaces = String(repeating: " ", count: max(0, width - text.count))
    return left ? spaces + text : text + spaces
}
