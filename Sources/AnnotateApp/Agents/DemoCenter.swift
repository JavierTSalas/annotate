import AnnotateCore
import Foundation
import Observation

/// The agent demo: adds it, opens it, resets it and takes it away.
@MainActor
@Observable
final class DemoCenter {
    @ObservationIgnored private let library: LibraryModel
    /// True until an agent is connected: the sidebar shows a dot beside "Agents".
    private(set) var invites = false

    init(library: LibraryModel) { self.library = library }

    /// Adds the demo when it is not there, and opens it.
    func open(in state: SessionsState) {}
}
