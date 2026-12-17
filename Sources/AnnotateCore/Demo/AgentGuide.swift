import Foundation

/// The agent guide: four steps from the demo meeting to an agent that did real work on it.
///
/// The guide is a pure function of what the app knows. The app draws the
/// cards, the checks and the buttons that this model gives. Each step can be
/// skipped, and no step blocks another. The agent can do the work at any
/// time, and the guide follows it.
public struct AgentGuide: Sendable, Equatable {
    public enum Step: String, CaseIterable, Codable, Sendable {
        /// Look at the demo meeting and click a moment.
        case look
        /// Give an agent the Annotate tools.
        case connect
        /// Give the agent the prompt.
        case ask
        /// See the five checks turn on.
        case watch
    }

    public enum State: String, Codable, Sendable {
        case done
        /// The step that the guide asks for now.
        case current
        /// A step after the current one.
        case waiting
        /// The person went past the step without doing it.
        case skipped
    }

    /// What the app knows now. The model is a pure function of this.
    public struct Input: Sendable, Equatable {
        /// The demo meeting is in the library.
        public var demoAdded: Bool
        /// The person clicked a moment of the demo. Step 1 is done.
        public var momentClicked: Bool
        /// The labels of the agents on this Mac, for example "Claude Code" and "Codex".
        public var agentsFound: [String]
        /// The labels of the agents that have the Annotate tools.
        public var agentsConnected: [String]
        /// The prompt was copied, or "Run it for me" was started.
        public var asked: Bool
        /// A "Run it for me" run is in progress.
        public var running: Bool
        /// The state of the five checks, from `DemoChecks.progress`.
        public var progress: DemoProgress?
        /// The steps that the person skipped.
        public var skipped: Set<Step>
        /// The seconds since Copy or Run. Nil when the app does not count them.
        public var secondsSinceAsk: Int?
        /// The last line of the output of a run that failed.
        public var runFailure: String?

        public init(demoAdded: Bool = false, momentClicked: Bool = false, agentsFound: [String] = [], agentsConnected: [String] = [],
                    asked: Bool = false, running: Bool = false, progress: DemoProgress? = nil, skipped: Set<Step> = [],
                    secondsSinceAsk: Int? = nil, runFailure: String? = nil) {
            self.demoAdded = demoAdded
            self.momentClicked = momentClicked
            self.agentsFound = agentsFound
            self.agentsConnected = agentsConnected
            self.asked = asked
            self.running = running
            self.progress = progress
            self.skipped = skipped
            self.secondsSinceAsk = secondsSinceAsk
            self.runFailure = runFailure
        }
    }

    public enum ActionID: String, Codable, Sendable {
        case addDemo = "add_demo"
        case openDemo = "open_demo"
        case connect
        case copyConfig = "copy_config"
        case copyPrompt = "copy_prompt"
        case runForMe = "run_for_me"
        case stopRun = "stop_run"
        case skip
        case recordMeeting = "record_meeting"
        case removeDemo = "remove_demo"
        case resetDemo = "reset_demo"
    }

    /// One button. The app does the work of `id` on the click.
    public struct Action: Sendable, Equatable, Hashable {
        public var id: ActionID
        public var title: String
        /// The main action of its card. A card that is done has none.
        public var primary: Bool
        /// The label of the agent that the action is for, when it is for one.
        public var agent: String?

        public init(id: ActionID, title: String, primary: Bool = false, agent: String? = nil) {
            self.id = id
            self.title = title
            self.primary = primary
            self.agent = agent
        }
    }

    public struct Card: Sendable, Equatable, Hashable, Identifiable {
        public var step: Step
        /// 1 to 4.
        public var number: Int
        public var title: String
        public var body: String
        /// The buttons of the card, the main one first. `skip` is the last.
        public var actions: [Action]
        public var state: State

        public var id: Step { step }

        public init(step: Step, number: Int, title: String, body: String, actions: [Action], state: State) {
            self.step = step
            self.number = number
            self.title = title
            self.body = body
            self.actions = actions
            self.state = state
        }
    }

    /// One of the five live checks.
    public struct CheckRow: Sendable, Equatable, Hashable, Identifiable {
        public var check: DemoProgress.Check
        public var title: String
        public var done: Bool
        /// What the agent must still do. Only the first check that is not done has one.
        public var hint: String?

        public var id: DemoProgress.Check { check }

        public init(check: DemoProgress.Check, title: String, done: Bool, hint: String? = nil) {
            self.check = check
            self.title = title
            self.done = done
            self.hint = hint
        }
    }

    /// The input that the guide was made from.
    public let input: Input

    public init(_ input: Input) {
        self.input = input
    }

    // MARK: Steps

    private func has(_ check: DemoProgress.Check) -> Bool {
        input.progress?.has(check) ?? false
    }

