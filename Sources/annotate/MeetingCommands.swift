import AnnotateCore
import ArgumentParser
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(macOS)
import AnnotateDrive
import AnnotateMeetings
#endif

// Meetings: find a call (Google Meet now, more providers later), offer to
// record it, and store its title, code and invitees in the session.

struct Meetings: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "meetings",
        abstract: "Detect meeting calls and read their title, code and invitees.",
        subcommands: subcommandList
    )

    /// `agenda` needs the Google sign-in of the Drive target, which is macOS only.
    static var subcommandList: [any ParsableCommand.Type] {
        var list: [any ParsableCommand.Type] = [Providers.self, Parse.self, Detect.self, Watch.self, Replay.self, Calendar.self]
        #if os(macOS)
        list.append(Agenda.self)
        #endif
        return list
    }

    struct Providers: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the meeting providers.")
        func run() {
            for p in MeetingProviders.all {
                let apps = p.nativeAppBundleIDs.isEmpty ? "browser" : p.nativeAppBundleIDs.joined(separator: ", ")
                print("\(p.id)  \(p.displayName)  (\(apps))")
            }
        }
    }

    struct Parse: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Parse one window title or address. Prints the match as JSON, or exits 1.")
        @Option(help: "Window or tab title.") var title: String?
        @Option(help: "Page address.") var url: String?
        @Option(help: "Bundle id of the app.") var app = "com.google.Chrome"

        func run() throws {
            let signal = MeetingSignal(kind: url == nil ? .window : .tab, appBundleID: app, title: title, url: url)
            guard let match = MeetingProviders.matches(in: [signal]).first else {
                print("No meeting.")
                throw ExitCode(1)
            }
            struct Out: Encodable { var meeting: MeetingInfo; var capturingMedia: Bool }
            try printJSON(Out(meeting: match.meeting, capturingMedia: match.capturingMedia))
        }
    }

    struct Detect: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Read this Mac once: browser windows, microphone use and meeting matches.")
        @Flag(help: "Print JSON.") var json = false

        func run() async throws {
            #if os(macOS)
            let snapshot = await SystemMeetingSignalSource().snapshot()
            let matches = MeetingProviders.matches(in: snapshot.signals)
            if json {
                struct Out: Encodable { var snapshot: MeetingSnapshot; var meetings: [MeetingInfo] }
                return try printJSON(Out(snapshot: snapshot, meetings: matches.map(\.meeting)))
            }
            print("Windows of browsers: \(snapshot.signals.count)")
            if snapshot.signals.isEmpty {
                print("  No titles. Grant Screen Recording to the app that runs this command.")
            }
            for s in snapshot.signals { print("  \(s.appBundleID)  \(s.title ?? "")") }
            let users = snapshot.microphoneUsers.map { $0.isEmpty ? "none" : $0.joined(separator: ", ") } ?? "unknown"
            print("Microphone in use by: \(users)")
            if matches.isEmpty { print("Meetings: none") }
            for m in matches {
                let live = snapshot.microphoneUsers.map {
                    BrowserCatalog.anyProcess($0, carriesAudioOf: m.meeting.app ?? "")
                } ?? false
                print("Meeting: \(m.meeting.providerName)  code: \(m.meeting.code ?? "-")  title: \(m.meeting.title ?? "-")  "
                      + "app: \(m.meeting.app ?? "-")  in call: \(live || m.capturingMedia ? "yes" : "not yet")")
            }
            #else
            throw ValidationError("annotate meetings detect needs macOS. Use `annotate meetings replay` on other systems.")
            #endif
        }
    }

    struct Watch: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Watch this Mac and print one JSON line for each meeting event.")
        @Option(help: "Stop after this many seconds. 0 means never.") var seconds = 0
        @Option(help: "Milliseconds between two reads.") var intervalMs: Int64 = 2_000

        func run() async throws {
            #if os(macOS)
            let monitor = AnnotateMeetings.systemMonitor(intervalMs: intervalMs)
            let stream = monitor.events()
            let deadline = seconds > 0 ? Date().addingTimeInterval(TimeInterval(seconds)) : nil
            let printer = Task {
                for await event in stream { try? printEventLine(event) }
            }
            if let deadline {
                try? await Task.sleep(nanoseconds: UInt64(max(0, deadline.timeIntervalSinceNow) * 1_000_000_000))
                printer.cancel()
            } else {
                await printer.value
            }
            #else
            throw ValidationError("annotate meetings watch needs macOS. Use `annotate meetings replay` on other systems.")
            #endif
        }
    }

    struct Replay: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Run the detector over recorded snapshots (a JSON array) and print the events.")
        @Argument(help: "A JSON file: an array of snapshots, as `annotate meetings detect --json` prints them.")
        var file: String
        @Option(help: "Recording policy for the advice: off, offer or auto.") var policy: String = "offer"

        func run() throws {
            let data = try Data(contentsOf: URL(fileURLWithPath: (file as NSString).expandingTildeInPath))
            let snapshots = try AnnotateJSON.decoder().decode([MeetingSnapshot].self, from: data)
            guard let p = MeetingRecordingPolicy(rawValue: policy) else {
                throw ValidationError("Use off, offer or auto.")
            }
            let start = snapshots.first?.atMs ?? 0
            var detector = MeetingDetector(anchor: ClockAnchor(utc: .now(), monotonicMs: start))
            var recording = false
            for s in snapshots {
                for event in detector.observe(s) {
                    try printEventLine(event)
                    for action in MeetingAdvisor.actions(for: event, policy: p, isRecording: recording,
                                                         startedForThisMeeting: recording) {
                        print("  -> \(action.label)")
                        if case .startRecording = action { recording = true }
                        if case .stopRecording = action { recording = false }
                    }
                }
            }
        }
    }

    struct Calendar: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Find the Google Calendar event of a meeting code and print its title and invitees.",
            discussion: "Reads an access token with the calendar.events.readonly scope from ANNOTATE_GOOGLE_ACCESS_TOKEN.")
        @Option(help: "Meeting code, for example abc-defg-hij.") var code: String
        @Option(help: "UTC time of the call. Default: now.") var at: String?

        func run() async throws {
            guard let token = ProcessInfo.processInfo.environment["ANNOTATE_GOOGLE_ACCESS_TOKEN"], !token.isEmpty else {
                throw ValidationError("Set ANNOTATE_GOOGLE_ACCESS_TOKEN to a token with \(GoogleCalendar.scope).")
            }
            let when = try at.map { text -> UTCStamp in
                guard let s = GoogleCalendar.parseTime(text) else { throw ValidationError("Bad time: \(text)") }
                return s
            } ?? UTCStamp.now()
            let enricher = GoogleCalendarEnricher(accessToken: { token }, fetch: { request in
                let (data, response) = try await URLSession.shared.data(for: request)
                return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
            })
            let meeting = MeetingInfo(provider: .googleMeet, providerName: "Google Meet", code: code,
                                      url: GoogleMeetProvider.joinURL(code: code))
            let out = try await enricher.enrich(meeting, at: when)
            if out.calendarEventId == nil { print("No calendar event has this code near \(when.rfc3339).") }
            try printJSON(out)
        }
    }
}

