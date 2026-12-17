import Foundation

/// The list of sessions under a sessions folder, for the library page of
/// `annotate review`.
public struct ReviewLibrary: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public var id: String
        public var title: String
        public var startedAt: UTCStamp
        public var durationMs: Int64?
        public var moments: Int
        public var hasRecording: Bool
        public var hasTranscript: Bool
        /// Talk share of `me`, 0 to 1. Nil without a transcript.
        public var meShare: Double?
        /// `Google Meet · Weekly sync`, when the session has a meeting.
        public var meeting: String?
        /// Names of the invitees, for search.
        public var invited: [String]
        /// Every transcript line, for search: page time, speaker, words.
        public var segments: [ReviewData.Segment]
    }

    public var root: String
    public var generatedBy: String
    public var sessions: [Entry]

    /// Every session folder directly under `root`, newest first. Folders
    /// without a readable `session.json` are skipped.
    public static func scan(root: URL) -> ReviewLibrary {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let entries = folders.compactMap { folder -> Entry? in
            guard let data = try? ReviewPage.data(folder: folder) else { return nil }
            return Entry(id: data.session.id, title: data.session.title, startedAt: data.session.startedAt,
                         durationMs: data.durationMs, moments: data.moments.count, hasRecording: data.video != nil,
                         hasTranscript: data.hasTranscript,
                         meShare: data.hasTranscript ? data.talk.first { $0.speaker == .me }?.share : nil,
                         meeting: data.meeting.map { m in [m.providerName, m.title].compactMap { $0 }.joined(separator: " · ") },
                         invited: data.meeting?.invited.map(\.label) ?? [],
                         segments: data.segments)
        }
        return ReviewLibrary(root: root.path, generatedBy: "Annotate \(AnnotateVersion.current)",
                             sessions: entries.sorted { $0.startedAt > $1.startedAt })
    }

    public static let dataMarker = "/*ANNOTATE_LIBRARY_DATA*/null"

    /// The library page with its data inline.
    public func html() throws -> String {
        let json = String(decoding: try AnnotateJSON.encoder(pretty: false).encode(self), as: UTF8.self)
        return ReviewAssets.libraryHTML.replacingOccurrences(of: Self.dataMarker, with: ReviewData.scriptSafe(json))
    }
}