    /// An agent opened the demo. It works, with the guide or without it.
    private var agentStarted: Bool { has(.read) }

    /// All 5 checks pass. The earlier steps do not matter then.
    public var isComplete: Bool { input.progress?.isComplete ?? false }

    /// True when the step did its job.
    public func isDone(_ step: Step) -> Bool {
        switch step {
        case .look: return input.momentClicked
        // An agent that reads the demo is connected, also when the app did not connect it.
        case .connect: return !input.agentsConnected.isEmpty || agentStarted
        case .ask: return input.asked || input.running || agentStarted
        case .watch: return isComplete
        }
    }

    /// True when the guide does not wait for the step: it is done or skipped.
    public func isPassed(_ step: Step) -> Bool {
        if isDone(step) || input.skipped.contains(step) { return true }
        // An agent at work does not wait for a click on a moment.
        if step == .look && agentStarted { return true }
        // A copied prompt passes Connect: the agent may be connected in a way the app does not see.
        return step == .connect && (input.asked || input.running)
    }

    public func state(of step: Step) -> State {
        if isDone(step) { return .done }
        if isPassed(step) { return .skipped }
        return step == current ? .current : .waiting
    }

    /// The first step that the guide waits for. Nil when all are done or skipped.
    public var current: Step? {
        for step in Step.allCases where !isPassed(step) { return step }
        return nil
    }

    /// The 4 progress dots. A dot is on when its step is done or skipped.
    public var dots: [Bool] {
        var list: [Bool] = []
        for step in Step.allCases { list.append(isPassed(step)) }
        return list
    }

    /// The 4 cards, in order.
    public var cards: [Card] {
        var list: [Card] = []
        for step in Step.allCases { list.append(card(step)) }
        return list
    }

    public func card(_ step: Step) -> Card {
        let state = state(of: step)
        var actions: [Action]
        let title: String
        let body: String
        switch step {
        case .look:
            title = "Look at the meeting"
            body = lookBody
            actions = lookActions
        case .connect:
            title = "Connect your agent"
            body = connectBody
            actions = connectActions
        case .ask:
            title = "Ask your agent"
            body = askBody
            actions = askActions
        case .watch:
            title = "Watch it work"
            body = watchBody
            actions = watchActions
        }
        if state == .done {
            for index in actions.indices { actions[index].primary = false }
        }
        if state == .current || state == .waiting {
            actions.append(Action(id: .skip, title: "Skip"))
        }
        let number = (Step.allCases.firstIndex(of: step) ?? 0) + 1
        return Card(step: step, number: number, title: title, body: body, actions: actions, state: state)
    }

    // MARK: Step 1, look

    private var lookBody: String {
        if input.momentClicked { return "You saw a moment: the ink, the screen and the words around it." }
        if !input.demoAdded { return "Add the demo meeting. It is short, made up, and easy to remove." }
        return "This is a meeting with ink. Click a moment."
    }

    private var lookActions: [Action] {
        if input.demoAdded || input.momentClicked { return [] }
        return [Action(id: .addDemo, title: Self.addDemoTitle, primary: true)]
    }

    /// The invitation to draw on the last screen of the demo. Show it only where the person can draw.
    public static let inkInvite = "Now you: circle the sticky note"

    // MARK: Step 2, connect

    private var connectBody: String {
        let connected = input.agentsConnected
        if connected.count == 1 { return "\(connected[0]) is connected." }
        if connected.count > 1 { return "\(Self.list(connected)) are connected." }
        if agentStarted { return "\(agentName) reached the demo. It is connected." }
        let found = input.agentsFound
        if found.isEmpty { return "No agent found on this Mac. Copy the config for your agent." }
        if found.count == 1 { return "Annotate found \(found[0]) on this Mac. Connect it with one click." }
        return "Annotate found \(Self.list(found)) on this Mac. Connect one with a click."
    }

    private var connectActions: [Action] {
        var actions: [Action] = []
        for agent in input.agentsFound where !input.agentsConnected.contains(agent) {
            actions.append(Action(id: .connect, title: "Connect \(agent)", primary: actions.isEmpty, agent: agent))
        }
        if input.agentsFound.isEmpty && input.agentsConnected.isEmpty {
            actions.append(Action(id: .copyConfig, title: "Copy the config", primary: true))
        } else {
            actions.append(Action(id: .copyConfig, title: "Use another agent"))
        }
        return actions
    }

    // MARK: Step 3, ask

    /// The first connected agent that Annotate can run: Claude Code or Codex. Nil without the demo: a run needs it.
    public var runner: String? {
        guard input.demoAdded else { return nil }
        var labels: [String] = []
        for agent in LocalAgent.allCases { labels.append(agent.label.lowercased()) }
        for name in input.agentsConnected where labels.contains(name.lowercased()) { return name }
        return nil
    }

