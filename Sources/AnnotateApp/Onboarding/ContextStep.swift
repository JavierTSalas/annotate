import AnnotateCore
import AppKit
import SwiftUI

/// Step 5: each moment saves the app, the window title and the browser page.
struct ContextStep: View {
    let model: OnboardingModel

    private var browsers: BrowserAutomation { model.browsers }
    private var allowed: Bool { browsers.allGranted }

    var body: some View {
        StepLayout(title: "Know where each moment was",
                   text: "Each moment saves the app, the window title and the web page. macOS asks once for each browser.",
                   note: note, model: model) {
            ZStack {
                BrandTokens.ground
                VStack(spacing: 14) {
                    MomentContextSample()
                    BrowserList(browsers: browsers)
                }
                .padding(.horizontal, 22)
            }
        } buttons: {
            if allowed {
                Button("Next") { model.next() }
                    .buttonStyle(CoralButtonStyle())
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Skip") { model.skipBrowsers() }.buttonStyle(QuietButtonStyle())
                Button(browsers.asking ? "Asking…" : primaryTitle) { model.allowBrowsers() }
                    .buttonStyle(CoralButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(browsers.asking)
            }
        }
        .onAppear { browsers.refresh() }
    }

    private var primaryTitle: String {
        browsers.installed.contains { browsers.status($0) == .denied } ? "Open System Settings" : "Allow Browsers"
    }

    private var note: String? {
        if allowed { return "Done. Moments now save the page." }
        if browsers.installed.contains(where: { browsers.status($0) == .notRunning }) {
            return "Annotate opens a closed browser in the background to ask."
        }
        return nil
    }
}

/// A sample of what a moment saves.
private struct MomentContextSample: View {
    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(BrandTokens.paper)
                .frame(width: 54, height: 36)
                .overlay(Circle().strokeBorder(BrandTokens.coral, lineWidth: 2).frame(width: 18, height: 18).offset(x: 8, y: -2))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("Safari").font(.system(size: 13, weight: .semibold)).foregroundStyle(BrandTokens.text)
                    Text("Q4 planning").font(.system(size: 13)).foregroundStyle(BrandTokens.textSecondary)
                }
                Text("docs.google.com/presentation/…").font(BrandTokens.mono).foregroundStyle(BrandTokens.textTertiary)
            }
            Spacer(minLength: 8)
            Text("04-52-13.480Z").font(BrandTokens.mono).foregroundStyle(BrandTokens.coral)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(BrandTokens.raised))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example moment: Safari, Q4 planning, with its web address and time")
    }
}

/// One row for each installed browser, with its state.
private struct BrowserList: View {
    let browsers: BrowserAutomation

    var body: some View {
        HStack(spacing: 10) {
            ForEach(browsers.installed) { browser in
                BrowserChip(name: browser.name, icon: browsers.icon(browser), status: browsers.status(browser))
            }
        }
    }
}

private struct BrowserChip: View {
    let name: String
    let icon: NSImage
    let status: BrowserAutomation.Status

    private var granted: Bool { status == .granted }

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: icon).resizable().frame(width: 20, height: 20)
            Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(BrandTokens.text)
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(granted ? BrandTokens.coral : BrandTokens.textTertiary)
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .overlay(Capsule().strokeBorder(granted ? BrandTokens.coral.opacity(0.6) : BrandTokens.hairline))
        .animation(BrandTokens.easeOut, value: granted)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name): \(status.label)")
    }
}
