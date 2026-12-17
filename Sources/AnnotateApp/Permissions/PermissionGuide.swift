import AnnotateCore
import AppKit
import Observation
import SwiftUI

/// Where Annotate.app is. macOS grants permissions to the app bundle, so every
/// permission flow must point at it, never at a bare build product.
enum AppLocation {
    static let bundleID = "app.annotate.Annotate"

    /// True when this process runs from an `.app` bundle.
    static var isBundled: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    /// This app when bundled, else an installed Annotate.app, else nil.
    static var appURL: URL? {
        if isBundled { return Bundle.main.bundleURL }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    @MainActor static var icon: NSImage {
        if let url = appURL { return NSWorkspace.shared.icon(forFile: url.path) }
        return NSApplication.shared.applicationIconImage ?? NSImage()
    }
}

/// A small native panel beside System Settings. It says what to turn on, holds
/// the app icon to drag into the list, and shows the state live. It closes by
/// itself when macOS grants the permission.
@MainActor
enum PermissionGuide {
    enum Target: Equatable {
        case system(PermissionKind)
        case browsers

        var title: String {
            switch self {
            case .system(.screenRecording), .system(.systemAudio): return "Screen & System Audio Recording"
            case .system(.microphone): return "Microphone"
            case .browsers: return "Automation"
            }
        }
    }

    private static var panel: NSPanel?
    private static var model: PermissionGuideModel?

    /// Opens System Settings at the pane and shows the guide beside it.
    static func show(_ target: Target, onGranted: (@MainActor () -> Void)? = nil) {
        switch target {
        case .system(let kind): PermissionCenter.shared.openSystemSettings(kind)
        case .browsers: BrowserAutomation.shared.openSystemSettings()
        }
        close()
        let model = PermissionGuideModel(target: target, onGranted: onGranted)
        let host = FirstClickHostingView(rootView: PermissionGuideView(model: model))
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                        styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel, .utilityWindow],
                        backing: .buffered, defer: false)
        p.contentView = host
        p.setContentSize(host.fittingSize)
        p.titlebarAppearsTransparent = true
        p.titleVisibility = .hidden
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.appearance = NSAppearance(named: .darkAqua)
        p.backgroundColor = NSColor(srgbRed: 0x14 / 255, green: 0x14 / 255, blue: 0x17 / 255, alpha: 1)
        p.identifier = NSUserInterfaceItemIdentifier("annotate.permission-guide")
        p.layoutIfNeeded()
        place(p)
        p.orderFrontRegardless()
        panel = p
        self.model = model
        model.start()
    }

    static func close() {
        model?.stop()
        panel?.close()
        panel = nil
        model = nil
    }

    /// Bottom right of the main screen, clear of the System Settings window in the center.
    private static func place(_ p: NSPanel) {
        guard let screen = NSScreen.main?.visibleFrame else { p.center(); return }
        let size = p.frame.size
        p.setFrameOrigin(NSPoint(x: screen.maxX - size.width - 24, y: screen.minY + 24))
    }
}

@MainActor @Observable
final class PermissionGuideModel {
    let target: PermissionGuide.Target
    private(set) var granted = false
    @ObservationIgnored private let onGranted: (@MainActor () -> Void)?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var watching = false
    /// This guide opened the system audio tap, so it closes it too.
    @ObservationIgnored private var startedAudioCheck = false

    init(target: PermissionGuide.Target, onGranted: (@MainActor () -> Void)?) {
        self.target = target
        self.onGranted = onGranted
    }

