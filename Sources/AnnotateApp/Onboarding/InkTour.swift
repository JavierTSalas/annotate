import AnnotateCore
import SwiftUI

// The look of Annotate's own pen: strokes that a hand drew, never a ruler. Each shape has a
// seed, so the same shape wobbles the same way at each draw, and a trim draws it in.

/// A pseudo random wobble that is the same for the same seed.
private func wobble(_ seed: Int, _ i: Int) -> CGFloat {
    let x = sin(Double(seed * 127 + i * 311) * 12.9898) * 43758.5453
    return CGFloat(x - x.rounded(.down)) - 0.5
}

/// A line from the left to the right of its frame, a little uneven.
struct InkLine: Shape {
    var seed = 1

    static func style(_ width: CGFloat) -> StrokeStyle { StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }

    func path(in r: CGRect) -> Path {
        var p = Path()
        let n = 8
        p.move(to: CGPoint(x: r.minX, y: r.midY + wobble(seed, 0) * r.height * 0.4))
        for i in 1...n {
            let x = r.minX + r.width * CGFloat(i) / CGFloat(n)
            let prev = r.minX + r.width * CGFloat(i - 1) / CGFloat(n)
            let y = r.midY + wobble(seed, i) * r.height * 0.5
            p.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: (x + prev) / 2, y: r.midY + wobble(seed, i + 40) * r.height))
        }
        return p
    }
}

/// A loop round its frame, the way a person circles a thing: it starts at the top left
/// and ends past its start.
struct InkLoop: Shape {
    var seed = 1

    func path(in r: CGRect) -> Path {
        var p = Path()
        let steps = 64, turn = 1.12
        let start = -0.62 * Double.pi
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let a = start + t * turn * 2 * .pi
            // The loop opens a little, as a hand does at the end of a circle.
            let grow = 1 + 0.08 * t + 0.025 * Double(wobble(seed, i / 8))
            let pt = CGPoint(x: r.midX + CGFloat(cos(a) * grow) * r.width / 2,
                             y: r.midY + CGFloat(sin(a) * grow) * r.height / 2)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }
}

/// A curved arrow from `from` to `to`, in the coordinates of its frame. The head comes last.
struct InkArrow: Shape {
    var from: CGPoint
    var to: CGPoint
    var bend: CGFloat = 0.28

    func path(in _: CGRect) -> Path {
        var p = Path()
        let dx = to.x - from.x, dy = to.y - from.y
        let control = CGPoint(x: (from.x + to.x) / 2 - dy * bend, y: (from.y + to.y) / 2 + dx * bend)
        p.move(to: from)
        p.addQuadCurve(to: to, control: control)
        // The head follows the end of the curve.
        let angle = atan2(to.y - control.y, to.x - control.x)
        for side: CGFloat in [-1, 1] {
            let a = angle + .pi + side * 0.5
            p.move(to: to)
            p.addLine(to: CGPoint(x: to.x + 12 * cos(a), y: to.y + 12 * sin(a)))
        }
        return p
    }
}

/// The coral stroke under the title of a step. It draws itself in when the step comes.
struct TitleInk: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn = false

    var body: some View {
        InkLine(seed: 3)
            .trim(from: 0, to: drawn || reduceMotion ? 1 : 0)
            .stroke(BrandTokens.coral, style: InkLine.style(3))
            .frame(width: 96, height: 8)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 0.45).delay(0.12)) { drawn = true }
            }
            .accessibilityHidden(true)
    }
}

/// Faint strokes at the corners of the onboarding page: the page is paper that a pen has touched.
struct OnboardingPaper: View {
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                InkLoop(seed: 11)
                    .stroke(BrandTokens.coral.opacity(0.10), style: InkLine.style(10))
                    .frame(width: 260, height: 190)
                    .offset(x: g.size.width - 170, y: g.size.height - 140)
                InkLine(seed: 5)
                    .stroke(BrandTokens.coral.opacity(0.08), style: InkLine.style(8))
                    .frame(width: 180, height: 26)
                    .offset(x: -40, y: g.size.height * 0.62)
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: The ink tour

/// After onboarding, the sidebar comes in and the pen writes three notes on the real window:
/// where to record, where to search, where the meetings are. A click, Return or Esc ends it.
struct InkTourView: View {
    let state: SessionsState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn = 0
    @State private var finale = false

    struct Note {
        let target: GuideTarget
        let text: String
    }

    static let notes: [Note] = [
        Note(target: .record, text: "Record a call or your screen"),
        Note(target: .search, text: "⌘K finds any word you said or saw"),
        Note(target: .meetings, text: "Your meetings land here"),
    ]

    var body: some View {
        GeometryReader { g in
            let origin = g.frame(in: .global).origin
            ZStack(alignment: .topLeading) {
                // A sheet of paper over the pages, so the notes never stand on the words of a
                // session. The sidebar and the meetings switch stay clear: the notes point at them.
                TourPaper(sidebar: state.tourSidebarIn ? SessionsMetrics.sidebarWidth : 0,
                          hole: state.guideTargets[.meetings]?.offsetBy(dx: -origin.x, dy: -origin.y))
                    .fill(Palette.ground.opacity(0.97), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)
                Color.clear.contentShape(Rectangle()).onTapGesture { state.endInkTour() }
                ForEach(Array(Self.notes.enumerated()), id: \.offset) { i, note in
                    if let rect = state.guideTargets[note.target]?.offsetBy(dx: -origin.x, dy: -origin.y) {
                        InkNote(text: note.text, target: rect, labelAt: labelPoint(note.target, rect, g.size), seed: i + 2,
                                drawn: i < drawn, reduceMotion: still)
                    }
                }
                finaleCard
                    .position(x: g.size.width / 2 + SessionsMetrics.sidebarWidth / 2, y: g.size.height - 84)
            }
        }
        .task { await play() }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel("A short tour of the window")
    }

