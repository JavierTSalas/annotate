import Foundation

/// The words of one session, ready for the index.
public struct SearchDocument: Sendable {
    public enum Kind: Int, Sendable {
        case transcript = 0, moment, screen, onScreen, action
    }

    public struct Line: Sendable {
        public var kind: Kind
        /// Position in the recording, when the line has one.
        public var offsetMs: Int64?
        public var text: String

        public init(kind: Kind, offsetMs: Int64?, text: String) {
            self.kind = kind
            self.offsetMs = offsetMs
            self.text = text
        }
    }

    /// The folder name.
    public var key: String
    /// The state of the files that this was read from.
    public var stamp: String
    /// The library row as JSON, so that a start reads no session file.
    public var entry: Data
    public var title: String
    public var people: String
    public var topics: String
    public var summary: String
    public var lines: [Line]
}

#if canImport(SQLite3)
import SQLite3

/// The search index of the library: one SQLite file on this Mac.
///
/// It holds the library rows, every word of every session (titles, people,
/// topics, summaries, transcripts, window titles, pages, action items), and
/// the text that was visible on screen. The recordings can be in Drive: the
/// words stay here, so search works offline. The file is a cache. Annotate
/// makes it again from the session folders when it is missing or damaged.
public final class SearchIndex: @unchecked Sendable {
    public struct Failure: Error, CustomStringConvertible { public var description: String }

    /// A session that matches, best first. A higher score is better.
    public struct Match: Sendable, Equatable {
        public var key: String
        public var score: Double
    }

