import AnnotateCore
import AppKit
import SwiftUI

/// Colors and small formatters of the Sessions window. The colors come
/// from `Palette`, which follows the light or dark appearance. The two speaker
/// colors are quiet, so that coral stays for what is live: the playhead and
/// the moment markers.
enum SessionsStyle {
    static let me = Palette.me
    static let others = Palette.others
    static let lane = Palette.lane
    static let selection = Palette.hover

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

    /// `today`, `yesterday` or `12 days ago`, by the days of the calendar and not by 24 hours.
    static func daysAgo(_ stamp: UTCStamp, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: stamp.date), to: calendar.startOfDay(for: now)).day ?? 0
        return days <= 0 ? "today" : days == 1 ? "yesterday" : "\(days) days ago"
    }

    /// Where the drawing of a moment is, for a person: `3 strokes in the top right`.
    /// The text for agents has the exact place too.
    static func drawing(_ strokes: [Stroke]) -> String {
        strokes.isEmpty ? "No drawing" : String(SessionMarkdown.describeInk(strokes).prefix { $0 != "(" }).trimmingCharacters(in: .whitespaces)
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
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Self.tint(person.shortLabel)))
            .overlay(Circle().strokeBorder(Palette.ground, lineWidth: 1.5))
            .help(person.label + (person.organizer ? " (organizer)" : ""))
            .accessibilityLabel(person.shortLabel)
    }

    /// A stable muted color for a name.
    static func tint(_ name: String) -> Color {
        let hash = name.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
        return Color(hue: Double(hash % 360) / 360, saturation: 0.5, brightness: 0.52)
    }
}

/// Up to `limit` avatars that overlap, then "+N".
struct PeopleStack: View {
    let people: [LibraryPerson]
    var limit = 4
    var size: CGFloat = 22

    var body: some View {
        // The next circle covers the edge only, never the second initial.
        HStack(spacing: -size * 0.16) {
            ForEach(Array(people.prefix(limit).enumerated()), id: \.offset) { _, p in
                PersonAvatar(person: p, size: size)
            }
            if people.count > limit {
                Text("+\(people.count - limit)")
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                    .padding(.leading, size * 0.32)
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

    /// The large copy for the stage has a key of its own.
    private func key(_ url: URL, large: Bool) -> NSURL { (large ? url.appendingPathExtension("large") : url) as NSURL }

    func cached(_ url: URL, large: Bool = false) -> NSImage? { cache.object(forKey: key(url, large: large)) }

    /// Keeps a picture that was made from bytes in memory, so no read of the file follows.
    func store(_ image: CGImage, for url: URL) {
        cache.setObject(NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)), forKey: key(url, large: false))
    }

    nonisolated static let maxPixel = 960

    /// The small copy of PNG bytes, as `image` makes it from a file.
    nonisolated static func thumbnail(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// Loads the pictures of the moments before their tab opens.
    func warm(_ urls: [URL]) {
        let wanted = urls.prefix(40).filter { cached($0) == nil }
        guard !wanted.isEmpty else { return }
        Task { for url in wanted { _ = await image(url) } }
    }

    func image(_ url: URL, large: Bool = false) async -> NSImage? {
        if let hit = cached(url, large: large) { return hit }
        let maxPixel = large ? 2_400 : Self.maxPixel
        let box = await Task.detached(priority: .userInitiated) { () -> Box in
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return Box(image: nil) }
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                                         kCGImageSourceCreateThumbnailWithTransform: true]
            return Box(image: CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary))
        }.value
        guard let cg = box.image else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(image, forKey: key(url, large: large))
        return image
    }
}

/// A screenshot of a moment. The tile holds its place in the ground color, and the
/// picture fades in when it was not in memory, so nothing jumps or blinks.
struct Thumbnail: View {
    let url: URL?
    @State private var image: NSImage?

    var body: some View {
        Rectangle().fill(Palette.raised)
            .overlay {
                if let image = image ?? url.flatMap({ ThumbnailCache.shared.cached($0) }) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).transition(.opacity)
                }
            }
            .clipped()
            .task(id: url) {
                guard let url, ThumbnailCache.shared.cached(url) == nil else { return }
                let loaded = await ThumbnailCache.shared.image(url)
                withAnimation(.easeOut(duration: 0.12)) { image = loaded }
            }
            .accessibilityHidden(true)
    }
}

/// The picture of a session, or a tile that says what the session is.
struct Poster: View {
    let entry: LibraryEntry
    var radius: CGFloat = 8
    @State private var image: NSImage?

    var body: some View {
        let picture = PosterStore.shared.cached(entry) ?? image
        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Palette.raised)
            .overlay {
                if let picture {
                    Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill).transition(.opacity)
                } else if PosterStore.shared.hasNone(entry) {
                    Image(systemName: entry.isMeeting ? "video" : entry.hasTranscript ? "waveform" : "scribble.variable")
                        .font(.system(size: radius * 2)).foregroundStyle(Palette.textTertiary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Palette.hairline))
            .task(id: entry.id) {
                guard PosterStore.shared.cached(entry) == nil else { return }
                let loaded = await PosterStore.shared.image(entry)
                withAnimation(.easeOut(duration: 0.12)) { image = loaded }
            }
            .accessibilityHidden(true)
    }
}
