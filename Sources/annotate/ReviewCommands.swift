import AnnotateCore
import ArgumentParser
import Foundation

extension Sessions {
    struct Render: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Write review.html and review-data.js into a session folder.",
            discussion: """
            review.html is the meeting review page. It has no network request, \
            so a teammate can open it by double-click from a synced Drive folder. \
            Render again after the transcript arrives.
            """)
        @Argument(help: "One or more session folders.") var folders: [String]

        func run() throws {
            for path in folders {
                let urls = try ReviewPage.render(folder: folderURL(path))
                urls.forEach { print($0.path) }
            }
        }
    }
}

struct Review: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Open the meeting review in the browser, from a server on 127.0.0.1 only.",
        discussion: """
        With no session, the start page lists every session in the sessions \
        folder, newest first, with search across all transcripts. The sessions \
        folder can be a shared Google Drive folder. Stop the server with Control-C.
        """)
    @Argument(help: "A session folder. Default: the library of all sessions.") var session: String?
    @Option(help: "The folder that holds the sessions. Default: the sessions folder of the settings, else ~/Movies/Annotate")
    var root: String?
    @Option(help: "The port on 127.0.0.1. 0 takes a free port.") var port: Int = 4747
    @Flag(help: "Do not open the browser.") var noOpen = false

    func run() throws {
        var rootURL = root.map(folderURL)
            ?? ((try? AnnotateSettings.load())?.sessionsRoot).map(folderURL)
            ?? defaultRoot()
        var path = "/"
        if let session {
            let folder = folderURL(session)
            let manifest = try SessionStore.load(folder: folder)
            rootURL = folder.deletingLastPathComponent()
            path = ReviewServer.sessionPath(manifest.id)
            if folder.lastPathComponent != manifest.id {
                throw ValidationError("The folder name must be the session id \(manifest.id).")
            }
        }
        let server: ReviewHTTPServer
        do {
            server = try ReviewHTTPServer(root: rootURL, port: port)
        } catch where port == 4747 {
            server = try ReviewHTTPServer(root: rootURL, port: 0)
        }
        let url = server.baseURL + path
        print("Sessions: \(rootURL.path)")
        print("Review:   \(url)")
        print("Only this computer can open it. Press Control-C to stop.")
        if !noOpen { openInBrowser(url) }
        server.run()
    }

    private func openInBrowser(_ url: String) {
        #if os(macOS)
        let tool = "/usr/bin/open"
        #else
        let tool = "/usr/bin/xdg-open"
        #endif
        guard FileManager.default.isExecutableFile(atPath: tool) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = [url]
        try? process.run()
    }
}
