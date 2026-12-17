import XCTest
@testable import AnnotateCore

final class ControlTests: XCTestCase {
    private func tempSocket() -> URL {
        // sockaddr_un holds about 104 bytes, so keep the path short.
        URL(fileURLWithPath: "/tmp/an-\(UUID().uuidString.prefix(8)).sock")
    }

    func testRequestUsesSnakeCaseAndRoundTrips() throws {
        let request = ControlRequest(id: 7, cmd: .draw, strokes: [[InkPoint(x: 0.1, y: 0.2, t: 0)]],
                                     display: 1, intervalMs: 8)
        let data = try AnnotateJSON.encoder(pretty: false).encode(request)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"interval_ms\":8"), text)
        XCTAssertTrue(text.contains("\"cmd\":\"draw\""), text)
        XCTAssertEqual(try AnnotateJSON.decoder().decode(ControlRequest.self, from: data), request)
    }

    func testSyncRequestAndReportRoundTrip() throws {
        let request = ControlRequest(id: 3, cmd: .sync, value: "now", path: "/tmp/s")
        let data = try AnnotateJSON.encoder(pretty: false).encode(request)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"cmd\":\"sync\""))
        XCTAssertEqual(try AnnotateJSON.decoder().decode(ControlRequest.self, from: data), request)

        let report = ControlSyncReport(signedIn: true, keychain: .needsAccess, jobs: [])
        let response = ControlResponse(id: 3, ok: true, sync: report, handledMs: 1)
        let text = String(decoding: try AnnotateJSON.encoder(pretty: false).encode(response), as: UTF8.self)
        XCTAssertTrue(text.contains("\"keychain\":\"needs_access\""), text)
        XCTAssertTrue(text.contains("\"signed_in\":true"), text)
        XCTAssertEqual(try AnnotateJSON.decoder().decode(ControlResponse.self, from: Data(text.utf8)), response)
    }

    func testBenchMeasurePercentilesAndVerdict() throws {
        let samples = (1...100).map(Double.init)
        let m = BenchReport.Measure(name: "x", detail: "", targetMs: 95, samplesMs: samples.shuffled())
        XCTAssertEqual(m.p50Ms, 50)
        XCTAssertEqual(m.p95Ms, 95)
        XCTAssertEqual(m.maxMs, 100)
        XCTAssertTrue(m.passed)
        let failing = BenchReport.Measure(name: "y", detail: "", targetMs: 94, samplesMs: samples)
        XCTAssertFalse(BenchReport(measures: [m, failing]).passed)
        XCTAssertFalse(BenchReport(measures: []).passed, "an empty bench proves nothing")
        let data = try AnnotateJSON.encoder().encode(BenchReport(measures: [m]))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"passed\" : true"))
        XCTAssertEqual(try AnnotateJSON.decoder().decode(BenchReport.self, from: data).measures, [m])
        XCTAssertTrue(BenchReport(measures: [m]).table().contains("PASS"))
    }

    func testExcludedWindowsAreBarAndWheel() {
        let w = ControlStatus.Windows(overlays: [10, 11], bar: 12, wheel: 13)
        XCTAssertEqual(w.excludedFromCapture, [12, 13])
        let withCoach = ControlStatus.Windows(overlays: [10], bar: 12, wheel: 13, coach: 14)
        XCTAssertEqual(withCoach.excludedFromCapture, [12, 13, 14])
    }

    func testSocketPathOverride() {
        XCTAssertEqual(ControlPaths.socketURL(environment: [ControlPaths.environmentKey: "/tmp/x.sock"]).path,
                       "/tmp/x.sock")
        XCTAssertEqual(ControlPaths.socketURL(environment: [:]).lastPathComponent, "control.sock")
    }

    func testClientAndServerExchangeLines() throws {
        let path = tempSocket()
        let server = ControlServer(path: path) { request in
            ControlResponse(id: request.id, ok: true,
                            status: ControlStatus(pen: request.value == "on", strokes: request.strokes?.count ?? 0))
        }
        try server.start()
        defer { server.stop() }
        let client = ControlClient(path: path, timeoutMs: 2_000)
        XCTAssertTrue(client.isServerRunning)
        let reply = try client.send(ControlRequest(id: 3, cmd: .pen, value: "on"))
        XCTAssertEqual(reply.id, 3)
        XCTAssertEqual(reply.status?.pen, true)
        // A large draw request crosses many reads.
        let big = Array(repeating: DrawShape.circle.strokes()[0], count: 200)
        XCTAssertEqual(try client.send(ControlRequest(id: 4, cmd: .draw, strokes: big)).status?.strokes, 200)
    }

    func testClientReportsAppNotRunning() {
        let client = ControlClient(path: tempSocket())
        XCTAssertFalse(client.isServerRunning)
        XCTAssertThrowsError(try client.send(ControlRequest(cmd: .status))) { error in
            guard case ControlSocketError.notRunning = error else { return XCTFail("\(error)") }
        }
    }

    func testSecondServerOnTheSamePathFails() throws {
        let path = tempSocket()
        let first = ControlServer(path: path) { ControlResponse(id: $0.id, ok: true) }
        try first.start()
        defer { first.stop() }
        let second = ControlServer(path: path) { ControlResponse(id: $0.id, ok: true) }
        XCTAssertThrowsError(try second.start())
    }

    func testStaleSocketFileIsReplaced() throws {
        let path = tempSocket()
        _ = FileManager.default.createFile(atPath: path.path, contents: Data())
        let server = ControlServer(path: path) { ControlResponse(id: $0.id, ok: true) }
        try server.start()
        defer { server.stop() }
        XCTAssertTrue(try ControlClient(path: path).send(ControlRequest(cmd: .status)).ok)
    }

    func testBadLineGetsAnError() throws {
        let path = tempSocket()
        let server = ControlServer(path: path) { ControlResponse(id: $0.id, ok: true) }
        try server.start()
        defer { server.stop() }
        let fd = try POSIXSocket.connect(path: path.path)
        defer { close(fd) }
        try POSIXSocket.writeAll(fd, Data("{\"id\":9,\"cmd\":\"fly\"}\n".utf8))
        var buffer: [UInt8] = []
        let line = try XCTUnwrap(POSIXSocket.readLine(fd, buffer: &buffer, timeoutMs: 2_000))
        let reply = try AnnotateJSON.decoder().decode(ControlResponse.self, from: line)
        XCTAssertEqual(reply.id, 9)
        XCTAssertFalse(reply.ok)
    }

    // MARK: Shapes

    func testShapesStayOnTheDisplayAndAreTimed() {
        for shape in DrawShape.allCases {
            let strokes = shape.strokes(center: (0.95, 0.05), size: 0.3)
            XCTAssertFalse(strokes.isEmpty, shape.rawValue)
            for stroke in strokes {
                XCTAssertGreaterThan(stroke.count, 2, shape.rawValue)
                XCTAssertTrue(stroke.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) })
                XCTAssertEqual(stroke.map(\.t), stroke.indices.map { $0 * DrawShape.sampleIntervalMs })
            }
        }
        XCTAssertEqual(DrawShape.arrow.strokes().count, 2)
    }

    func testCircleIsRoundOnAWideDisplay() {
        let pts = DrawShape.circle.strokes(center: (0.5, 0.5), size: 0.4, aspect: 2)[0]
        let xs = pts.map(\.x), ys = pts.map(\.y)
        let widthInHeights = (xs.max()! - xs.min()!) * 2
        XCTAssertEqual(widthInHeights, ys.max()! - ys.min()!, accuracy: 0.01)
    }

    func testParsePoints() {
        XCTAssertEqual(DrawShape.parsePoints("0.1,0.2; 0.3,0.4")?.map(\.x), [0.1, 0.3])
        XCTAssertNil(DrawShape.parsePoints("0.1,0.2;2,0"))
        XCTAssertNil(DrawShape.parsePoints("nope"))
    }
}
