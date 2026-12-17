import AnnotateCore
import ArgumentParser
import Foundation

// Commands that control the running app over its control socket.
// Each command sends one request and prints one short line.
// When the app does not run, or the app refuses the request, the command
// prints the error and exits with code 1.

/// Options that every control command accepts.
struct ControlOptions: ParsableArguments {
    @Option(help: "The control socket of the app. Default: ~/Library/Application Support/Annotate/control.sock")
    var socket: String?

    var client: ControlClient {
        guard let socket else { return ControlClient() }
        return ControlClient(path: URL(fileURLWithPath: (socket as NSString).expandingTildeInPath))
    }

    /// Sends one request. Throws `ExitCode(1)` after it prints the error.
    func send(_ request: ControlRequest) throws -> ControlResponse {
        let response: ControlResponse
        do {
            response = try client.send(request)
        } catch let error as ControlSocketError {
            fail(error.description)
        } catch {
            fail("\(error)")
        }
        guard response.ok else { fail(response.error ?? "Annotate refused the \(request.cmd.rawValue) command.") }
        return response
    }

    /// Sends one request and returns the state after it.
    func status(after request: ControlRequest) throws -> ControlStatus {
        let response = try send(request)
        guard let status = response.status else { fail("Annotate sent no status for \(request.cmd.rawValue).") }
        return status
    }

    private func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("error: \(message)\n".utf8))
        Foundation.exit(1)
    }
}

/// One short line for the state after a command.
func shortSummary(_ s: ControlStatus) -> String {
    "pen \(s.pen ? "on" : "off"), \(s.tool.rawValue), \(s.mode.rawValue), \(s.strokes) strokes"
}

// MARK: - status

struct StatusCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status", abstract: "Show the state of the running app.")
    @OptionGroup var control: ControlOptions
    @Flag(help: "Print JSON.") var json = false

    func run() throws {
        let s = try control.status(after: ControlRequest(cmd: .status))
        if json { return try printJSON(s) }
        print(Self.render(s))
    }

    static func render(_ s: ControlStatus) -> String {
        func yesNo(_ b: Bool) -> String { b ? "yes" : "no" }
        func ids(_ v: [Int]) -> String { v.isEmpty ? "none" : v.map(String.init).joined(separator: ", ") }
        let fade = s.expiresInMs.map { String(format: "in %.1f s", Double($0) / 1000) } ?? "none due"
        var lines = [
            "Annotate \(s.version)",
            "Pen:        \(s.pen ? "on" : "off")  (hotkey \(s.hotkey), presses \(s.hotkeyPresses), releases \(s.hotkeyReleases))",
            "Tool:       \(s.tool.rawValue)",
            "Mode:       \(s.mode.rawValue)",
            "Strokes:    \(s.strokes)  (undo: \(yesNo(s.canUndo)), redo: \(yesNo(s.canRedo)))",
            "Fade:       \(fade)  (ink lasts \(String(format: "%.0f", Double(s.expiryMs) / 1000)) s)",
            "Recording:  \(yesNo(s.recording))",
            "Session:    \(s.session ?? "none")",
            "Moments:    \(s.moments)",
            "Displays:   \(s.displays.count)",
        ]
        for d in s.displays {
            lines.append(String(format: "  %d: %.0f x %.0f pt, scale %.0f, id %u%@",
                                d.index, d.widthPt, d.heightPt, d.scale, d.id, d.main ? ", main" : ""))
        }
        lines.append("Windows:    overlays \(ids(s.windows.overlays)); bar \(s.windows.bar.map(String.init) ?? "none"); "
                     + "wheel \(s.windows.wheel.map(String.init) ?? "none")")
        return lines.joined(separator: "\n")
    }
}

// MARK: - pen, tool, mode, hotkey

struct PenCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pen", abstract: "Switch the pen on or off. Default: toggle.")
    enum Action: String, ExpressibleByArgument, CaseIterable { case on, off, toggle }
    @Argument(help: "on, off or toggle.") var action: Action = .toggle
    @OptionGroup var control: ControlOptions

    func run() throws {
        let s = try control.status(after: ControlRequest(cmd: .pen, value: action.rawValue))
        print("Pen \(s.pen ? "on" : "off"). \(shortSummary(s))")
    }
}

struct ToolCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "tool", abstract: "Select the pencil or the eraser.")
    @Argument(help: "pencil or eraser.") var tool: Tool
    @OptionGroup var control: ControlOptions

    func run() throws {
        let s = try control.status(after: ControlRequest(cmd: .tool, value: tool.rawValue))
        print("Tool \(s.tool.rawValue). \(shortSummary(s))")
    }
}

struct ModeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mode", abstract: "Draw on the screen, on a whiteboard or in the playground.")
    @Argument(help: "screen, whiteboard or playground.") var mode: CanvasMode
    @OptionGroup var control: ControlOptions

    func run() throws {
        let s = try control.status(after: ControlRequest(cmd: .mode, value: mode.rawValue))
        print("Mode \(s.mode.rawValue). \(shortSummary(s))")
    }
}

struct HotkeyCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "hotkey", abstract: "Act as if a person tapped or held the hotkey.")
    enum Action: String, ExpressibleByArgument, CaseIterable { case tap, hold }
    @Argument(help: "tap or hold.") var action: Action
    @OptionGroup var control: ControlOptions

    func run() throws {
        let s = try control.status(after: ControlRequest(cmd: .hotkey, value: action.rawValue))
        print("Hotkey \(action.rawValue). \(shortSummary(s))")
    }
}

