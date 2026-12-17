import AnnotateCore
import AppKit
import SwiftUI

/// Colors and small formatters of the Sessions window. The brand colors come
/// from `BrandTokens`. The two speaker colors are quiet, so that coral stays
/// for what is live: the playhead and the moment markers.
enum SessionsStyle {
    static let me = Color(.sRGB, red: 0x8A / 255, green: 0xB4 / 255, blue: 0xFF / 255)
    static let others = Color(.sRGB, red: 0x7F / 255, green: 0xD1 / 255, blue: 0xAE / 255)
    static let lane = Color.white.opacity(0.05)
    static let selection = Color.white.opacity(0.08)

    static func color(_ speaker: Speaker) -> Color { speaker == .me ? me : others }

    /// `1:05:03` or `5:03`.
    static func clock(_ ms: Int64) -> String {
        let total = max(0, ms) / 1000
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// `1 h 5 min` or `12 min` or `40 s`.
    static func length(_ ms: Int64?) -> String {
        guard let ms, ms > 0 else { return "–" }
        let total = ms / 1000
        if total < 60 { return "\(total) s" }
        let (h, m) = (total / 3600, total / 60 % 60)
        return h > 0 ? "\(h) h \(m) min" : "\(m) min"
    }

    static func day(_ stamp: UTCStamp, now: Date = Date()) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(stamp.date) { return "Today" }
        if cal.isDateInYesterday(stamp.date) { return "Yesterday" }
        let sameYear = cal.component(.year, from: stamp.date) == cal.component(.year, from: now)
        return stamp.date.formatted(sameYear ? .dateTime.weekday(.wide).day().month(.wide)
                                             : .dateTime.day().month(.wide).year())
    }

    static func time(_ stamp: UTCStamp) -> String {
        stamp.date.formatted(date: .omitted, time: .shortened)
    }

    static func syncSymbol(_ state: LibrarySync.State) -> String {
        switch state {
        case .local: return "internaldrive"
        case .queued: return "icloud.and.arrow.up"
        case .syncing: return "arrow.triangle.2.circlepath.icloud"
        case .waiting: return "icloud.slash"
        case .synced: return "checkmark.icloud"
        case .failed: return "exclamationmark.icloud"
        }
    }

    static func syncLabel(_ sync: LibrarySync) -> String {
        switch sync.state {
        case .local: return "On this Mac only"
        case .queued: return "Waiting to sync"
        case .syncing: return "Syncing to Drive"
        case .waiting: return "Sync paused" + (sync.message.map { ": \($0)" } ?? "")
        case .synced: return sync.destination == .driveFolder ? "In the Drive folder" : "In Google Drive"
        case .failed: return "Sync failed" + (sync.message.map { ": \($0)" } ?? "")
        }
    }
}

/// A small round avatar with initials.
struct PersonAvatar: View {
    let person: LibraryPerson
    var size: CGFloat = 22

    var body: some View {
        Text(person.initials)
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(BrandTokens.text)
            .frame(width: size, height: size)
            .background(Circle().fill(Self.tint(person.label)))
            .overlay(Circle().strokeBorder(BrandTokens.ground, lineWidth: 1.5))
            .help(person.label + (person.organizer ? " (organizer)" : ""))
    }

    /// A stable muted color for a name.
    static func tint(_ name: String) -> Color {
        let hash = name.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
        return Color(hue: Double(hash % 360) / 360, saturation: 0.35, brightness: 0.42)
    }
}

/// Up to `limit` avatars that overlap, then "+N".
struct PeopleStack: View {
    let people: [LibraryPerson]
    var limit = 4
    var size: CGFloat = 22

    var body: some View {
        HStack(spacing: -size * 0.3) {
            ForEach(Array(people.prefix(limit).enumerated()), id: \.offset) { _, p in
                PersonAvatar(person: p, size: size)
            }
            if people.count > limit {
                Text("+\(people.count - limit)")
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(BrandTokens.textSecondary)
                    .padding(.leading, size * 0.45)
            }
        }
    }
}

/// Screenshots, downscaled off the main thread and kept in memory.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSURL, NSImage>()

    private struct Box: @unchecked Sendable { let image: CGImage? }

    func cached(_ url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }

    func image(_ url: URL, maxPixel: Int = 960) async -> NSImage? {
        if let hit = cached(url) { return hit }
        let box = await Task.detached(priority: .userInitiated) { () -> Box in
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return Box(image: nil) }
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                                         kCGImageSourceCreateThumbnailWithTransform: true]
            return Box(image: CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary))
        }.value
        guard let cg = box.image else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}

/// An image from the thumbnail cache, with a quiet placeholder while it loads.
struct Thumbnail: View {
    let url: URL?
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Rectangle().fill(BrandTokens.raised)
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "photo").foregroundStyle(BrandTokens.textTertiary)
            }
        }
        .clipped()
        .task(id: url) {
            guard let url else { image = nil; return }
            image = ThumbnailCache.shared.cached(url)
            if image == nil { image = await ThumbnailCache.shared.image(url) }
        }
    }
}
