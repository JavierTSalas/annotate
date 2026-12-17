import Foundation

/// The four screens of the agent demo, drawn in code.
///
/// Each screen is a plausible app with one thing wrong on it. The ink of each
/// moment is made from the same numbers as the drawing, so that a circle is
/// always round the right cell. No stock asset and no real brand is in them.
///
/// The words on the sticky note of screen 4 are in no text file of the demo.
/// An agent that reports them has read the picture.
public enum DemoScreens {
    public static let width = 1440
    public static let height = 900
    /// The colour of the pen.
    public static let inkColour: UInt32 = 0xFF5247

    /// One stroke in pixels, with the time of each point in milliseconds from its pen-down.
    public struct Path: Sendable, Equatable {
        public var points: [(x: Double, y: Double)]
        public var durationMs: Int

        public static func == (a: Path, b: Path) -> Bool {
            a.durationMs == b.durationMs && a.points.count == b.points.count
                && zip(a.points, b.points).allSatisfy { $0.x == $1.x && $0.y == $1.y }
        }

        /// The stroke as ink: fractions of the display and a time for each point.
        public var ink: [InkPoint] {
            points.enumerated().map { i, p in
                InkPoint(x: p.x / Double(DemoScreens.width), y: p.y / Double(DemoScreens.height),
                         t: durationMs * i / max(1, points.count - 1))
            }
        }
    }

    /// The PNG of a screen with its ink, as the capture takes it at the last pen-up. `scene` is 1 to 4.
    public static func png(scene: Int) -> Data? {
        guard (1...4).contains(scene) else { return nil }
        return canvas(scene: scene, ink: true).png()
    }

    /// The picture of a screen. Without ink it is the frame for the video before the pen comes down.
    public static func canvas(scene: Int, ink: Bool) -> DemoCanvas {
        var c: DemoCanvas
        switch scene {
        case 1: c = budget()
        case 2: c = snackBot()
        case 3: c = terminal()
        default: c = calendar()
        }
        if ink {
            for path in paths(scene: scene) {
                c.ink(path.points.map { (x: $0.x / Double(width), y: $0.y / Double(height)) }, inkColour)
            }
        }
        return c
    }

    /// The strokes of a moment, in the order the pen made them.
    public static func paths(scene: Int) -> [Path] {
        switch scene {
        case 1:
            let r = Budget.wrongCell
            return [loop(cx: Double(r.x) + Double(r.w) / 2, cy: Double(r.y) + Double(r.h) / 2,
                         rx: Double(r.w) / 2 + 38, ry: Double(r.h) / 2 + 30, durationMs: 1_300)]
        case 2:
            let r = SnackBot.typo
            let y = Double(r.y + r.h) + 16
            return [Path(points: [(Double(r.x) - 6, y + 1), (Double(r.x) + Double(r.w) * 0.35, y - 1),
                                  (Double(r.x) + Double(r.w) * 0.7, y + 2), (Double(r.x + r.w) + 8, y)], durationMs: 600)]
        case 3:
            let r = Terminal.command
            return [box(x: Double(r.x) - 10, y: Double(r.y) - 15, w: Double(r.w) + 24, h: Double(r.h) + 34, durationMs: 1_500)]
        default:
            let (from, to) = (Week.arrowFrom, Week.arrowTo)
            let (dx, dy) = (to.x - from.x, to.y - from.y)
            let length = (dx * dx + dy * dy).squareRoot()
            let (ux, uy) = (dx / length, dy / length)
            func head(_ turn: Double) -> Path {
                let (cs, sn) = (cos(turn), sin(turn))
                let (bx, by) = (-(ux * cs - uy * sn), -(ux * sn + uy * cs))
                return Path(points: [(to.x + bx * 38, to.y + by * 38), (to.x, to.y)], durationMs: 180)
            }
            let middle = (x: from.x + dx * 0.5 + 4, y: from.y + dy * 0.5 - 6)
            return [Path(points: [from, middle, to], durationMs: 700), head(0.5), head(-0.5)]
        }
    }

