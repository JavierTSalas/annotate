import Foundation

/// Applies engine effects to a session store.
///
/// The app uses the same loop with a real screen capture. `frame` returns the
/// PNG data of the screen for a `captureFrame` effect, or nil when no frame
/// is available.
public struct SessionDriver {
    public var engine: AnnotationEngine
    public let store: SessionStore
    public var frame: (Int) -> Data?
    public private(set) var log: [AnnotationEngine.Effect] = []

    public init(engine: AnnotationEngine = .init(), store: SessionStore, frame: @escaping (Int) -> Data?) {
        self.engine = engine
        self.store = store
        self.frame = frame
    }

    public mutating func apply(_ effects: [AnnotationEngine.Effect]) throws {
        for effect in effects {
            log.append(effect)
            switch effect {
            case .captureFrame(let token):
                if let data = frame(token) {
                    try data.write(to: store.pendingFrameURL(token: token), options: .atomic)
                }
            case .momentClosed(let draft):
                try store.commit(draft)
            case .inkChanged, .inkExpired, .penChanged, .modeChanged:
                break
            }
        }
    }

    /// Runs every timer that is due up to `now`.
    public mutating func advance(to now: Int64) throws {
        while let wake = engine.nextWakeMs, wake <= now {
            let effects = engine.tick(at: wake)
            try apply(effects)
            if effects.isEmpty { break }
        }
    }
}

/// Writes a synthetic session through the real engine and store.
///
/// The CLI command `annotate simulate` and the tests use it. The recording
/// is an empty placeholder file and the screenshots are 1 x 1 pixel images.
public enum SessionSimulator {
    /// A valid 1 x 1 PNG.
    public static let pixelPNG = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    @discardableResult
    public static func run(root: URL, startedAt: UTCStamp, title: String? = "Simulated session",
                           config: AnnotationEngine.Config = .init()) throws -> URL {
        let anchor = ClockAnchor(utc: startedAt, monotonicMs: 1_000_000)
        func at(_ ms: Int64) -> Int64 { anchor.monotonicMs + ms }
        let store = try SessionStore(root: root, anchor: anchor, title: title, config: config)
        var driver = SessionDriver(engine: AnnotationEngine(config: config), store: store) { _ in pixelPNG }

        let recordingURL = try store.recordingStarted(
            atMonotonicMs: at(1_000), widthPx: 2560, heightPx: 1600, codec: "hevc",
            audioTracks: [AudioTrack(index: 1, source: .system, speaker: .others),
                          AudioTrack(index: 2, source: .microphone, speaker: .me)])
        FileManager.default.createFile(atPath: recordingURL.path, contents: Data())

        func stroke(_ points: [(Double, Double)], from start: Int64, lasting ms: Int64) throws {
            try driver.advance(to: at(start))
            try driver.apply(driver.engine.strokeBegan(at: at(start)))
            let samples = points.enumerated().map { i, p in
                InkPoint(x: p.0, y: p.1, t: Int(ms) * i / max(1, points.count - 1))
            }
            try driver.apply(driver.engine.strokeEnded(points: samples, at: at(start + ms)))
        }

        // Moment 1: three quick strokes around a figure in the top right.
        try driver.apply(driver.engine.setPen(armed: true, at: at(5_000)))
        try stroke([(0.62, 0.30), (0.66, 0.23), (0.74, 0.22), (0.82, 0.27), (0.83, 0.34), (0.72, 0.37), (0.62, 0.30)],
                   from: 5_400, lasting: 900)
        try stroke([(0.58, 0.40), (0.61, 0.36)], from: 6_800, lasting: 250)
        try stroke([(0.61, 0.36), (0.60, 0.39), (0.61, 0.36), (0.585, 0.365)], from: 7_300, lasting: 300)

        // Moment 2: an underline in the bottom left, then one stroke undone.
        try stroke([(0.10, 0.82), (0.34, 0.82)], from: 24_000, lasting: 500)
        try stroke([(0.10, 0.85), (0.34, 0.85)], from: 25_000, lasting: 500)
        try driver.apply(driver.engine.undo(at: at(26_000)))

        // The ink expires and the pen switches off.
        let end = at(26_000 + config.expiryMs + 5_000)
        try driver.advance(to: end)
        try driver.apply(driver.engine.finish())
        try store.finish(atMonotonicMs: end)

        func segment(_ speaker: Speaker, _ from: Int64, _ to: Int64, _ text: String) -> TranscriptSegment {
            TranscriptSegment(speaker: speaker, startedAt: anchor.utc(atMonotonicMs: at(from)),
                              endedAt: anchor.utc(atMonotonicMs: at(to)), offsetMs: from - 1_000, text: text)
        }
        let system = [
            segment(.others, 2_000, 4_500, "Can you show where the forecast changed?"),
            segment(.others, 15_000, 18_000, "And which line item drives that?"),
        ]
        let microphone = [
            segment(.me, 4_800, 8_200, "Yes. This number in the top right is the one that worries me."),
            // The microphone hears the speakers: an echo of the system line.
            segment(.me, 15_200, 18_100, "and which line item drives that"),
            segment(.me, 22_500, 26_000, "This row. Hosting costs doubled since October."),
        ]
        try SessionStore.attachTranscript(TranscriptMerger.merge(microphone: microphone, system: system),
                                          folder: store.folder)
        return store.folder
    }
}
