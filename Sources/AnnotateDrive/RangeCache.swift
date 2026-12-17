import Foundation

/// The parts of one Drive file that were read so far, in a sparse file on disk.
///
/// The player reads a recording in blocks of 1 MiB. A block comes from Drive once and
/// then from disk, so a second look at the same minute starts at once, also offline.
public actor RangeCache {
    public static let block: Int64 = 1 << 20
    public nonisolated let size: Int64
    private let data: URL
    private let map: URL
    private var have: Set<Int64>
    private var running: [Int64: Task<Data, Error>] = [:]
    private let load: @Sendable (Range<Int64>) async throws -> Data

    public init(name: String, size: Int64, folder: URL, load: @escaping @Sendable (Range<Int64>) async throws -> Data) {
        self.size = size
        self.load = load
        data = folder.appendingPathComponent(name + ".part")
        map = folder.appendingPathComponent(name + ".map")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let saved = (try? JSONDecoder().decode([Int64].self, from: Data(contentsOf: map))) ?? []
        have = FileManager.default.fileExists(atPath: data.path) ? Set(saved) : []
        if !FileManager.default.fileExists(atPath: data.path) {
            _ = FileManager.default.createFile(atPath: data.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
    }

    /// The share of the file that is on this Mac, from 0 to 1.
    public var share: Double { min(1, Double(Int64(have.count) * Self.block) / Double(max(size, 1))) }

    /// The bytes from `offset` to the end of its block, at most `length`.
    public func read(offset: Int64, length: Int64) async throws -> Data {
        guard offset < size else { return Data() }
        let index = offset / Self.block
        let bytes = try await block(index)
        let from = Int(offset - index * Self.block)
        guard from < bytes.count else { return Data() }
        return bytes.subdata(in: from..<min(bytes.count, from + Int(length)))
    }

    /// Reads the next blocks ahead of the player.
    public func prefetch(after offset: Int64, blocks: Int) {
        let first = offset / Self.block + 1
        for i in first..<(first + Int64(blocks)) where i * Self.block < size && !have.contains(i) && running[i] == nil {
            _ = start(i)
        }
    }

    private func start(_ index: Int64) -> Task<Data, Error> {
        let range = (index * Self.block)..<min(size, (index + 1) * Self.block), load = self.load
        let task = Task { try await load(range) }
        running[index] = task
        Task { _ = try? await finish(index, task) }
        return task
    }

    @discardableResult
    private func finish(_ index: Int64, _ task: Task<Data, Error>) async throws -> Data {
        defer { running[index] = nil }
        let bytes = try await task.value
        if !have.contains(index), let h = try? FileHandle(forWritingTo: data) {
            defer { try? h.close() }
            try h.seek(toOffset: UInt64(index * Self.block))
            try h.write(contentsOf: bytes)
            have.insert(index)
            try? JSONEncoder().encode(have.sorted()).write(to: map, options: .atomic)
        }
        return bytes
    }

    private func block(_ index: Int64) async throws -> Data {
        if have.contains(index), let h = try? FileHandle(forReadingFrom: data) {
            defer { try? h.close() }
            try h.seek(toOffset: UInt64(index * Self.block))
            let want = Int(min(Self.block, size - index * Self.block))
            if let bytes = try h.read(upToCount: want), bytes.count == want { return bytes }
            have.remove(index)
        }
        return try await (running[index] ?? start(index)).value
    }

    /// Deletes the oldest cached recordings until the folder is below `limit` bytes.
    public static func trim(folder: URL, limit: Int64) {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? [])
            .filter { $0.pathExtension == "part" }
            .map { url -> (URL, Int64, Date) in
                let v = try? url.resourceValues(forKeys: keys)
                return (url, Int64(v?.totalFileAllocatedSize ?? 0), v?.contentModificationDate ?? .distantPast)
            }
            .sorted { $0.2 > $1.2 }
        var used: Int64 = 0
        for (url, bytes, _) in files {
            used += bytes
            if used > limit {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("map"))
            }
        }
    }
}
