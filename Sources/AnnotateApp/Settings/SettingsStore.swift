import AnnotateCore
import AppKit
import Observation
import SwiftUI

extension Notification.Name {
    /// Posted on the main thread after any settings change: from the Settings
    /// window, from onboarding, or from `annotate settings set` (the file watcher).
    /// `userInfo["old"]` holds the previous `AnnotateSettings`.
    static let annotateSettingsDidChange = Notification.Name("AnnotateSettingsDidChange")
}

/// The live copy of `AnnotateSettings` for the app.
///
/// It is the only writer of the settings file in the app. Each change is
/// saved at once and posted, so every layer applies it without a restart.
/// A watcher on the folder reloads the file when the CLI changes it.
@MainActor @Observable
final class SettingsStore {
    static let shared = SettingsStore()

    private(set) var settings: AnnotateSettings
    /// The last load or save error, for the Settings window.
    private(set) var lastError: String?

    @ObservationIgnored let url: URL
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var lastData: Data?
    @ObservationIgnored private var handlers: [(AnnotateSettings, AnnotateSettings) -> Void] = []

    /// `ANNOTATE_SETTINGS_FILE` when set, as for the CLI. Tests use it to keep the real file untouched.
    static var defaultURL: URL {
        if let env = ProcessInfo.processInfo.environment["ANNOTATE_SETTINGS_FILE"], !env.isEmpty {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath)
        }
        // `shared` is made once, by the first test that touches it. A test run never gets the real file.
        if isTesting {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("annotate-tests-\(ProcessInfo.processInfo.processIdentifier)/settings.json")
        }
        return AnnotateSettings.defaultURL
    }

    private static let isTesting = NSClassFromString("XCTestCase") != nil

    init(url: URL = SettingsStore.defaultURL) {
        self.url = url
        do {
            settings = try AnnotateSettings.load(from: url)
        } catch {
            settings = AnnotateSettings()
            lastError = "The settings file is not valid. Annotate uses the defaults. \(error.localizedDescription)"
        }
        lastData = try? Data(contentsOf: url)
        startWatching()
    }

    /// Changes the settings, saves them and tells every observer.
    func update(_ change: (inout AnnotateSettings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        let old = settings
        settings = next
        save()
        notify(old: old)
    }

    /// Sets one value from text, with the same rules as the CLI.
    func set(_ key: AnnotateSettings.Key, to text: String) throws {
        var next = settings
        try next.set(key, to: text)
        update { $0 = next }
    }

    /// A SwiftUI binding to one setting.
    func binding<Value>(_ keyPath: WritableKeyPath<AnnotateSettings, Value>) -> Binding<Value> {
        Binding(get: { self.settings[keyPath: keyPath] },
                set: { value in self.update { $0[keyPath: keyPath] = value } })
    }

    /// Calls `handler(old, new)` after each change. For layers that do not use SwiftUI.
    func observe(_ handler: @escaping (_ old: AnnotateSettings, _ new: AnnotateSettings) -> Void) {
        handlers.append(handler)
    }

    // MARK: File

    private func save() {
        do {
            try settings.save(to: url)
            lastData = try? Data(contentsOf: url)
            lastError = nil
        } catch {
            lastError = "Annotate could not save the settings. \(error.localizedDescription)"
        }
    }

    private func notify(old: AnnotateSettings) {
        for handler in handlers { handler(old, settings) }
        NotificationCenter.default.post(name: .annotateSettingsDidChange, object: self, userInfo: ["old": old])
    }

    /// Reloads the file after a change by another process.
    func reloadFromDisk() {
        guard let data = try? Data(contentsOf: url), data != lastData else { return }
        lastData = data
        guard let loaded = try? AnnotateJSON.decoder().decode(AnnotateSettings.self, from: data) else {
            lastError = "The settings file is not valid. Annotate keeps the last good values."
            return
        }
        guard loaded != settings else { return }
        let old = settings
        settings = loaded
        lastError = nil
        notify(old: old)
    }

    /// Watches the folder, because an atomic save replaces the file.
    private func startWatching() {
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.reloadFromDisk() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }
}
