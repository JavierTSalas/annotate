import AnnotateCore
import ArgumentParser
import Foundation
#if os(macOS)
import AnnotateInsights
#endif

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

extension Sessions {
    struct Insights: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Write the name, summary, topics, follow-ups and chapters of sessions.",
            discussion: """
            Saves insights.json in each session folder. --model device uses the language model of macOS: private, \
            nothing leaves this Mac. haiku and sonnet run `claude -p` with no tools: the words and the text on the \
            screen go to the model of your Claude Code login. That needs your yes: in the app, or --send-text for this \
            run. Sessions marked to stay away from AI services are never sent. The default is the session_insights_model setting. \
            Set ANNOTATE_CLAUDE_PATH when claude is not on the PATH.
            """)
        @Argument(help: "Session folders. With --all, every session that needs insights.") var sessions: [String] = []
        @Flag(help: "Every session under --root whose insights are missing or stale.") var all = false
        @Option(help: "The folder that holds the sessions. Default: ~/Movies/Annotate") var root: String?
        @Option(help: "device (private, on this Mac), haiku or sonnet. Default: the setting.") var model: String?
        @Flag(help: "Print the prompt and the claude command. Send nothing.") var dryRun = false
        @Flag(help: "Make insights again even when they are current.") var force = false
        @Flag(help: "For haiku and sonnet: yes, send the words, names, window titles and screen text of these sessions to Anthropic.")
        var sendText = false

        private func openLibrary(_ folder: URL) throws -> SessionLibrary {
            let root = folder.deletingLastPathComponent()
            let library = SessionLibrary(root: root, syncQueueURL: nil, indexURL: SessionLibrary.defaultIndexURL(root: root))
            library.refresh()
            return library
        }

        private func seen(_ folder: URL) -> [(offsetMs: Int64?, text: String)] {
            #if os(macOS)
            guard let library = try? openLibrary(folder),
                  let entry = library.entries.first(where: { $0.folder.lastPathComponent == folder.lastPathComponent }) else { return [] }
            return library.seenText(entry)
            #else
            return []
            #endif
        }

        func run() async throws {
            let settings = (try? AnnotateSettings.load(from: SettingsFileOption.defaultURL)) ?? AnnotateSettings()
            let chosen = try model.map {
                guard let m = InsightsModel(rawValue: $0.lowercased()), m != .off else {
                    throw ValidationError("Use --model device, haiku or sonnet.")
                }
                return m
            } ?? settings.sessionInsightsModel
            var folders = sessions.map(folderURL)
            if all {
                let rootURL = root.map(folderURL) ?? settings.sessionsRootURL
                let library = SessionLibrary(root: rootURL, syncQueueURL: nil)
                folders += library.refresh().filter { force || $0.needsInsights }.map(\.folder)
            }
            if !force && !all { folders = folders.filter { InsightsMaker.needsInsights(folder: $0) || dryRun } }
            if folders.isEmpty { print("No session needs insights."); return }
            if dryRun {
                for folder in folders {
                    print("# \(folder.lastPathComponent)")
                    print(try InsightsMaker.input(folder: folder, onScreen: seen(folder)).prompt())
                }
                guard chosen != .device else { print("The model of macOS reads this, on this Mac."); return }
                let exe = ClaudeLocator.find()?.path ?? "claude"
                let runner = ClaudeCodeRunner(executable: URL(fileURLWithPath: exe), model: chosen == .off ? .haiku : chosen)
                print("Command: \(exe) \(runner.arguments.map { $0.contains(" ") || $0.contains("{") ? "'\($0)'" : $0 }.joined(separator: " "))")
                return
            }
            guard chosen != .off else { throw ClaudeCodeRunner.Failure.off }
            let consent = chosen.provider.flatMap { provider in
                sendText ? TextConsent(provider: provider, destination: chosen.destination ?? provider, scope: .allSessions) : settings.textConsent
            }
            let exe = ClaudeLocator.find()
            if chosen.usesClaude, exe == nil {
                throw ValidationError("Claude Code (claude) was not found. Install it, or set ANNOTATE_CLAUDE_PATH.")
            }
            var failed = 0
            for folder in folders {
                let start = Date()
                do {
                    #if os(macOS)
                    let library = try openLibrary(folder)
                    guard let entry = library.entries.first(where: { $0.folder.lastPathComponent == folder.lastPathComponent }) else {
                        throw ValidationError("\(folder.path) is not a session.")
                    }
                    guard case .written(let i) = try await SessionEnricher.enrich(entry, library: library, model: chosen, claude: exe, consent: consent) else {
                        print("\(folder.lastPathComponent): \(entry.displayTitle) (too little to summarize)")
                        continue
                    }
                    #else
                    guard chosen.usesClaude, let exe else { throw ValidationError("Use --model haiku or --model sonnet here.") }
                    let i = try await InsightsMaker.make(folder: folder, runner: ClaudeCodeRunner(executable: exe, model: chosen), consent: consent)
                    #endif
                    print("\(folder.lastPathComponent): \(i.title ?? "-") · \(i.tags.joined(separator: ", ")) (\(Int(Date().timeIntervalSince(start))) s)")
                } catch {
                    failed += 1
                    print("\(folder.lastPathComponent): \(error)")
                }
            }
            if failed > 0 { throw ExitCode(1) }
        }
    }
}
