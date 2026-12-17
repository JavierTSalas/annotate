import AnnotateCore
import AppKit
import AVFoundation

/// Five sessions that look like real ones, for the tests of the window and its
/// snapshots: a long call with people, moments and a transcript; a second call;
/// a spoken recording with no name; ink with no recording; and a clip of a few seconds.
enum SessionsDemo {
    static func write(into root: URL, now: Date = Date()) async throws {
        let film = try await video()
        let today = UTCStamp(date: now.addingTimeInterval(-2 * 3600))
        try session(root: root, start: today, title: "Q4 forecast review", minutes: 32, moments: 4, lines: 70,
                    people: [("Dana Ruiz", "dana@example.com", true), ("Lee Park", "lee@example.com", false),
                             (nil, "sam@example.com", false)],
                    special: "Hosting costs doubled since October.")
        try session(root: root, start: UTCStamp(date: now.addingTimeInterval(-26 * 3600)), title: "Design crit",
                    minutes: 18, moments: 1, lines: 30, people: [("Ari Cole", "ari@example.com", true)], special: nil)
        try session(root: root, start: UTCStamp(date: now.addingTimeInterval(-5 * 86400)), title: nil,
                    minutes: 4, moments: 1, lines: 0, people: [], special: nil, recording: false)
        try session(root: root, start: UTCStamp(date: now.addingTimeInterval(-50 * 3600)), title: nil,
                    minutes: 9, moments: 0, lines: 16, people: [], special: nil)
        try session(root: root, start: UTCStamp(date: now.addingTimeInterval(-3 * 3600)), title: nil,
                    minutes: 0, moments: 0, lines: 0, people: [], special: nil, seconds: 8)
        // Each recording is a real file, so that the player and the pictures work.
        for entry in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            guard let manifest = try? SessionStore.load(folder: entry) else { continue }
            for r in manifest.recordings {
                let file = entry.appendingPathComponent(r.file)
                try? FileManager.default.removeItem(at: file)
                try FileManager.default.copyItem(at: film, to: file)
            }
        }
    }

    nonisolated(unsafe) private static var film: URL?

    /// A small film of two seconds, made once for each test run.
    static func video() async throws -> URL {
        if let film, FileManager.default.fileExists(atPath: film.path) { return film }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-film-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 400,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 400,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<20 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 640, 400, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: 640, height: 400, bitsPerComponent: 8,
                                   bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                ctx.setFillColor(CGColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 400))
                ctx.setFillColor(CGColor(srgbRed: 0.16, green: 0.18, blue: 0.24, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 370, width: 640, height: 30))
                for i in 0..<8 {
                    ctx.setFillColor(CGColor(srgbRed: 0.31, green: 0.45, blue: 0.85, alpha: 1))
                    ctx.fill(CGRect(x: 60 + i * 66, y: 50, width: 40, height: 60 + (i * 47 + frame * 4) % 220))
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 20, timescale: 10))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        film = url
        return url
    }

    /// A large library: `count` sessions over the last months, with a few people,
    /// short transcripts and a moment in every third one. For the timing tests.
    static func writeMany(into root: URL, count: Int, now: Date = Date()) throws {
        let names = ["Dana Ruiz", "Lee Park", "Ari Cole", "Sam Ito", "Kim Ng", "Jo Silva", "Max Berg", "Ray Kim"]
        let titles = ["Weekly sync", "Design crit", "Pipeline review", "1:1", "Hiring plan", "Pricing page", "Board prep",
                      "Customer call", "Retro", "Roadmap"]
        for i in 0..<count {
            let start = UTCStamp(date: now.addingTimeInterval(-Double(i) * 9 * 3600 - 600))
            let people = (0..<(1 + i % 3)).map { k -> (String?, String, Bool) in
                let name = names[(i + k * 3) % names.count]
                return (name, name.lowercased().replacingOccurrences(of: " ", with: ".") + "@example.com", k == 0)
            }
            try session(root: root, start: start, title: "\(titles[i % titles.count]) \(i)", minutes: 5 + (i * 7) % 55,
                        moments: i % 3 == 0 ? 1 : 0, lines: 20, people: people,
                        special: i == count / 2 ? "The migration slipped a quarter." : nil)
        }
    }

    private static let phrases = [
        "Can you show where the forecast changed?", "This number in the top right is the one that worries me.",
        "Which line item drives that?", "Let's look at the regional split first.", "I think the churn model is too optimistic.",
        "We should ship the pricing page before the review.", "Agreed. I'll write it up after the call.",
        "The dashboard lags by a day, so take it with salt.", "Can we circle back to the hiring plan?",
        "That chart is the one I meant.",
    ]

    private static func session(root: URL, start: UTCStamp, title: String?, minutes: Int, moments: Int, lines: Int,
                                people: [(String?, String, Bool)], special: String?, recording: Bool = true, seconds: Int = 0) throws {
        let id = SessionManifest.folderName(startedAt: start, title: title)
        let folder = root.appendingPathComponent(id, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: folder.appendingPathComponent("moments"), withIntermediateDirectories: true)
        let recStart = start.advanced(byMilliseconds: 1_000)
        let lengthMs = Int64(minutes) * 60_000 + Int64(seconds) * 1_000
        var recordings: [Recording] = []
        if recording {
            let file = Recording.fileName(startedAt: recStart)
            fm.createFile(atPath: folder.appendingPathComponent(file).path, contents: Data())
            recordings.append(Recording(file: file, startedAt: recStart, endedAt: recStart.advanced(byMilliseconds: lengthMs),
                                        widthPx: 2560, heightPx: 1600, codec: "hvc1", audioTracks: AudioTrack.standard))
        }
        var transcript: [TranscriptSegment] = []
        for i in 0..<lines {
            let offset = Int64(i) * lengthMs / Int64(max(lines, 1)) + 1_000
            let speaker: Speaker = i % 3 == 1 ? .me : .others
            let text = (special != nil && i == lines / 2) ? special! : phrases[i % phrases.count]
            let dur = Int64(2_000 + (i * 700) % 6_000)
            transcript.append(TranscriptSegment(speaker: speaker, startedAt: recStart.advanced(byMilliseconds: offset),
                                                endedAt: recStart.advanced(byMilliseconds: offset + dur), offsetMs: offset, text: text))
        }
        var list: [Moment] = []
        for n in 0..<moments {
            let offset = lengthMs * Int64(n + 1) / Int64(moments + 1)
            let ended = recStart.advanced(byMilliseconds: offset)
            let mid = ended.fileName
            let shot = "moments/\(mid).png"
            try screenshot(number: n + 1).write(to: folder.appendingPathComponent(shot))
            let x = 0.2 + 0.15 * Double(n % 4)
            let stroke = Stroke(id: n + 1, points: (0..<12).map { k in
                let a = Double(k) / 11 * 2 * Double.pi
                return InkPoint(x: x + 0.08 * cos(a), y: 0.4 + 0.06 * sin(a), t: k * 40)
            })
            list.append(Moment(id: mid, startedAt: ended.advanced(byMilliseconds: -1_800), endedAt: ended,
                               recording: recordings.first?.file, videoOffsetMs: recording ? offset : nil,
                               screenshot: shot, mode: .screen, strokes: [stroke]))
        }
        let manifest = SessionManifest(id: id, title: title, startedAt: start,
                                       endedAt: start.advanced(byMilliseconds: lengthMs + 2_000),
                                       recordings: recordings, moments: list,
                                       transcript: transcript.isEmpty ? nil : SessionStore.transcriptName)
        var json = try XCTJSON.object(AnnotateJSON.encoder().encode(manifest))
        if !people.isEmpty {
            var participants: [[String: Any]] = people.map { p in
                var d: [String: Any] = ["email": p.1, "source": "calendar", "organizer": p.2]
                if let name = p.0 { d["name"] = name }
                return d
            }
            participants.append(["name": "Me", "email": "me@example.com", "source": "calendar", "is_self": true])
            json["meeting"] = ["provider": "google_meet", "provider_name": "Google Meet", "title": title ?? "",
                               "participants": participants]
        }
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
            .write(to: folder.appendingPathComponent(SessionStore.manifestName))
        if !transcript.isEmpty {
            try AnnotateJSON.encoder().encode(transcript).write(to: folder.appendingPathComponent(SessionStore.transcriptName))
        }
    }

    /// A fake screen: a dark app with a chart and a coral circle.
    static func screenshot(number: Int) throws -> Data {
        let w = 1280, h = 800
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(srgbRed: 0.16, green: 0.18, blue: 0.24, alpha: 1))
        ctx.fill(CGRect(x: 0, y: h - 60, width: w, height: 60))
        for i in 0..<10 {
            let barH = CGFloat(120 + ((i * 53 + number * 31) % 380))
            ctx.setFillColor(CGColor(srgbRed: 0.31, green: 0.45, blue: 0.85, alpha: 1))
            ctx.fill(CGRect(x: CGFloat(120 + i * 100), y: 100, width: 60, height: barH))
        }
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0x5B / 255, blue: 0x45 / 255, alpha: 1))
        ctx.setLineWidth(8)
        ctx.strokeEllipse(in: CGRect(x: 200 + number * 180, y: 300, width: 220, height: 160))
        let image = ctx.makeImage()!
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .png, properties: [:])!
    }
}

/// JSON object helpers for the demo.
enum XCTJSON {
    static func object(_ data: Data) throws -> [String: Any] {
        (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}
