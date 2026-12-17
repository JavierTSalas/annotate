import AnnotateCore
import ArgumentParser
import Foundation

/// `annotate demo`: the agent demo, a short made-up meeting to try an agent on.
///
/// The app has the same demo behind "Add Agent Demo". Both use `DemoSession`,
/// so the content is the same.
struct DemoCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "demo",
        abstract: "Add, check, reset or remove the agent demo: \"\(DemoMeeting.title)\".",
        discussion: """
        The demo is a meeting of 80 seconds with 4 moments. Each moment is a real use: a wrong number, a typo, \
        a word that the transcript got wrong, and a decision that conflicts with the screen. \
        Add it, give the prompt to your agent, and see 5 checks pass.
        """,
        subcommands: [Add.self, Prompt.self, Status.self, Reset.self, Remove.self],
        defaultSubcommand: Status.self)

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Write the demo session. A demo that is there stays as it is.")
        @OptionGroup var root: AgentRootOption
        @Flag(help: "Print JSON.") var json = false

        func run() throws {
            let folder = try DemoSession.add(root: root.url)
            if json { return try printJSON(["path": folder.path, "id": folder.lastPathComponent]) }
            print(folder.path)
            print("Next: annotate demo prompt")
        }
    }

    struct Prompt: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print the prompt to give to your agent.")
        @Flag(help: "Print what a good answer looks like instead.") var expected = false

        func run() {
            print(expected ? DemoMeeting.expectedAnswer : DemoMeeting.prompt)
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print the 5 checks of the demo.")
        @OptionGroup var root: AgentRootOption
        @Flag(help: "Print JSON.") var json = false

        struct Row: Encodable {
            var check: String, title: String, done: Bool
        }
        struct Report: Encodable {
            var path: String, agent: String?, complete: Bool, screensSeen: Int, momentsWithItems: Int, items: Int, checks: [Row]
        }

        func run() throws {
            guard let folder = DemoSession.find(root: root.url) else {
                throw AgentCLIError("No demo in \(root.url.path). Run: annotate demo add")
            }
            let p = DemoChecks.progress(folder: folder, dictionary: DictionaryStore(), activity: AgentActivityLog())
            let rows = DemoProgress.Check.allCases.map { Row(check: $0.rawValue, title: $0.title, done: p.has($0)) }
            if json {
                return try printJSON(Report(path: folder.path, agent: p.agent, complete: p.isComplete, screensSeen: p.screensSeen,
                                            momentsWithItems: p.momentsWithItems, items: p.items, checks: rows))
            }
            print(folder.lastPathComponent)
            for row in rows { print("\(row.done ? "✓" : "○") \(row.title)") }
            if let agent = p.agent { print("Agent: \(agent)") }
            print(p.isComplete ? "All 5 checks pass." : "\(p.done.count) of 5. Give your agent the prompt: annotate demo prompt")
        }
    }

    struct Reset: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Put the demo back to its first state: no work, no transcript fix, no word that it taught.")
        @OptionGroup var root: AgentRootOption

        func run() throws {
            guard let folder = try DemoSession.reset(root: root.url, dictionary: DictionaryStore(), activity: AgentActivityLog()) else {
                throw AgentCLIError("No demo in \(root.url.path). Run: annotate demo add")
            }
            print("Reset \(folder.lastPathComponent)")
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Delete the demo and the words that it taught. You can add it again.")
        @OptionGroup var root: AgentRootOption

        func run() throws {
            let gone = try DemoSession.remove(root: root.url, dictionary: DictionaryStore(), activity: AgentActivityLog())
            print(gone ? "Removed the demo." : "No demo in \(root.url.path).")
        }
    }
}