    private var askBody: String {
        if input.running { return "\(runner ?? "Your agent") works on the demo now. You can stop the run at any time." }
        if input.asked { return "Your agent has the prompt. You can copy it again." }
        if agentStarted { return "\(agentName) works on the demo. The prompt is here if you need it." }
        if let runner { return "Copy this prompt for your agent, or let \(runner) run it here." }
        return "Copy this prompt and give it to your agent."
    }

    private var askActions: [Action] {
        let copy = Action(id: .copyPrompt, title: "Copy the prompt")
        if input.running {
            return [Action(id: .stopRun, title: "Stop", agent: runner), copy]
        }
        if let runner {
            return [Action(id: .runForMe, title: "Run it for me", primary: true, agent: runner), copy]
        }
        return [Action(id: .copyPrompt, title: copy.title, primary: true)]
    }

    // MARK: Step 4, watch

    private var checksDone: Int { input.progress?.done.count ?? 0 }
    private var checksTotal: Int { DemoProgress.Check.allCases.count }

    private var watchBody: String {
        if checksDone == 0 { return "The \(checksTotal) checks turn on one by one while your agent works." }
        return "\(checksLine). The Work tab shows what your agent wrote."
    }

    private var watchActions: [Action] {
        let touched = checksDone > 0 || (input.progress?.items ?? 0) > 0
        if touched && !input.running { return [Action(id: .resetDemo, title: "Reset the demo")] }
        return []
    }

    /// The 5 live checks, in order.
    public var checks: [CheckRow] {
        var next: DemoProgress.Check? = .read
        if let progress = input.progress { next = progress.next }
        var rows: [CheckRow] = []
        for check in DemoProgress.Check.allCases {
            let hint: String? = check == next ? self.hint(for: check) : nil
            rows.append(CheckRow(check: check, title: check.title, done: has(check), hint: hint))
        }
        return rows
    }

    /// What the agent must still do for a check.
    public func hint(for check: DemoProgress.Check) -> String {
        switch check {
        case .read:
            return "The agent has not opened the meeting yet."
        case .screens:
            let screens = DemoMeeting.scenes.count
            let seen = min(max(input.progress?.screensSeen ?? 0, input.progress?.momentsWithItems ?? 0), screens)
            if seen == 0 { return "The agent has not looked at the screens yet." }
            return "The agent has looked at \(seen) of \(screens) screens."
        case .misheard:
            return "The agent has not corrected \"\(DemoMeeting.heard)\" yet."
        case .summary:
            return "The agent has not written a summary yet."
        case .stickyNote:
            return "The agent has not said what the sticky note says yet."
        }
    }

    /// "3 of 5 checks pass", or "All 5 checks pass".
    public var checksLine: String {
        if isComplete { return "All \(checksTotal) checks pass" }
        if checksDone == 1 { return "1 of \(checksTotal) checks passes" }
        return "\(checksDone) of \(checksTotal) checks pass"
    }

    /// The seconds after Copy or Run before the guide offers a fix.
    public static let stallSeconds = 45

    /// One calm line with a fix, when a run failed or nothing came from the agent in time.
    public var stallHint: String? {
        if isComplete { return nil }
        if !input.running, let failure = input.runFailure {
            let line = Self.oneLine(failure, limit: 100)
            if line.isEmpty { return "The run stopped. Run it again, or copy the prompt." }
            return "The run stopped: \(line)"
        }
        guard input.asked || input.running, checksDone == 0 else { return nil }
        guard let waited = input.secondsSinceAsk, waited >= Self.stallSeconds else { return nil }
        if input.running { return "Nothing from the run yet. Wait a little more, or stop it and run it again." }
        if input.agentsConnected.isEmpty { return "Nothing yet. Ask your agent: which Annotate tools do you have?" }
        return "Nothing yet. Your agent may wait for your permission in its own window."
    }

    /// The block for the end. Only when all 5 checks pass.
    public var finish: (title: String, body: String, actions: [Action])? {
        guard isComplete else { return nil }
        let record = Action(id: .recordMeeting, title: "Record a real meeting", primary: true)
        let remove = Action(id: .removeDemo, title: "Remove the demo")
        let body = "\(agentName) read the meeting, looked at each screen and wrote the work. Try a real meeting next."
        return (title: "Your agent did real work on a meeting", body: body, actions: [record, remove])
    }

    // MARK: The prompt and the expected answer

    public var expectedTitle: String { "Your agent should say something like this" }
    /// A line for below the expected answer.
    public var expectedCaption: String { "The words of your agent will differ. The facts are the same." }
    public var expectedAnswer: String { DemoMeeting.expectedAnswer }
    public var prompt: String { DemoMeeting.prompt }