    /// A closed loop by hand: a little more than one turn, not a perfect ellipse.
    private static func loop(cx: Double, cy: Double, rx: Double, ry: Double, durationMs: Int) -> Path {
        let count = 34
        let points = (0..<count).map { i -> (x: Double, y: Double) in
            let turn = -2.0 + Double(i) / Double(count - 1) * (2 * Double.pi * 1.06)
            let wobble = 1 + 0.035 * sin(turn * 3)
            return (cx + rx * wobble * cos(turn), cy + ry * wobble * sin(turn))
        }
        return Path(points: points, durationMs: durationMs)
    }

    /// A box by hand: four sides that end near the start.
    private static func box(x: Double, y: Double, w: Double, h: Double, durationMs: Int) -> Path {
        var points: [(x: Double, y: Double)] = []
        let corners = [(x, y), (x + w, y + 3), (x + w - 2, y + h), (x + 3, y + h - 2), (x - 1, y - 4)]
        for (a, b) in zip(corners, corners.dropFirst()) {
            for step in 0..<6 {
                let t = Double(step) / 6
                points.append((a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t))
            }
        }
        points.append(corners[4])
        return Path(points: points, durationMs: durationMs)
    }

    // MARK: Colours and the window

    private enum Tone {
        static let page: UInt32 = 0xF4F2EE
        static let bar: UInt32 = 0xE7E4DD
        static let dot: UInt32 = 0xC6C2B9
        static let panel: UInt32 = 0xFFFFFF
        static let line: UInt32 = 0xE3E0D9
        static let text: UInt32 = 0x1F1E1C
        static let muted: UInt32 = 0x7A776F
        static let teal: UInt32 = 0x1F7A6B
        static let red: UInt32 = 0xC8372D
        static let green: UInt32 = 0x2E7D4F
    }

    /// The title bar and, for a page, the address.
    private static func window(title: String, address: String?, page: UInt32 = Tone.page, bar: UInt32 = Tone.bar,
                               dot: UInt32 = Tone.dot, label: UInt32 = 0x55524C) -> DemoCanvas {
        var c = DemoCanvas(width: width, height: height, background: page)
        c.fill(x: 0, y: 0, w: width, h: 52, bar)
        for i in 0..<3 { c.disc(cx: 30 + i * 24, cy: 26, radius: 7, dot) }
        c.text(title, centre: width / 2, y: 19, scale: 2, label, bold: true)
        if let address {
            c.fill(x: 0, y: 52, w: width, h: 44, bar)
            c.fill(x: 280, y: 58, w: 880, h: 30, Tone.panel, radius: 15)
            c.text(address, centre: width / 2, y: 66, scale: 2, Tone.muted)
        }
        return c
    }

    // MARK: 1. The budget

    enum Budget {
        static let rows: [(item: String, now: String, before: String, change: String)] = [
            ("Sparkling water", "$48,210.00", "$479.80", "+9,948%"),
            ("Coffee beans", "$1,240.50", "$1,198.00", "+4%"),
            ("Trail mix", "$312.40", "$298.75", "+5%"),
            ("Oat milk", "$268.10", "$255.30", "+5%"),
            ("Dark chocolate", "$190.00", "$175.20", "+8%"),
        ]
        static let total = (item: "Total", now: "$50,221.00", before: "$2,407.05", change: "+1,986%")
        static let top = 300
        static let rowHeight = 80
        static let columns = (item: 100, now: 820, before: 1090, change: 1330)
        /// The cell with the wrong number.
        static let wrongCell = (x: columns.now - DemoCanvas.textWidth(rows[0].now, scale: 3), y: top + 30,
                                w: DemoCanvas.textWidth(rows[0].now, scale: 3), h: 21)
    }

