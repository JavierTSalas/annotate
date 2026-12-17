import AnnotateCore
import ArgumentParser
import Foundation

/// Workstream L, sessions app: the same library and review model that the
/// Sessions window uses, from the command line.
extension Sessions {
    struct Library: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List sessions as the Sessions window shows them: title, people, length, sync state.",
            discussion: "With --search, keeps sessions whose title, people, transcript or ink contain every word.")
        @Option(help: "The folder that holds the sessions. Default: ~/Movies/Annotate") var root: String?
        @Option(help: "Words to find.") var search: String?
        @Option(help: "The sync queue file. Default: <support>/sync-queue.json") var syncQueue: String?
        @Flag(help: "Print JSON.") var json = false

        struct Row: Encodable {
            var entry: LibraryEntry
            var match: String?
            var snippet: String?
            var offsetMs: Int64?
        }

        func run() throws {
            let library = SessionLibrary(root: root.map(folderURL) ?? defaultRoot(),
                                         syncQueueURL: syncQueue.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
                                             ?? SessionLibrary.defaultSyncQueueURL)
            library.refresh()
            let hits = library.search(search ?? "")
            if json {
                try printJSON(hits.map {
                    Row(entry: $0.entry, match: search == nil ? nil : $0.place.rawValue, snippet: $0.snippet, offsetMs: $0.offsetMs)
                })
                return
            }
            if hits.isEmpty { print("No sessions."); return }
            for hit in hits {
                let e = hit.entry
                let length = e.durationMs.map { SessionMarkdown.clock($0) } ?? "--:--"
                let people = e.people.isEmpty ? "" : " · " + e.people.map(\.label).joined(separator: ", ")
                print("\(e.startedAt.rfc3339)  \(length)  \(e.moments) moments  \(e.sync.state.rawValue)  \(e.displayTitle)\(people)")
                if let snippet = hit.snippet {
                    print("    \(hit.offsetMs.map { "+" + SessionMarkdown.clock($0) + " " } ?? "")\(snippet)")
                }
            }
        }
    }

    struct Review: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Print the review model of a session: speaker lanes, talk share, moment markers.",
            discussion: "With --at, prints the transcript line that plays at that video position.")
        @Argument(help: "The session folder.") var session: String
        @Option(help: "A video position, for example 00:21 or 21000ms.") var at: String?
        @Option(help: "Print the transcript lines that contain these words.") var find: String?
        @Flag(help: "Print the whole session as Markdown for an agent.") var agent = false

        func run() throws {
            let review = try SessionReview(folder: folderURL(session))
            if agent { print(try review.agentMarkdown()); return }
            if let at {
                let ms = AgentTime.parseDuration(at) ?? 0
                if let i = review.lineIndex(atMs: ms) {
                    let s = review.transcript[i]
                    print("+\(SessionMarkdown.clock(s.offsetMs)) \(SessionReview.label(s.speaker)): \(s.text)")
                } else {
                    print("No line at +\(SessionMarkdown.clock(ms)).")
                }
                return
            }
            if let find {
                for i in review.search(find) {
                    let s = review.transcript[i]
                    print("+\(SessionMarkdown.clock(s.offsetMs)) \(SessionReview.label(s.speaker)): \(s.text)")
                }
                return
            }
            print("\(review.manifest.title ?? review.manifest.id) · \(SessionMarkdown.clock(review.durationMs))")
            print("Recording: \(review.recordingURL?.lastPathComponent ?? "none")")
            for speaker in [Speaker.me, .others] {
                let share = review.talkShare[speaker].map { "\(Int(($0 * 100).rounded()))%" } ?? "-"
                let spans = review.lanes[speaker] ?? []
                print("\(SessionReview.label(speaker)): \(share), \(spans.count) spans")
            }
            for m in review.markers {
                print("Moment \(m.number) at +\(SessionMarkdown.clock(m.positionMs))\(m.screenshot == nil ? " (no screenshot)" : "")")
            }
        }
    }
}