    // MARK: Entry points

    /// The places in the app that lead to the guide.
    public enum Entry: String, CaseIterable, Sendable {
        case emptyLibrary = "empty_library"
        case sidebar
        case settings
        case search
        case onboarding
        case afterRecording = "after_recording"
    }

    static let addDemoTitle = "Add Agent Demo"
    static let openDemoTitle = "Open the agent demo"

    /// The words and the action of an entry point.
    /// - Parameters:
    ///   - demoAdded: the demo is in the library. The action opens it then.
    ///   - agentConnected: at least one agent has the Annotate tools.
    public static func entry(_ entry: Entry, demoAdded: Bool, agentConnected: Bool)
        -> (title: String, body: String?, action: Action, showsDot: Bool) {
        let demo = demoAdded ? Action(id: .openDemo, title: openDemoTitle) : Action(id: .addDemo, title: addDemoTitle)
        var main = demo
        main.primary = true
        switch entry {
        case .emptyLibrary:
            let body = demoAdded ? "Open the made-up meeting and watch your agent do real work on it."
                : "Add a made-up meeting and watch your agent do real work on it."
            return (title: "Try the agent demo", body: body, action: main, showsDot: false)
        case .sidebar:
            return (title: "Agents", body: nil, action: demo, showsDot: !agentConnected)
        case .settings:
            let body = "A made-up meeting that shows what your agent can do with Annotate."
            return (title: "Agent demo", body: body, action: demo, showsDot: false)
        case .search:
            let title = demoAdded ? openDemoTitle : "Add the agent demo"
            return (title: title, body: nil, action: Action(id: demo.id, title: title), showsDot: false)
        case .onboarding:
            let body = demoAdded ? "Open the demo meeting and let your agent work on it. You can skip this step."
                : "Add a demo meeting and let your agent work on it. You can skip this step."
            return (title: "Meet your agent", body: body, action: demo, showsDot: false)
        case .afterRecording:
            // This offer is about the meeting of the person, so it does not lead to the demo.
            if agentConnected {
                let body = "Give your agent this prompt. It reads the meeting and writes the action items."
                let copy = Action(id: .copyPrompt, title: "Copy the prompt", primary: true)
                return (title: "Have your agent review it", body: body, action: copy, showsDot: false)
            }
            let body = "Connect an agent first. Then it can read this meeting and write the action items."
            let connect = Action(id: .connect, title: "Connect an agent", primary: true)
            return (title: "Have your agent review it", body: body, action: connect, showsDot: false)
        }
    }

    /// The prompt for a real meeting, for "Have your agent review it".
    /// - Parameter session: the folder name of the session. Nil asks for the latest one.
    public static func reviewPrompt(session: String? = nil) -> String {
        let name = sessionName(session ?? "")
        let open = name.isEmpty ? "Open the latest session." : "Open the session \"\(name)\"."
        return """
        Use the Annotate tools. \(open) Go through each moment and look at its screenshot. \
        Add an action item for each problem or follow-up you find, with the screen and a theme. \
        If the transcript got a word wrong, fix it and add the word to the dictionary. \
        Then set a summary, and tell me what is still open.
        """
    }

    // MARK: Words

    /// The name of the agent that works on the demo, or "Your agent".
    var agentName: String {
        guard let client = input.progress?.agent, client.lowercased() != "me" else { return "Your agent" }
        let label = AgentLiveLine.label(client: client)
        return label == AgentLiveLine.unknownAgent ? "Your agent" : label
    }

    /// "A", "A and B", "A, B and C", or "4 agents".
    static func list(_ names: [String]) -> String {
        if names.count > 3 { return "\(names.count) agents" }
        guard let last = names.last else { return "" }
        if names.count == 1 { return last }
        let head = names.dropLast().joined(separator: ", ")
        return "\(head) and \(last)"
    }

    /// The last line of a text that is not empty, cut to a length that fits a card.
    static func oneLine(_ text: String, limit: Int) -> String {
        let lines = text.split(whereSeparator: \.isNewline)
        var line = ""
        for candidate in lines.reversed() {
            let trimmed = candidate.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                line = trimmed
                break
            }
        }
        if line.count <= limit { return line }
        return String(line.prefix(limit - 1)) + "\u{2026}"
    }

    /// A folder name is safe in a prompt: letters, digits, spaces and a few marks.
    static func sessionName(_ text: String) -> String {
        let marks: Set<Character> = [" ", "-", "_", ".", ":"]
        var kept = ""
        for character in text where character.isLetter || character.isNumber || marks.contains(character) {
            kept.append(character)
        }
        return String(kept.trimmingCharacters(in: .whitespaces).prefix(120))
    }
}
