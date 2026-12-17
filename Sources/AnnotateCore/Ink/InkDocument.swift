import Foundation

/// The ink on screen, with undo and redo.
///
/// Every change is a command on the undo stack: add, erase, clear. Expiry is
/// a clear with a different reason, so undo also restores expired ink.
/// A new stroke after a clear drops the history before it, so old ink cannot
/// return under new ink.
public struct InkDocument: Sendable, Equatable {
    public enum ClearReason: String, Sendable, Codable {
        case user
        case expiry
    }

    private struct Removed: Sendable, Equatable {
        var index: Int
        var stroke: Stroke
    }

    private enum Change: Sendable, Equatable {
        case add(Stroke)
        case remove([Removed])
        case clear([Stroke], ClearReason)
    }

    public private(set) var strokes: [Stroke] = []
    private var undoStack: [Change] = []
    private var redoStack: [Change] = []
    private var nextID = 1

    public init() {}

    /// A new empty document whose stroke ids continue after `previous`.
    /// A view can cache its paths by stroke id, so an id must never return
    /// with other points.
    public init(continuingIDsOf previous: InkDocument) {
        nextID = previous.nextID
    }

    public var isEmpty: Bool { strokes.isEmpty }
    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    /// Adds a pencil stroke and returns it with its id.
    @discardableResult
    public mutating func add(points: [InkPoint]) -> Stroke {
        if case .clear = undoStack.last { undoStack.removeAll() }
        let stroke = Stroke(id: nextID, tool: .pencil, points: points)
        nextID += 1
        strokes.append(stroke)
        undoStack.append(.add(stroke))
        redoStack.removeAll()
        return stroke
    }

    /// Ids of the strokes that an eraser path touches.
    public func strokesHit(by path: [InkPoint], radius: Double, aspect: Double) -> Set<Int> {
        Set(strokes.filter { InkGeometry.path(path, touches: $0, radius: radius, aspect: aspect) }.map(\.id))
    }

    /// Removes whole strokes. Returns false when no listed stroke exists.
    @discardableResult
    public mutating func erase(ids: Set<Int>) -> Bool {
        let removed = strokes.enumerated()
            .filter { ids.contains($0.element.id) }
            .map { Removed(index: $0.offset, stroke: $0.element) }
        guard !removed.isEmpty else { return false }
        strokes.removeAll { ids.contains($0.id) }
        undoStack.append(.remove(removed))
        redoStack.removeAll()
        return true
    }

    /// Removes all ink. Returns false when there is no ink.
    @discardableResult
    public mutating func clear(_ reason: ClearReason = .user) -> Bool {
        guard !strokes.isEmpty else { return false }
        undoStack.append(.clear(strokes, reason))
        strokes.removeAll()
        redoStack.removeAll()
        return true
    }

    @discardableResult
    public mutating func undo() -> Bool {
        guard let change = undoStack.popLast() else { return false }
        switch change {
        case .add(let stroke):
            strokes.removeAll { $0.id == stroke.id }
        case .remove(let removed):
            for r in removed.sorted(by: { $0.index < $1.index }) {
                strokes.insert(r.stroke, at: min(r.index, strokes.count))
            }
        case .clear(let old, _):
            strokes = old
        }
        redoStack.append(change)
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        guard let change = redoStack.popLast() else { return false }
        switch change {
        case .add(let stroke):
            strokes.append(stroke)
        case .remove(let removed):
            let ids = Set(removed.map(\.stroke.id))
            strokes.removeAll { ids.contains($0.id) }
        case .clear:
            strokes.removeAll()
        }
        undoStack.append(change)
        return true
    }
}
