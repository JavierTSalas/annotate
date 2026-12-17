import AnnotateCore
import AnnotateDrive
import AppKit
import Observation

/// Gives a Google access token with a calendar scope, and runs the sign-in.
protocol CalendarAccess: Sendable {
    /// Never shows a system dialog. Throws `Problem.locked` when the sign-in needs the person's OK.
    func token() async throws -> String
    func connect() async throws
    /// Asks the person to let Annotate read its Google sign-in. Only for a click on Allow.
    func allow() async -> Bool
}

/// The Google sign-in of Drive sync, with the calendar scope added.
struct GoogleCalendarAccess: CalendarAccess {
    /// The sign-in to read. Nil: the one of this Mac. A test gives its own.
    var given: GoogleAuth?

    private func auth() throws -> GoogleAuth {
        if let given { return given }
        guard let client = DriveSettings.load().oauthClient else {
            throw CalendarModel.Problem.noClient
        }
        return GoogleAuth(client: client, store: TokenStores.standard())
    }

    func token() async throws -> String {
        let auth = try auth()
        guard await auth.isSignedIn else { throw CalendarModel.Problem.notConnected }
        var other: (any Error)?
        for scope in [GoogleOAuth.calendarScope, GoogleOAuth.calendarReadScope] {
            do {
                return try await auth.validAccessToken(requiring: scope)
            } catch let error as DriveError where error.kind == .keychain {
                // The sign-in is there. macOS asks the person before Annotate can read it.
                throw CalendarModel.Problem.locked
            } catch let error as DriveError where error.kind == .auth {
                // No grant for the calendar, or Google wants a new sign-in.
                continue
            } catch {
                other = error
            }
        }
        // Without a network, the sign-in is still there: it is not "not connected".
        throw other ?? CalendarModel.Problem.notConnected
    }

    func allow() async -> Bool {
        await KeychainAccessPrompt.ask(sync: KeychainAccessPrompt.appSync(), reason: .calendar)
    }

    func connect() async throws {
        _ = try await auth().signIn(open: { url in
            Task { @MainActor in NSWorkspace.shared.open(url) }
        }, extraScopes: [GoogleOAuth.calendarScope])
    }
}

/// The events of the library's time range, kept on this Mac so that meetings show at once and offline.
struct AgendaCache: Codable {
    var fetchedAt: Date
    var events: [GoogleCalendar.Event]
}

/// One week of meetings: Google Calendar events joined with the sessions.
/// Without a calendar connection, it shows the recorded sessions alone.
@MainActor
@Observable
final class CalendarModel {
    enum Problem: Error, Equatable {
        case noClient
        /// No Google sign-in on this Mac, or none for the calendar.
        case notConnected
        /// The sign-in is there, but macOS asks the person before Annotate can read it.
        case locked
    }

    enum Status: Equatable {
        case idle
        case loading
        case ready
        case notConnected
        /// Connected, but Annotate needs the person's OK to read its sign-in. The Allow button asks.
        case locked
        case noClient
        case failed(String)
    }

    private(set) var weekStart: Date
    private(set) var items: [CalendarItem] = []
    private(set) var status: Status = .idle
    @ObservationIgnored private let library: LibraryModel
    @ObservationIgnored private let access: (any CalendarAccess)?
    @ObservationIgnored private var cache: [Date: [GoogleCalendar.Event]] = [:]
    @ObservationIgnored private var generation = 0
    @ObservationIgnored let calendar: Calendar
    /// The state of the meetings in the library: connected, offline, or not set up.
    private(set) var agendaStatus: Status = .idle
    private(set) var agendaDate: Date?
    @ObservationIgnored private var agendaEvents: [GoogleCalendar.Event] = []
    @ObservationIgnored private var agendaTask: Task<Void, Never>?
    @ObservationIgnored private let agendaURL: URL?
    /// Sends one request. Tests replace it.
    @ObservationIgnored var fetch: @Sendable (URLRequest) async throws -> (Data, Int) = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    init(library: LibraryModel, access: (any CalendarAccess)? = GoogleCalendarAccess(), now: Date = Date(),
         calendar: Calendar = .current, agendaURL: URL? = nil) {
        self.agendaURL = agendaURL
        self.library = library
        self.access = access
        self.calendar = calendar
        weekStart = MeetingCalendar.week(containing: now, calendar: calendar)[0]
    }

