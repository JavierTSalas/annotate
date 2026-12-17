import AnnotateCore
import AppKit
import Observation
import SwiftUI

// MARK: 1. Draw

struct DrawStep: View {
    let model: OnboardingModel

    var body: some View {
        StepLayout(title: "Draw something.", text: "Hold the mouse button and draw. \(fadeText)", model: model) {
            Playground(model: model)
        } buttons: {
            ZStack(alignment: .trailing) {
                if model.flow.hasDrawn {
                    Button("Next") { model.next() }
                        .buttonStyle(CoralButtonStyle())
                        .keyboardShortcut(.defaultAction)
                        .transition(.scale(scale: 0.8, anchor: .trailing).combined(with: .opacity))
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.left").font(.system(size: 12, weight: .semibold))
                        Text("Circle the sun to continue").font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(BrandTokens.coralHover)
                    .frame(height: 40)
                    .transition(.opacity)
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.7), value: model.flow.hasDrawn)
        }
    }

    private var fadeText: String {
        let s = model.store.settings.expirySeconds
        switch s {
        case 0: return "Ink stays until you clear it."
        case 60: return "Ink fades one minute after your last mark."
        case let s where s % 60 == 0: return "Ink fades \(s / 60) minutes after your last mark."
        default: return "Ink fades \(s) seconds after your last mark."
        }
    }
}

/// A small drawing surface. It needs no permission, so the first stroke comes in seconds.
struct Playground: View {
    let model: OnboardingModel
    @State private var strokes: [[CGPoint]] = []
    @State private var live: [CGPoint] = []
    @State private var circled = false

