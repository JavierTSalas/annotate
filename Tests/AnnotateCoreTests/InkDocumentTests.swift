import XCTest
@testable import AnnotateCore

final class InkDocumentTests: XCTestCase {
    private func line(_ y: Double) -> [InkPoint] { [InkPoint(x: 0.1, y: y), InkPoint(x: 0.5, y: y, t: 100)] }

    func testAddUndoRedo() {
        var doc = InkDocument()
        doc.add(points: line(0.1))
        doc.add(points: line(0.2))
        XCTAssertEqual(doc.strokes.map(\.id), [1, 2])
        XCTAssertTrue(doc.undo())
        XCTAssertEqual(doc.strokes.map(\.id), [1])
        XCTAssertTrue(doc.redo())
        XCTAssertEqual(doc.strokes.map(\.id), [1, 2])
        XCTAssertFalse(doc.redo())
    }

    func testNewStrokeDropsRedo() {
        var doc = InkDocument()
        doc.add(points: line(0.1))
        doc.undo()
        doc.add(points: line(0.2))
        XCTAssertFalse(doc.canRedo)
        XCTAssertEqual(doc.strokes.count, 1)
    }

    func testEraseKeepsOrderOnUndo() {
        var doc = InkDocument()
        for y in [0.1, 0.2, 0.3, 0.4] { doc.add(points: line(y)) }
        XCTAssertTrue(doc.erase(ids: [2, 4]))
        XCTAssertEqual(doc.strokes.map(\.id), [1, 3])
        doc.undo()
        XCTAssertEqual(doc.strokes.map(\.id), [1, 2, 3, 4])
        doc.redo()
        XCTAssertEqual(doc.strokes.map(\.id), [1, 3])
        XCTAssertFalse(doc.erase(ids: [99]))
    }

    func testClearIsUndoable() {
        var doc = InkDocument()
        doc.add(points: line(0.1))
        doc.add(points: line(0.2))
        XCTAssertTrue(doc.clear())
        XCTAssertTrue(doc.isEmpty)
        XCTAssertFalse(doc.clear(), "clearing an empty document is not a change")
        doc.undo()
        XCTAssertEqual(doc.strokes.count, 2)
    }

    func testStrokeAfterClearDropsOldHistory() {
        var doc = InkDocument()
        doc.add(points: line(0.1))
        doc.clear(.expiry)
        doc.add(points: line(0.2))
        doc.undo()
        XCTAssertTrue(doc.isEmpty)
        XCTAssertFalse(doc.undo(), "expired ink must not return under new ink")
    }

    func testEraserHitTest() {
        var doc = InkDocument()
        doc.add(points: line(0.2))
        doc.add(points: line(0.8))
        let path = [InkPoint(x: 0.3, y: 0.0), InkPoint(x: 0.3, y: 0.21)]
        XCTAssertEqual(doc.strokesHit(by: path, radius: 0.015, aspect: 1.6), [1])
        XCTAssertEqual(doc.strokesHit(by: [InkPoint(x: 0.9, y: 0.5)], radius: 0.015, aspect: 1.6), [])
    }

    func testStrokeJSON() throws {
        let stroke = Stroke(id: 7, points: [InkPoint(x: 0.62, y: 0.3), InkPoint(x: 0.83, y: 0.22, t: 40)])
        let json = String(decoding: try AnnotateJSON.encoder(pretty: false).encode(stroke), as: UTF8.self)
        XCTAssertEqual(json, #"{"bbox":[0.62,0.22,0.83,0.3],"id":7,"points":[[0.62,0.3,0],[0.83,0.22,40]],"tool":"pencil"}"#)
        XCTAssertEqual(try AnnotateJSON.decoder().decode(Stroke.self, from: Data(json.utf8)), stroke)
    }
}
