import AnnotateCore
import AnnotateDrive
import AppKit
import Observation

/// Gives a Google access token with a calendar scope, and runs the sign-in.
protocol CalendarAccess: Sendable {
    func token() async throws -> String
    func connect() async throws
}

/// The Google sign-in of Drive sync, with the calendar scope added.
struct GoogleCalendarAccess: CalendarAccess {
    private func auth() throws -> GoogleAuth {
        guard let client = DriveSettings.load().oauthClient else {
            throw CalendarModel.Problem.noClient
        }
        return GoogleAuth(client: client, store: TokenStores.standard())
    }

    func token() async throws -> String {
        let auth = try auth()
        guard await auth.isSignedIn else { throw CalendarModel.Problem.notConnected }
        if let t = try? await auth.validAccessToken(requiring: GoogleOAuth.calendarScope) { return t }
        if let t = try? await auth.validAccessToken(requiring: GoogleOAuth.calendarReadScope) { return t }
        throw CalendarModel.Problem.notConnected
    }

    func connect() async throws {
        _ = try await auth().signIn(open: { url in
            Task { @MainActor in NSWorkspace.shared.open(url) }
        }, extraScopes: [GoogleOAuth.calendarScope])
    }
}

/// One week of meetings: Google Calendar events joined with the sessions.
/// Without a calendar connection, it shows the recorded sessions alone.
@MainActor
@Observable
final class CalendarModel {
    enum Problem: Error, Equatable {
        case noClient
        case notConnected
    }

    enum Status: Equatable {
        case idle
        case loading
        case ready
        case notConnected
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
    /// Sends one request. Tests replace it.
    @ObservationIgnored var fetch: @Sendable (URLRequest) async throws -> (Data, Int) = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    init(library: LibraryModel, access: (any CalendarAccess)? = GoogleCalendarAccess(), now: Date = Date(),
         calendar: Calendar = .current) {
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
    }

    func connect() {
        guard let access else { return }
        status = .loading
        Task {
            do {
                try await access.connect()
                await load(force: true)
            } catch Problem.noClient {
                status = .noClient
            } catch {
                status = .failed("\(error)")
            }
        }
    }

    var weekLabel: String {
        let end = calendar.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
        let f = Date.FormatStyle().day().month(.abbreviated)
        return "\(weekStart.formatted(f)) – \(end.formatted(f.year()))"
    }
}
