import AnnotateCore
import AppKit
import Combine
import Observation
import SwiftUI

// MARK: 1. Draw

struct DrawStep: View {
    let model: OnboardingModel

    var body: some View {
        StepLayout(title: "Draw something.", text: "Press and drag a circle round the sun. \(fadeText)", model: model) {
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
                    .foregroundStyle(BrandTokens.coralText)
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
                if strokes.isEmpty && live.isEmpty {
                    SunHint(color: BrandTokens.ink(model.store.settings))
                        .position(sun)
                        .transition(.opacity)
                }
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

/// A dashed ring that breathes round the sun, to show where to draw. It goes at the first stroke.
private struct SunHint: View {
    let color: Color
    @State private var breathe = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .strokeBorder(color.opacity(0.7), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 7]))
            .frame(width: 76, height: 76)
            .scaleEffect(breathe ? 1.08 : 0.96)
            .opacity(breathe ? 0.95 : 0.5)
            .animation(reduceMotion ? nil : .easeInOut(duration: 1.1).repeatForever(autoreverses: true), value: breathe)
            .onAppear { breathe = true }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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

/// Feedback for the hotkey step: each key lights as it goes down, and each
/// thing the person tries gets a check.
///
/// In the app it follows the real hotkey: the real pen, the real wheel. The
/// global hotkey takes the chord before any window sees it, so this class
/// reads the state of the driver 60 times a second while the step shows.
/// Without the app (tests) it reads key events of its own window.
@MainActor @Observable
final class HotkeyTryout {
    enum State { case idle, pressed, wheel, penOn, penOff }
    private(set) var state: State = .idle
    /// The modifiers held now.
    private(set) var held: HotkeyChord.Modifiers = []
    /// The chord key is down now.
    private(set) var keyDown = false
    private(set) var didTap = false
    private(set) var didHold = false
    private(set) var didStop = false
    /// True when the real hotkey drives this step.
    private(set) var isLive = false

    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var pressID = 0
    @ObservationIgnored private var wasPenOn = false

    var allDone: Bool { didTap && didHold && didStop }

    func start(chord: HotkeyChord, holdMs: Int) {
        stop()
        if LiveApp.model != nil { startLive() } else { startLocal(chord: chord, holdMs: holdMs) }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        timer?.invalidate()
        timer = nil
        held = []
        keyDown = false
    }

    // MARK: Live

    private func startLive() {
        isLive = true
        wasPenOn = LiveApp.penOn
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func poll() {
        guard let model = LiveApp.model else { return }
        let mods = HotkeyChord.Modifiers(NSEvent.modifierFlags)
        if mods != held { held = mods }
        let down: Bool = model.hotkeyDriver.isKeyDown
        let wheel: Bool = model.hotkeyDriver.isWheelOpen
        let pen: Bool = model.controller.penOn
        if down != keyDown { keyDown = down }
        if down && !didTap { didTap = true }
        if wheel && !didHold { didHold = true }
        if wasPenOn && !pen && !didStop { didStop = true }
        wasPenOn = pen
        let next: State = Self.state(down: down, wheel: wheel, pen: pen, tried: didTap)
        if next != state { state = next }
    }

    static func state(down: Bool, wheel: Bool, pen: Bool, tried: Bool) -> State {
        if wheel { return .wheel }
        if down { return .pressed }
        if pen { return .penOn }
        return tried ? .penOff : .idle
    }

    // MARK: Local

    private func startLocal(chord: HotkeyChord, holdMs: Int) {
        isLive = false
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            let press = KeyPress(event)
            let consumed = MainActor.assumeIsolated { self?.handle(press, chord: chord, holdMs: holdMs) ?? false }
            return consumed ? nil : event
        }
    }

    /// Returns true when the event is used up.
    private func handle(_ event: KeyPress, chord: HotkeyChord, holdMs: Int) -> Bool {
        if event.kind == .flags {
            held = event.modifiers
            return false
        }
        if event.kind == .down, event.keyCode == 53 {
            if state == .penOn { didStop = true }
            state = .penOff
            return true
        }
        guard event.keyCode == chord.macKeyCode else { return false }
        if event.kind == .down {
            guard event.modifiers == chord.modifiers else { return false }
            keyDown = true
            if event.isRepeat { return true }
            state = .pressed
            didTap = true
            pressID += 1
            let id = pressID
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(holdMs))
                if self.pressID == id, self.state == .pressed {
                    self.state = .wheel
                    self.didHold = true
                }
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
        for m in order where chord.modifiers.contains(m) { flags.append(held.contains(m) || keyDown) }
        flags.append(keyDown)
        return flags
    }
}

struct HotkeyStep: View {
    let model: OnboardingModel
    @State private var recorder = HotkeyRecorder()
    @State private var tryout = HotkeyTryout()
    @State private var saved: String?

    private var chord: HotkeyChord { (try? HotkeyChord(parsing: model.store.settings.hotkey)) ?? .default }

    var body: some View {
        StepLayout(title: "Your hotkey", text: "Press it now. It works anywhere, in any app.",
                   note: recorder.error ?? saved, noteTone: recorder.error == nil ? .plain : .fault, model: model) {
            ZStack {
                BrandTokens.ground
                if recorder.isRecording { recordingCard } else { tryoutCard }
            }
        } buttons: {
            if recorder.isRecording {
                Button("Cancel") { stopRecording() }.buttonStyle(QuietButtonStyle())
            } else {
                Button { startRecording() } label: {
                    Label("Change shortcut", systemImage: "keyboard")
                }
                .buttonStyle(QuietButtonStyle())
            }
            Button("Next") { model.next() }
                .buttonStyle(CoralButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(recorder.isRecording)
        }
        .onAppear(perform: startTryout)
        .onDisappear(perform: leave)
    }

    private var tryoutCard: some View {
        VStack(spacing: 16) {
            HStack(spacing: 32) {
                capsButton
                HotkeyChecklist(tryout: tryout)
            }
            Text(statusText)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tryout.state == .idle ? BrandTokens.textSecondary : BrandTokens.coralText)
                .contentTransition(.opacity)
                .animation(BrandTokens.easeOut, value: tryout.state)
        }
    }

    /// The key caps. A click starts the recorder.
    private var capsButton: some View {
        Button { startRecording() } label: {
            VStack(spacing: 8) {
                KeyCaps(symbols: chord.symbols, lit: tryout.lit(for: chord))
                Text("Click to change").font(.system(size: 11)).foregroundStyle(BrandTokens.textTertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Click, then press the shortcut you want")
        .accessibilityLabel("Hotkey \(chord.displayString). Click to change.")
    }

    private var recordingCard: some View {
        VStack(spacing: 14) {
            KeyCaps(symbols: heldSymbols, lit: heldSymbols.map { $0 != "?" }, waiting: true)
            Text("Press the shortcut you want. Esc cancels.")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(BrandTokens.textSecondary)
        }
    }

    private func startTryout() {
        tryout.start(chord: chord, holdMs: model.store.settings.wheelHoldMs)
    }

    private func startRecording() {
        tryout.stop()
        LiveApp.setPen(false)
        saved = nil
        recorder.start { new in
            model.store.update { $0.hotkey = new.description }
            saved = "Saved. \(new.displayString) is your hotkey now."
            startTryout()
        }
    }

    private func stopRecording() {
        recorder.stop()
        startTryout()
    }

    /// The pen must not stay live when the step goes: it would cover the next step.
    private func leave() {
        tryout.stop()
        recorder.stop()
        LiveApp.setPen(false)
    }

    private var heldSymbols: [String] {
        let mods = HotkeyChord(modifiers: recorder.heldModifiers, key: "a").symbols.dropLast()
        return Array(mods) + ["?"]
    }

    private var statusText: String {
        switch tryout.state {
        case .idle: return "Try it: press \(chord.displayString)."
        case .pressed: return "Pen on."
        case .wheel: return "The wheel. Move to a tool and release."
        case .penOn: return tryout.isLive ? "Pen on. Draw anywhere. Press Esc to stop." : "Pen on. Press Esc to stop."
        case .penOff: return tryout.allDone ? "That is all of it. You are ready." : "Pen off. Now hold \(chord.displayString) for the wheel."
        }
    }
}

/// Tap, hold, Esc: each row gets a check when the person has tried it.
private struct HotkeyChecklist: View {
    let tryout: HotkeyTryout

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HotkeyChecklistRow(key: "Tap", text: "pen on", done: tryout.didTap)
            HotkeyChecklistRow(key: "Hold", text: "the wheel", done: tryout.didHold)
            HotkeyChecklistRow(key: "Esc", text: "pen off", done: tryout.didStop)
        }
    }
}

private struct HotkeyChecklistRow: View {
    let key: String
    let text: String
    let done: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(done ? BrandTokens.coral : BrandTokens.textTertiary)
                .scaleEffect(done ? 1 : 0.9)
                .animation(.spring(response: 0.25, dampingFraction: 0.6), value: done)
            Text(key).font(.system(size: 13, weight: .semibold)).foregroundStyle(BrandTokens.text)
            Text(text).font(.system(size: 13)).foregroundStyle(BrandTokens.textSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(key): \(text). \(done ? "Done" : "Not tried yet")")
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
                   text: "macOS asks once. Turn on Annotate in the top list. Annotate finds the grant and restarts itself.",
                   model: model) {
            ZStack {
                BrandTokens.ground
                VStack(spacing: 16) {
                    HStack(spacing: 12) {
                        AppTile().frame(width: 30, height: 30)
                        Text("Annotate").font(.system(size: 15, weight: .medium))
                        Spacer()
                        Capsule()
                            .fill(found ? BrandTokens.coral : BrandTokens.line(light: 0.14, dark: 0.16))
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
            ScreenRecordingButtons(model: model, status: status, asked: $asked)
        }
    }

    private var statusText: String {
        ScreenRecordingCopy.status(status, restarting: model.restarting, asked: asked)
    }
}

/// The words under the switch of the Screen Recording step.
enum ScreenRecordingCopy {
    /// "Restarting…" shows only when the restart runs, never for the state alone.
    static func status(_ status: PermissionStatus, restarting: Bool, asked: Bool) -> String {
        if restarting { return "Access found. Restarting…" }
        switch status {
        case .needsRestart: return "Access found. Restart Annotate to use it."
        case .granted: return "Access found."
        case .notAsked, .denied:
            return asked ? "Waiting for access. Turn on Annotate in the top list."
                : "Annotate records the screen only while you record."
        }
    }
}

/// The buttons of the Screen Recording step. A restart that takes more than 3 s offers "Restart now".
private struct ScreenRecordingButtons: View {
    let model: OnboardingModel
    let status: PermissionStatus
    @Binding var asked: Bool

    var body: some View {
        if model.restarting {
            if model.restartIsSlow { restartButton("Restart now") }
        } else if status == .granted {
            Button("Next") { model.next() }
                .buttonStyle(CoralButtonStyle())
                .keyboardShortcut(.defaultAction)
        } else if status == .needsRestart {
            restartButton("Restart Annotate")
        } else {
            Button("Later") { model.next() }.buttonStyle(QuietButtonStyle())
            Button(asked ? "Open System Settings Again" : "Open System Settings") {
                asked = true
                model.allowScreenRecording()
            }
            .buttonStyle(CoralButtonStyle())
            .keyboardShortcut(.defaultAction)
        }
    }

    private func restartButton(_ title: String) -> some View {
        Button(title) { model.restartNow() }
            .buttonStyle(CoralButtonStyle())
            .keyboardShortcut(.defaultAction)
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
                    trackRow("Others", color: BrandTokens.line(light: 0.4, dark: 0.55), live: nil, seed: 7)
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
                Button("Allow Microphone") { model.allowMicrophone() }
                    .buttonStyle(CoralButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { if status == .granted { level.start() } }
        .onChange(of: status) { _, new in if new == .granted { level.start() } }
        .onDisappear { level.stop() }
    }

    private func trackRow(_ name: String, color: Color, live: Double?, seed: Double) -> some View {
        HStack(spacing: 16) {
            Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(BrandTokens.label(color)).frame(width: 56, alignment: .leading)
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

// MARK: 6. Drive

struct DriveStep: View {
    let model: OnboardingModel
    private let sample = UTCStamp.now().fileName

    var body: some View {
        StepLayout(title: DriveCopy.title(model.driveOption), text: text, note: model.driveStatus,
                   noteTone: model.driveFailed ? .fault : .plain, model: model) {
            DrivePicture(option: model.driveOption, localPath: localPath, sample: sample)
        } buttons: {
            DriveButtons(model: model)
        }
        .onAppear { model.refreshDrive() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // The person can come back from the browser, or from the Drive installer.
            model.refreshDrive()
        }
    }

    private var text: String {
        if model.connectingDrive { return DriveCopy.unverifiedHint }
        return DriveCopy.text(model.driveOption, calendar: model.asksForCalendar)
    }

    private var localPath: String {
        (model.store.settings.sessionsRootURL.path as NSString).abbreviatingWithTildeInPath
    }
}

/// The words of the Drive step, one set for each `DriveOption`.
enum DriveCopy {
    static let unverifiedHint =
        "Google can show \u{201C}Google hasn\u{2019}t verified this app\u{201D}. Select Advanced, then Go to Annotate."

    static func title(_ option: DriveOption) -> String {
        switch option {
        case .connected: return "Google Drive is ready"
        case .signIn: return "Connect Google Drive"
        case .folder: return "Sync with Google Drive"
        case .localOnly: return "Sessions stay on this Mac"
        }
    }

    static func text(_ option: DriveOption, calendar: Bool) -> String {
        switch option {
        case .connected(let email):
            let who = email.map { "as \($0)" } ?? "to Google"
            return "You are signed in \(who). Sessions upload after you stop recording."
        case .signIn:
            let base = "Sessions upload after you stop recording. Annotate sees only the files it makes."
            return calendar ? base + " It uses your calendar for meeting names and the record link." : base
        case .folder:
            return "Google Drive for desktop is on this Mac. Sessions copy into its folder after you stop recording."
        case .localOnly:
            return "To sync later, install Google Drive for desktop. Annotate finds it by itself. Settings has the options."
        }
    }

    static func primary(_ option: DriveOption, connecting: Bool, syncIsOn: Bool) -> String {
        switch option {
        case .connected: return syncIsOn ? "Continue" : "Use Google Drive"
        case .signIn: return connecting ? "Open sign-in again" : "Connect Google Drive"
        case .folder: return "Use Drive Folder"
        case .localOnly: return "Continue"
        }
    }
}

/// The buttons of the Drive step. No state has a disabled button.
private struct DriveButtons: View {
    let model: OnboardingModel

    var body: some View {
        if model.driveOption == .localOnly {
            Button("Get Google Drive") { model.getDriveForDesktop() }
                .buttonStyle(QuietButtonStyle())
                .help("Opens the download page of Google Drive for desktop.")
        } else {
            Button("Not now") { model.skipDrive() }.buttonStyle(QuietButtonStyle())
        }
        Button(primaryTitle) { model.connectDrive() }
            .buttonStyle(CoralButtonStyle())
            .keyboardShortcut(.defaultAction)
    }

    private var primaryTitle: String {
        DriveCopy.primary(model.driveOption, connecting: model.connectingDrive,
                          syncIsOn: model.store.settings.syncMode == .googleSignIn)
    }
}

/// The picture of the Drive step: where a session goes.
private struct DrivePicture: View {
    let option: DriveOption
    let localPath: String
    let sample: String

    var body: some View {
        ZStack {
            BrandTokens.ground
            VStack(spacing: 14) {
                DriveGlyph(symbol: symbol, checked: isConnected)
                Text(place).font(BrandTokens.mono).foregroundStyle(BrandTokens.textSecondary)
                    .lineLimit(1).truncationMode(.middle)
                Text("\(sample)/").font(BrandTokens.mono).foregroundStyle(BrandTokens.coralText)
            }
            .padding(.horizontal, 24)
        }
    }

    private var symbol: String { option == .localOnly ? "laptopcomputer" : "folder" }

    /// The check mark shows only after the sign-in, so it never says "done" too early.
    private var isConnected: Bool {
        if case .connected = option { return true }
        return false
    }

    private var place: String {
        switch option {
        case .localOnly: return "\(localPath)/"
        case .connected(let email): return email.map { "\($0) / Annotate /" } ?? "My Drive / Annotate /"
        case .signIn, .folder: return "My Drive / Annotate /"
        }
    }
}

private struct DriveGlyph: View {
    let symbol: String
    let checked: Bool

    var body: some View {
        ZStack {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(BrandTokens.text)
            if checked {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .heavy))
                    .foregroundStyle(BrandTokens.coral)
                    .offset(y: 3)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: 7. Meet tip

struct MeetTipStep: View {
    let model: OnboardingModel

    private var hotkey: String {
        ((try? HotkeyChord(parsing: model.store.settings.hotkey)) ?? .default).displayString
    }

    var body: some View {
        StepLayout(title: "One tip for Meet",
                   text: "Share your entire screen. Meet hides ink in a window or tab share. When a call starts, Annotate offers to record.",
                   note: "Annotate lives in your menu bar. Press \(hotkey) at any time.", model: model) {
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
            Button("Next") { model.next() }
                .buttonStyle(CoralButtonStyle())
                .keyboardShortcut(.defaultAction)
        }
    }

    private func tile(_ name: String, inset: CGFloat, selected: Bool) -> some View {
        VStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(BrandTokens.raised)
                .overlay(RoundedRectangle(cornerRadius: 5).fill(BrandTokens.line(light: 0.07, dark: 0.1)).padding(inset))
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

/// Step "Make it searchable": an abstract picture of what smart search does. Rows of words come in
/// from a session and settle; then a lens passes over them and one word lights in coral.
/// Still, at the found word, with Reduce Motion.
struct IntakeAnimation: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            let t: Double = reduceMotion ? 3.4 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: IntakeDrawing.period)
            Canvas { g, size in IntakeDrawing(t: t, size: size).draw(in: &g) }
        }
        .accessibilityHidden(true)
    }
}

/// The drawing of one frame. Small functions with plain types, so that each one type-checks fast.
struct IntakeDrawing {
    let t: Double
    let size: CGSize

    /// The words of each row, as widths in points.
    static let rows: [[CGFloat]] = [[34, 58, 22, 46, 30, 64, 26], [48, 26, 70, 38, 52, 24, 40], [28, 44, 36, 60, 22, 50, 34]]
    /// The word that the search finds: row 1, word 2.
    static let found = (row: 1, word: 2)
    static let height: CGFloat = 8
    static let gap: CGFloat = 8

    /// 0 to 1 over the span from `from` to `to` seconds, eased.
    func progress(_ from: Double, _ to: Double) -> CGFloat {
        let x = min(max((t - from) / (to - from), 0), 1)
        return CGFloat(x * x * (3 - 2 * x))
    }

    func draw(in g: inout GraphicsContext) {
        let top = (size.height - 3 * Self.height - 2 * 10) / 2
        for (r, widths) in Self.rows.enumerated() {
            let y = top + CGFloat(r) * (Self.height + 10)
            drawRow(&g, r: r, widths: widths, y: y)
        }
        drawLens(&g, top: top)
    }

    private func rowWidth(_ widths: [CGFloat]) -> CGFloat { widths.reduce(0, +) + Self.gap * CGFloat(widths.count - 1) }

    private func drawRow(_ g: inout GraphicsContext, r: Int, widths: [CGFloat], y: CGFloat) {
        let start = (size.width - rowWidth(widths)) / 2
        var x = start
        for (w, width) in widths.enumerated() {
            // Each word comes in from the left, one after the other, and fades in.
            let delay = Double(r) * 0.18 + Double(w) * 0.09
            let p = progress(delay, delay + 0.7)
            let shift = (1 - p) * -60
            let rect = CGRect(x: x + shift, y: y, width: width, height: Self.height)
            let isFound = r == Self.found.row && w == Self.found.word
            let lit = isFound ? progress(2.7, 3.0) : 0
            let fade = 1 - progress(3.8, Self.endFade)
            let word = BrandTokens.textTertiary.opacity(Double(0.35 * p * fade))
            g.fill(Path(roundedRect: rect, cornerRadius: Self.height / 2), with: .color(word))
            if lit > 0 {
                g.fill(Path(roundedRect: rect, cornerRadius: Self.height / 2), with: .color(BrandTokens.coral.opacity(Double(lit * fade))))
            }
            x += width + Self.gap
        }
    }

    /// The length of one pass, in seconds. The words fade out at its end.
    static let period: Double = 4.2
    static let endFade: Double = period

    /// The lens: it comes in after the words, moves along the middle row and stops on the found word.
    private func drawLens(_ g: inout GraphicsContext, top: CGFloat) {
        let widths = Self.rows[Self.found.row]
        let start = (size.width - rowWidth(widths)) / 2
        var target = start
        for w in 0..<Self.found.word { target += widths[w] + Self.gap }
        target += widths[Self.found.word] / 2
        let y = top + CGFloat(Self.found.row) * (Self.height + 10) + Self.height / 2
        let move = progress(1.6, 2.7)
        let x = start - 20 + (target - start + 20) * move
        let show = progress(1.4, 1.7) * (1 - progress(3.8, Self.endFade))
        guard show > 0 else { return }
        let radius: CGFloat = 13
        let ring = Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
        g.stroke(ring, with: .color(BrandTokens.text.opacity(Double(0.75 * show))), lineWidth: 2)
        var handle = Path()
        handle.move(to: CGPoint(x: x + radius * 0.7, y: y + radius * 0.7))
        handle.addLine(to: CGPoint(x: x + radius * 1.4, y: y + radius * 1.4))
        g.stroke(handle, with: .color(BrandTokens.text.opacity(Double(0.75 * show))), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
    }
}