#if os(macOS)
extension Meetings {
    /// The calendar invites around today, with the sessions that recorded them.
    struct Agenda: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List calendar invites by date, with the sessions that recorded them.",
            discussion: "Reads Google Calendar with the Google sign-in of Annotate. Changes nothing.")
        @Option(help: "Days before today.") var back = 14
        @Option(help: "Days after today.") var ahead = 7
        @Flag(help: "Print JSON.") var json = false
        @OptionGroup var root: AgentRootOption

        func run() async throws {
            let auth = GoogleAuth(client: DriveSettings.load().oauthClient, store: TokenStores.standard())
            let token: String
            do { token = try await auth.validAccessToken(requiring: GoogleOAuth.calendarScope) } catch {
                throw AgentCLIError("Google Calendar is not connected: \(error)")
            }
            let today = Foundation.Calendar.current.startOfDay(for: Date())
            let from = UTCStamp(date: today.addingTimeInterval(-Double(back) * 86_400))
            let to = UTCStamp(date: today.addingTimeInterval(Double(ahead + 1) * 86_400))
            let events = try await MeetingCalendar.events(from: from, to: to, accessToken: token) { request in
                let (data, response) = try await URLSession.shared.data(for: request)
                return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
            }
            let library = SessionLibrary(root: root.url)
            let sessions = library.refresh().filter { $0.startedAt >= from && $0.startedAt < to }
            let items = MeetingCalendar.join(events: events, sessions: sessions).filter { $0.eventId != nil }
            if json { return try printJSON(items) }
            if items.isEmpty { print("No invites between \(from.rfc3339) and \(to.rfc3339).") }
            for i in items {
                let when = i.start.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
                let who = i.people.isEmpty ? "no guests" : "\(i.people.count) invited"
                print("\(when)  \(i.title)  (\(who))" + (i.isRecorded ? "  recorded: \(i.sessionIds.joined(separator: ", "))" : ""))
            }
        }
    }
}
#endif

func printEventLine(_ event: MeetingEvent) throws {
    print(String(decoding: try AnnotateJSON.encoder(pretty: false).encode(event), as: UTF8.self))
}

extension MeetingAction {
    var label: String {
        switch self {
        case .offerRecording(let m): return "offer to record \"\(MeetingAdvisor.sessionTitle(for: m))\""
        case .startRecording(let m): return "start recording \"\(MeetingAdvisor.sessionTitle(for: m))\""
        case .attach: return "store the meeting in the session"
        case .offerStop: return "offer to stop the recording"
        case .stopRecording: return "stop the recording"
        case .lookUpCalendar: return "look up the calendar event"
        }
    }
}
