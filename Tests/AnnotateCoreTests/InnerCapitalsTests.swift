import XCTest
@testable import AnnotateCore

/// Terms with a capital inside them: a recognizer writes `hub spot` or `hubspot`,
/// and the replace pass writes `HubSpot`.
final class InnerCapitalsTests: XCTestCase {
    let now = UTCStamp("2026-12-18T00:00:00.000Z")!

    private func line(_ text: String) -> TranscriptSegment {
        TranscriptSegment(speaker: .me, startedAt: now, endedAt: now.advanced(byMilliseconds: 1_000), offsetMs: 0, text: text)
    }

    private func dictionary(_ terms: String...) throws -> SmartDictionary {
        var d = SmartDictionary()
        for term in terms { try d.add(term, by: .person, now: now) }
        return d
    }

    private func fixed(_ text: String, _ d: SmartDictionary, isKnownWord: (@Sendable (String) -> Bool)? = nil) -> String {
        TranscriptFixer.apply(d, to: [line(text)], isKnownWord: isKnownWord, now: now).segments[0].text
    }

    func testThePartsOfAWord() {
        let table: [(String, [String])] = [
            ("HubSpot", ["Hub", "Spot"]), ("OpenRouter", ["Open", "Router"]), ("SwiftUI", ["Swift", "UI"]),
            ("NSHostingView", ["NS", "Hosting", "View"]), ("FluidAudio", ["Fluid", "Audio"]), ("OpenAI", ["Open", "AI"]),
            ("macOS", ["mac", "OS"]), ("iPhone", ["i", "Phone"]), ("iOS", ["i", "OS"]), ("XCTest", ["XC", "Test"]),
            ("OAuth", ["O", "Auth"]), ("GPT4All", ["GPT4", "All"]), ("PostgreSQL", ["Postgre", "SQL"]),
            // No capital inside.
            ("kubectl", ["kubectl"]), ("Postgres", ["Postgres"]), ("API", ["API"]), ("APIs", ["APIs"]), ("URLs", ["URLs"]),
            ("K8s", ["K8s"]),
            // Not letters and digits only.
            ("Node.js", ["Node.js"]), ("next-auth", ["next-auth"]), ("O'Brien", ["O'Brien"]),
        ]
        for (word, parts) in table { XCTAssertEqual(InnerCapitals.parts(word), parts, word) }
    }

    func testTheTermAsItIsHeard() {
        XCTAssertEqual(InnerCapitals.apart("HubSpot"), "hub spot")
        XCTAssertEqual(InnerCapitals.apart("NSHostingView"), "ns hosting view")
        XCTAssertEqual(InnerCapitals.apart("HubSpot CRM"), "hub spot crm")
        XCTAssertNil(InnerCapitals.apart("kubectl"))
        XCTAssertNil(InnerCapitals.apart("Dana Ruiz"))
        // Parts that are common words, or one letter, are not safe with a space between them.
        for term in ["LinkedIn", "WeWork", "YouTube", "FaceTime", "MySQL", "iPhone", "iOS", "OAuth"] {
            XCTAssertNil(InnerCapitals.apart(term), term)
        }
    }

    func testPartsWithSpacesBecomeTheTermAndTheFixCanBeUndone() throws {
        let d = try dictionary("HubSpot", "OpenRouter", "SwiftUI", "NSHostingView", "FluidAudio")
        let lines = [
            line("We moved the leads from hub spot to Open Router."),
            line("The Swift UI view sits in an NS hosting view, and fluid-audio does the speech."),
            line("Nothing here."),
        ]
        let result = TranscriptFixer.apply(d, to: lines, now: now)
        XCTAssertEqual(result.segments.map(\.text), [
            "We moved the leads from HubSpot to OpenRouter.",
            "The SwiftUI view sits in an NSHostingView, and FluidAudio does the speech.",
            "Nothing here.",
        ])
        XCTAssertEqual(result.fixes, 5)
        XCTAssertEqual(result.used, ["HubSpot": 1, "OpenRouter": 1, "SwiftUI": 1, "NSHostingView": 1, "FluidAudio": 1])
        XCTAssertEqual(result.segments[0].originalText, lines[0].text)
        XCTAssertEqual(result.segments[0].fixes?.map(\.from), ["hub spot", "Open Router"])
        XCTAssertEqual(result.segments[0].fixes?.map(\.to), ["HubSpot", "OpenRouter"])
        XCTAssertEqual(result.segments[0].fixes?.first?.term, "HubSpot")
        XCTAssertEqual(result.segments[0].fixes?.first?.by, "dictionary")
        XCTAssertEqual(TranscriptFixer.mark(result.segments[0]), " (fixed: hub spot → HubSpot, Open Router → OpenRouter)")
        // A second pass changes nothing.
        XCTAssertEqual(TranscriptFixer.apply(d, to: result.segments, now: now), TranscriptFixer.Result(segments: result.segments, fixes: 0, used: [:]))
        // Undo puts the lines back as the recognizer wrote them.
        var undone = result.segments
        XCTAssertEqual(TranscriptFixer.undo(&undone, at: 0).count, 2)
        XCTAssertEqual(TranscriptFixer.undo(&undone, at: 1).count, 3)
        XCTAssertEqual(undone, lines)
    }

