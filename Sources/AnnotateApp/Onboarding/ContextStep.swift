import AnnotateCore
import AppKit
import SwiftUI

/// Step 5: each moment saves the app, the window title and the browser page.
struct ContextStep: View {
    let model: OnboardingModel

    private var browsers: BrowserAutomation { model.browsers }
    private var allowed: Bool { browsers.primaryGranted }

    var body: some View {
        StepLayout(title: "Save where you were",
                   text: "Each moment keeps the app, the window title and the web page, so you find it again later.",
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
                Button("Not Now") { model.skipBrowsers() }.buttonStyle(QuietButtonStyle())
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
        return targets.count == 1 ? "Allow \(targets[0].name)" : "Allow Browsers"
    }

    private var note: String? {
        if allowed { return "Done. Your moments now save the page." }
        if browsers.asking != nil { return "macOS asks now. Choose Allow." }
        return "macOS asks once for each browser. Annotate reads the address only, and only at a moment."
    }
}

/// A sample of what a moment saves.
private struct MomentContextSample: View {
    var body: some View {
        HStack(spacing: 12) {
            thumbnail
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("Safari").font(.system(size: 13, weight: .semibold)).foregroundStyle(BrandTokens.text)
                    Text("Q4 planning").font(.system(size: 13)).foregroundStyle(BrandTokens.textSecondary)
                }
                Text("docs.google.com/presentation/…").font(BrandTokens.mono).foregroundStyle(BrandTokens.textTertiary)
            }
            Spacer(minLength: 8)
            Text("04-52-13Z").font(BrandTokens.mono).foregroundStyle(BrandTokens.coralText)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(BrandTokens.raised))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example moment: Safari, Q4 planning, with its web address and time")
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
    private let columns: [GridItem] = [GridItem(.adaptive(minimum: 132), spacing: 8)]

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
