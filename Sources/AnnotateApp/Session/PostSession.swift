import AnnotateCapture
import AnnotateCore
import AnnotateDrive
import AnnotateInsights
import AnnotateSpeech
import Foundation

/// The work after a session ends: the transcript, then the sync.
///
/// `SessionStore` writes the review page with the session files, and again
/// when the transcript lands. So this type has no review step.
/// Sessions run one after the other, in the order in which they ended.
@MainActor
final class PostSession {
    /// The instance that the launch handler made.
    static private(set) var shared: PostSession?

    /// Registers the launch handler. Call once, before the app runs.
    static func install() {
        AppHooks.launchHandlers.append { model in
            let post = PostSession()
            shared = post
            model.session.onSessionEnded = { [weak post] folder in
                NoticeCenter.shared.recordingEnded(folder)
                post?.sessionEnded(folder)
            }
            model.session.beforeCapture = {
                // The main window stays out of the recording.
                SessionsWindow.hideForRecording()
                await CuePlayer.shared.playStart()
            }
            model.session.afterCapture = {
                CuePlayer.shared.playStop()
                SessionsWindow.restoreAfterRecording()
            }
            // The speech model takes seconds to load. Load it while the recording runs.
            model.session.onRecordingStarted = { [weak session = model.session] in
                NoticeCenter.shared.recordingStarted(session?.folder)
                let settings = SettingsStore.shared.settings
                guard settings.transcribeAfterRecording else { return }
                Task.detached(priority: .utility) { await SpeechEngines.prewarm(settings.speechEngine, locale: settings.transcriptLocale) }
            }
            // Raw audio is large. It goes after 7 days, with or without a transcript.
            let root = model.session.root
            Task.detached(priority: .utility) { RawAudio.pruneExpired(sessionsRoot: root) }
            post.recoverCrashedSessions(root: root, open: { [weak session = model.session] in session?.folder })
        }
    }

    /// What happened to one session.
    struct Outcome: Sendable, Equatable {
        var folder: URL
        /// Transcript lines. Nil when no transcript ran.
        var transcriptSegments: Int?
        var transcriptError: String?
        /// Words that are new in the dictionary after this session.
        var newWords: [String] = []
        var synced = false
        var syncLink: URL?
        var syncError: String?
        /// The sync waits until the person allows Keychain access.
        var needsKeychain = false
    }

    /// The result for the last session that finished its work.
    private(set) var lastOutcome: Outcome?
    /// Folders that wait for their work or are in work.
    private(set) var pending: [URL] = []
    private var chain: Task<Void, Never>?
    /// One per process and sync mode, so that one engine owns the queue file.
    private var drive: (mode: AnnotateSettings.SyncMode, sync: DriveSync)?

    func sessionEnded(_ folder: URL) {
        let settings = SettingsStore.shared.settings
        let sync = sessionSync(for: settings)
        let previous = chain
        pending.append(folder)
        chain = Task { [weak self] in
            await previous?.value
            let outcome = await PostSession.run(folder: folder, settings: settings, sync: sync)
            self?.lastOutcome = outcome
            NoticeCenter.shared.workDone(outcome)
            self?.pending.removeAll { $0 == folder }
            if outcome.needsKeychain, let drive = self?.driveSync(for: settings) {
                await KeychainAccessPrompt.ask(sync: drive)
            }
        }
    }

    /// Repairs and closes the sessions that a crash left open, then gives
    /// each one the normal work: transcript, notice and sync.
    ///
    /// Runs once at launch. A folder that changed in the last minute is left
    /// alone, so a recording that starts meanwhile is never touched.
    func recoverCrashedSessions(root: URL, open: @escaping @MainActor () -> URL?) {
        Task { [weak self] in
            let skip = Set([open()].compactMap { $0 })
            let reports = await Task.detached(priority: .utility) {
                await CrashSalvage.recover(root: root, excluding: skip)
            }.value
            for report in reports {
                let steps = report.recordings.map { "\($0.key): \($0.value.steps.joined(separator: ", "))" }
                PostSession.log("recovered \(report.folder.lastPathComponent) after a crash. \(steps.joined(separator: "; "))")
                guard report.folder != open() else { continue }
                NoticeCenter.shared.recovered(report.folder)
                self?.sessionEnded(report.folder)
            }
        }
    }

    /// Waits until the work of every ended session is done.
    func drain() async {
        await chain?.value
    }

    private func sessionSync(for settings: AnnotateSettings) -> (any SessionSyncing)? {
        driveSync(for: settings)?.sessionSync
    }

