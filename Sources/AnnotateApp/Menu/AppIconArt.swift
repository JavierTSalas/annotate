import AppKit
import SwiftUI

/// The app icon drawn in code: the dark tile and the gradient "A".
///
/// A bundled app has `AppIcon.icns` from `Brand/icon`. A build that runs
/// without a bundle, for example `swift run AnnotateApp`, uses this one, so
/// the Dock shows the real icon in development too.
@MainActor
enum AppIconArt {
    static func image(size: CGFloat = 512) -> NSImage? {
        let renderer = ImageRenderer(content: Tile().frame(width: size, height: size))
        renderer.scale = 2
        return renderer.nsImage
    }

    /// Sets the Dock icon when the bundle has no `AppIcon.icns`.
    static func applyIfUnbundled() {
        guard Bundle.main.url(forResource: "AppIcon", withExtension: "icns") == nil else { return }
        if let image = image() { NSApp.applicationIconImage = image }
    }

    /// The geometry of `Brand/icon/annotate-icon.svg`: an 824 pt tile in a 1024 pt canvas.
    struct Tile: View {
        var body: some View {
            GeometryReader { g in
                let s = g.size.width / 1024
                RoundedRectangle(cornerRadius: 185 * s, style: .continuous)
                    .fill(LinearGradient(colors: [Color(.sRGB, red: 0x25 / 255, green: 0x25 / 255, blue: 0x2A / 255),
                                                  Color(.sRGB, red: 0x0C / 255, green: 0x0C / 255, blue: 0x0E / 255)],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay(RoundedRectangle(cornerRadius: 185 * s, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 2 * s))
                    .overlay(AnnotateMark(lineWidth: 52 * s).padding(150 * s))
                    .frame(width: 824 * s, height: 824 * s)
                    .shadow(color: .black.opacity(0.45), radius: 14 * s, y: 12 * s)
                    .frame(width: g.size.width, height: g.size.height)
            }
        }
    }
}