    static let version: Int32 = 1
    /// Lines of session n have the row ids n × this, and up.
    private static let span: Int64 = 1_000_000
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private var db: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]
    private let lock = NSLock()

    /// Opens or makes the index. Nil keeps it in memory.
    public init(url: URL?) throws {
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            do { try open(url.path) } catch {
                // Damaged or from another version: it is a cache, so start again.
                close()
                for ext in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + ext) }
                try open(url.path)
            }
        } else {
            try open(":memory:")
        }
    }

    deinit { close() }

    private func close() {
        for s in statements.values { sqlite3_finalize(s) }
        statements = [:]
        if db != nil { sqlite3_close_v2(db) }
        db = nil
    }

    private func open(_ path: String) throws {
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw failure("open")
        }
        sqlite3_busy_timeout(db, 4_000)
        try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA temp_store=MEMORY;")
        let have = try rows("PRAGMA user_version") { sqlite3_column_int($0, 0) }.first ?? 0
        if have != 0 && have != Self.version { throw Failure(description: "index version \(have)") }
        // IF NOT EXISTS: the app and the CLI can open a new file at the same time.
        try exec("""
        CREATE TABLE IF NOT EXISTS sessions(n INTEGER PRIMARY KEY, key TEXT UNIQUE NOT NULL, stamp TEXT NOT NULL, entry BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS seen(key TEXT NOT NULL, file TEXT NOT NULL, stamp TEXT NOT NULL, lines BLOB NOT NULL,
                                        PRIMARY KEY(key, file)) WITHOUT ROWID;
        CREATE VIRTUAL TABLE IF NOT EXISTS docs USING fts5(title, people, topics, summary, transcript, action, screen, on_screen, moment,
            content='', contentless_delete=1, tokenize='unicode61 remove_diacritics 2', prefix='2 3');
        CREATE VIRTUAL TABLE IF NOT EXISTS lines USING fts5(text, kind UNINDEXED, offset_ms UNINDEXED,
            tokenize='unicode61 remove_diacritics 2', prefix='2 3');
        CREATE VIRTUAL TABLE IF NOT EXISTS vocab USING fts5vocab(docs, 'row');
        PRAGMA user_version = \(Self.version);
        """)
    }

    // MARK: Rows of the library

    public func stored() throws -> [(key: String, stamp: String, entry: Data)] {
        try locked {
            try rows("SELECT key, stamp, entry FROM sessions") { (Self.text($0, 0), Self.text($0, 1), Self.blob($0, 2)) }
        }
    }

    /// Writes sessions in one transaction. Text read from the screen stays with its session.
    public func put(_ documents: [SearchDocument]) throws {
        guard !documents.isEmpty else { return }
        try locked { try transaction { for d in documents { try write(d) } } }
    }

    public func remove(_ keys: [String]) throws {
        guard !keys.isEmpty else { return }
        try locked {
            try transaction {
                for key in keys {
                    guard let n = try number(key) else { continue }
                    try clear(n)
                    try run("DELETE FROM sessions WHERE n = ?", [.int(n)])
                    try run("DELETE FROM seen WHERE key = ?", [.text(key)])
                }
            }
        }
    }

    private func write(_ d: SearchDocument) throws {
        try run("""
        INSERT INTO sessions(key, stamp, entry) VALUES(?, ?, ?)
        ON CONFLICT(key) DO UPDATE SET stamp = excluded.stamp, entry = excluded.entry
        """, [.text(d.key), .text(d.stamp), .blob(d.entry)])
        guard let n = try number(d.key) else { return }
        try clear(n)
        let lines = d.lines + (try seenLines(d.key))
        func joined(_ k: SearchDocument.Kind) -> Value {
            .text(lines.filter { $0.kind == k }.map(\.text).joined(separator: "\n"))
        }
        try run("""
        INSERT INTO docs(rowid, title, people, topics, summary, transcript, action, screen, on_screen, moment)
        VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """, [.int(n), .text(d.title), .text(d.people), .text(d.topics), .text(d.summary), joined(.transcript),
              joined(.action), joined(.screen), joined(.onScreen), joined(.moment)])
        for (i, line) in lines.prefix(Int(Self.span) - 1).enumerated() {
            try run("INSERT INTO lines(rowid, text, kind, offset_ms) VALUES(?, ?, ?, ?)",
                    [.int(n * Self.span + Int64(i)), .text(line.text), .int(Int64(line.kind.rawValue)), line.offsetMs.map(Value.int) ?? .null])
        }
    }

    private func clear(_ n: Int64) throws {
        try run("DELETE FROM docs WHERE rowid = ?", [.int(n)])
        try run("DELETE FROM lines WHERE rowid >= ? AND rowid < ?", [.int(n * Self.span), .int((n + 1) * Self.span)])
    }

    private func number(_ key: String) throws -> Int64? {
        try rows("SELECT n FROM sessions WHERE key = ?", [.text(key)]) { sqlite3_column_int64($0, 0) }.first
    }

    // MARK: Text on screen

    private struct SeenLine: Codable { var offsetMs: Int64?; var text: String }

    private func seenLines(_ key: String) throws -> [SearchDocument.Line] {
        try rows("SELECT lines FROM seen WHERE key = ? ORDER BY file", [.text(key)]) { Self.blob($0, 0) }.flatMap { data in
            ((try? JSONDecoder().decode([SeenLine].self, from: data)) ?? [])
                .map { SearchDocument.Line(kind: .onScreen, offsetMs: $0.offsetMs, text: $0.text) }
        }
    }

    /// The files of a session whose text was read, with the state of each file then.
    public func seenFiles(_ key: String) throws -> [String: String] {
        try locked {
            Dictionary(try rows("SELECT file, stamp FROM seen WHERE key = ?", [.text(key)]) { (Self.text($0, 0), Self.text($0, 1)) },
                       uniquingKeysWith: { a, _ in a })
        }
    }

    public func seenText(_ key: String) throws -> [(offsetMs: Int64?, text: String)] {
        try locked { try seenLines(key).map { ($0.offsetMs, $0.text) } }
    }

    /// Keeps the text that was read from a screenshot or a recording. The next `put` of the session indexes it.
    public func setSeen(_ key: String, file: String, stamp: String, lines: [(offsetMs: Int64?, text: String)]) throws {
        let data = try JSONEncoder().encode(lines.map { SeenLine(offsetMs: $0.offsetMs, text: $0.text) })
        try locked {
            try run("INSERT OR REPLACE INTO seen(key, file, stamp, lines) VALUES(?, ?, ?, ?)",
                    [.text(key), .text(file), .text(stamp), .blob(data)])
        }
    }

    // MARK: Search

    /// Field weights, in the column order of `docs`: a title counts most, text on screen least.
    private static let weights = "12.0, 8.0, 6.0, 4.0, 2.0, 4.0, 2.0, 0.6, 1.0"

    /// Sessions that have every word, best first.
    public func search(_ query: SearchQuery, limit: Int = 5_000) throws -> [Match] {
        guard !query.terms.isEmpty else { return [] }
        var text = query.terms.map { SearchQuery.fts($0) }.joined(separator: " AND ")
        if !query.excluded.isEmpty {
            text = "(\(text)) NOT (" + query.excluded.map { SearchQuery.fts($0) }.joined(separator: " OR ") + ")"
        }
        return try locked {
            try rows("""
            SELECT s.key, d.score FROM (SELECT rowid AS n, bm25(docs, \(Self.weights)) AS score FROM docs WHERE docs MATCH ?
            ORDER BY score LIMIT ?) d JOIN sessions s ON s.n = d.n ORDER BY d.score
            """, [.text(text), .int(Int64(limit))]) { Match(key: Self.text($0, 0), score: -sqlite3_column_double($0, 1)) }
        }
    }

    /// Sessions that have an excluded word, for a query of filters and `-words` only.
    func containing(_ terms: [SearchQuery.Term]) throws -> Set<String> {
        guard !terms.isEmpty else { return [] }
        let text = terms.map { SearchQuery.fts($0) }.joined(separator: " OR ")
        return try locked {
            Set(try rows("SELECT s.key FROM docs d JOIN sessions s ON s.n = d.rowid WHERE docs MATCH ?", [.text(text)]) { Self.text($0, 0) })
        }
    }

    /// The line of a session that shows the match best, and how many lines have every word.
    public func bestLine(_ query: SearchQuery, in key: String) throws -> (line: SearchDocument.Line, count: Int)? {
        guard !query.terms.isEmpty else { return nil }
        return try locked {
            guard let n = try number(key) else { return nil }
            let range: [Value] = [.int(n * Self.span), .int((n + 1) * Self.span)]
            func lines(_ op: String, _ limit: Int64) throws -> [SearchDocument.Line] {
                let match = query.terms.map { SearchQuery.fts($0) }.joined(separator: op)
                return try rows("SELECT text, kind, offset_ms FROM lines WHERE lines MATCH ? AND rowid >= ? AND rowid < ? LIMIT ?",
                                [.text(match)] + range + [.int(limit)]) {
                    SearchDocument.Line(kind: .init(rawValue: Int(sqlite3_column_int64($0, 1))) ?? .transcript,
                                        offsetMs: sqlite3_column_type($0, 2) == SQLITE_NULL ? nil : sqlite3_column_int64($0, 2),
                                        text: Self.text($0, 0))
                }
            }
            let all = try lines(" AND ", 500)
            // Words that someone said say more than words on a screen.
            if let best = all.min(by: { $0.kind.rawValue < $1.kind.rawValue }) { return (best, all.count) }
            let some = try lines(" OR ", 200)
            var best: (line: SearchDocument.Line, score: Int)?
            for l in some {
                let score = query.score(l.text) * 10 - l.kind.rawValue
                if score > (best?.score ?? .min) { best = (l, score) }
            }
            return best.map { ($0.line, 1) }
        }
    }

    /// The lines of every session that have all words, best first, and how many there are.
    public func lines(_ query: SearchQuery, kinds: [SearchDocument.Kind], limit: Int) throws
        -> (lines: [(key: String, line: SearchDocument.Line)], total: Int) {
        guard !query.terms.isEmpty else { return ([], 0) }
        let text = query.terms.map { SearchQuery.fts($0) }.joined(separator: " AND ")
        let allowed = kinds.map { String($0.rawValue) }.joined(separator: ",")
        return try locked {
            let found = try rows("""
            SELECT l.text, l.kind, l.offset_ms, s.key FROM (SELECT rowid AS r, text, kind, offset_ms, rank FROM lines
            WHERE lines MATCH ? AND kind IN (\(allowed)) ORDER BY rank LIMIT ?) l JOIN sessions s ON s.n = l.r / \(Self.span)
            ORDER BY l.rank
            """, [.text(text), .int(Int64(limit))]) { s in
                (Self.text(s, 3), SearchDocument.Line(
                    kind: .init(rawValue: Int(sqlite3_column_int64(s, 1))) ?? .transcript,
                    offsetMs: sqlite3_column_type(s, 2) == SQLITE_NULL ? nil : sqlite3_column_int64(s, 2), text: Self.text(s, 0)))
            }
            // A count past the limit costs a second look, so it stops at 500.
            let total = found.count < limit ? found.count : try rows(
                "SELECT count(*) FROM (SELECT 1 FROM lines WHERE lines MATCH ? AND kind IN (\(allowed)) LIMIT 500)",
                [.text(text)]) { Int(sqlite3_column_int64($0, 0)) }.first ?? found.count
            return (found.map { (key: $0.0, line: $0.1) }, total)
        }
    }

    /// Corrects words that no session has, for example `rumage` to `rummage`. Nil when nothing changes.
    public func corrected(_ query: SearchQuery) throws -> SearchQuery? {
        var out = query, changed = false
        try locked {
            for (i, term) in query.terms.enumerated() where term.words.count == 1 && term.prefix && term.words[0].count >= 4 {
                let word = term.words[0]
                let known = try rows("SELECT 1 FROM vocab WHERE term >= ? AND term < ? LIMIT 1",
                                     [.text(word), .text(word + "\u{10FFFF}")]) { _ in true }
                guard known.isEmpty, let first = word.first else { continue }
                let allowed = word.count >= 8 ? 2 : 1
                var best: (word: String, distance: Int, count: Int64)?
                for (w, count) in try rows("SELECT term, doc FROM vocab WHERE term >= ? AND term < ?",
                                           [.text(String(first)), .text(String(first) + "\u{10FFFF}")],
                                           { (Self.text($0, 0), sqlite3_column_int64($0, 1)) }) where abs(w.count - word.count) <= allowed {
                    let d = Self.distance(Array(word), Array(w))
                    guard d <= allowed else { continue }
                    if best == nil || d < best!.distance || (d == best!.distance && count > best!.count) { best = (w, d, count) }
                }
                if let best { out.terms[i].words = [best.word]; changed = true }
            }
        }
        return changed ? out : nil
    }

    /// Edits between two words. Two swapped letters count as one edit.
    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        var before: [Int] = [], last = Array(0...b.count)
        for i in 1...a.count {
            var row = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                row[j] = min(last[j] + 1, row[j - 1] + 1, last[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { row[j] = min(row[j], before[j - 2] + 1) }
            }
            before = last
            last = row
        }
        return last[b.count]
    }

    // MARK: SQLite

    private enum Value { case int(Int64), text(String), blob(Data), null }

    private func locked<T>(_ work: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try work()
    }

    private func failure(_ what: String) -> Failure {
        Failure(description: "Search index (\(what)): \(db.map { String(cString: sqlite3_errmsg($0)) } ?? "not open")")
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure("exec") }
    }

    private func transaction(_ work: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do { try work(); try exec("COMMIT") } catch { try? exec("ROLLBACK"); throw error }
    }

    private func prepare(_ sql: String, _ values: [Value]) throws -> OpaquePointer {
        var s = statements[sql]
        if s == nil {
            guard sqlite3_prepare_v3(db, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &s, nil) == SQLITE_OK else { throw failure("prepare") }
            statements[sql] = s
        }
        guard let s else { throw failure("prepare") }
        sqlite3_reset(s)
        for (i, v) in values.enumerated() {
            let at = Int32(i + 1)
            switch v {
            case .int(let n): sqlite3_bind_int64(s, at, n)
            case .text(let t): sqlite3_bind_text(s, at, t, -1, Self.transient)
            case .blob(let d): _ = d.withUnsafeBytes { sqlite3_bind_blob64(s, at, $0.baseAddress, sqlite3_uint64(d.count), Self.transient) }
            case .null: sqlite3_bind_null(s, at)
            }
        }
        return s
    }

    private func run(_ sql: String, _ values: [Value] = []) throws {
        let s = try prepare(sql, values)
        defer { sqlite3_reset(s); sqlite3_clear_bindings(s) }
        guard sqlite3_step(s) == SQLITE_DONE else { throw failure("write") }
    }

    private func rows<T>(_ sql: String, _ values: [Value] = [], _ read: (OpaquePointer) -> T) throws -> [T] {
        let s = try prepare(sql, values)
        defer { sqlite3_reset(s); sqlite3_clear_bindings(s) }
        var out: [T] = []
        while true {
            switch sqlite3_step(s) {
            case SQLITE_ROW: out.append(read(s))
            case SQLITE_DONE: return out
            default: throw failure("read")
            }
        }
    }

    private static func text(_ s: OpaquePointer, _ i: Int32) -> String {
        sqlite3_column_text(s, i).map { String(cString: $0) } ?? ""
    }

    private static func blob(_ s: OpaquePointer, _ i: Int32) -> Data {
        guard let p = sqlite3_column_blob(s, i) else { return Data() }
        return Data(bytes: p, count: Int(sqlite3_column_bytes(s, i)))
    }
}
#endif
