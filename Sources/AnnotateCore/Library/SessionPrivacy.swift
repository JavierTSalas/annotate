import Foundation

/// A mark in a session folder: no AI service gets the text of this session.
///
/// The file is `.annotate-no-ai.json`. It is hidden, so Drive sync never uploads it.
/// The mark is about AI services only. Drive sync has its own setting.
public enum SessionPrivacy {
    public static let fileName = ".annotate-no-ai.json"

    private struct Mark: Codable { var noAI: Bool; var at: UTCStamp }

    /// Any file there counts, also one that cannot be read: in doubt, nothing is sent.
    public static func isMarked(folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(fileName).path)
    }

    public static func set(_ on: Bool, folder: URL) throws {
        let url = folder.appendingPathComponent(fileName)
        if on {
            try AnnotateJSON.encoder().encode(Mark(noAI: true, at: .now())).write(to: url, options: .atomic)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