    var body: some View {
        GeometryReader { geo in
            let sun = CGPoint(x: geo.size.width * 0.66, y: geo.size.height * 0.42)
            ZStack(alignment: .topLeading) {
                BrandTokens.paper
                Landscape(sun: sun)
                Canvas { context, _ in
                    let settings = model.store.settings
                    let ink = BrandTokens.ink(settings)
                    let width = settings.inkWidth
                    for points in strokes + [live] where !points.isEmpty {
                        let path = Self.path(points)
                        context.stroke(path, with: .color(BrandTokens.halo),
                                       style: StrokeStyle(lineWidth: width + 4, lineCap: .round, lineJoin: .round))
                        context.stroke(path, with: .color(ink),
                                       style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { live.append($0.location) }
                    .onEnded { _ in
                        if live.count == 1, let p = live.first { live.append(CGPoint(x: p.x + 0.5, y: p.y)) }
                        strokes.append(live)
                        if Self.encircles(live, center: sun) { circled = true }
                        live = []
                        // A circle opens Next. After three tries, any stroke does.
                        if circled || strokes.count >= 3 { model.drew() }
                    })
                .onHover { inside in if inside { NSCursor.crosshair.push() } else { NSCursor.pop() } }

                Text(chipText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.black.opacity(0.85))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white)
                        .shadow(color: .black.opacity(0.08), radius: 2, y: 1))
                    .padding(14)
                    .animation(BrandTokens.easeOut, value: circled)
                    .allowsHitTesting(false)

                if !strokes.isEmpty {
                    Button {
                        strokes = []
                        circled = false
                    } label: {
                        Image(systemName: "eraser").font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.black.opacity(0.7))
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(.white).shadow(color: .black.opacity(0.08), radius: 2, y: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Clear all")
                    .frame(maxWidth: .infinity, alignment: .topTrailing)
                    .padding(12)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Drawing area")
    }

    private var chipText: String {
        if circled { return "Nice. That is a moment." }
        if strokes.count >= 3 { return "Close enough. Next is ready." }
        return "Circle the sun"
    }

    static func path(_ points: [CGPoint]) -> Path {
        var p = Path()
        guard let first = points.first else { return p }
        p.move(to: first)
        // Midpoint quadratic curves give a smooth line at no extra cost.
        for i in 1..<points.count {
            let a: CGPoint = points[i - 1], b: CGPoint = points[i]
            let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            p.addQuadCurve(to: mid, control: a)
        }
        if let last = points.last { p.addLine(to: last) }
        return p
    }

    /// True when the stroke goes most of the way around the center.
    static func encircles(_ points: [CGPoint], center: CGPoint) -> Bool {
        guard points.count > 8 else { return false }
        var sweep = 0.0
        var previous: Double = atan2(Double(points[0].y - center.y), Double(points[0].x - center.x))
        var distance = 0.0
        for p in points {
            let angle: Double = atan2(Double(p.y - center.y), Double(p.x - center.x))
            var d: Double = angle - previous
            if d > .pi { d -= 2 * .pi }
            if d < -.pi { d += 2 * .pi }
            sweep += d
            previous = angle
            distance += Double(hypot(p.x - center.x, p.y - center.y))
        }
        return abs(sweep) > 1.6 * .pi && distance / Double(points.count) < 90
    }
}

private struct Landscape: View {
    let sun: CGPoint

    var body: some View {
        Canvas { context, size in
            let h = size.height, w = size.width
            var far = Path()
            far.move(to: CGPoint(x: w * 0.2, y: h * 0.86))
            far.addLine(to: CGPoint(x: w * 0.39, y: h * 0.47))
            far.addLine(to: CGPoint(x: w * 0.55, y: h * 0.7))
            far.addLine(to: CGPoint(x: w * 0.66, y: h * 0.58))
            far.addLine(to: CGPoint(x: w * 0.82, y: h * 0.86))
            far.closeSubpath()
            context.fill(far, with: .color(Color(white: 0.85)))
            let r: CGFloat = 24
            context.fill(Path(ellipseIn: CGRect(x: sun.x - r, y: sun.y - r, width: 2 * r, height: 2 * r)),
                         with: .color(Color(.sRGB, red: 0.95, green: 0.76, blue: 0.3)))
        }
        .allowsHitTesting(false)
    }
}

// MARK: 2. Hotkey

/// Feedback for the hotkey inside the onboarding window: each key lights as it goes down.
@MainActor @Observable
final class HotkeyTryout {
    enum State { case idle, pressed, wheel, penOn, penOff }
    private(set) var state: State = .idle
    /// The modifiers held now.
    private(set) var held: HotkeyChord.Modifiers = []
    /// The chord key is down now.
    private(set) var keyDown = false

    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var pressID = 0

    func start(chord: HotkeyChord, holdMs: Int) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            let press = KeyPress(event)
            let consumed = MainActor.assumeIsolated { self?.handle(press, chord: chord, holdMs: holdMs) ?? false }
            return consumed ? nil : event
        }
        NotificationCenter.default.post(name: .annotateOnboardingWantsHotkey, object: nil, userInfo: ["active": true])
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            NotificationCenter.default.post(name: .annotateOnboardingWantsHotkey, object: nil, userInfo: ["active": false])
        }
        monitor = nil
        held = []
        keyDown = false
    }

    /// Returns true when the event is used up.
    private func handle(_ event: KeyPress, chord: HotkeyChord, holdMs: Int) -> Bool {
        if event.kind == .flags {
            held = event.modifiers
            return false
        }
        if event.kind == .down, event.keyCode == 53 { state = .penOff; return true }
        guard event.keyCode == chord.macKeyCode else { return false }
        if event.kind == .down {
            guard event.modifiers == chord.modifiers else { return false }
            keyDown = true
            if event.isRepeat { return true }
            state = .pressed
            pressID += 1
            let id = pressID
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(holdMs))
                if self.pressID == id, self.state == .pressed { self.state = .wheel }
            }
        } else {
            keyDown = false
            guard state == .pressed || state == .wheel else { return false }
            state = .penOn
        }
        return true
    }

    /// One lit flag for each symbol of the chord, in order.
    func lit(for chord: HotkeyChord) -> [Bool] {
        var flags: [Bool] = []
        let order: [HotkeyChord.Modifiers] = [.control, .option, .shift, .command]
        for m in order where chord.modifiers.contains(m) { flags.append(held.contains(m)) }
        flags.append(keyDown)
        return flags
    }
}

extension Notification.Name {
    /// Posted while the hotkey step of onboarding listens for the hotkey (`userInfo["active"]`).
    /// The global hotkey should pause, so that the press reaches the step and the pen stays off.
    static let annotateOnboardingWantsHotkey = Notification.Name("AnnotateOnboardingWantsHotkey")
}

struct HotkeyStep: View {
    let model: OnboardingModel
    @State private var recorder = HotkeyRecorder()
    @State private var tryout = HotkeyTryout()
    @State private var saved: String?

    private var chord: HotkeyChord { (try? HotkeyChord(parsing: model.store.settings.hotkey)) ?? .default }

