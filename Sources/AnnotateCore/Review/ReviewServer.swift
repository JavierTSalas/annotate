import Foundation

/// The routes of `annotate review`. Pure: a request in, a response out.
/// `ReviewHTTPServer` puts it on a socket.
///
/// | Path | Response |
/// | --- | --- |
/// | `/` | Library: every session under `root`, newest first, with search |
/// | `/s/<id>/` | The review page of a session |
/// | `/s/<id>/review-data.js` | Its data, rendered fresh from `session.json` |
/// | `/s/<id>/<file>` | A file of the session folder, with byte ranges for video |
public struct ReviewServer: Sendable {
    public struct Request: Sendable {
        public var method: String
        public var target: String
        public var headers: [String: String]

        public init(method: String, target: String, headers: [String: String] = [:]) {
            self.method = method
            self.target = target
            var lower: [String: String] = [:]
            for (k, v) in headers { lower[k.lowercased()] = v }
            self.headers = lower
        }
    }

    public struct Response: Sendable {
        public enum Body: Sendable, Equatable {
            case data(Data)
            /// A slice of a file, sent in chunks.
            case file(URL, offset: UInt64, length: UInt64)
        }

        public var status: Int
        public var headers: [(String, String)]
        public var body: Body

        public var contentLength: UInt64 {
            switch body {
            case .data(let d): return UInt64(d.count)
            case .file(_, _, let length): return length
            }
        }

        public func header(_ name: String) -> String? {
            headers.first { $0.0.lowercased() == name.lowercased() }?.1
        }

        static func text(_ status: Int, _ text: String) -> Response {
            Response(status: status, headers: [("Content-Type", "text/plain; charset=utf-8")], body: .data(Data(text.utf8)))
        }

        static func redirect(_ location: String) -> Response {
            Response(status: 302, headers: [("Location", location)], body: .data(Data()))
        }
    }

    /// The folder that holds the session folders.
    public var root: URL
    /// The port, for the Host check. Nil skips the check.
    public var port: Int?

    public init(root: URL, port: Int? = nil) {
        self.root = root.standardizedFileURL
        self.port = port
    }

    /// The path of a session page: `/s/<id>/`.
    public static func sessionPath(_ id: String) -> String {
        "/s/" + percentEncode(id) + "/"
    }

    static func percentEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    public func respond(_ req: Request) -> Response {
        guard req.method == "GET" || req.method == "HEAD" else { return .text(405, "Only GET and HEAD.") }
        // Refuse other host names, so a web page cannot reach this server through DNS rebinding.
        if let port, let host = req.headers["host"],
           !["127.0.0.1:\(port)", "localhost:\(port)", "[::1]:\(port)"].contains(host.lowercased()) {
            return .text(403, "Wrong host.")
        }
        let rawPath = String(req.target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        guard let path = rawPath.removingPercentEncoding else { return .text(400, "Bad path.") }

        if path == "/" || path == "/index.html" {
            do {
                let html = try ReviewLibrary.scan(root: root).html()
                return Response(status: 200, headers: [("Content-Type", "text/html; charset=utf-8"),
                                                       ("Cache-Control", "no-store")], body: .data(Data(html.utf8)))
            } catch { return .text(500, "Library failed: \(error)") }
        }
        guard path.hasPrefix("/s/") else { return .text(404, "Not found.") }

        let parts = path.dropFirst(3).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let id = parts.first, !id.isEmpty, !Self.isUnsafe(id) else { return .text(404, "Not found.") }
        let folder = root.appendingPathComponent(id, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(SessionStore.manifestName).path) else {
            return .text(404, "No session \(id).")
        }
        if parts.count == 1 { return .redirect(Self.sessionPath(id)) }
        let rest = Array(parts.dropFirst())
        if rest.contains(where: Self.isUnsafe) && rest != [""] { return .text(404, "Not found.") }
        let file = rest.joined(separator: "/")

        switch file {
        case "", ReviewPage.htmlName:
            return Response(status: 200, headers: [("Content-Type", "text/html; charset=utf-8"), ("Cache-Control", "no-store")],
                            body: .data(Data(ReviewPage.html.utf8)))
        case ReviewPage.dataName:
            do {
                let script = try ReviewPage.dataScript(ReviewPage.data(folder: folder))
                return Response(status: 200, headers: [("Content-Type", "text/javascript; charset=utf-8"),
                                                       ("Cache-Control", "no-store")], body: .data(Data(script.utf8)))
            } catch { return .text(500, "Session data failed: \(error)") }
        default:
            return serveFile(folder.appendingPathComponent(file), within: folder, range: req.headers["range"])
        }
    }

    /// Empty, `.`, `..` and hidden components are refused.
    static func isUnsafe(_ component: String) -> Bool {
        component.isEmpty || component.hasPrefix(".") || component.contains("\\") || component.contains("\0")
    }

    func serveFile(_ url: URL, within folder: URL, range: String?) -> Response {
        let target = url.standardizedFileURL.resolvingSymlinksInPath().path
        let base = folder.standardizedFileURL.resolvingSymlinksInPath().path
        guard target.hasPrefix(base + "/") else { return .text(404, "Not found.") }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target, isDirectory: &isDir), !isDir.boolValue,
              let attrs = try? FileManager.default.attributesOfItem(atPath: target),
              let size = (attrs[.size] as? NSNumber)?.uint64Value else { return .text(404, "Not found.") }
        let fileURL = URL(fileURLWithPath: target)
        var headers: [(String, String)] = [("Content-Type", Self.contentType(fileURL.pathExtension)),
                                           ("Accept-Ranges", "bytes")]
        guard let range else {
            return Response(status: 200, headers: headers, body: .file(fileURL, offset: 0, length: size))
        }
        guard let (start, end) = Self.parseRange(range, size: size) else {
            headers.append(("Content-Range", "bytes */\(size)"))
            return Response(status: 416, headers: headers, body: .data(Data()))
        }
        headers.append(("Content-Range", "bytes \(start)-\(end)/\(size)"))
        return Response(status: 206, headers: headers, body: .file(fileURL, offset: start, length: end - start + 1))
    }

    /// One range: `bytes=0-99`, `bytes=100-` or `bytes=-100`. Returns inclusive bounds.
    static func parseRange(_ header: String, size: UInt64) -> (UInt64, UInt64)? {
        guard header.hasPrefix("bytes="), size > 0 else { return nil }
        let spec = header.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
        let bounds = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard bounds.count == 2 else { return nil }
        if bounds[0].isEmpty {
            guard let suffix = UInt64(bounds[1]), suffix > 0 else { return nil }
            return (size - min(suffix, size), size - 1)
        }
        guard let start = UInt64(bounds[0]), start < size else { return nil }
        if bounds[1].isEmpty { return (start, size - 1) }
        guard let end = UInt64(bounds[1]), end >= start else { return nil }
        return (start, min(end, size - 1))
    }

    static func contentType(_ ext: String) -> String {
        switch ext.lowercased() {
        case "html": return "text/html; charset=utf-8"
        case "js": return "text/javascript; charset=utf-8"
        case "json": return "application/json"
        case "md", "jsonl", "txt": return "text/plain; charset=utf-8"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        default: return "application/octet-stream"
        }
    }
}
