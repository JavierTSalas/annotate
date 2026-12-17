import AnnotateCore
import Foundation

/// Plays the short sounds of Annotate. Silent in a test and while the sounds are off.
@MainActor
final class CuePlayer {
    static let shared = CuePlayer()

    /// Returns when the sound is over, so that the capture can start.
    func playStart() async {}
    func playStop() {}
}