    var body: some View {
        StepLayout(title: "Your hotkey", text: "Tap to draw. Hold for the wheel. Press Esc to stop.",
                   note: recorder.error ?? saved, model: model) {
            ZStack {
                BrandTokens.ground
                if recorder.isRecording { recordingCard } else { tryoutCard }
            }
        } buttons: {
            if recorder.isRecording {
                Button("Cancel") { stopRecording() }.buttonStyle(QuietButtonStyle())
            } else {
                Button { startRecording() } label: {
                    Label("Change Shortcut", systemImage: "keyboard")
                }
                .buttonStyle(QuietButtonStyle())
            }
            Button("Next") { model.next() }
                .buttonStyle(CoralButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(recorder.isRecording)
        }
        .onAppear(perform: startTryout)
        .onDisappear { tryout.stop(); recorder.stop() }
    }

    private var tryoutCard: some View {
        VStack(spacing: 14) {
            HStack(spacing: 28) {
                Button { startRecording() } label: {
                    KeyCaps(symbols: chord.symbols, lit: tryout.lit(for: chord))
                }
                .buttonStyle(.plain)
                .help("Click to change the shortcut")
                ZStack {
                    if tryout.state == .wheel {
                        WheelPreview().transition(.scale(scale: 0.9).combined(with: .opacity))
                    } else {
                        legend.transition(.opacity)
                    }
                }
                .frame(width: 120, height: 120)
                .animation(.timingCurve(0.2, 0.9, 0.25, 1, duration: 0.12), value: tryout.state == .wheel)
            }
            Text(statusText)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tryout.state == .idle ? BrandTokens.textTertiary : BrandTokens.coralHover)
        }
    }

    private var recordingCard: some View {
        VStack(spacing: 14) {
            KeyCaps(symbols: heldSymbols, lit: heldSymbols.map { $0 != "?" }, waiting: true)
            Text("Press the new shortcut. Esc cancels.")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(BrandTokens.textSecondary)
        }
    }

    private func startTryout() {
        tryout.start(chord: chord, holdMs: model.store.settings.wheelHoldMs)
    }

    private func startRecording() {
        tryout.stop()
        saved = nil
        recorder.start { new in
            model.store.update { $0.hotkey = new.description }
            saved = "Saved. \(new.displayString) is your hotkey. Settings shows it too."
            startTryout()
        }
    }

    private func stopRecording() {
        recorder.stop()
        startTryout()
    }

    private var heldSymbols: [String] {
        let mods = HotkeyChord(modifiers: recorder.heldModifiers, key: "a").symbols.dropLast()
        return Array(mods) + ["?"]
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 8) {
            legendRow("Tap", "pen on")
            legendRow("Hold", "wheel")
            legendRow("Esc", "pen off")
        }
        .font(.system(size: 13))
    }

    private func legendRow(_ key: String, _ text: String) -> some View {
        Text("\(Text(key).fontWeight(.semibold).foregroundStyle(BrandTokens.text)) \(text)")
            .foregroundStyle(BrandTokens.textSecondary)
    }

    private var statusText: String {
        switch tryout.state {
        case .idle: return "Try it now: press \(chord.displayString). Click the keys to change them."
        case .pressed: return "Pen on."
        case .wheel: return "Wheel open. Release to choose."
        case .penOn: return "Pen on. Press Esc to stop."
        case .penOff: return "Pen off."
        }
    }
}

/// A small copy of the wheel: Pencil at the top, then clockwise Redo, Clear all, Eraser, Undo.
struct WheelPreview: View {
    static let items: [(String, String)] = [("pencil.tip", "Pencil"), ("arrow.uturn.forward", "Redo"),
                                            ("trash", "Clear all"), ("eraser", "Eraser"), ("arrow.uturn.backward", "Undo")]

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let r = size * 0.36
            ZStack {
                Circle().fill(BrandTokens.raised.opacity(0.86))
                    .overlay(Circle().strokeBorder(BrandTokens.hairline))
                Circle().fill(BrandTokens.ground).frame(width: size * 0.3, height: size * 0.3)
                ForEach(Array(Self.items.enumerated()), id: \.offset) { i, item in
                    Image(systemName: item.0)
                        .font(.system(size: size * 0.12, weight: .semibold))
                        .foregroundStyle(i == 0 ? BrandTokens.coral : BrandTokens.text)
                        .position(Self.point(index: i, size: size, radius: r))
                        .accessibilityLabel(item.1)
                }
            }
            .frame(width: size, height: size)
        }
    }

    /// The center of a segment icon. Pencil at the top, then clockwise.
    static func point(index: Int, size: CGFloat, radius: CGFloat) -> CGPoint {
        let fraction: Double = Double(index) / Double(items.count)
        let angle: Double = -Double.pi / 2 + fraction * 2 * Double.pi
        let x: CGFloat = size / 2 + radius * CGFloat(cos(angle))
        let y: CGFloat = size / 2 + radius * CGFloat(sin(angle))
        return CGPoint(x: x, y: y)
    }
}

