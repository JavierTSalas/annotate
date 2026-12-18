import AnnotateCore
import SwiftUI

/// What the menu bar panel shows. The status item fills it in; tests fill it by hand.
@MainActor
@Observable
final class StatusPanelModel {
    var penOn = false
    var mode: CanvasMode = .screen
    /// Start of the running recording. Nil when none runs.
    var since: Date?
    var moments = 0
    /// A start or a stop is in flight.
    var pending = false
    /// The pen hotkey, for example "⌃⌥A". Empty when none is set.
    var hotkey = ""
    /// A staged dev build that is newer than this copy. Nil hides the update row.
    var update: DevBuild?
    /// "Build 430 · cda0abe" in the footer. Empty hides it.
    var build = ""
    /// Why the last update did not start. Nil when none failed.
    var updateProblem: String?

    var recording: Bool { since != nil }

    /// The one-line state at the top right.
    var statusText: String {
        if pending { return recording ? "Stopping…" : "Starting…" }
        if recording { return moments == 1 ? "1 moment" : "\(moments) moments" }
        return penOn ? "Pen live" : "Ready"
    }
}

/// What the panel buttons do. Every action closes nothing by itself: the owner decides.
struct StatusPanelActions {
    var toggleRecording: () -> Void = {}
    var togglePen: () -> Void = {}
    var setMode: (CanvasMode) -> Void = { _ in }
    var openSessions: () -> Void = {}
    /// Nil hides the Settings button.
    var openSettings: (() -> Void)?
    var quit: () -> Void = {}
    /// Quits, installs the staged dev build and starts it.
    var installUpdate: () -> Void = {}
    var close: () -> Void = {}
}

/// The panel under the menu bar A: record, the pen, Sessions. The onboarding look, small.
struct StatusPanelView: View {
    static let width: CGFloat = 288

    let model: StatusPanelModel
    let actions: StatusPanelActions

    var body: some View {
        VStack(spacing: 0) {
            header
            VStack(spacing: 10) {
                recordButton
                penCard
                SessionsRow(action: actions.openSessions)
                if let update = model.update {
                    UpdateRow(update: update, problem: model.updateProblem, action: actions.installUpdate)
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 12)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            footer
        }
        .frame(width: Self.width)
        .background(Palette.ground)
        .onExitCommand(perform: actions.close)
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: 8) {
            AnnotateMark(lineWidth: 2.2).frame(width: 18, height: 18)
            Text("Annotate").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                if model.recording && !model.pending {
                    Circle().fill(Palette.coral).frame(width: 7, height: 7)
                } else if model.penOn {
                    Circle().fill(Palette.coral.opacity(0.9)).frame(width: 7, height: 7)
                }
                Text(model.statusText).font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(model.recording || model.penOn ? Palette.coralText : Palette.textSecondary)
            }
        }
        .padding(.horizontal, 14).frame(height: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Annotate, " + model.statusText)
    }

    private var recordButton: some View {
        Button(action: actions.toggleRecording) {
            HStack(spacing: 8) {
                if let since = model.since {
                    RoundedRectangle(cornerRadius: 2).frame(width: 9, height: 9)
                    if model.pending {
                        Text("Stopping…")
                    } else {
                        TimelineView(.periodic(from: since, by: 1)) { _ in
                            Text("Stop  " + RecordingClock.text(since: since)).monospacedDigit()
                        }
                    }
                } else {
                    Circle().frame(width: 9, height: 9)
                    Text(model.pending ? "Starting…" : "Record")
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(CoralButton(size: .large))
        .disabled(model.pending)
        .help(model.recording ? "Stop the recording and save the session" : "Record the screen and the sound")
        .accessibilityLabel(model.pending ? model.statusText : (model.recording ? "Stop recording" : "Record"))
    }

    private var penCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "pencil.tip")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(model.penOn ? Palette.coralText : Palette.textSecondary)
                    .frame(width: 18)
                Text("Pen").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                if !model.hotkey.isEmpty {
                    Text(model.hotkey).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.textSecondary)
                        .padding(.horizontal, 6).frame(height: 20)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.raised))
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 4)
                PenSwitch(on: model.penOn, hotkey: model.hotkey, action: actions.togglePen)
            }
            ModeSwitch(mode: model.mode, choose: actions.setMode)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline))
    }

    private var footer: some View {
        HStack(spacing: 4) {
            if let open = actions.openSettings {
                FooterButton(title: "Settings", symbol: "gearshape", keys: "⌘,", key: ",", action: open)
            }
            Spacer(minLength: 4)
            if !model.build.isEmpty {
                // "Build 433" fits beside Settings and Quit. The commit is in the tooltip.
                Text(model.build.components(separatedBy: " · ")[0]).font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Palette.textSecondary).lineLimit(1).fixedSize()
                    .help("\(model.build): the build of Annotate that runs")
                Spacer(minLength: 4)
            }
            FooterButton(title: "Quit", symbol: "power", keys: "⌘Q", key: "q", action: actions.quit)
        }
        .padding(.horizontal, 8).frame(height: 40)
    }
}

