import AnnotateCore
import ArgumentParser
import Foundation

/// `annotate dictionary`: the names and technical words that Annotate knows.
///
/// The person owns the dictionary. These commands act as the person: they can
/// pin, delete and bring back a term. An agent works through `annotate mcp`,
/// with limits.
struct DictionaryCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "dictionary",
        abstract: "List and change the dictionary of names and technical words, and fix a transcript line.",
        discussion: """
        The dictionary is dictionary.json in the Annotate support folder. \
        It grows from the people of a meeting, the screens, corrections and the work of agents. \
        ANNOTATE_SUPPORT_DIR selects another support folder.
        """,
        subcommands: [List.self, Add.self, Update.self, Ignore.self, Remove.self, Changes.self, Undo.self,
                      Vocabulary.self, Learn.self, Fix.self],
        defaultSubcommand: List.self)

    struct FileOption: ParsableArguments {
        @Option(name: .customLong("file"), help: "The dictionary file. Default: dictionary.json in the support folder.")
        var file: String?
        var store: DictionaryStore { file.map { DictionaryStore(url: folderURL($0)) } ?? DictionaryStore() }
    }

    static func kind(_ raw: String?) throws -> DictionaryTerm.Kind? {
        guard let raw else { return nil }
        guard let k = DictionaryTerm.Kind(rawValue: raw) else {
            throw AgentCLIError("Kind must be one of person, product, acronym, code, other.")
        }
        return k
    }

    static func state(_ raw: String?) throws -> DictionaryTerm.State? {
        guard let raw else { return nil }
        guard let s = DictionaryTerm.State(rawValue: raw) else {
            throw AgentCLIError("State must be one of suggested, active, ignored.")
        }
        return s
    }

    /// Runs a change and prints the term. A refusal of the dictionary is the error text.
    static func change(_ store: DictionaryStore, json: Bool, _ body: (inout SmartDictionary) throws -> DictionaryTerm) throws {
        let term: DictionaryTerm
        do { term = try store.update(body) } catch let failure as DictionaryFailure { throw AgentCLIError(failure) }
        if json { return try printJSON(term) }
        print(term.line)
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print the terms. Ignored terms show only with --state ignored.")
        @Option(help: "Only this state: suggested, active or ignored.") var state: String?
        @Option(help: "Only this kind: person, product, acronym, code or other.") var kind: String?
        @Option(help: "Only terms that have this text, in the term or in a heard form.") var search: String?
        @Flag(help: "Print JSON.") var json = false
        @OptionGroup var file: FileOption

        func run() throws {
            let d = file.store.load()
            let wanted = try DictionaryCommand.state(state)
            var terms = d.filter(state: wanted, kind: try DictionaryCommand.kind(kind), text: search)
            if wanted == nil { terms.removeAll { $0.state == .ignored } }
            if json { return try printJSON(terms) }
            if terms.isEmpty { return print("No terms.") }
            for t in terms { print(t.line) }
        }
    }

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Add a term. It is active at once.")
        @Argument(help: "The term as it must be written, for example kubectl.") var text: String
        @Option(help: "person, product, acronym, code or other.") var kind: String?
        @Option(name: .customLong("sounds-like"), help: "What the recognizer writes for it, for example \"cube cuddle\". Repeat for more.")
        var soundsLike: [String] = []
        @Flag(help: "Pin the term: it never fades and agents cannot change it.") var pin = false
        @Flag(help: "Print JSON.") var json = false
        @OptionGroup var file: FileOption

        func run() throws {
            let k = try DictionaryCommand.kind(kind)
            try DictionaryCommand.change(file.store, json: json) { d in
                var t = try d.add(text, kind: k, soundsLike: soundsLike, by: .person, now: .now())
                if pin {
                    var u = SmartDictionary.TermUpdate()
                    u.pinned = true
                    t = try d.update(t.text, u, by: .person, now: .now())
                }
                return t
            }
        }
    }

    struct Update: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Change a term: its text, kind, heard forms, state or pin.")
        @Argument(help: "The term.") var text: String
        @Option(help: "The new text of the term.") var rename: String?
        @Option(help: "person, product, acronym, code or other.") var kind: String?
        @Option(name: .customLong("add-sounds-like"), help: "A heard form to add. Repeat for more.") var add: [String] = []
        @Option(name: .customLong("remove-sounds-like"), help: "A heard form to remove. Repeat for more.") var remove: [String] = []
        @Option(help: "suggested, active or ignored.") var state: String?
        @Flag(inversion: .prefixedNo, help: "Pin the term, or take the pin off.") var pin: Bool?
        @Flag(help: "Print JSON.") var json = false
        @OptionGroup var file: FileOption

        func run() throws {
            var u = SmartDictionary.TermUpdate()
            u.rename = rename
            u.kind = try DictionaryCommand.kind(kind)
            u.addSoundsLike = add
            u.removeSoundsLike = remove
            u.state = try DictionaryCommand.state(state)
            u.pinned = pin
            try DictionaryCommand.change(file.store, json: json) { try $0.update(text, u, by: .person, now: .now()) }
        }
    }

    struct Ignore: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Ignore a term. It is not used and no source brings it back.")
        @Argument(help: "The term.") var text: String
        @Flag(help: "Print JSON.") var json = false
        @OptionGroup var file: FileOption

        func run() throws {
            var u = SmartDictionary.TermUpdate()
            u.state = .ignored
            try DictionaryCommand.change(file.store, json: json) { try $0.update(text, u, by: .person, now: .now()) }
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Delete a term.",
            discussion: "A source can bring a deleted term back. Use ignore to keep a word out.")
        @Argument(help: "The term.") var text: String
        @OptionGroup var file: FileOption

        func run() throws {
            do {
                let gone = try file.store.update { try $0.remove(text, by: .person) }
                print("Deleted \(gone.text).")
            } catch let failure as DictionaryFailure { throw AgentCLIError(failure) }
        }
    }

    struct Changes: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print what agents changed, the newest first. Each change has an id for undo.")
        @Flag(help: "Print JSON.") var json = false
        @OptionGroup var file: FileOption

        func run() throws {
            let changes = file.store.load().agentChanges
            if json { return try printJSON(changes) }
            if changes.isEmpty { return print("No changes by agents.") }
            for c in changes {
                let note = c.note.map { " (\($0))" } ?? ""
                print("\(c.id) · \(c.at) · \(c.by) · \(c.action.rawValue) · \(c.term)\(note)")
            }
        }
    }

    struct Undo: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Put a term back to what it was before a change of an agent.")
        @Argument(help: "The change id from `annotate dictionary changes`, for example C3.") var id: String
        @OptionGroup var file: FileOption

        func run() throws {
            do {
                let c = try file.store.update { try $0.undo(change: id) }
                print("Undone \(c.id): \(c.action.rawValue) \(c.term).")
            } catch let failure as DictionaryFailure { throw AgentCLIError(failure) }
        }
    }

    struct Vocabulary: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Print the active terms that a speech recognizer gets, one for each line.")
        @Option(help: "The most terms.") var limit = SmartDictionary.vocabularyCap
        @Flag(help: "Print JSON, with the heard forms.") var json = false
        @OptionGroup var file: FileOption

        func run() throws {
            let terms = file.store.load().vocabulary(limit: limit)
            if json { return try printJSON(terms) }
            for t in terms { print(t.text) }
        }
    }

    struct Learn: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Read a session again for the dictionary: its people, its screens and the work of agents.")
        @Argument(help: sessionHelp) var session: String
        @Flag(help: "Print JSON.") var json = false
        @OptionGroup var root: AgentRootOption
        @OptionGroup var file: FileOption

        func run() throws {
            let s = try root.open(session)
            let store = file.store
            do {
                let terms = try DictionaryLearner.learnFromSession(s, in: store) + DictionaryLearner.learnFromWork(s, in: store)
                if json { return try printJSON(terms) }
                if terms.isEmpty { return print("Nothing new.") }
                for t in terms { print(t.line) }
            } catch let failure as DictionaryFailure { throw AgentCLIError(failure) }
        }
    }

    struct Fix: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Fix words in one transcript line. The original stays in the file, and the dictionary learns the pair.",
            discussion: "Without --line or --at, the words must be in one line only.")
        @Argument(help: sessionHelp) var session: String
        @Option(help: "The words as the transcript has them.") var from: String
        @Option(help: "The words as they must be.") var to: String
        @Option(help: "The line number, from 1. `annotate transcript` shows the lines in order.") var line: Int?
        @Option(help: ArgumentHelp("The time of the line. \(timeHelp)")) var at: String?
        @Option(help: "The dictionary term, when --to holds more than the term.") var term: String?
        @Option(help: "person, product, acronym, code or other.") var kind: String?
        @Flag(help: "Change the transcript only. The dictionary learns nothing.") var noDictionary = false
        @Flag(help: "Print JSON.") var json = false
        @OptionGroup var root: AgentRootOption
        @OptionGroup var file: FileOption

        struct Output: Encodable {
            var line: Int
            var text: String
            var fix: TranscriptFix
            var term: DictionaryTerm?
        }

        func run() throws {
            let s = try root.open(session)
            guard !s.transcript.isEmpty else { throw AgentCLIError("This session has no transcript yet.") }
            let done: TranscriptCorrection.Outcome
            do {
                done = try TranscriptCorrection.apply(
                    s, from: from, to: to, line: line, at: try root.resolve(at, s), term: term,
                    kind: try DictionaryCommand.kind(kind), by: .person, store: noDictionary ? nil : file.store)
            } catch let failure as TranscriptFixer.Failure { throw AgentCLIError(failure) }
            if json { return try printJSON(Output(line: done.line, text: done.text, fix: done.fix, term: done.term)) }
            print("Fixed line \(done.line): \(done.fix.from) → \(done.fix.to)")
            print(done.text)
            if let term = done.term { print("Dictionary: " + term.line) }
            if let refusal = done.refusal { print("The dictionary did not take the word: \(refusal)") }
        }
    }
}
