import AnnotateCore
import Foundation
import Observation

/// Tells the person what happened: a banner of macOS, or a toast when the window is in front.
@MainActor
@Observable
final class NoticeCenter {
    static let shared = NoticeCenter()

    /// True when the person said yes or no to banners in macOS already.
    private(set) var isAnswered = false

    func recordingStarted(_ folder: URL?) {}
    func recordingEnded(_ folder: URL) {}
    /// The transcript and the sync of one session are done, or they failed.
    func workDone(_ outcome: PostSession.Outcome) {}
}