extension Tool: ExpressibleByArgument {}
extension CanvasMode: ExpressibleByArgument {}

// MARK: - undo, redo, clear

struct UndoCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "undo", abstract: "Undo the last ink change.")
    @OptionGroup var control: ControlOptions

    func run() throws {
        let s = try control.status(after: ControlRequest(cmd: .undo))
        print("Undo done. \(shortSummary(s))")
    }
}

struct RedoCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "redo", abstract: "Redo the last undone ink change.")
    @OptionGroup var control: ControlOptions

    func run() throws {
        let s = try control.status(after: ControlRequest(cmd: .redo))
        print("Redo done. \(shortSummary(s))")
    }
}

struct ClearCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "clear", abstract: "Remove all ink.")
    @OptionGroup var control: ControlOptions

    func run() throws {
        let s = try control.status(after: ControlRequest(cmd: .clear))
        print("Ink cleared. \(shortSummary(s))")
    }
}

// MARK: - draw

extension DrawShape: ExpressibleByArgument {}

struct DrawCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "draw",
        abstract: "Draw through the mouse code path of the app.",
        discussion: """
        Coordinates are display fractions: 0,0 is the top-left corner and 1,1 is the bottom-right corner. \
        Give --points to draw your own stroke. Give --points more than once to draw more strokes.
        """)
    @Option(help: "line, circle, underline, check, arrow, box or zigzag.") var shape: DrawShape = .circle
    @Option(help: "The center of the shape as x,y.") var at: String = "0.5,0.5"
    @Option(help: "The height of the shape, as a fraction of the display height.") var size: Double = 0.2
    @Option(help: "One stroke as \"x,y;x,y;...\". It replaces --shape.") var points: [String] = []
    @Option(help: "The display index, as `annotate status` lists it.") var display: Int = 0
    @Option(help: "Time between two mouse events, in milliseconds. 0 sends one burst.") var intervalMs: Int = 8
    @OptionGroup var control: ControlOptions

    func validate() throws {
        guard size > 0, size <= 1 else { throw ValidationError("--size must be above 0 and at most 1.") }
        guard intervalMs >= 0 else { throw ValidationError("--interval-ms must be 0 or more.") }
        guard display >= 0 else { throw ValidationError("--display must be 0 or more.") }
        if points.isEmpty, Self.parseCenter(at) == nil {
            throw ValidationError("--at must be x,y with values from 0 to 1, for example 0.5,0.5.")
        }
        for p in points where DrawShape.parsePoints(p) == nil {
            throw ValidationError("Bad --points \"\(p)\". Use x,y;x,y with values from 0 to 1.")
        }
    }

    static func parseCenter(_ text: String) -> (x: Double, y: Double)? {
        guard let p = DrawShape.parsePoints(text), p.count == 1 else { return nil }
        return (p[0].x, p[0].y)
    }

    func run() throws {
        let strokes: [[InkPoint]]
        let label: String
        if points.isEmpty {
            let s = try control.status(after: ControlRequest(cmd: .status))
            guard let d = s.displays.first(where: { $0.index == display }) else {
                throw failure("Display \(display) does not exist. Run `annotate status` to list the displays.")
            }
            let aspect = d.heightPt > 0 ? d.widthPt / d.heightPt : 1.6
            strokes = shape.strokes(center: Self.parseCenter(at) ?? (0.5, 0.5), size: size, aspect: aspect)
            label = shape.rawValue
        } else {
            strokes = points.compactMap(DrawShape.parsePoints)
            label = "\(strokes.count) custom \(strokes.count == 1 ? "stroke" : "strokes")"
        }
        let response = try control.send(ControlRequest(cmd: .draw, strokes: strokes, display: display,
                                                       intervalMs: intervalMs))
        let handled = response.handledMs.map { String(format: " in %.0f ms", $0) } ?? ""
        let after = response.status.map { " " + shortSummary($0) } ?? ""
        print("Drew \(label) on display \(display)\(handled).\(after)")
    }

    private func failure(_ message: String) -> ExitCode {
        FileHandle.standardError.write(Data("error: \(message)\n".utf8))
        return ExitCode(1)
    }
}

// MARK: - bench

struct BenchCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bench",
        abstract: "Measure the latency budget in the running app. Exit code 1 when a measure is over its target.")
    @Option(help: "Samples for each measure.") var samples: Int = 30
    @Flag(help: "Print JSON.") var json = false
    @OptionGroup var control: ControlOptions

    func validate() throws {
        guard samples > 0 else { throw ValidationError("--samples must be 1 or more.") }
    }

    func run() throws {
        let response = try control.send(ControlRequest(cmd: .bench, samples: samples))
        var report = response.bench ?? BenchReport(measures: [])

        // The CLI round trip: connect, send `status`, read the answer.
        let clock = ContinuousClock()
        var roundTrips: [Double] = []
        for _ in 0..<samples {
            let elapsed = try clock.measure { _ = try control.send(ControlRequest(cmd: .status)) }
            let (seconds, attoseconds) = elapsed.components
            roundTrips.append(Double(seconds) * 1000 + Double(attoseconds) / 1e15)
        }
        report.measures.append(BenchReport.Measure(
            name: "control_round_trip",
            detail: "The CLI connects to the socket, sends status and reads the answer.",
            targetMs: 50, samplesMs: roundTrips))

        if json { try printJSON(report) } else { print(report.table()) }
        if !report.passed { throw ExitCode(1) }
    }
}