    func testAnyCaseInOnePieceBecomesTheTerm() throws {
        let d = try dictionary("HubSpot", "iPhone", "LinkedIn", "macOS")
        XCTAssertEqual(fixed("hubspot, Hubspot and HUBSPOT are one tool.", d), "HubSpot, HubSpot and HubSpot are one tool.")
        XCTAssertEqual(fixed("Hubspot's API on my Iphone, see linkedin and MacOS.", d), "HubSpot's API on my iPhone, see LinkedIn and macOS.")
        // The term as the dictionary has it is right: no fix, no original text.
        let right = TranscriptFixer.apply(d, to: [line("HubSpot and LinkedIn on macOS.")], now: now)
        XCTAssertEqual(right.fixes, 0)
        XCTAssertNil(right.segments[0].originalText)
        XCTAssertNil(right.segments[0].fixes)
        // One right place and one wrong place in a line: one fix.
        let mixed = TranscriptFixer.apply(d, to: [line("HubSpot, not hub spot.")], now: now)
        XCTAssertEqual(mixed.segments[0].text, "HubSpot, not HubSpot.")
        XCTAssertEqual(mixed.fixes, 1)
        XCTAssertEqual(mixed.segments[0].fixes?.map(\.from), ["hub spot"])
    }

    func testALongerWordIsNotCutAndCommonWordsStay() throws {
        let d = try dictionary("HubSpot", "LinkedIn", "WeWork", "FaceTime", "YouTube")
        for text in ["The hubspots are fine.", "A hub spotter.", "This is linked in the doc.", "We work on it.",
                     "I need more face time with you.", "Can you tube the tyre?"] {
            XCTAssertEqual(fixed(text, d), text)
        }
        XCTAssertEqual(fixed("wework and youtube", d), "WeWork and YouTube")
    }

    func testATermWithNoCapitalInsideIsNotRewritten() throws {
        let d = try dictionary("Postgres", "kubectl", "API", "Dana Ruiz")
        for text in ["postgres is down.", "Kubectl is the tool.", "The api of dana ruiz."] {
            XCTAssertEqual(fixed(text, d), text)
        }
    }

    func testAnOrdinaryWordIsNotRewrittenToATermThatDiffersInCapitalsOnly() throws {
        let d = try dictionary("ReAct", "NeXT")
        // "next" is a common first word. No lexicon is necessary for it.
        XCTAssertEqual(fixed("The next step.", d), "The next step.")
        // With a lexicon, "react" stays. Its parts with a space are still the term.
        let lexicon: @Sendable (String) -> Bool = { ["react"].contains($0) }
        XCTAssertEqual(fixed("We react to the re act paper.", d, isKnownWord: lexicon), "We react to the ReAct paper.")
        // Without a lexicon the term wins. The fix shows and can be undone.
        XCTAssertEqual(fixed("The react agent.", d), "The ReAct agent.")
    }

    func testTermsOfMoreWordsAndTheLongestFormFirst() throws {
        var d = try dictionary("HubSpot CRM", "HubSpot")
        try d.add("Spot", soundsLike: ["spot bot"], by: .person, now: now)
        XCTAssertEqual(fixed("The hub spot crm and the hubspot portal.", d), "The HubSpot CRM and the HubSpot portal.")
        // A heard form of another term does not cut into the parts.
        XCTAssertEqual(fixed("hub spot bot", d), "HubSpot bot")
    }

    func testOnlyActiveTermsRewrite() throws {
        var d = SmartDictionary()
        _ = d.suggest(SmartDictionary.Observation(text: "OpenRouter", kind: .product, source: .ai), now: now)
        XCTAssertEqual(fixed("open router", d), "open router", "A suggestion changes no transcript")
        try d.add("HubSpot", by: .person, now: now)
        var ignore = SmartDictionary.TermUpdate()
        ignore.state = .ignored
        try d.update("HubSpot", ignore, by: .person, now: now)
        XCTAssertEqual(fixed("hub spot", d), "hub spot", "An ignored term replaces nothing")
    }
}