    var days: [Date] { (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: weekStart) } }

    func move(weeks: Int) {
        weekStart = calendar.date(byAdding: .day, value: 7 * weeks, to: weekStart) ?? weekStart
        Task { await load() }
    }

    func today() {
        weekStart = MeetingCalendar.week(containing: Date(), calendar: calendar)[0]
        Task { await load() }
    }

    /// Joins at once with the cached events, then fetches the week.
    func load(force: Bool = false) async {
        let start = weekStart
        let end = calendar.date(byAdding: .day, value: 7, to: start) ?? start
        rejoin()
        guard let access else { status = .ready; return }
        if cache[start] != nil && !force { status = .ready; return }
        generation += 1
        let mine = generation
        status = .loading
        do {
            let token = try await access.token()
            let events = try await MeetingCalendar.events(from: UTCStamp(date: start), to: UTCStamp(date: end),
                                                          accessToken: token, fetch: fetch)
            guard mine == generation else { return }
            cache[start] = events
            status = .ready
        } catch Problem.noClient {
            status = .noClient
        } catch Problem.notConnected {
            status = .notConnected
        } catch Problem.locked {
            status = .locked
        } catch {
            guard mine == generation else { return }
            status = .failed("\(error)")
        }
        rejoin()
    }

    /// Joins the events of the week with the library. Runs after each library refresh too.
    func rejoin() {
        let start = weekStart
        let end = calendar.date(byAdding: .day, value: 7, to: start) ?? start
        let sessions = library.library.entries.filter { $0.startedAt.date >= start && $0.startedAt.date < end }
        items = MeetingCalendar.join(events: cache[start] ?? [], sessions: sessions)
        if agendaDate != nil { joinAgenda() }
    }

    // MARK: Meetings of the library

    static let agendaBack: TimeInterval = 60 * 86_400, agendaAhead: TimeInterval = 14 * 86_400

    /// Shows the saved meetings at once, then reads the calendar when the copy is older than five minutes.
    func loadAgenda(force: Bool = false) {
        if agendaDate == nil, let agendaURL, let data = try? Data(contentsOf: agendaURL),
           let cache = try? JSONDecoder().decode(AgendaCache.self, from: data) {
            agendaEvents = cache.events
            agendaDate = cache.fetchedAt
            joinAgenda()
        }
        guard let access, agendaTask == nil else { return }
        if !force, let agendaDate, Date().timeIntervalSince(agendaDate) < 300, agendaStatus == .ready { return }
        if agendaEvents.isEmpty { agendaStatus = .loading }
        agendaTask = Task { [weak self] in
            await self?.fetchAgenda(access)
            self?.agendaTask = nil
        }
    }

    /// The tests wait on this.
    func agendaLoaded() async { await agendaTask?.value }

    private func fetchAgenda(_ access: any CalendarAccess) async {
        do {
            let token = try await access.token()
            let now = Date()
            let events = try await MeetingCalendar.events(from: UTCStamp(date: now.addingTimeInterval(-Self.agendaBack)),
                                                          to: UTCStamp(date: now.addingTimeInterval(Self.agendaAhead)),
                                                          accessToken: token, fetch: fetch)
            agendaEvents = events
            agendaDate = now
            agendaStatus = .ready
            if let agendaURL, let data = try? JSONEncoder().encode(AgendaCache(fetchedAt: now, events: events)) {
                try? FileManager.default.createDirectory(at: agendaURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: agendaURL, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: agendaURL.path)
            }
            joinAgenda()
            await nameRecordedCalls()
        } catch Problem.noClient {
            agendaStatus = .noClient
        } catch Problem.notConnected {
            agendaStatus = .notConnected
        } catch Problem.locked {
            agendaStatus = .locked
        } catch {
            // Offline: the saved meetings stay. Say so only when there is nothing to show.
            agendaStatus = agendaEvents.isEmpty ? .failed("The calendar did not answer. Annotate tries again when you are online.") : .ready
        }
    }

    private func joinAgenda() {
        let a = MeetingCalendar.agenda(events: agendaEvents, sessions: library.library.entries, now: .now())
        library.setAgenda(upcoming: a.upcoming, missed: a.missed)
    }

    /// Writes the title, the times and the invitees of a sure match into the session.
    private func nameRecordedCalls() async {
        let found = library.library.entries.compactMap { e in
            MeetingCalendar.event(for: e, in: agendaEvents).map { (e.folder, $0) }
        }
        guard !found.isEmpty else { return }
        await Task.detached(priority: .utility) {
            for (folder, event) in found {
                guard let meeting = try? SessionStore.load(folder: folder).meeting else { continue }
                _ = try? SessionStore.attachMeeting(GoogleCalendar.enrich(meeting, with: event), folder: folder)
            }
        }.value
        await library.refresh()
    }

    func connect() {
        guard let access else { return }
        agendaStatus = .loading
        status = .loading
        Task {
            do {
                try await access.connect()
                await load(force: true)
                loadAgenda(force: true)
            } catch Problem.noClient {
                status = .noClient
                agendaStatus = .noClient
            } catch {
                status = .failed("\(error)")
                agendaStatus = .notConnected
            }
        }
    }

    /// True while the question of the Allow button is open.
    private(set) var asking = false

    /// The Allow button: the one question about the Google sign-in, then the meetings load.
    func allow() {
        guard let access, !asking else { return }
        asking = true
        Task {
            let allowed = await access.allow()
            asking = false
            guard allowed else { return }
            await load(force: true)
            loadAgenda(force: true)
        }
    }

    var weekLabel: String {
        let end = calendar.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
        let f = Date.FormatStyle().day().month(.abbreviated)
        return "\(weekStart.formatted(f)) – \(end.formatted(f.year()))"
    }
}
