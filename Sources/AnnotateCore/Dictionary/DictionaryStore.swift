import Foundation

/// Reads and changes `dictionary.json` under a lock, so that the app, the CLI
/// and the agents of several sessions can write at the same time.
public struct DictionaryStore: Sendable {
    public let url: URL

    public init(url: URL = DictionaryStore.defaultURL) {
        self.url = url
    }

    /// `<support>/dictionary.json`. `ANNOTATE_SUPPORT_DIR` overrides the support folder.
    public static var defaultURL: URL {
        let env = ProcessInfo.processInfo.environment["ANNOTATE_SUPPORT_DIR"]
        let folder = env.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            ?? AnnotateSettings.supportDirectory
        return folder.appendingPathComponent(SmartDictionary.fileName)
    }

    /// The dictionary. A missing or damaged file gives an empty one.
    public func load() -> SmartDictionary {
        guard let data = try? Data(contentsOf: url),
              let dictionary = try? AnnotateJSON.decoder().decode(SmartDictionary.self, from: data) else { return SmartDictionary() }
        return dictionary
    }

    /// The state of the file: it changes with each write. The app reads again when it differs.
    public var stamp: String? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let ms = Int64(((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1000)
        return "\(ms)/\((a[.size] as? NSNumber)?.int64Value ?? 0)"
    }

    /// Loads, changes and saves under the lock. A change that throws writes nothing.
    @discardableResult
    public func update<T>(_ change: (inout SmartDictionary) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lock = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).lock")
        guard Self.acquire(lock) else { throw DictionaryFailure.locked }
        defer { try? FileManager.default.removeItem(at: lock) }
        var dictionary = load()
        let before = dictionary
        let result = try change(&dictionary)
        if dictionary != before {
            try AnnotateJSON.encoder().encode(dictionary).write(to: url, options: .atomic)
        }
        return result
    }

    /// Creates the lock file exclusively. A lock older than 10 s is stale and is removed.
    private static func acquire(_ lock: URL) -> Bool {
        for _ in 0..<100 {
            let fd = open(lock.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
            if fd >= 0 {
                close(fd)
                return true
            }
            if let made = (try? FileManager.default.attributesOfItem(atPath: lock.path))?[.modificationDate] as? Date,
               Date().timeIntervalSince(made) > 10 {
                try? FileManager.default.removeItem(at: lock)
                continue
            }
            usleep(20_000)
        }
        return false
    }
}