// MARK: 3. Screen Recording

struct ScreenRecordingStep: View {
    let model: OnboardingModel
    @State private var asked = false

    private var status: PermissionStatus { model.permissions.screenRecording }
    private var found: Bool { status == .granted || status == .needsRestart }

    var body: some View {
        StepLayout(title: "Allow Screen Recording",
                   text: "macOS asks once. Annotate finds the grant and restarts itself.", model: model) {
            ZStack {
                BrandTokens.ground
                VStack(spacing: 16) {
                    HStack(spacing: 12) {
                        AppTile().frame(width: 30, height: 30)
                        Text("Annotate").font(.system(size: 15, weight: .medium))
                        Spacer()
                        Capsule()
                            .fill(found ? BrandTokens.coral : Color.white.opacity(0.16))
                            .frame(width: 44, height: 26)
                            .overlay(Circle().fill(.white).padding(3).frame(width: 26), alignment: found ? .trailing : .leading)
                            .animation(BrandTokens.easeOut, value: found)
                    }
                    .padding(.horizontal, 16)
                    .frame(width: 340, height: 56)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(BrandTokens.raised))
                    HStack(spacing: 8) {
                        Circle().fill(found ? BrandTokens.coral : BrandTokens.textTertiary).frame(width: 7, height: 7)
                        Text(statusText).font(.system(size: 13)).foregroundStyle(BrandTokens.textSecondary)
                    }
                }
            }
        } buttons: {
            if status == .granted {
                Button("Next") { model.next() }
                    .buttonStyle(CoralButtonStyle())
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Later") { model.next() }.buttonStyle(QuietButtonStyle())
                Button(asked ? "Open System Settings Again" : "Open System Settings") {
                    asked = true
                    model.allowScreenRecording()
                }
                .buttonStyle(CoralButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(found)
            }
        }
    }

    private var statusText: String {
        if model.restarting || status == .needsRestart { return "Access found. Restarting…" }
        if status == .granted { return "Access found." }
        return asked ? "Waiting for access. Turn on Annotate in the list." : "Annotate records the screen only while you record."
    }
}

/// The app icon, small: the coral caret on a dark tile.
struct AppTile: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(BrandTokens.ground)
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(BrandTokens.hairline))
            .overlay(AnnotateMark(lineWidth: 2.5).padding(7))
    }
}

// MARK: 4. Microphone

struct MicrophoneStep: View {
    let model: OnboardingModel
    @State private var level = MicLevelMonitor()

    private var status: PermissionStatus { model.permissions.microphone }

    var body: some View {
        StepLayout(title: "Allow Microphone", text: "Your voice and the meeting record on separate tracks.", model: model) {
            ZStack(alignment: .leading) {
                BrandTokens.ground
                VStack(alignment: .leading, spacing: 18) {
                    trackRow("Me", color: BrandTokens.coral, live: status == .granted ? level.level : nil, seed: 1)
                    trackRow("Others", color: Color.white.opacity(0.55), live: nil, seed: 7)
                    Text("Two tracks. Two speakers in the transcript.")
                        .font(.system(size: 13)).foregroundStyle(BrandTokens.textTertiary)
                }
                .padding(.horizontal, 26)
            }
        } buttons: {
            Button("Later") { model.next() }.buttonStyle(QuietButtonStyle())
            switch status {
            case .granted:
                Button("Next") { model.next() }.buttonStyle(CoralButtonStyle()).keyboardShortcut(.defaultAction)
            case .denied:
                Button("Open System Settings") { model.allowMicrophone() }
                    .buttonStyle(CoralButtonStyle()).keyboardShortcut(.defaultAction)
            default:
                Button("Allow microphone") { model.allowMicrophone() }
                    .buttonStyle(CoralButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { if status == .granted { level.start() } }
        .onChange(of: status) { _, new in if new == .granted { level.start() } }
        .onDisappear { level.stop() }
    }

    private func trackRow(_ name: String, color: Color, live: Double?, seed: Double) -> some View {
        HStack(spacing: 16) {
            Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(color).frame(width: 56, alignment: .leading)
            Waveform(color: color, live: live, seed: seed).frame(height: 34)
        }
    }
}

/// Bars that move. With a live level they follow the microphone.
struct Waveform: View {
    var color: Color
    var live: Double?
    var seed: Double

    static let barCount: Int = 34
    static let barWidth: CGFloat = 3

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            bars(time: timeline.date.timeIntervalSinceReferenceDate)
        }
        .accessibilityHidden(true)
    }

    private func bars(time: Double) -> some View {
        Canvas { context, size in
            draw(in: &context, size: size, time: time)
        }
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, time: Double) {
        let rects: [CGRect] = Self.barRects(size: size, time: time, seed: seed, live: live)
        let shading: GraphicsContext.Shading = .color(color)
        for rect in rects {
            context.fill(Path(roundedRect: rect, cornerRadius: Self.barWidth / 2), with: shading)
        }
    }

    /// The bar rectangles at a moment. Small typed steps keep the type checker fast.
    static func barRects(size: CGSize, time: Double, seed: Double, live: Double?) -> [CGRect] {
        let step: CGFloat = size.width / CGFloat(barCount)
        var rects: [CGRect] = []
        rects.reserveCapacity(barCount)
        for i in 0..<barCount {
            let amplitude: Double = barAmplitude(index: i, time: time, seed: seed, live: live)
            let height: CGFloat = max(3, size.height * CGFloat(amplitude))
            let x: CGFloat = CGFloat(i) * step + step / 2 - barWidth / 2
            let y: CGFloat = (size.height - height) / 2
            rects.append(CGRect(x: x, y: y, width: barWidth, height: height))
        }
        return rects
    }

    static func barAmplitude(index: Int, time: Double, seed: Double, live: Double?) -> Double {
        let i: Double = Double(index)
        let a: Double = sin(time * 3.1 + i * 0.55 + seed)
        let b: Double = sin(time * 1.3 + i * 0.21 + seed * 2)
        let wave: Double = 0.5 + 0.5 * a * b
        guard let live else { return 0.12 + 0.55 * wave * wave }
        let level: Double = 0.08 + min(0.92, live * 1.6)
        return level * (0.35 + 0.65 * wave)
    }
}

// MARK: 5. Drive

struct DriveStep: View {
    let model: OnboardingModel
    private let sample = UTCStamp.now().fileName

