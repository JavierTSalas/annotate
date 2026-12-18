import AnnotateCapture
import AppKit
import XCTest
@testable import AnnotateApp

/// A window that Annotate opens while it records comes into the video: the keeper sees it
/// and asks for a new filter. No capture runs here; the filter is a closure.
@MainActor
final class CaptureWindowKeeperTests: XCTestCase {
    @MainActor private final class Screen {
        var visible: Set<CGWindowID> = [10, 11, 12]
        var chrome: Set<CGWindowID> = [12, 13]
        /// The windows that the window server lists for the app.
        var listed: Set<CGWindowID> = [10, 11, 12, 13]
        var fails = false
        var asked: [Set<CGWindowID>] = []
        var whileBuilding: (() async -> Void)?
    }

    private func keeper(_ screen: Screen) -> CaptureWindowKeeper {
        CaptureWindowKeeper(kept: [10, 11], hooks: .init(
            visible: { screen.visible },
            chrome: { screen.chrome },
            rebuild: { chrome in
                screen.asked.append(chrome)
                await screen.whileBuilding?()
                return screen.fails ? nil : screen.listed.subtracting(chrome)
            }))
    }

    func testAMenuThatOpensDuringARecordingComesIntoTheVideo() async {
        let screen = Screen()
        let keeper = keeper(screen)
        let first = await keeper.check()
        XCTAssertFalse(first, "the filter of the start has every window that shows")

        // The person opens a menu in Settings.
        screen.visible.insert(40)
        screen.listed.insert(40)
        let second = await keeper.check()
        XCTAssertTrue(second)
        XCTAssertEqual(screen.asked, [[12, 13]], "one new filter, without the bar and the wheel")
        XCTAssertTrue(keeper.watch.known.contains(40), "the menu is in the video")
        XCTAssertFalse(keeper.watch.known.contains(12), "the bar is not")
        let third = await keeper.check()
        XCTAssertFalse(third, "no second filter for the same menu")

        // It closes, and a sheet opens: a new window, a new filter.
        screen.visible.remove(40)
        let closed = await keeper.check()
        XCTAssertFalse(closed)
        screen.visible.insert(41)
        screen.listed.insert(41)
        let sheet = await keeper.check()
        XCTAssertTrue(sheet)
        XCTAssertEqual(keeper.rebuilds, 2)
    }

    func testTheWheelAndTheBarNeverAskForAFilter() async {
        let screen = Screen()
        let keeper = keeper(screen)
        // The wheel shows, and a second bar window is made after the start.
        screen.visible.formUnion([13, 14])
        screen.chrome.insert(14)
        screen.listed.insert(14)
        let asked = await keeper.check()
        XCTAssertFalse(asked)
        XCTAssertEqual(keeper.rebuilds, 0)
        // With the next filter the new chrome is in the list to leave out.
        screen.visible.insert(40)
        screen.listed.insert(40)
        _ = await keeper.check()
        XCTAssertEqual(screen.asked, [[12, 13, 14]])
        XCTAssertEqual(keeper.watch.known, [10, 11, 40])
    }

    func testOneFilterAtATimeAndAFailureIsTriedAgain() async {
        let screen = Screen()
        let keeper = keeper(screen)
        screen.visible.insert(40)
        screen.listed.insert(40)
        // A second look while the filter is being built asks for nothing.
        var inner: Bool?
        screen.whileBuilding = { inner = await keeper.check() }
        screen.fails = true
        let first = await keeper.check()
        XCTAssertTrue(first)
        XCTAssertEqual(inner, false)
        XCTAssertEqual(screen.asked.count, 1)
        screen.whileBuilding = nil
        XCTAssertFalse(keeper.watch.known.contains(40), "the filter failed: the old one still runs")

        // The next look tries again, and gives up after three tries in all.
        _ = await keeper.check()
        _ = await keeper.check()
        let fourth = await keeper.check()
        XCTAssertFalse(fourth)
        XCTAssertEqual(screen.asked.count, CaptureWindowWatch.maxTries)

        // A filter that works for another window takes the first one along.
        screen.fails = false
        screen.visible.insert(41)
        screen.listed.insert(41)
        _ = await keeper.check()
        XCTAssertEqual(keeper.watch.known, [10, 11, 40, 41])
    }

    /// The windows of the app that show are read from AppKit: a window that is ordered in is
    /// there, by its window number, and gone when it is ordered out.
    func testTheVisibleWindowsOfTheApp() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        XCTAssertFalse(CaptureWindowKeeper.visibleWindows().contains(CGWindowID(window.windowNumber)))
        window.orderFrontRegardless()
        XCTAssertTrue(CaptureWindowKeeper.visibleWindows().contains(CGWindowID(window.windowNumber)))
        window.orderOut(nil)
        XCTAssertFalse(CaptureWindowKeeper.visibleWindows().contains(CGWindowID(window.windowNumber)))
        window.close()
    }

    /// A window number past `CGWindowID` (the menu bar item's window on macOS 26 gives
    /// 0x1_0000_0000) is left out, and does not stop the app.
    func testWindowNumbersPastTheWindowIDAreLeftOut() {
        XCTAssertEqual(CaptureWindowKeeper.windowIDs([0x1_0000_0000, 42, -1, 0, Int(UInt32.max)]), [42, UInt32.max])
    }
}
