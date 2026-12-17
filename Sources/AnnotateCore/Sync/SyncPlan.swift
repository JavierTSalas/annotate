import Foundation

/// The files of a session folder in upload order.
///
/// Text reaches the destination first, so an agent can read the session
/// before the large files arrive. The order is:
/// 1. `SESSION.md`, then the other text files (`*.json`, `*.jsonl`, `*.md`).
/// 2. Screenshots in `moments/`.
/// 3. Recordings.
///
/// Files that the session writes later (the transcript, an updated
/// `SESSION.md`) get a new fingerprint, and the next sync uploads them again.
public enum SyncPlan {
    public enum Tier: Int, Codable, Sendable, Comparable {
        case text = 0, screenshot = 1, recording = 2

        public static func < (a: Tier, b: Tier) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Item: Equatable, Sendable {
        /// Path inside the session folder, with `/` as separator.
        public var path: String
        public var tier: Tier
        public var fingerprint: FileFingerprint

        public init(path: String, tier: Tier, fingerprint: FileFingerprint) {
            self.path = path
            self.tier = tier
            self.fingerprint = fingerprint
        }

        /// The MIME type that the destination stores.
        public var contentType: String { SyncPlan.contentType(forPath: path) }
    }

    static let recordingExtensions: Set<String> = ["mp4", "mov", "m4a", "m4v", "caf", "wav"]
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic"]

    public static func tier(forPath path: String) -> Tier {
        let ext = (path as NSString).pathExtension.lowercased()
        if recordingExtensions.contains(ext) { return .recording }
        if imageExtensions.contains(ext) { return .screenshot }
        return .text
    }

    public static func contentType(forPath path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "md": return "text/markdown"
        case "html", "htm": return "text/html"
        case "js": return "text/javascript"
        case "css": return "text/css"
        case "txt": return "text/plain"
        case "json": return "application/json"
        case "jsonl": return "application/x-ndjson"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "heic": return "image/heic"
        case "mp4": return "video/mp4"
        case "m4v": return "video/x-m4v"
        case "mov": return "video/quicktime"
        case "m4a": return "audio/mp4"
        case "caf": return "audio/x-caf"
        case "wav": return "audio/wav"
        default: return "application/octet-stream"
        }
    }

    /// Folders that never leave the Mac. `raw/` holds lossless per-source
    /// audio for the transcript, and the app deletes it afterwards.
    public static let localOnlyFolders: Set<String> = ["raw"]

    /// Lists the files of a session folder in upload order. Hidden files and
    /// folders (for example `moments/.pending`) and `localOnlyFolders` are left out.
    public static func items(in folder: URL) throws -> [Item] {
        let fm = FileManager.default
        let base = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard let walker = fm.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey],
                                         options: [.skipsHiddenFiles]) else {
            throw SessionError.unreadable(folder.path)
        }
        var items: [Item] = []
        for case let url as URL in walker {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let path = relativePath(of: url, in: base)
            if let top = path.split(separator: "/").first, path.contains("/"), localOnlyFolders.contains(String(top)) {
                continue
            }
            items.append(Item(path: path, tier: tier(forPath: path), fingerprint: try FileFingerprint(of: url)))
        }
        return items.sorted(by: order)
    }

    /// Upload order: tier, then `SESSION.md` first inside the text tier, then path.
    public static func order(_ a: Item, _ b: Item) -> Bool {
        if a.tier != b.tier { return a.tier < b.tier }
        let aFirst = a.path == SessionStore.markdownName, bFirst = b.path == SessionStore.markdownName
        if aFirst != bFirst { return aFirst }
        return a.path < b.path
    }

    static func relativePath(of url: URL, in base: URL) -> String {
        let full = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let root = base.pathComponents
        return full.dropFirst(root.count).joined(separator: "/")
    }
}

/// Size and modification time of a file. A change means "upload again".
public struct FileFingerprint: Codable, Equatable, Sendable {
    public var size: Int64
    public var modifiedMs: Int64

    public init(size: Int64, modifiedMs: Int64) {
        self.size = size
        self.modifiedMs = modifiedMs
    }

    public init(of url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let date = attributes[.modificationDate] as? Date ?? Date(timeIntervalSince1970: 0)
        self.init(size: size, modifiedMs: Int64((date.timeIntervalSince1970 * 1000).rounded()))
    }
}
