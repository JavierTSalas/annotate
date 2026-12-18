import CoreGraphics
import Foundation

/// Which windows of the recording app are in the video, and when the filter of a running
/// recording must be built again.
///
/// The filter of a recording leaves out the chrome of Annotate (the bar, the wheel, the
/// coach) by app: it excludes Annotate, and names the windows of Annotate that stay in the
/// video (`ScreenCaptureSource.displayFilter`). ScreenCaptureKit fixes that list when the
/// filter is made. A window that Annotate opens later (a menu, a popover, a sheet, a new
/// window) is in no list, so it counts as a window of an excluded app and is missing from
/// the video. A review of Annotate, recorded with Annotate, then shows none of the menus
/// that the person opens.
///
/// So the app looks at its own windows while it records (`CaptureWindowWatch`). When one
/// shows that the filter does not keep, the filter is built again from the windows that
/// exist then. The chrome stays out, and the ink layer stays in, as before.
public enum CaptureWindows {
    public struct Window: Equatable, Sendable {
        public var id: CGWindowID
        /// The process that owns the window. nil for a window with no app.
        public var owner: pid_t?

        public init(id: CGWindowID, owner: pid_t?) {
            self.id = id
            self.owner = owner
        }
    }

    public struct Plan: Equatable, Sendable {
        /// The apps to exclude from the display: the owners of the windows to leave out.
        public var apps: Set<pid_t>
        /// The windows of those apps that stay in the video.
        public var keep: Set<CGWindowID>
    }

    /// What a filter needs so that the video has every window but the ones to leave out.
    public static func plan(windows: [Window], leavingOut: Set<CGWindowID>) -> Plan {
        let owners = Set(windows.filter { leavingOut.contains($0.id) }.compactMap(\.owner))
        let keep = windows.filter { window in
            guard let owner = window.owner else { return false }
            return owners.contains(owner) && !leavingOut.contains(window.id)
        }
        return Plan(apps: owners, keep: Set(keep.map(\.id)))
    }

    /// The windows of one app that a filter with this plan has in the video: all of them but
    /// the ones to leave out. With no window to leave out no app is excluded, and the same holds.
    public static func inVideo(windows: [Window], of app: pid_t, leavingOut: Set<CGWindowID>) -> Set<CGWindowID> {
        Set(windows.filter { $0.owner == app && !leavingOut.contains($0.id) }.map(\.id))
    }
}

/// Knows which windows of the app the filter of the running recording keeps, and tells when
/// a window shows that it does not keep.
public struct CaptureWindowWatch: Equatable, Sendable {
    /// The windows of the app that the filter keeps in the video.
    public private(set) var known: Set<CGWindowID>
    private var tries: [CGWindowID: Int] = [:]

    /// How often a new filter is built for one window that never comes into it. The window
    /// server can list a new window a moment late; a window that it never lists must not
    /// cost a new filter five times a second.
    public static let maxTries = 3

    public init(known: Set<CGWindowID> = []) {
        self.known = known
    }

    /// The windows that show and are missing from the video. Empty: the filter is good.
    /// - Parameters:
    ///   - visible: the windows of the app that show now.
    ///   - chrome: the windows to leave out of the video. They are never missing.
    public func missing(visible: Set<CGWindowID>, chrome: Set<CGWindowID>) -> Set<CGWindowID> {
        visible.subtracting(known).subtracting(chrome).filter { tries[$0, default: 0] < Self.maxTries }
    }

    /// A new filter was built because `missing` showed.
    /// - Parameter kept: the windows of the app that the new filter keeps, or nil when no
    ///   filter could be built. The old filter then still runs.
    public mutating func built(for missing: Set<CGWindowID>, kept: Set<CGWindowID>?) {
        if let kept { known = kept }
        for id in missing where !known.contains(id) { tries[id, default: 0] += 1 }
        tries = tries.filter { !known.contains($0.key) }
    }
}
