import AnnotateCore
import AppKit
import AVFoundation
import ImageIO

/// A picture for each session: its first drawing, else a frame of the recording.
///
/// Posters are small JPEGs in the caches folder, so a row shows its picture at
/// once, also when the recording moved to Drive. `warm` fills the memory cache after
/// each refresh, before a row asks, so the list does not draw empty boxes.
@MainActor
final class PosterStore {
    /// The tests give it a folder of their own.
    static var shared = PosterStore()

    private let memory = NSCache<NSString, NSImage>()
    private var none: Set<String> = []
    private var running: [String: Task<NSImage?, Never>] = [:]
    private let folder: URL
    nonisolated static let pixels = 720

    private struct Box: @unchecked Sendable { let image: CGImage? }

    init(folder: URL? = nil) {
        self.folder = folder ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.annotate.posters", isDirectory: true)
        memory.countLimit = 400
    }

    /// Keeps the poster of a session that has moments, made from bytes in memory.
    func store(_ image: CGImage, folder: URL) {
        memory.setObject(NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)),
                         forKey: "\(folder.lastPathComponent)#1" as NSString)
    }

    /// The poster of PNG bytes, as a load from the file makes it.
    nonisolated static func poster(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    /// The picture when it is in memory.
    func cached(_ e: LibraryEntry) -> NSImage? { memory.object(forKey: key(e) as NSString) }
    /// True when the session has nothing to show, so the row draws its own tile for good.
    func hasNone(_ e: LibraryEntry) -> Bool { none.contains(key(e)) }

    private func key(_ e: LibraryEntry) -> String { "\(e.folder.lastPathComponent)#\(min(e.moments, 1))" }

    func image(_ e: LibraryEntry) async -> NSImage? {
        let key = key(e)
        if let hit = memory.object(forKey: key as NSString) { return hit }
        if none.contains(key) { return nil }
        if let task = running[key] { return await task.value }
        let session = e.folder, file = folder.appendingPathComponent(key + ".jpg")
        let task = Task { () -> NSImage? in
            let box = await Task.detached(priority: .userInitiated) { Box(image: await Self.load(session, cache: file)) }.value
            let image = box.image.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            // Kept here, so that each row that waits for this picture finds it.
            if let image { memory.setObject(image, forKey: key as NSString) } else if e.endedAt != nil { none.insert(key) }
            running[key] = nil
            return image
        }
        running[key] = task
        return await task.value
    }

    /// Loads the pictures of the newest sessions ahead of the rows.
    func warm(_ entries: [LibraryEntry]) {
        let wanted = entries.prefix(80).filter { cached($0) == nil && !hasNone($0) }
        guard !wanted.isEmpty else { return }
        Task { for e in wanted { _ = await image(e) } }
    }

    private nonisolated static func load(_ session: URL, cache: URL) async -> CGImage? {
        if let image = thumbnail(cache) { return image }
        guard let manifest = try? SessionStore.load(folder: session) else { return nil }
        var made: CGImage?
        for m in manifest.moments where made == nil {
            made = m.screenshot.flatMap { thumbnail(session.appendingPathComponent($0)) }
        }
        if made == nil {
            for r in manifest.recordings where made == nil {
                let url = session.appendingPathComponent(r.file)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                made = await frame(url, durationMs: r.durationMs ?? 0)
            }
        }
        if let made { save(made, to: cache) }
        return made
    }

    private nonisolated static func thumbnail(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    private nonisolated static func frame(_ url: URL, durationMs: Int64) async -> CGImage? {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: pixels, height: pixels)
        // Past the first seconds, when the meeting window is up.
        let ms = min(max(durationMs / 5, 800), 60_000)
        return try? await g.image(at: CMTime(value: ms, timescale: 1000)).image
    }

    private nonisolated static func save(_ image: CGImage, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        CGImageDestinationFinalize(dest)
    }
}