    private static func budget() -> DemoCanvas {
        var c = window(title: "Snack Budget \u{B7} Q4", address: "snacks.local/budget/q4")
        c.text("Snack Budget", x: 80, y: 130, scale: 5, Tone.text, bold: true)
        c.fill(x: 80 + DemoCanvas.textWidth("Snack Budget", scale: 5) + 28, y: 128, w: 78, h: 40, Tone.teal, radius: 10)
        c.text("Q4", x: 80 + DemoCanvas.textWidth("Snack Budget", scale: 5) + 46, y: 138, scale: 3, 0xFFFFFF, bold: true)
        c.text("Office Ops  \u{B7}  5 line items  \u{B7}  Updated today 9:02 AM", x: 80, y: 190, scale: 2, Tone.muted)

        let b = Budget.self
        let bottom = b.top + b.rowHeight * (b.rows.count + 1)
        c.fill(x: 60, y: 236, w: 1320, h: bottom - 236 + 8, Tone.line, radius: 14)
        c.fill(x: 61, y: 237, w: 1318, h: bottom - 236 + 6, Tone.panel, radius: 13)
        c.text("LINE ITEM", x: b.columns.item, y: 262, scale: 2, Tone.muted, bold: true)
        c.text("THIS QUARTER", right: b.columns.now, y: 262, scale: 2, Tone.muted, bold: true)
        c.text("LAST QUARTER", right: b.columns.before, y: 262, scale: 2, Tone.muted, bold: true)
        c.text("CHANGE", right: b.columns.change, y: 262, scale: 2, Tone.muted, bold: true)
        for (i, row) in (b.rows + [b.total]).enumerated() {
            let y = b.top + i * b.rowHeight
            let last = i == b.rows.count
            c.fill(x: 61, y: y, w: 1318, h: last ? 2 : 1, last ? Tone.muted : Tone.line)
            c.text(row.item, x: b.columns.item, y: y + 30, scale: 3, Tone.text, bold: last)
            c.text(row.now, right: b.columns.now, y: y + 30, scale: 3, Tone.text, bold: last)
            c.text(row.before, right: b.columns.before, y: y + 30, scale: 3, Tone.muted)
            let big = row.change.count > 4
            c.text(row.change, right: b.columns.change, y: y + 30, scale: 3, big ? Tone.red : Tone.muted, bold: big)
        }
        return c
    }

    // MARK: 2. SnackBot

    enum SnackBot {
        static let label = "Order Cofee"
        static let button = (x: 100, y: 590, w: 560, h: 120)
        static let labelX = button.x + (button.w - DemoCanvas.textWidth(label, scale: 6)) / 2
        static let labelY = button.y + (button.h - 42) / 2
        /// The word with the typo.
        static let typo = (x: labelX + 6 * 36, y: labelY, w: DemoCanvas.textWidth("Cofee", scale: 6), h: 42)
    }