    /// The app's one sync for the current mode. The control socket uses it too.
    func driveSync(for settings: AnnotateSettings) -> DriveSync? {
        guard settings.syncMode != .off else { return nil }
        if drive?.mode != settings.syncMode {
            drive = (settings.syncMode, DriveSync(settings: settings))
        }
        return drive?.sync
    }

    /// Not on the main actor: speech and uploads take minutes.
    private nonisolated static func run(folder: URL, settings: AnnotateSettings,
                                        sync: (any SessionSyncing)?) async -> Outcome {
        var outcome = Outcome(folder: folder)
        let name = folder.lastPathComponent
        let hasRecording = (try? SessionStore.load(folder: folder))?.recordings.isEmpty == false
        let dictionary = DictionaryStore()
        let wordsBefore = dictionary.load()
        let speech = SpeechEngines.choose(settings.speechEngine, locale: settings.transcriptLocale, dictionary: dictionary.load()) { error in
            log("Parakeet did not run, so Apple's recognizer did: \(error)")
            Task { @MainActor in SpeechModelCenter.shared.fellBack(error) }
        }
        // Before the transcript: the transcriber deletes the lossless sidecars
        // that the polish reads. The transcript itself reads the sidecars as
        // they were captured. A failure keeps the recording as it was.
        if settings.polishAudio, hasRecording {
            let result = await SessionPolish.polish(folder: folder)
            for r in result.recordings {
                if let report = r.report {
                    log("polished the audio of \(name)/\(r.file) from \(report.input) in \(report.elapsedMs) ms.")
                } else if let error = r.error {
                    log("the audio polish of \(name)/\(r.file) failed: \(error)")
                }
            }
        }
        if settings.transcribeAfterRecording, hasRecording, speech.engine == .parakeet || AppleSpeechRecognizer.isAvailable {
            do {
                let transcriber = OnDeviceTranscriber(recognizer: speech.recognizer, extractor: AVAudioExtractor(),
                                                      locale: settings.transcriptLocale, dictionary: dictionary)
                let report = try await transcriber.transcribeSession(folder: folder)
                outcome.transcriptSegments = report.segments
                log("transcript of \(name) by \(speech.engine.rawValue): \(report.segments) lines, \(report.fixes ?? 0) words put right.")
            } catch {
                outcome.transcriptError = "\(error)"
                log("the transcript of \(name) failed: \(error)")
            }
        }
        learnWords(folder: folder, dictionary: dictionary)
        // The people, titles and screenshot text of the session count as new words too.
        if outcome.transcriptSegments != nil { outcome.newWords = DictionaryNews.newWords(before: wordsBefore, after: dictionary.load()) }
        if let sync {
            do {
                outcome.syncLink = try await sync.sync(sessionFolder: folder) { _ in }
                outcome.synced = true
                log("\(name) is synced.")
            } catch {
                outcome.syncError = "\(error)"
                outcome.needsKeychain = (error as? SyncFailure)?.kind == .keychain
                    || (error as? DriveError)?.kind == .keychain
                log(outcome.needsKeychain
                    ? "the sync of \(name) waits for Keychain access to the Google sign-in."
                    : "the sync of \(name) failed: \(error)")
            }
        }
        return outcome
    }

    /// Feeds the dictionary from what the session showed, all on this Mac: the people of the
    /// meeting (active at once), window titles and the text of moment screenshots (candidates
    /// until a second session or source shows them). The words of agents come in when they write.
    private nonisolated static func learnWords(folder: URL, dictionary: DictionaryStore) {
        guard let s = try? AgentSession(folder: folder), s.manifest.demo != true else { return }
        let learned = (try? DictionaryLearner.learnFromSession(s, in: dictionary)) ?? []
        // At most 40 screenshots: Vision takes about 0.1 s for each.
        let text = s.manifest.moments.compactMap(\.screenshot).prefix(40)
            .compactMap { ScreenReader.text(ofImageAt: folder.appendingPathComponent($0)) }
            .joined(separator: "\n")
        let seen = text.isEmpty ? [] : (try? DictionaryLearner.learnFromScreenText(text, session: s, in: dictionary,
                                                                                    isKnownWord: { EnglishWords.contains($0) })) ?? []
        if !learned.isEmpty || !seen.isEmpty { log("the dictionary learned \(learned.count + seen.count) words from \(folder.lastPathComponent).") }
    }

    /// A session title can hold a percent sign, so the text is not the format.
    private nonisolated static func log(_ text: String) {
        NSLog("%@", "Annotate: " + text)
    }
}