/// Screen, Whiteboard or Playground: equal parts of one track.
private struct ModeSwitch: View {
    let mode: CanvasMode
    let choose: (CanvasMode) -> Void

    private static let options: [(CanvasMode, String, String)] = [
        (.screen, "Screen", "Draw over the apps on screen"),
        (.whiteboard, "Whiteboard", "Draw on a blank board"),
        (.playground, "Playground", "Practice. Nothing is saved"),
    ]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Self.options, id: \.0) { option in
                let on = option.0 == mode
                Button { choose(option.0) } label: {
                    Text(option.1)
                        .font(.system(size: 12, weight: on ? .semibold : .medium))
                        .foregroundStyle(on ? Palette.text : Palette.textSecondary)
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity).frame(height: 26)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Palette.surface)
                                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.hairline))
                                    .shadow(color: .black.opacity(0.08), radius: 1, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .help(option.2)
                .accessibilityLabel(option.1)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.raised))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Canvas")
    }
}

/// "Open Sessions": a full-width row, as the rows of the window sidebar.
private struct SessionsRow: View {
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "rectangle.stack").font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.textSecondary).frame(width: 18)
                Text("Open Sessions").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.textTertiary)
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hover ? Palette.raised : Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { hover = $0 }
        .help("Open the Annotate window")
        .accessibilityLabel("Open Sessions")
    }
}

/// A quiet text button of the footer.
private struct FooterButton: View {
    let title: String
    let symbol: String
    let keys: String
    /// With ⌘, while the panel is the key window.
    let key: KeyEquivalent
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11.5, weight: .medium))
                Text(title).font(.system(size: 12.5, weight: .medium))
            }
            .foregroundStyle(hover ? Palette.text : Palette.textSecondary)
            .padding(.horizontal, 8).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hover ? Palette.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { hover = $0 }
        .keyboardShortcut(key, modifiers: .command)
        .help("\(title) (\(keys))")
        .accessibilityLabel(title == "Quit" ? "Quit Annotate" : title)
    }
}

/// The pen switch. Its own track, so that on is coral in every window, key or not.
private struct PenSwitch: View {
    let on: Bool
    let hotkey: String
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Capsule()
                .fill(on ? Palette.coral : Palette.raised)
                .overlay(Capsule().strokeBorder(on ? Color.clear : Palette.stroke))
                .frame(width: 34, height: 20)
                .overlay(alignment: on ? .trailing : .leading) {
                    Circle().fill(Color.white)
                        .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                        .frame(width: 16, height: 16).padding(2)
                }
                .animation(reduceMotion ? nil : BrandTokens.easeOut, value: on)
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .help(hotkey.isEmpty ? "Pen" : "Pen (\(hotkey))")
        .accessibilityLabel("Pen")
        .accessibilityValue(on ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
        .accessibilityHint(hotkey.isEmpty ? "" : "Shortcut \(hotkey)")
    }
}

/// A staged dev build waits: what changed, and one button that restarts into it.
struct UpdateRow: View {
    let update: DevBuild
    let problem: String?
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.coralText)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Update ready").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                    Text(update.summary).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Palette.textSecondary)
                }
                Spacer(minLength: 4)
                Button("Restart", action: action)
                    .buttonStyle(CoralButton(size: .small))
                    .help("Quit Annotate, install build \(update.build) and start it again")
                    .accessibilityLabel("Restart to install build \(update.build)")
            }
            if !update.changes.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(update.changes.prefix(4).enumerated()), id: \.offset) { _, line in
                        Text("· " + line).lineLimit(1).truncationMode(.tail)
                    }
                    if update.changes.count > 4 { Text("and \(update.changes.count - 4) more") }
                }
                .font(.system(size: 11.5)).foregroundStyle(Palette.textSecondary)
                .help(update.changes.joined(separator: "\n"))
            }
            if let problem {
                Text(problem).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.coralText)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Update ready, " + update.summary)
    }
}