    func start() {
        if case .system = target {
            PermissionCenter.shared.beginWatching()
            watching = true
        }
        let t = Timer(timeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { PermissionGuideModel.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if watching { PermissionCenter.shared.endWatching(); watching = false }
        if startedAudioCheck { PermissionCenter.shared.stopSystemAudioCheck(); startedAudioCheck = false }
    }

    private static func tick() {
        // The timer reaches the live model through the guide.
        PermissionGuide.currentModel?.check()
    }

    func check() {
        let now: Bool
        switch target {
        case .system(.systemAudio):
            // macOS does not tell. A sound that Annotate hears is the proof.
            let center = PermissionCenter.shared
            if PermissionCenter.canAskForSystemAudio, !center.isCheckingSystemAudio {
                center.startSystemAudioCheck()
                startedAudioCheck = true
            }
            now = center.systemAudio == .heard
        case .system(let kind):
            let s = PermissionCenter.shared.status(kind)
            now = s == .granted || s == .needsRestart
        case .browsers:
            BrowserAutomation.shared.refresh()
            now = BrowserAutomation.shared.primaryGranted && !BrowserAutomation.shared.anyDenied
        }
        guard now, !granted else { return }
        granted = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            self.onGranted?()
            PermissionGuide.close()
        }
    }

    var steps: [String] {
        let pane = "System Settings > Privacy & Security > \(target.title)"
        switch target {
        case .browsers:
            return ["Open \(pane).", "Find Annotate in the list.", "Turn on each browser under it."]
        case .system(.systemAudio):
            return ["Open \(pane).", "Turn on Annotate under System Audio Recording Only.",
                    "Play any sound. Annotate continues when it hears your Mac."]
        case .system:
            return ["Open \(pane).", "Turn on Annotate.", "Not in the list? Drag the icon below into it."]
        }
    }

    /// The line beside the dot while the guide waits.
    var waitingText: String {
        target == .system(.systemAudio) ? "Listening for a sound…" : "Waiting for access…"
    }
}

extension PermissionGuide {
    static var currentModel: PermissionGuideModel? { model }
}

struct PermissionGuideView: View {
    let model: PermissionGuideModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                AppTile().frame(width: 26, height: 26)
                Text("Allow \(model.target.title)")
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(2)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(model.steps.enumerated()), id: \.offset) { item in
                    GuideStepRow(number: item.offset + 1, text: item.element)
                }
            }
            if case .system = model.target { DraggableAppIcon() }
            GuideStatus(granted: model.granted, waitingText: model.waitingText)
        }
        .padding(20)
        .padding(.top, 8)
        .frame(width: 340, alignment: .leading)
        .foregroundStyle(BrandTokens.text)
        .background(BrandTokens.surface)
        .preferredColorScheme(.dark)
    }
}

private struct GuideStepRow: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(BrandTokens.onCoral)
                .frame(width: 18, height: 18)
                .background(Circle().fill(BrandTokens.coral))
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(BrandTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The real app icon. Dragging it gives System Settings the Annotate.app bundle.
private struct DraggableAppIcon: View {
    var body: some View {
        if let url = AppLocation.appURL {
            HStack(spacing: 14) {
                Image(nsImage: AppLocation.icon)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                    .help("Drag into the list in System Settings")
                VStack(alignment: .leading, spacing: 2) {
                    Text(url.deletingPathExtension().lastPathComponent).font(.system(size: 13, weight: .semibold))
                    Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(BrandTokens.textTertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(BrandTokens.raised))
        } else {
            UnbundledWarning()
        }
    }
}

/// Shown when Annotate runs as a bare build product with no Annotate.app to point at.
struct UnbundledWarning: View {
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(BrandTokens.coral)
            Text("This copy of Annotate is not an app bundle, so macOS cannot list it. Build Annotate.app with scripts/release/build-app.sh and open it.")
                .font(.system(size: 12))
                .foregroundStyle(BrandTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(BrandTokens.raised))
    }
}

private struct GuideStatus: View {
    let granted: Bool
    var waitingText: String = "Waiting for access…"
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(granted ? BrandTokens.coral : BrandTokens.textTertiary)
                .frame(width: 8, height: 8)
                .opacity(granted || !pulse ? 1 : 0.35)
                .animation(granted ? .default : .easeInOut(duration: 0.8).repeatForever(), value: pulse)
            Text(granted ? "Access found. Continuing…" : waitingText)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(granted ? BrandTokens.text : BrandTokens.textSecondary)
        }
        .onAppear { pulse = true }
    }
}
