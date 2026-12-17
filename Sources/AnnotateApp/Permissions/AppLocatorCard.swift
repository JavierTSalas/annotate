import AppKit
import SwiftUI

/// The real app in the guide panel: the icon to drag, the full path, and the
/// buttons that get Annotate into a list or a file window of System Settings.
struct AppLocatorCard: View {
    let url: URL
    /// True when Annotate runs from a folder that is not Applications.
    var offersInstall: Bool = AppInstaller.canOffer
    @State private var copied = false
    @State private var problem: String?
    @State private var installing = false

    private var path: String { url.path }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AppLocatorHeader(url: url)
            HStack(spacing: 8) {
                Button(copied ? "Copied" : "Copy Path", action: copyPath)
                    .help("Copies \(path)")
                Button("Show in Finder", action: showInFinder)
                Spacer(minLength: 0)
            }
            .buttonStyle(GuideButtonStyle())
            if copied { GuideHint(text: AppLocatorCopy.pasteHint) }
            if offersInstall { installRow }
            if let problem { GuideHint(text: problem) }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(BrandTokens.raised))
    }

    /// The text has its own line, so the button keeps its full label.
    private var installRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(AppLocatorCopy.notInApplications)
                .font(.system(size: 12))
                .foregroundStyle(BrandTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(installing ? "Installing…" : "Install in Applications", action: install)
                .buttonStyle(GuideButtonStyle(prominent: true))
                .help("Copies Annotate into Applications and starts it from there.")
        }
    }

    private func copyPath() {
        AppLocatorCopy.copy(path)
        copied = true
    }

    private func showInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func install() {
        guard !installing else { return }
        installing = true
        problem = nil
        do {
            try AppInstaller.installAndRelaunch()
        } catch {
            installing = false
            problem = AppLocatorCopy.installFailed
        }
    }
}

/// The words of the card.
enum AppLocatorCopy {
    static let pasteHint = "In the file window, press ⇧⌘G, then ⌘V, then Return."
    static let notInApplications = "Annotate is not in Applications."
    static let installFailed = "Annotate could not copy itself. Drag Annotate into Applications in Finder."

    /// Puts the path on the clipboard as text.
    @MainActor static func copy(_ path: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(path, forType: .string)
    }
}

/// The icon to drag, the name and the full path. The path wraps; it is never cut.
private struct AppLocatorHeader: View {
    let url: URL

    private var folder: String {
        (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 48, height: 48)
                .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                .help("Drag into the list or into the file window of System Settings")
            VStack(alignment: .leading, spacing: 3) {
                Text(url.lastPathComponent).font(.system(size: 13, weight: .semibold))
                Text(folder)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(BrandTokens.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .help(url.path)
            }
        }
    }
}

/// A small line of help under the buttons.
private struct GuideHint: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(BrandTokens.coralHover)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Small buttons of the guide panel. The prominent one is coral with dark text.
struct GuideButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(prominent ? BrandTokens.onCoral : BrandTokens.text)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(fill(pressed: configuration.isPressed)))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.white.opacity(prominent ? 0 : 0.14)))
            .contentShape(Rectangle())
    }

    private func fill(pressed: Bool) -> Color {
        if prominent { return pressed ? BrandTokens.coralHover : BrandTokens.coral }
        return pressed ? BrandTokens.ground : BrandTokens.surface
    }
}
