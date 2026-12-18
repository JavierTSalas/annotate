import CoreGraphics
import XCTest
@testable import AnnotateCapture

/// The review of build 433 was a recording of Annotate with Annotate, and the menus that the
/// person opened in Settings are not in the video. The filter of a recording names the
/// windows of the app that stay in the video when it is made; a window that opens later was
/// left out with the chrome. These are the rules for the filter and for building it again.
final class CaptureWindowsTests: XCTestCase {
    private typealias Window = CaptureWindows.Window
    private let annotate: pid_t = 500, chrome: pid_t = 600
    // The windows of Annotate: the ink layer, the main window, the bar, the wheel, the coach.
    private let ink: CGWindowID = 10, main: CGWindowID = 11, bar: CGWindowID = 12, wheel: CGWindowID = 13, coach: CGWindowID = 14
    private var leftOut: Set<CGWindowID> { [bar, wheel, coach] }

    private func windows(_ extra: [CGWindowID] = []) -> [Window] {
        ([ink, main, bar, wheel, coach] + extra).map { Window(id: $0, owner: annotate) }
            + [Window(id: 20, owner: chrome), Window(id: 21, owner: chrome), Window(id: 30, owner: nil)]
    }

    func testTheFilterLeavesOutTheChromeAndKeepsEveryOtherWindowOfTheApp() {
        let plan = CaptureWindows.plan(windows: windows(), leavingOut: leftOut)
        XCTAssertEqual(plan.apps, [annotate], "only the app of the chrome is excluded: the audio of every other app stays")
        XCTAssertEqual(plan.keep, [ink, main], "the ink layer and the main window are in the video")
        XCTAssertEqual(CaptureWindows.inVideo(windows: windows(), of: annotate, leavingOut: leftOut), [ink, main])
    }

    func testAWindowThatOpensLaterIsInTheNextFilter() {
        let menu: CGWindowID = 40, sheet: CGWindowID = 41
        let later = windows([menu, sheet])
        let plan = CaptureWindows.plan(windows: later, leavingOut: leftOut)
        XCTAssertEqual(plan.keep, [ink, main, menu, sheet])
        XCTAssertFalse(plan.keep.contains(bar) || plan.keep.contains(wheel) || plan.keep.contains(coach), "the chrome stays out")
        XCTAssertFalse(plan.keep.contains(20), "windows of other apps need no place in the list")
        XCTAssertEqual(CaptureWindows.inVideo(windows: later, of: annotate, leavingOut: leftOut), [ink, main, menu, sheet])
    }

    func testChromeThatIsMadeLaterStaysOutWithTheNewList() {
        // A wheel window made after the start has a new number. The app gives the list again.
        let wheel2: CGWindowID = 50
        let plan = CaptureWindows.plan(windows: windows([wheel2]), leavingOut: leftOut.union([wheel2]))
        XCTAssertEqual(plan.keep, [ink, main])
    }

    func testWithNothingToLeaveOutNoAppIsExcluded() {
        let plan = CaptureWindows.plan(windows: windows(), leavingOut: [])
        XCTAssertEqual(plan.apps, [])
        XCTAssertEqual(plan.keep, [])
        XCTAssertEqual(CaptureWindows.inVideo(windows: windows(), of: annotate, leavingOut: []), [ink, main, bar, wheel, coach])
    }

    // MARK: When to build the filter again

    func testAMenuThatOpensAsksForANewFilterOnce() {
        var watch = CaptureWindowWatch(known: [ink, main])
        XCTAssertEqual(watch.missing(visible: [ink, main, bar], chrome: leftOut), [], "the first filter is good")
        let menu: CGWindowID = 40
        XCTAssertEqual(watch.missing(visible: [ink, main, bar, menu], chrome: leftOut), [menu], "the menu is missing from the video")
        watch.built(for: [menu], kept: [ink, main, menu])
        XCTAssertEqual(watch.missing(visible: [ink, main, bar, menu], chrome: leftOut), [], "one filter is enough")
        // The menu closes: nothing to do. A second menu is a new window.
        XCTAssertEqual(watch.missing(visible: [ink, main, bar], chrome: leftOut), [])
        XCTAssertEqual(watch.missing(visible: [ink, main, 42], chrome: leftOut), [42])
    }

    func testTheChromeNeverAsksForAFilter() {
        let watch = CaptureWindowWatch(known: [ink, main])
        let wheel2: CGWindowID = 50
        XCTAssertEqual(watch.missing(visible: [ink, bar, wheel, coach], chrome: leftOut), [])
        XCTAssertEqual(watch.missing(visible: [ink, wheel2], chrome: leftOut.union([wheel2])), [], "also chrome that is new")
        // A window of the app that is hidden when the recording starts is in the first filter already.
        XCTAssertEqual(watch.missing(visible: [main], chrome: leftOut), [])
    }

    func testAWindowThatNeverComesIntoTheFilterIsTriedThreeTimes() {
        var watch = CaptureWindowWatch(known: [ink, main])
        let ghost: CGWindowID = 60
        for round in 1...CaptureWindowWatch.maxTries {
            XCTAssertEqual(watch.missing(visible: [ink, ghost], chrome: leftOut), [ghost], "round \(round)")
            // The window server does not list it, or the filter failed (nil).
            watch.built(for: [ghost], kept: round == 2 ? nil : [ink, main])
        }
        XCTAssertEqual(watch.missing(visible: [ink, ghost], chrome: leftOut), [], "then it is left alone")
        XCTAssertEqual(watch.known, [ink, main], "a filter that failed leaves the old one in place")
        // Another window still gets its filter, and a late listing of the first one is taken.
        XCTAssertEqual(watch.missing(visible: [ink, ghost, 61], chrome: leftOut), [61])
        watch.built(for: [61], kept: [ink, main, ghost, 61])
        XCTAssertEqual(watch.missing(visible: [ink, ghost, 61], chrome: leftOut), [])
    }
}
