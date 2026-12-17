import AnnotateCore
import Foundation

/// Meeting detection on macOS.
///
/// The rules (providers, detector, advisor, calendar match) are portable and
/// live in `AnnotateCore/Meeting`. This target reads the Mac: window titles
/// and microphone use. See `docs/meetings.md`.
public enum AnnotateMeetings {
    /// A monitor over this Mac, with the default providers.
    public static func systemMonitor(intervalMs: Int64 = 2_000) -> MeetingMonitor {
        MeetingMonitor(source: SystemMeetingSignalSource(), intervalMs: intervalMs)
    }

    /// Bundle id prefixes for the capture layer's meeting audio track
    /// (`RecordingSettings.meetingApps`): only the app that runs the call.
    public static func meetingAudioApps(for meeting: MeetingInfo) -> [String] {
        guard let app = meeting.app else { return [] }
        return BrowserCatalog.audioProcessPrefixes(for: app)
    }
}
