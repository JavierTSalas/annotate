import AnnotateCore
import AppKit
import SwiftUI
import XCTest
@testable import AnnotateApp

/// The menus of the settings rows are the system's own: one item for each choice, and one check.
///
/// The person's review of build 433, at Settings > General: "Oh, you need to fix this dude. This
/// looks terrible." A settings form sets its own switch for every toggle, and a choice of a menu
/// is a toggle too. With that style each choice was two menu items, its name and an empty one,
/// and the empty one after the chosen item had a second check: "Ink fades after" had 14 items
/// for its 6 choices and was 298 points high.
@MainActor
final class SettingsMenuTests: XCTestCase {
    struct Item: Equatable {
        var title: String
        var on = false
        var separator = false
    }

    struct Opened {
        var items: [Item]
        var size: CGSize
        /// The menu's window on the screen, and its picture, when the menu was held open.
        var frame: CGRect?
        var picture: NSBitmapImageRep?

        var choices: [Item] { items.filter { !$0.separator } }
    }

    @MainActor final class Places { var frames: [String: CGRect] = [:] }

    @MainActor private final class Tracking {
        var menu: NSMenu?
        var opened: Opened?
        var ended = false
    }

    private var root: URL!

    override func setUp() async throws {
        _ = NSApplication.shared
        root = tempFolder()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeState() -> SessionsState {
        let settings = SettingsStore(url: root.appendingPathComponent("settings.json"))
        let defaults = UserDefaults(suiteName: "annotate.tests.\(UUID().uuidString)")!
        let library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil), defaults: defaults)
        return SessionsState(library: library, settings: settings, calendarAccess: nil, storageBackend: FakeStorage(),
                             background: false, dictionaryStore: nil)
    }

    /// A view that writes down where its choice menus are, from the top left of the window's content.
    static func tracked<V: View>(_ view: V, into places: Places) -> some View {
        view.overlayPreferenceValue(ChoiceMenuPlaces.self) { anchors in
            GeometryReader { proxy in
                let frames = anchors.mapValues { proxy[$0] }
                Color.clear.onChange(of: frames, initial: true) { _, now in places.frames = now }
            }
            .allowsHitTesting(false)
        }
    }

    /// Clicks a point of the window, as events of that window, and gives back the menu that
    /// opened. The menu closes at once, or after `hold` when its picture is wanted.
    static func openMenu(in window: NSWindow, at point: CGPoint, hold: TimeInterval = 0) async throws -> Opened? {
        let tracking = Tracking()
        let center = NotificationCenter.default
        let begin = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            nonisolated(unsafe) let menu = note.object as? NSMenu
            MainActor.assumeIsolated {
                guard let menu, tracking.menu == nil else { return }
                tracking.menu = menu
                let items = menu.items.filter { !$0.isHidden }
                    .map { Item(title: $0.title, on: $0.state == .on, separator: $0.isSeparatorItem) }
                tracking.opened = Opened(items: items, size: menu.size)
                // The menu runs its own loop until it closes, so the close comes from a timer of that loop.
                let close = Timer(timeInterval: hold, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        if hold > 0, let shown = NSApp.windows.first(where: { $0.isVisible && String(describing: type(of: $0)).contains("Menu") }),
                           let view = shown.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                            view.cacheDisplay(in: view.bounds, to: rep)
                            tracking.opened?.frame = shown.frame
                            tracking.opened?.picture = rep
                        }
                        tracking.menu?.cancelTrackingWithoutAnimation()
                    }
                }
                RunLoop.main.add(close, forMode: .common)
            }
        }
        let end = center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { tracking.ended = true }
        }
        defer { center.removeObserver(begin); center.removeObserver(end) }

        let height = window.contentView?.bounds.height ?? 0
        let place = NSPoint(x: point.x, y: height - point.y)
        for (n, type) in [NSEvent.EventType.leftMouseDown, .leftMouseUp].enumerated() {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: place, modifierFlags: [],
                                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 7000 + n,
                                                         clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
        let limit = Date().addingTimeInterval(6 + hold)
        while !tracking.ended, Date() < limit { try await Task.sleep(for: .milliseconds(20)) }
        tracking.menu?.cancelTrackingWithoutAnimation()
        return tracking.opened
    }

    /// The size of a plain AppKit menu with the same items.
    static func plainSize(_ items: [Item]) -> CGSize {
        let menu = NSMenu()
        for item in items {
            if item.separator { menu.addItem(.separator()); continue }
            let plain = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
            plain.state = item.on ? .on : .off
            menu.addItem(plain)
        }
        return menu.size
    }

    /// Every menu of every settings page: its items are its choices, each with a name, one of
    /// them checked, and the menu is as high as a plain menu with those items.
    func testEachMenuOfTheSettingsHasOneItemForEachChoiceAndOneCheck() async throws {
        var seen: [String: [String]] = [:]
        for pane in SettingsWindow.Pane.allCases {
            let state = makeState()
            // With no copy in Drive the storage rows are off, and a menu that is off does not open.
            if pane == .sync { state.settings.update { $0.syncMode = .driveFolder } }
            let places = Places()
            // The whole page without its scroll view, so that every row is in the window.
            let page = SettingsPaneView(pane: pane, store: state.settings, state: state)
                .frame(width: 640).padding(32).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            let host = SessionsWindowTests.host(Self.tracked(page, into: places), size: CGSize(width: 704, height: 1900), appearance: .aqua)
            let window = try XCTUnwrap(host.window)
            // On the screen, since a menu opens only from a window that is there, but not to be seen.
            window.alphaValue = 0
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(150))

            for (title, frame) in places.frames.sorted(by: { $0.value.minY < $1.value.minY }) {
                let name = "\(pane.title) > \(title)"
                XCTAssertLessThan(frame.maxY, 1900, "\(name) is in the window")
                let opened = try await Self.openMenu(in: window, at: CGPoint(x: frame.midX, y: frame.midY))
                let menu = try XCTUnwrap(opened, "\(name): no menu opened")
                XCTAssertGreaterThan(menu.choices.count, 1, name)
                XCTAssertEqual(menu.choices.filter { $0.title.isEmpty }.count, 0, "\(name) has items without a name: \(menu.items)")
                XCTAssertEqual(menu.choices.filter(\.on).count, 1, "\(name) has one check: \(menu.items)")
                XCTAssertEqual(menu.size.height, Self.plainSize(menu.items).height, accuracy: 1, "\(name) is as high as a plain menu")
                seen[title] = menu.choices.map(\.title)
            }
        }
        XCTAssertEqual(seen["Ink fades after"], ["15 seconds", "30 seconds", "1 minute", "2 minutes", "5 minutes", "Never"])
        XCTAssertEqual(seen["Hold for the wheel"], ["Short (140 ms)", "Normal (180 ms)", "Long (260 ms)"])
        XCTAssertGreaterThanOrEqual(seen.count, 9, "the menus of the settings pages: \(seen.keys.sorted())")
    }

    /// At the window's first size the General page fits, so it does not scroll by a few points.
    /// In a small window it scrolls, and the header then shows a line where the page goes under it.
    func testTheGeneralPageFitsItsWindowAndShowsALineOnlyWhileScrolled() async throws {
        func scroll(_ host: NSView) throws -> NSScrollView {
            try XCTUnwrap(SessionsWindowTests.scrollViews(host).filter { !$0.isHiddenOrHasHiddenAncestor }
                .max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
        }
        /// How dark the row of points under the header is, right of the sidebar.
        func line(_ host: NSView) throws -> Double {
            let rep = try XCTUnwrap(NSBitmapImageRep(data: SessionsWindowTests.png(host)))
            let pixels = Pixels(try XCTUnwrap(rep.cgImage))
            let scale = Double(pixels.width) / Double(host.bounds.width)
            let y = Int((SessionsMetrics.header - 0.5) * scale), above = Int((SessionsMetrics.header - 6) * scale)
            var sum = 0.0
            let xs = stride(from: pixels.width / 2, to: pixels.width - 40, by: 16)
            for x in xs {
                let a = pixels.rgba(x, above), b = pixels.rgba(x, y)
                sum += Double(abs(a.r - b.r) + abs(a.g - b.g) + abs(a.b - b.b))
            }
            return sum / Double(xs.underestimatedCount)
        }

        let state = makeState()
        state.show(.settings(.general))
        let large = SessionsWindowTests.host(SessionsRootView(state: state), appearance: .aqua)
        try await Task.sleep(for: .milliseconds(150))
        let page = try scroll(large)
        XCTAssertLessThanOrEqual(page.documentView?.frame.height ?? .infinity, page.contentView.bounds.height,
                                 "the General page fits a window of 1320 x 820")
        XCTAssertLessThan(try line(large), 2, "no line under the header while the page is at its top")

        let small = SessionsWindowTests.host(SessionsRootView(state: state), size: CGSize(width: 820, height: 560), appearance: .aqua)
        try await Task.sleep(for: .milliseconds(150))
        let list = try scroll(small)
        XCTAssertGreaterThan(list.documentView?.frame.height ?? 0, list.contentView.bounds.height, "a small window scrolls")
        XCTAssertLessThan(try line(small), 2, "no line at the top of the small window either")
        list.contentView.scroll(to: NSPoint(x: 0, y: 40))
        list.reflectScrolledClipView(list.contentView)
        try await Task.sleep(for: .milliseconds(150))
        small.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(try line(small), 4, "the header shows its line while the page is scrolled")
    }
}
