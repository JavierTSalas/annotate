import Foundation

/// Where the command-line tool of the app is: the server that agents start with `annotate mcp`.
enum AgentConnection {
    /// The command-line tool inside the app.
    static var tool: URL {
        let inApp = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/annotate")
        return FileManager.default.isExecutableFile(atPath: inApp.path) ? inApp
            : URL(fileURLWithPath: "/Applications/Annotate.app/Contents/Helpers/annotate")
    }
}