    private static func snackBot() -> DemoCanvas {
        var c = window(title: "SnackBot \u{B7} Order", address: "snackbot.local/order")
        c.text("SnackBot", x: 80, y: 126, scale: 6, Tone.text, bold: true)
        c.text("Your office snack robot. Orders arrive by 3 PM.", x: 80, y: 190, scale: 2, Tone.muted)

        c.fill(x: 60, y: 236, w: 840, h: 574, Tone.line, radius: 14)
        c.fill(x: 61, y: 237, w: 838, h: 572, Tone.panel, radius: 13)
        c.text("TODAY'S USUAL", x: 100, y: 272, scale: 2, Tone.muted, bold: true)
        for (i, line) in ["2 x  Oat milk latte", "1 x  Double espresso", "1 x  Trail mix"].enumerated() {
            c.text(line, x: 100, y: 322 + i * 60, scale: 3, Tone.text)
            c.fill(x: 100, y: 362 + i * 60, w: 760, h: 1, Tone.line)
        }
        c.text("Deliver to: Break room, 2nd floor", x: 100, y: 524, scale: 2, Tone.muted)
        let b = SnackBot.button
        c.fill(x: b.x, y: b.y, w: b.w, h: b.h, Tone.teal, radius: 26)
        c.text(SnackBot.label, x: SnackBot.labelX, y: SnackBot.labelY, scale: 6, 0xFFFFFF, bold: true)
        c.text("You can change the order until 11 AM.", x: 100, y: 744, scale: 2, Tone.muted)

        c.fill(x: 940, y: 236, w: 440, h: 300, Tone.line, radius: 14)
        c.fill(x: 941, y: 237, w: 438, h: 298, Tone.panel, radius: 13)
        c.text("ROBOT STATUS", x: 980, y: 272, scale: 2, Tone.muted, bold: true)
        c.disc(cx: 992, cy: 334, radius: 10, Tone.green)
        c.text("Ready", x: 1016, y: 322, scale: 3, Tone.text, bold: true)
        c.text("Battery 82%", x: 980, y: 386, scale: 2, Tone.text)
        c.text("Queue: 0 orders", x: 980, y: 424, scale: 2, Tone.text)
        c.text("Last order: Monday 9:12 AM", x: 980, y: 462, scale: 2, Tone.muted)
        return c
    }

    // MARK: 3. The terminal

    enum Terminal {
        static let prompt = "otto@breakroom ~ $ "
        static let fix = "kubectl rollout restart deploy/espresso-api"
        static let answer = "deployment.apps/espresso-api restarted"
        static let left = 80
        static let top = 120
        static let lineHeight = 48
        /// The command that fixes the machine.
        static let command = (x: left + prompt.count * 18, y: top + 2 * lineHeight,
                              w: DemoCanvas.textWidth(fix, scale: 3), h: 21)
    }

    private static func terminal() -> DemoCanvas {
        var c = window(title: "otto@breakroom: ~", address: nil, page: 0x16181C, bar: 0x25282E, dot: 0x4A4E57, label: 0xA9ADB5)
        let t = Terminal.self
        let (prompt, typed, output): (UInt32, UInt32, UInt32) = (0x7FD99A, 0xF0EEE8, 0xB4B8C0)
        func line(_ n: Int) -> Int { t.top + n * t.lineHeight }
        func command(_ n: Int, _ text: String) {
            c.text(t.prompt, x: t.left, y: line(n), scale: 3, prompt)
            c.text(text, x: t.left + t.prompt.count * 18, y: line(n), scale: 3, typed)
        }
        func status(_ n: Int, _ state: String, _ colour: UInt32, _ rest: String) {
            c.text("espresso-api", x: t.left, y: line(n), scale: 3, output)
            c.text(state, x: t.left + 15 * 18, y: line(n), scale: 3, colour, bold: true)
            c.text(rest, x: t.left + 22 * 18, y: line(n), scale: 3, output)
        }
        command(0, "espresso status")
        status(1, "HUNG", 0xFF7B72, "last heartbeat 14 min ago")
        command(2, t.fix)
        c.text(t.answer, x: t.left, y: line(3), scale: 3, output)
        command(4, "espresso status")
        status(5, "OK", 0x7FD99A, "brewing")
        c.text(t.prompt, x: t.left, y: line(6), scale: 3, prompt)
        c.fill(x: t.left + t.prompt.count * 18, y: line(6) - 3, w: 15, h: 27, typed)
        return c
    }

    // MARK: 4. The calendar

    enum Week {
        static let days = ["MON", "TUE", "WED", "THU", "FRI"]
        static let left = 60
        static let columnWidth = 208
        static let top = 280
        static let hourHeight = 80
        static func y(hour: Double) -> Int { top + Int((hour - 9) * Double(hourHeight)) }
        static func x(day: Int) -> Int { left + day * columnWidth }
        /// The pen goes from Taco Tuesday to a free place on Thursday.
        static let arrowFrom = (x: Double(x(day: 2)) + 6, y: Double(y(hour: 12.5)))
        static let arrowTo = (x: Double(x(day: 3)) + Double(columnWidth) / 2, y: Double(y(hour: 13.5)))
        static let note = ["DO NOT MOVE", "TACO", "TUESDAY."]
        static let signature = "- Otto"
    }

