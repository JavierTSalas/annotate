import Foundation

/// Writes the meeting review page of a session folder.
///
/// - `review.html` is the same for every session: one file with inline CSS
///   and JavaScript, no network request. Its source is `Viewer/review.html`.
/// - `review-data.js` holds the data of the session as one JavaScript
///   assignment, because a `file://` page cannot fetch JSON.
///
/// `session.json` stays the source of truth. Render again after any change.
public enum ReviewPage {
    public static let htmlName = "review.html"
    public static let dataName = "review-data.js"
    public static let dataGlobal = "ANNOTATE_REVIEW"

    /// The page, with no session data.
    public static var html: String { ReviewAssets.reviewHTML }

    /// `review-data.js` for a session.
    public static func dataScript(_ data: ReviewData) throws -> String {
        "// Annotate meeting review data. Generated from session.json. Do not edit.\n"
            + "window.\(dataGlobal) = \(try data.json());\n"
    }

    public static func data(folder: URL) throws -> ReviewData {
        let manifest = try SessionStore.load(folder: folder)
        let transcript = (try? SessionStore.loadTranscript(folder: folder)) ?? []
        return ReviewData.build(manifest: manifest, transcript: transcript)
    }

    /// Writes `review.html` and `review-data.js` into the session folder and
    /// returns their URLs.
    @discardableResult
    public static func render(folder: URL) throws -> [URL] {
        let data = try data(folder: folder)
        let html = folder.appendingPathComponent(htmlName)
        let script = folder.appendingPathComponent(dataName)
        try Data(self.html.utf8).write(to: html, options: .atomic)
        try Data(try dataScript(data).utf8).write(to: script, options: .atomic)
        return [html, script]
    }
}