    var body: some View {
        StepLayout(title: "Connect Google Drive", text: text, note: model.driveStatus, model: model) {
            ZStack {
                BrandTokens.ground
                VStack(spacing: 14) {
                    ZStack {
                        Image(systemName: "folder")
                            .font(.system(size: 34, weight: .regular))
                            .foregroundStyle(BrandTokens.text)
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .heavy))
                            .foregroundStyle(BrandTokens.coral)
                            .offset(y: 3)
                    }
                    .accessibilityHidden(true)
                    Text("My Drive / Annotate /").font(BrandTokens.mono).foregroundStyle(BrandTokens.textSecondary)
                    Text("\(sample)/").font(BrandTokens.mono).foregroundStyle(BrandTokens.coral)
                }
            }
        } buttons: {
            Button("Skip") { model.next() }.buttonStyle(QuietButtonStyle())
            Button(model.connectingDrive ? "Connecting…" : primaryTitle) { model.connectDrive() }
                .buttonStyle(CoralButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(model.connectingDrive || (!model.canSignIn && model.driveFolder == nil))
        }
    }

    private var primaryTitle: String { model.canSignIn ? "Connect Drive" : "Use Drive Folder" }

    private var text: String {
        if model.canSignIn { return "Sessions upload after you stop. Annotate sees only files it makes." }
        if model.driveFolder != nil { return "Sessions copy into your Google Drive folder after you stop." }
        return "Install Google Drive for desktop to sync sessions, or skip. You can connect later in Settings."
    }
}

// MARK: 6. Meet tip

struct MeetTipStep: View {
    let model: OnboardingModel

    var body: some View {
        StepLayout(title: "One tip for Meet",
                   text: "Share your entire screen. Meet hides ink in a window or tab share. When a call starts, Annotate offers to record.",
                   model: model) {
            ZStack {
                BrandTokens.ground
                HStack(spacing: 14) {
                    tile("Entire screen", inset: 8, selected: true)
                    tile("A window", inset: 24, selected: false)
                    tile("A tab", inset: 30, selected: false)
                }
                .padding(.horizontal, 20)
            }
        } buttons: {
            Button("Start annotating") { model.finish() }
                .buttonStyle(CoralButtonStyle())
                .keyboardShortcut(.defaultAction)
        }
    }

    private func tile(_ name: String, inset: CGFloat, selected: Bool) -> some View {
        VStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(BrandTokens.raised)
                .overlay(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.1)).padding(inset))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? BrandTokens.coral : BrandTokens.hairline, lineWidth: selected ? 2.5 : 1))
                .frame(height: 96)
            Text(name)
                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? BrandTokens.text : BrandTokens.textTertiary)
        }
        .frame(maxWidth: .infinity)
    }
}