    private static func calendar() -> DemoCanvas {
        var c = window(title: "Team Calendar \u{B7} This week", address: "calendar.local/week")
        let k = Week.self
        c.text("This week", x: 80, y: 130, scale: 5, Tone.text, bold: true)
        c.text("Team Calendar  \u{B7}  Office Ops", x: 80, y: 190, scale: 2, Tone.muted)

        let gridWidth = k.columnWidth * k.days.count
        let bottom = k.y(hour: 16)
        c.fill(x: k.left - 1, y: 235, w: gridWidth + 2, h: bottom - 235 + 1, Tone.line)
        c.fill(x: k.left, y: 236, w: gridWidth, h: bottom - 236, Tone.panel)
        for hour in 9...15 { c.fill(x: k.left, y: k.y(hour: Double(hour)), w: gridWidth, h: 1, Tone.line) }
        for (d, name) in k.days.enumerated() {
            if d > 0 { c.fill(x: k.x(day: d), y: 236, w: 1, h: bottom - 236, Tone.line) }
            c.text(name, centre: k.x(day: d) + k.columnWidth / 2, y: 252, scale: 2, d == 1 ? Tone.text : Tone.muted, bold: true)
        }
        func event(day: Int, from: Double, to: Double, time: String, name: String, fill: UInt32, edge: UInt32, ink: UInt32) {
            let (x, y, h) = (k.x(day: day) + 8, k.y(hour: from) + 2, k.y(hour: to) - k.y(hour: from) - 4)
            c.fill(x: x, y: y, w: k.columnWidth - 16, h: h, fill, radius: 8)
            c.fill(x: x, y: y + 6, w: 5, h: h - 12, edge)
            if h < 50 {
                c.text("\(time) \(name)", x: x + 16, y: y + (h - 14) / 2, scale: 2, ink, bold: true)
            } else {
                c.text(time, x: x + 16, y: y + 12, scale: 2, ink)
                c.text(name, x: x + 16, y: y + 36, scale: 2, ink, bold: true)
            }
        }
        for d in 0..<k.days.count {
            event(day: d, from: 9.5, to: 10, time: "9:30", name: "Standup", fill: 0xDDE6FA, edge: 0x4668C9, ink: 0x2B4490)
        }
        event(day: 1, from: 12, to: 13, time: "12:00", name: "Taco Tuesday", fill: 0xFFDDB0, edge: 0xE8821E, ink: 0x74400A)
        event(day: 2, from: 14, to: 15, time: "2:00", name: "Budget review", fill: 0xD8F0E2, edge: 0x2E8B5C, ink: 0x1D5F40)
        event(day: 4, from: 15, to: 16, time: "3:00", name: "Demo day", fill: 0xEADCF8, edge: 0x8A56C2, ink: 0x56307F)

        // The sticky note. Its words are in the picture only.
        c.fill(x: 1146, y: 138, w: 260, h: 244, 0xD9D4C8, radius: 2)
        c.fill(x: 1140, y: 130, w: 260, h: 244, 0xFFE680, radius: 2)
        c.fill(x: 1140, y: 364, w: 260, h: 10, 0xF0D45A)
        c.fill(x: 1230, y: 118, w: 80, h: 26, 0xEDE8DA)
        for (i, line) in k.note.enumerated() {
            c.text(line, x: 1166, y: 172 + i * 40, scale: 3, 0x4A3F00, bold: true)
        }
        c.text(k.signature, x: 1166, y: 316, scale: 3, 0x4A3F00)
        return c
    }
}
