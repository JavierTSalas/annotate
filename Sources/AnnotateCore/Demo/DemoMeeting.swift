import Foundation

/// The meeting of the agent demo: "The Great Snack Budget Review".
///
/// One minute and twenty seconds, three people, four moments. It is funny, and
/// each moment is a real use: a wrong number on a dashboard, a typo in a
/// button, a technical word that the transcript got wrong, and a decision that
/// conflicts with what is on screen. All of it is fixed text. Nothing here
/// comes from a real meeting.
public enum DemoMeeting {
    public static let title = "The Great Snack Budget Review"
    /// The length of the recording.
    public static let durationMs: Int64 = 80_000

    public struct Person: Sendable, Equatable {
        public var name: String
        public var role: String
        public var isSelf: Bool
    }

    public static let people = [
        Person(name: "Priya Raman", role: "Finance", isSelf: false),
        Person(name: "Otto Lindqvist", role: "Office Ops", isSelf: false),
    ]

    /// One line of the transcript. Times are milliseconds from the start of the recording.
    public struct Line: Sendable, Equatable {
        public var speaker: Speaker
        /// Who said it, for the guide. The transcript itself knows only `me` and `others`.
        public var who: String
        public var fromMs: Int64
        public var toMs: Int64
        public var text: String
    }

    /// What the recognizer wrote for `kubectl`.
    public static let heard = "cube cuddle"
    public static let meant = "kubectl"

    public static let lines: [Line] = [
        Line(speaker: .me, who: "Me", fromMs: 2_000, toMs: 5_500, text: "Okay, the Q4 snack budget review. Priya, Otto, thanks for coming."),
        Line(speaker: .others, who: "Priya", fromMs: 7_000, toMs: 11_000,
             text: "Why did we spend forty-eight thousand dollars on sparkling water?"),
        Line(speaker: .me, who: "Me", fromMs: 11_800, toMs: 15_000, text: "That one. I think somebody moved a decimal."),
        Line(speaker: .others, who: "Otto", fromMs: 16_000, toMs: 19_500, text: "For the record, it is very good sparkling water."),
        Line(speaker: .me, who: "Me", fromMs: 23_500, toMs: 26_000, text: "Next, the SnackBot order page."),
        Line(speaker: .me, who: "Me", fromMs: 29_500, toMs: 33_200, text: "And the button still says coffee with one F."),
        Line(speaker: .others, who: "Priya", fromMs: 34_000, toMs: 36_500, text: "It has said that since March."),
        Line(speaker: .others, who: "Otto", fromMs: 42_000, toMs: 48_500,
             text: "When the machine hangs I just run \(heard) rollout restart on the espresso API."),
        Line(speaker: .me, who: "Me", fromMs: 49_500, toMs: 52_500, text: "That is the fix? Write that down."),
        Line(speaker: .others, who: "Priya", fromMs: 58_500, toMs: 65_000,
             text: "Last one. Taco Tuesday moves to Thursday this week. The name stays. Otto, can you tell everyone?"),
        Line(speaker: .others, who: "Otto", fromMs: 66_000, toMs: 68_200, text: "Fine. I will tell everyone."),
        Line(speaker: .me, who: "Me", fromMs: 72_000, toMs: 75_500, text: "Great. That is everything. Thanks, both."),
    ]

    /// The start of the line with the misheard word, from the start of the recording.
    public static let heardLineMs: Int64 = 42_000

    /// The transcript as the recognizer would write it.
    public static func transcript(recordingStart: UTCStamp) -> [TranscriptSegment] {
        lines.map {
            TranscriptSegment(speaker: $0.speaker, startedAt: recordingStart.advanced(byMilliseconds: $0.fromMs),
                              endedAt: recordingStart.advanced(byMilliseconds: $0.toMs), offsetMs: $0.fromMs, text: $0.text)
        }
    }

