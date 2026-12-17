import AnnotateCore
import Foundation
import Observation

/// The work of agents on one session (`work.json`), live.
@MainActor
@Observable
final class WorkModel {
    @ObservationIgnored let folder: URL
    @ObservationIgnored let isDemo: Bool
    private(set) var work: SessionWork?

    init(folder: URL, isDemo: Bool) {
        self.folder = folder
        self.isDemo = isDemo
        work = (try? Data(contentsOf: folder.appendingPathComponent(SessionWork.fileName)))
            .flatMap { try? AnnotateJSON.decoder().decode(SessionWork.self, from: $0) }
    }

    /// The Work tab shows for the demo, and for a session that an agent worked on.
    var isShown: Bool { isDemo || work != nil }
}
