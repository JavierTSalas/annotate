import AnnotateCore
import AppKit
import SwiftUI

/// Step 7: each moment saves the app, the window title and the browser page.
struct ContextStep: View {
    let model: OnboardingModel

    private var browsers: BrowserAutomation { model.browsers }
    private var allowed: Bool { browsers.primaryGranted }

    var body: some View {
        StepLayout(title: "Save where you were",
                   text: ContextCopy.text,
                   note: note, model: model) {
            ZStack {
                BrandTokens.ground
                VStack(spacing: 12) {
                    MomentContextSample()
                    BrowserGrid(browsers: browsers)
                }
                .padding(.horizontal, 22)
            }
        } buttons: {
            if allowed {
                Button("Next") { model.next() }
                    .buttonStyle(CoralButtonStyle())
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Not now") { model.skipBrowsers() }.buttonStyle(QuietButtonStyle())
                Button(primaryTitle) { model.allowBrowsers() }
                    .buttonStyle(CoralButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(browsers.asking != nil)
            }
        }
        .onAppear { browsers.refresh() }
    }

    private var primaryTitle: String {
        if browsers.asking != nil { return "Answer macOS…" }
        if browsers.anyDenied { return "Open System Settings" }
        let targets = browsers.primaryTargets
        return targets.count == 1 ? "Allow \(targets[0].name)" : "Allow browsers"
    }

    private var note: String? {
        if allowed { return "Done. Your moments now save the page." }
        if browsers.asking != nil { return "macOS asks now. Choose Allow." }
        return ContextCopy.ask
    }
}

/// The words of the step, apart from the view, so that a test can read them.
enum ContextCopy {
    static let text = "When you mark a moment, Annotate notes what was in front of you: the app, the window and the web page. "
        + "Later you search “the pricing page” or “Figma” and land on that moment of the recording."
    static let ask = "For the web page, macOS asks once for each browser. Annotate reads only the address, and only when you mark a moment."
}

/// A sample of what a moment saves: the drawing, and the three facts with their names.
private struct MomentContextSample: View {
    var body: some View {
        HStack(spacing: 14) {
            thumbnail
            VStack(alignment: .leading, spacing: 4) {
                Text("Moment at 12:04").font(BrandTokens.label).foregroundStyle(BrandTokens.coralText)
                fact("App", "Safari")
                fact("Window", "Q4 planning")
                fact("Page", "docs.google.com/presentation/…", mono: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(BrandTokens.raised))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example moment at 12:04: the app Safari, the window Q4 planning, and the web page")
    }

    private func fact(_ name: String, _ value: String, mono: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.system(size: 12)).foregroundStyle(BrandTokens.textTertiary).frame(width: 52, alignment: .leading)
            Text(value).font(mono ? BrandTokens.mono : .system(size: 13, weight: .medium)).foregroundStyle(BrandTokens.text).lineLimit(1)
        }
    }

    private var thumbnail: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(BrandTokens.paper)
            .frame(width: 54, height: 36)
            .overlay(Circle().strokeBorder(BrandTokens.coral, lineWidth: 2).frame(width: 18, height: 18).offset(x: 8, y: -2))
    }
}

/// One chip for each installed browser. A click asks macOS about that browser.
private struct BrowserGrid: View {
    let browsers: BrowserAutomation
    /// Wide enough for a long name, "Microsoft Edge", with the icon and the mark: at 132 "Chrome" was cut.
    static let chipWidth: CGFloat = 168
    private let columns: [GridItem] = [GridItem(.adaptive(minimum: BrowserGrid.chipWidth), spacing: 8)]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(browsers.installed) { browser in
                Button {
                    Task { await browsers.request([browser]) }
                } label: {
                    BrowserChip(name: browser.name, icon: browsers.icon(browser), status: browsers.status(browser),
                                asking: browsers.asking == browser.bundleID)
                }
                .buttonStyle(.plain)
                .disabled(browsers.status(browser) == .granted || browsers.asking != nil)
            }
        }
    }
}

private struct BrowserChip: View {
    let name: String
    let icon: NSImage
    let status: BrowserAutomation.Status
    let asking: Bool

    private var granted: Bool { status == .granted }
    private var symbol: String {
        if granted { return "checkmark.circle.fill" }
        return status == .denied ? "exclamationmark.circle" : "circle"
    }
    private var border: Color { granted ? BrandTokens.coral.opacity(0.6) : BrandTokens.hairline }

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: icon).resizable().frame(width: 20, height: 20)
            Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(BrandTokens.text).lineLimit(1)
            Spacer(minLength: 4)
            if asking {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(granted ? BrandTokens.coral : BrandTokens.textTertiary)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(Capsule().fill(BrandTokens.line(light: 0.05, dark: 0.06)))
        .overlay(Capsule().strokeBorder(border))
        .contentShape(Capsule())
        .animation(BrandTokens.easeOut, value: granted)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name): \(status.label)")
    }
}
