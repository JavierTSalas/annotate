import AnnotateCore
import Foundation
import Observation

/// Whether a recording runs, for the Record button of the window.
@MainActor
@Observable
final class RecordingStatus {
    static let shared = RecordingStatus()
    /// Start of the running recording. Nil when none runs.
    private(set) var since: Date?
    /// The folder of the open session: the library does not name or clean it up yet.
    private(set) var folder: URL?
    /// Starts or stops. Nil in tests and previews, where the button does nothing.
    @ObservationIgnored var toggle: (() -> Void)?

    func update(since: Date?, folder: URL?) {
        if self.since != since { self.since = since }
        if self.folder != folder { self.folder = folder }
    }
}
