import SwiftUI

// The pages of the window stay after the first visit, hidden. A change of the page then
// only changes which one shows: nothing is built again, and each page keeps its place.

/// What a page of the window knows about its place. Work that asks macOS, the disk or the
/// network starts only on the page that shows. An object, not plain values: a new value in
/// the environment would run every view of the page again.
@MainActor @Observable
final class PagePlace {
    /// False for a page that is built and hidden.
    fileprivate(set) var isShown: Bool
    /// The sidebar is a rail, so the header row needs room for the window buttons.
    fileprivate(set) var isBesideRail: Bool
    /// Light or dark when the page last showed. A hidden page does not follow a change.
    @ObservationIgnored private var look: ColorScheme?

    init(isShown: Bool, isBesideRail: Bool) {
        self.isShown = isShown
        self.isBesideRail = isBesideRail
    }

    fileprivate func look(_ now: ColorScheme, shown: Bool) -> ColorScheme {
        if shown { look = now }
        return look ?? now
    }
}

/// The pages that are built, and which one shows.
@MainActor @Observable
final class PageStack {
    private(set) var pages: [SessionsState.Page] = [.library]
    @ObservationIgnored private var places: [SessionsState.Page: PagePlace] = [.library: PagePlace(isShown: true, isBesideRail: false)]

    /// Builds a page, hidden until it is the one to show.
    func keep(_ page: SessionsState.Page) {
        guard places[page] == nil else { return }
        places[page] = PagePlace(isShown: false, isBesideRail: false)
        pages.append(page)
    }

    /// Only the page that shows learns where the sidebar is.
    func show(_ page: SessionsState.Page, besideRail: Bool) {
        keep(page)
        for (p, place) in places where p != page && place.isShown { place.isShown = false }
        guard let place = places[page] else { return }
        if place.isBesideRail != besideRail { place.isBesideRail = besideRail }
        if !place.isShown { place.isShown = true }
    }

    func place(of page: SessionsState.Page) -> PagePlace? { places[page] }
}

extension EnvironmentValues {
    /// Nil outside the pages of the window, where a view shows as long as it exists.
    @Entry var pagePlace: PagePlace?
}

extension View {
    /// Runs `work` each time the page shows, and cancels it when the page hides.
    func whileShown(_ work: @escaping @MainActor () async -> Void) -> some View { modifier(WhileShown(work: work)) }

    /// Runs `work` when the page hides or goes away.
    func onPageHide(_ work: @escaping @MainActor () -> Void) -> some View { modifier(OnPageHide(work: work)) }

    /// Takes the room that is there. With all four limits set, SwiftUI does not ask the
    /// content for its smallest size, which a scroll view answers with a layout of its content.
    func fills(alignment: Alignment = .center) -> some View {
        frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: alignment)
    }
}

private struct WhileShown: ViewModifier {
    @Environment(\.pagePlace) private var page
    let work: @MainActor () async -> Void

    func body(content: Content) -> some View {
        let shown = page?.isShown ?? true
        content.task(id: shown) { if shown { await work() } }
    }
}

private struct OnPageHide: ViewModifier {
    @Environment(\.pagePlace) private var page
    let work: @MainActor () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: page?.isShown ?? true) { _, now in if !now { work() } }.onDisappear(perform: work)
    }
}

/// Puts every page in the same place. Only the page that shows follows the size of the
/// window: the hidden ones keep their last size, so that a live resize lays out one page.
struct KeptPagesLayout: Layout {
    var shown: Int

    func makeCache(subviews: Subviews) -> [CGSize?] { Array(repeating: nil, count: subviews.count) }

    func updateCache(_ cache: inout [CGSize?], subviews: Subviews) {
        while cache.count < subviews.count { cache.append(nil) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize?]) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 1080, height: 820))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize?]) {
        for (i, page) in subviews.enumerated() {
            if i == shown || cache[i] == nil { cache[i] = bounds.size }
            page.place(at: bounds.origin, proposal: ProposedViewSize(cache[i]!))
        }
    }
}

/// Room at the left of a header row for the window buttons, which hang over the rail.
struct WindowButtonsSpace: View {
    @Environment(\.pagePlace) private var page

    var body: some View {
        Color.clear.frame(width: page?.isBesideRail == true ? SessionsMetrics.windowButtons - SessionsMetrics.railWidth - 16 : 0, height: 1)
    }
}

/// The page that shows, and the pages that were open before, hidden.
struct KeptPages: View {
    let state: SessionsState

    var body: some View {
        KeptPagesLayout(shown: state.pages.pages.firstIndex(of: state.page) ?? 0) {
            ForEach(state.pages.pages, id: \.self) { KeptPage(page: $0, state: state).equatable() }
        }
    }
}

/// One page. Equal pages are not drawn again when another one shows.
private struct KeptPage: View, @MainActor Equatable {
    let page: SessionsState.Page
    let state: SessionsState
    @Environment(\.colorScheme) private var scheme

    static func == (a: KeptPage, b: KeptPage) -> Bool { a.page == b.page && a.state === b.state }

    var body: some View {
        let place = state.pages.place(of: page), shown = place?.isShown ?? true
        PageContent(page: page, state: state).equatable()
            .environment(\.pagePlace, place)
            .environment(\.colorScheme, place?.look(scheme, shown: shown) ?? scheme)
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
    }
}

private struct PageContent: View, @MainActor Equatable {
    let page: SessionsState.Page
    let state: SessionsState

    static func == (a: PageContent, b: PageContent) -> Bool { a.page == b.page && a.state === b.state }

    var body: some View {
        switch page {
        case .library: LibraryPage(state: state)
        case .calendar: CalendarWeekView(state: state)
        case .storage: StorageView(model: state.storage) { state.openFromCalendar($0) }
        case .dictionary: DictionaryView(model: state.dictionary) { state.openFromCalendar($0) }
        case .search: SearchPage(state: state, model: state.searchPage)
        case .settings(let pane): SettingsPage(pane: pane, state: state)
        }
    }
}