    private var finaleCard: some View {
        HStack(spacing: 16) {
            Text("You're set. Press \(hotkey) and draw on anything.")
                .font(BrandTokens.hand(20))
                .foregroundStyle(Palette.text)
            Button("Start annotating") { state.endInkTour() }
                .buttonStyle(CoralButton(size: .large))
                .keyboardShortcut(.defaultAction)
        }
        .padding(.leading, 22).padding(.trailing, 12).padding(.vertical, 12)
        .floating(radius: 16, line: Palette.hairline, shadow: 0.25, blur: 24)
        .opacity(finale ? 1 : 0)
        .offset(y: finale || still ? 0 : 16)
        .allowsHitTesting(finale)
    }

    /// Nothing moves: Reduce Motion is on, or a test asked for the end of the tour.
    private var still: Bool { reduceMotion || !state.inkTourMoves }

    private var hotkey: String { HotkeyCenter.Combo.fromSettings(state.settings.settings.hotkey).display }

    /// Where the words of a note start: right of the sidebar for its buttons, under the
    /// header for the meetings switch. Always inside the window.
    private func labelPoint(_ target: GuideTarget, _ r: CGRect, _ size: CGSize) -> CGPoint {
        // Each note stands beside its button, at about the same height, so its arrow is short
        // and crosses no other loop.
        let x0 = SessionsMetrics.sidebarWidth + 64
        let p: CGPoint
        switch target {
        case .record: p = CGPoint(x: x0, y: r.midY - 6)
        case .search: p = CGPoint(x: x0 + 26, y: r.midY + 26)
        case .meetings: p = CGPoint(x: r.maxX + 62, y: r.midY - 20)
        }
        return CGPoint(x: min(max(p.x, 16), max(16, size.width - 300)), y: min(max(p.y, 8), size.height - 160))
    }

    private func play() async {
        state.showSidebar = true
        guard !still else {
            state.tourSidebarIn = true
            drawn = Self.notes.count
            finale = true
            return
        }
        try? await Task.sleep(for: .milliseconds(180))
        withAnimation(.spring(response: 0.55, dampingFraction: 0.8)) { state.tourSidebarIn = true }
        try? await Task.sleep(for: .milliseconds(520))
        for i in Self.notes.indices {
            guard state.inkTour else { return }
            withAnimation(.easeInOut(duration: 0.6)) { drawn = i + 1 }
            try? await Task.sleep(for: .milliseconds(820))
        }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) { finale = true }
    }
}

/// One note of the tour: a loop round the real control, an arrow, and words that write
/// themselves from left to right.
private struct InkNote: View {
    let text: String
    let target: CGRect
    let labelAt: CGPoint
    let seed: Int
    let drawn: Bool
    let reduceMotion: Bool

    var body: some View {
        let loop = target.insetBy(dx: -10, dy: -9)
        let start = CGPoint(x: labelAt.x - 8, y: labelAt.y + 16)
        let end = Self.arrowEnd(from: start, loop: loop)
        let ink = BrandTokens.coral
        ZStack(alignment: .topLeading) {
            InkLoop(seed: seed)
                .trim(from: 0, to: drawn ? 1 : 0)
                .stroke(ink, style: InkLine.style(3))
                .frame(width: loop.width, height: loop.height)
                .offset(x: loop.minX, y: loop.minY)
            InkArrow(from: start, to: end)
                .trim(from: 0, to: drawn ? 1 : 0)
                .stroke(ink, style: InkLine.style(2.5))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.5).delay(0.3), value: drawn)
            Text(text)
                .font(BrandTokens.hand(22))
                .foregroundStyle(Palette.coralText)
                .fixedSize()
                .mask(alignment: .leading) {
                    Rectangle().scaleEffect(x: drawn ? 1 : 0, anchor: .leading)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.7).delay(0.45), value: drawn)
                }
                .offset(x: labelAt.x, y: labelAt.y)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityHidden(!drawn)
    }

    /// Where the arrow ends: the point of the loop that faces the words, a little outside it.
    static func arrowEnd(from start: CGPoint, loop: CGRect) -> CGPoint {
        let dx = start.x - loop.midX, dy = start.y - loop.midY
        let a = loop.width / 2 + 7, b = loop.height / 2 + 7
        let reach = sqrt(dx * dx / (a * a) + dy * dy / (b * b))
        guard reach > 1 else { return CGPoint(x: loop.maxX + 7, y: loop.midY) }
        return CGPoint(x: loop.midX + dx / reach, y: loop.midY + dy / reach)
    }
}

/// The paper of the tour: the window without the sidebar and without the button that a note points at.
private struct TourPaper: Shape {
    var sidebar: CGFloat
    var hole: CGRect?

    func path(in r: CGRect) -> Path {
        var p = Path()
        p.addRect(CGRect(x: r.minX + sidebar, y: r.minY, width: max(0, r.width - sidebar), height: r.height))
        if let hole { p.addRoundedRect(in: hole.insetBy(dx: -16, dy: -14), cornerSize: CGSize(width: 22, height: 22)) }
        return p
    }
}