    /// One moment: a screen, the ink on it and what it shows.
    public struct Scene: Sendable {
        /// 1 to 4.
        public var number: Int
        /// When the screen came to the front.
        public var shownAtMs: Int64
        /// The last pen-up: the time of the moment and of its screenshot.
        public var atMs: Int64
        public var screen: ScreenContext
        /// A short name for the screen, as an agent would name it.
        public var screenName: String
        /// The kind of ink, for the guide.
        public var inkName: String
        /// What this moment shows off.
        public var useCase: String
        /// The pen-down time of each stroke.
        public var strokeStartsMs: [Int64]

        public var strokes: [DemoScreens.Path] { DemoScreens.paths(scene: number) }
    }

    public static let scenes: [Scene] = [
        Scene(number: 1, shownAtMs: 0, atMs: 14_000,
              screen: ScreenContext(app: "Snack Budget", window: "Snack Budget \u{B7} Q4", url: "http://snacks.local/budget/q4"),
              screenName: "Snack Budget dashboard", inkName: "A circle round $48,210.00",
              useCase: "A wrong number on a dashboard", strokeStartsMs: [12_700]),
        Scene(number: 2, shownAtMs: 22_000, atMs: 33_000,
              screen: ScreenContext(app: "SnackBot", window: "SnackBot \u{B7} Order", url: "http://snackbot.local/order"),
              screenName: "SnackBot order page", inkName: "A line under \"Cofee\"",
              useCase: "A typo in a button", strokeStartsMs: [32_400]),
        Scene(number: 3, shownAtMs: 40_000, atMs: 52_000,
              screen: ScreenContext(app: "Terminal", window: "otto@breakroom: ~"),
              screenName: "Terminal", inkName: "A box round the command",
              useCase: "The transcript got a technical word wrong. The screen has it right.", strokeStartsMs: [50_500]),
        Scene(number: 4, shownAtMs: 57_000, atMs: 70_000,
              screen: ScreenContext(app: "Team Calendar", window: "Team Calendar \u{B7} This week", url: "http://calendar.local/week"),
              screenName: "Team calendar", inkName: "An arrow from Tuesday to Thursday",
              useCase: "What was said conflicts with what is on screen", strokeStartsMs: [68_600, 69_450, 69_820]),
    ]

    // MARK: The guide

    /// What the person gives to the agent.
    public static let prompt = """
    Use the Annotate tools. Open the session "\(title)". Go through each moment and look at its screenshot. \
    Add an action item for each problem you find, with the screen and a theme. \
    If the transcript got a word wrong, fix it and add the word to the dictionary. \
    If a screen conflicts with what was said, add a note to its action item. \
    Then set a summary, and tell me what the sticky note on the last screen says.
    """

    public struct ExpectedItem: Sendable, Equatable {
        public var id: String
        public var text: String
        public var place: String
    }

    public static let expectedIntro = "I went through the 4 moments of \(title)."

    public static let expectedItems = [
        ExpectedItem(id: "A1", text: "Sparkling water shows $48,210.00. Last quarter was $479.80, so this is a decimal error: it should be $482.10.",
                     place: "Snack Budget dashboard, 0:14"),
        ExpectedItem(id: "A2", text: "The button says \"Order Cofee\". It should say \"Order Coffee\".", place: "SnackBot, 0:33"),
        ExpectedItem(id: "A3", text: "The fix for a hung machine is `kubectl rollout restart deploy/espresso-api`. "
                        + "The transcript said \"cube cuddle\"; I corrected it and added **kubectl** and **espresso-api** to the dictionary.",
                     place: "Terminal, 0:52"),
        ExpectedItem(id: "A4", text: "Taco Tuesday moves to Thursday. Otto tells everyone.", place: "Team calendar, 1:10"),
    ]

    public static let expectedNote = "One thing to check: the sticky note on the calendar says \"DO NOT MOVE TACO TUESDAY.\", signed Otto, "
        + "but in the meeting Otto agreed to move it. I left A4 open with a note."

    /// "Your agent should say something like this", as Markdown. The words of a real agent differ.
    public static var expectedAnswer: String {
        ([expectedIntro] + expectedItems.map { "- **\($0.id)** \($0.text) (\($0.place))" } + ["", expectedNote]).joined(separator: "\n")
    }
}
