import AnnotateCore
import AnnotateSpeech
import AppKit
import SwiftUI

struct SettingsPaneView: View {
    let pane: SettingsWindow.Pane
    let store: SettingsStore
    var state: SessionsState?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let error = store.lastError {
                Label(error, systemImage: "exclamationmark.triangle").font(.system(size: 13)).foregroundStyle(Palette.coralText)
            }
            switch pane {
            case .general: GeneralPane(store: store, state: state)
            case .recording: RecordingPane(store: store)
            case .notices: NoticesPane(store: store)
            case .meetings: MeetingsPane(store: store)
            case .sync: SessionsPane(store: store, state: state)
            case .ai: AIPane(store: store, state: state)
            case .agents: AgentsPane(store: store, state: state)
            case .permissions: PermissionsPane()
            case .updates: Form { UpdatesSection(updates: DevUpdates.shared) }
            }
        }
        .settingsCards()
        .tint(Palette.coral)
        .background(Palette.ground)
    }
}

// MARK: General

private struct GeneralPane: View {
    let store: SettingsStore
    var state: SessionsState?

    /// The width of a stroke on the main display, as far as the preview has room for it.
    static func previewWidth(_ settings: AnnotateSettings, displayHeight: CGFloat? = NSScreen.main?.frame.height) -> Double {
        min(22, Double(InkStyle(settings).inkWidth(displayHeight: displayHeight ?? 900)))
    }

    static let expiryChoices: [(String, Int)] = [("15 seconds", 15), ("30 seconds", 30), ("1 minute", 60),
                                                 ("2 minutes", 120), ("5 minutes", 300), ("Never", 0)]
    static let holdChoices: [(String, Int)] = [("Short (140 ms)", 140), ("Normal (180 ms)", 180), ("Long (260 ms)", 260)]
    static let swatches = ["#FF5B45", "#FFD60A", "#32D74B", "#0A84FF", "#BF5AF2", "#F5F5F7"]

    var body: some View {
        Form {
            Section {
                LabeledContent("Hotkey") { HotkeyField(store: store) }
                ChoiceRow("Hold for the wheel", selection: store.binding(\.wheelHoldMs)) {
                    ForEach(Self.choices(Self.holdChoices, current: store.settings.wheelHoldMs, unit: "ms"), id: \.1) {
                        Text($0.0).tag($0.1)
                    }
                }
            } header: { Text("Pen") } footer: {
                Text("Tap the hotkey to draw. Hold it for the wheel. Press Esc to stop.")
            }

            Section {
                ChoiceRow("Ink fades after", selection: store.binding(\.expirySeconds)) {
                    ForEach(Self.choices(Self.expiryChoices, current: store.settings.expirySeconds, unit: "s"), id: \.1) {
                        Text($0.0).tag($0.1)
                    }
                }
                LabeledContent("Color") { InkSwatches(store: store, swatches: Self.swatches) }
                LabeledContent("Width") {
                    HStack(spacing: 12) {
                        Slider(value: store.binding(\.inkWidth), in: 2...12, step: 1).frame(width: 160)
                        // The stroke as the pen draws it on this display, so the preview is the true width.
                        InkPreview(color: BrandTokens.ink(store.settings), width: Self.previewWidth(store.settings))
                            .frame(width: 72, height: 28)
                    }
                }
            } header: { Text("Ink") } footer: {
                Text("One timer covers all ink. Each stroke restarts it.")
            }

            Section {
                LabeledContent("Appearance") {
                    SegmentedSwitch(options: [(AnnotateSettings.Appearance.system, "Automatic", nil, nil), (.light, "Light", nil, nil), (.dark, "Dark", nil, nil)],
                                    selection: store.binding(\.appearance))
                }
            } header: { Text("Window") } footer: {
                Text("Automatic follows the macOS appearance. The pen, bar and wheel stay dark.")
            }

            Section {
                LabeledContent {
                    Button("Show the guide") { state?.guide = Guide() }
                } label: {
                    Text("Guide")
                    Text("Five short cards about this window.")
                }
                LabeledContent {
                    Button("Show again") { Onboarding.show(from: .draw) }
                } label: {
                    Text("Onboarding")
                    Text("The first steps: the pen, the permissions and Drive.")
                }
                LabeledContent("Version") {
                    Text(AnnotateVersion.current).foregroundStyle(Palette.textSecondary).textSelection(.enabled)
                }
            }
        }
    }

    /// Adds the current value when it is not in the list, for example after `annotate settings set`.
    static func choices(_ list: [(String, Int)], current: Int, unit: String) -> [(String, Int)] {
        list.contains { $0.1 == current } ? list : list + [("\(current) \(unit)", current)]
    }
}

private struct InkSwatches: View {
    let store: SettingsStore
    let swatches: [String]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(swatches, id: \.self) { hex in
                let rgb = AnnotateSettings.rgb(fromHex: hex)!
                let selected = store.settings.inkColor == hex
                Button { store.update { $0.inkColor = hex } } label: {
                    Circle().fill(Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue))
                        .frame(width: 18, height: 18)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.9 : 0.15), lineWidth: selected ? 2 : 1)
                            .padding(selected ? -3 : 0))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hex)
            }
            ColorPicker("Custom", selection: customBinding, supportsOpacity: false).labelsHidden()
        }
    }

    private var customBinding: Binding<Color> {
        Binding(get: { BrandTokens.ink(store.settings) }, set: { color in
            guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
            store.update { $0.inkColor = AnnotateSettings.hex(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent) }
        })
    }
}

struct InkPreview: View {
    var color: Color
    var width: Double

    var body: some View {
        Canvas { context, size in
            var p = Path()
            p.move(to: CGPoint(x: 6, y: size.height * 0.7))
            p.addCurve(to: CGPoint(x: size.width - 6, y: size.height * 0.3),
                       control1: CGPoint(x: size.width * 0.35, y: -size.height * 0.1),
                       control2: CGPoint(x: size.width * 0.6, y: size.height * 1.1))
            let style = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
            context.stroke(p, with: .color(BrandTokens.halo), style: StrokeStyle(lineWidth: width + 4, lineCap: .round))
            context.stroke(p, with: .color(color), style: style)
        }
        .accessibilityHidden(true)
    }
}

// MARK: Recording

private struct RecordingPane: View {
    let store: SettingsStore
    private var speech: SpeechModelCenter { .shared }

    static let qualities: [(String, Int)] = [("720p", 1_280), ("1080p", 1_920), ("1440p", 2_560), ("4K", 3_840)]
    static let gaps: [(String, Int64)] = [("1.5 seconds", 1_500), ("2.5 seconds", 2_500), ("4 seconds", 4_000), ("6 seconds", 6_000)]
    static let locales = ["en-US", "en-GB", "es-ES", "es-MX", "fr-FR", "de-DE", "it-IT", "pt-BR", "nl-NL", "ja-JP", "ko-KR", "zh-CN"]

    var body: some View {
        Form {
            Section {
                Toggle(isOn: store.binding(\.recordSystemAudio)) {
                    Text("System audio")
                    Text("The meeting. Speaker “Others” in the transcript.")
                }
                Toggle(isOn: store.binding(\.recordMicrophone)) {
                    Text("Microphone")
                    Text("Your voice. Speaker “Me” in the transcript.")
                }
            } header: { Text("Audio") } footer: {
                Text("Use headphones. With speakers, the microphone records the meeting a second time.")
            }

            Section("Video") {
                ChoiceRow("Quality", selection: store.binding(\.maxLongEdgePx)) {
                    ForEach(Self.qualities, id: \.1) { Text($0.0).tag($0.1) }
                }
                ChoiceRow("Frame rate", selection: store.binding(\.framesPerSecond)) {
                    ForEach(AnnotateSettings.frameRates, id: \.self) { Text("\($0) fps").tag($0) }
                }
            }

            Section {
                ChoiceRow("Moment ends after a pause of", selection: store.binding(\.momentGapMs)) {
                    ForEach(gapChoices, id: \.1) { Text($0.0).tag($0.1) }
                }
                Toggle(isOn: store.binding(\.recordScreenContext)) {
                    Text("Save where each moment was")
                    Text("The app, the window title and the web page.")
                }
            } header: { Text("Moments") } footer: {
                Text("A moment is one burst of strokes. Annotate saves a screenshot at its end.")
            }

            transcript
        }
    }

    private var speechNote: String {
        let use = SpeechModelCopy.inUse(store.settings, center: speech) + " Both work on this Mac, and no audio leaves it."
        return speech.isReady ? "\(use) \(ParakeetModel.credit)" : use
    }

    private var transcript: some View {
        Section {
            Toggle("Transcribe after recording", isOn: store.binding(\.transcribeAfterRecording))
            ChoiceRow("Language", selection: localeBinding) {
                Text("System (\(Self.name(Locale.current.identifier)))").tag("system")
                Divider()
                ForEach(localeChoices, id: \.self) { Text(Self.name($0)).tag($0) }
            }
            .disabled(!store.settings.transcribeAfterRecording)
            if speech.canRun(locale: store.settings.transcriptLocale) {
                SpeechModelRow(center: speech)
                if speech.isReady {
                    ChoiceRow("Write transcripts with", selection: store.binding(\.speechEngine)) {
                        Text(ParakeetModel.name).tag(AnnotateSettings.SpeechEngine.parakeet)
                        Text("Apple's recognizer").tag(AnnotateSettings.SpeechEngine.apple)
                    }
                }
            }
        } header: { Text("Transcript") } footer: {
            Text(speechNote)
        }
        .whileShown { speech.refresh() }
    }

    private var gapChoices: [(String, Int64)] {
        let current = store.settings.momentGapMs
        return Self.gaps.contains { $0.1 == current } ? Self.gaps : Self.gaps + [("\(current) ms", current)]
    }

    private var localeChoices: [String] {
        guard let current = store.settings.transcriptLocale, !Self.locales.contains(current) else { return Self.locales }
        return Self.locales + [current]
    }

    private var localeBinding: Binding<String> {
        Binding(get: { store.settings.transcriptLocale ?? "system" },
                set: { value in try? store.set(.transcriptLocale, to: value) })
    }

    static func name(_ identifier: String) -> String {
        Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }
}

/// The speech model: download, progress, or ready with its size.
private struct SpeechModelRow: View {
    let center: SpeechModelCenter

    var body: some View {
        LabeledContent {
            switch center.state {
            case .downloading(let p):
                HStack(spacing: 12) {
                    DownloadBar(progress: p, total: center.downloadBytes).frame(width: 170)
                    Button("Cancel") { center.cancel() }
                }
            case .ready:
                HStack(spacing: 12) {
                    StateLabel(text: "Ready, \(SpeechModelCopy.megabytes(center.bytesOnDisk))", good: true)
                    Button("Remove") { center.remove() }.help("Deletes the model from this Mac. You can download it again.")
                }
            case .absent, .failed:
                Button(SpeechModelCopy.button(center)) { center.download() }
            }
        } label: {
            Text(ParakeetModel.name)
            Text(detail)
        }
    }

    private var detail: String {
        switch center.state {
        case .failed(let reason): return reason
        case .ready: return "Fewer errors in software names, and about 3 times faster."
        case .downloading: return "You can leave this page. The download goes on."
        case .absent:
            return "Fewer errors in software names, and about 3 times faster. One time, from \(ParakeetModel.source), into Annotate's folder."
        }
    }
}

// MARK: Meetings

private struct MeetingsPane: View {
    let store: SettingsStore

    var body: some View {
        Form {
            Section {
                ChoiceRow("When a call starts", selection: store.binding(\.meetingRecording)) {
                    Text("Do nothing").tag(MeetingRecordingPolicy.off)
                    Text("Offer to record").tag(MeetingRecordingPolicy.offer)
                    Text("Record automatically").tag(MeetingRecordingPolicy.auto)
                }
                Toggle(isOn: store.binding(\.meetingCalendarLookup)) {
                    Text("Read the calendar for title and invitees")
                    Text("The session takes the name of the meeting.")
                }
            } header: { Text("Google Meet") } footer: {
                Text("Automatic recording stops when the call ends.")
            }
            MeetingHandoffSection(store: store)
        }
    }
}

/// What Annotate does with the session when a call ends.
private struct MeetingHandoffSection: View {
    let store: SettingsStore

    var body: some View {
        Section {
            ChoiceRow("Share the session folder with", selection: store.binding(\.meetingShareWith)) {
                Text("Nobody").tag(MeetingSharePolicy.nobody)
                Text("Invitees in my domain").tag(MeetingSharePolicy.sameDomain)
                Text("All invitees").tag(MeetingSharePolicy.allInvitees)
            }
            Toggle(isOn: store.binding(\.meetingCalendarLink)) {
                Text("Add the record link to the calendar event")
                Text("Invitees find the recording in the event.")
            }
            if !usesGoogleSignIn { MeetingHandoffHint() }
        } header: { Text("When a call ends") } footer: {
            Text("Invitees get view access in Google Drive. Drive sends no email.")
        }
    }

    private var usesGoogleSignIn: Bool { store.settings.syncMode == .googleSignIn }
}

/// Sharing and the calendar link need the Google sign-in of Drive sync.
private struct MeetingHandoffHint: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(Palette.textSecondary)
            Text("These two need Google Drive (sign in).").foregroundStyle(Palette.textSecondary)
            Spacer()
            Button("Open Sessions & Drive") { SettingsWindow.show(.sync) }
        }
        .font(.callout)
    }
}

// MARK: Sessions and sync

private struct SessionsPane: View {
    let store: SettingsStore
    var state: SessionsState?

    static let shortChoices: [(String, Int)] = [("Never", 0), ("Shorter than 15 seconds", 15), ("Shorter than 30 seconds", 30),
                                                ("Shorter than 1 minute", 60), ("Shorter than 2 minutes", 120)]

    var body: some View {
        Form {
            names
            place
            drive
            StorageSection(store: store)
        }
        // Four cards, each with a note: the notes are behind a "?" beside each title.
        .environment(\.sectionNotes, .behindHelp)
    }

    private var shortest: Binding<Int> {
        Binding(get: { store.settings.hideShorterThanSeconds }, set: { (n: Int) in
            if let state { state.setHideShorterThan(n) } else { store.update { $0.hideShorterThanSeconds = n } }
        })
    }

    private var shortChoices: [(String, Int)] {
        GeneralPane.choices(Self.shortChoices, current: store.settings.hideShorterThanSeconds, unit: "seconds")
    }

    private var names: some View {
        Section {
            ChoiceRow("Hide short clips", selection: shortest) {
                ForEach(shortChoices, id: \.1) { Text($0.0).tag($0.1) }
            }
        } header: { Text("Library") } footer: { Text("Names, summaries and keywords are in Smart search.") }
    }

    private var place: some View {
        Section {
            // The folder and what the person can do with it, on one row: a button that stands
            // alone on a row of its own does not say what it opens.
            LabeledContent("Folder") {
                HStack(spacing: 8) {
                    Text(Self.abbreviated(store.settings.sessionsRootURL.path))
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle)
                        .help(store.settings.sessionsRootURL.path)
                        .place("sessions folder")
                    Button("Open in Finder", action: reveal).help("See your sessions as folders in Finder").place("open in Finder")
                    Button("Choose…", action: chooseFolder).help("Keep your sessions in another folder")
                }
            }
            if store.settings.sessionsRoot != nil {
                LabeledContent {
                    Button("Use the default folder") { store.update { $0.sessionsRoot = nil } }
                } label: {
                    Text("Folder of your choice")
                    Text("The default is \(Self.abbreviated(AnnotateSettings().sessionsRootURL.path)).")
                }
            }
        } header: { Text("Where sessions live") } footer: {
            Text("Each session is one folder in it: the recording, a screenshot for each moment, the transcript, and SESSION.md. Open in Finder shows them.")
        }
    }

    private var drive: some View {
        Section {
            ChoiceRow("Copy sessions to", selection: store.binding(\.syncMode)) {
                Text("Nowhere, keep them on this Mac").tag(AnnotateSettings.SyncMode.off)
                Text("Google Drive (sign in)").tag(AnnotateSettings.SyncMode.googleSignIn)
                Text("Google Drive for desktop folder").tag(AnnotateSettings.SyncMode.driveFolder)
            }
            syncDetail
        } header: { Text("Google Drive") } footer: {
            Text("Sessions stay on this Mac first. They upload after you stop recording.")
        }
    }

    @ViewBuilder private var syncDetail: some View {
        switch store.settings.syncMode {
        case .off:
            EmptyView()
        case .googleSignIn:
            GoogleAccountRow(store: store)
        case .driveFolder:
            LabeledContent("Folder") {
                if let folder = DriveFolderLocator.myDrive() {
                    Text(Self.abbreviated(folder.appendingPathComponent("Annotate").path))
                        .font(.system(.body, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                } else {
                    Text("Google Drive for desktop is not installed.").foregroundStyle(Palette.textSecondary)
                }
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.directoryURL = store.settings.sessionsRootURL
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.update { $0.sessionsRoot = url.path }
    }

    /// Opens the sessions folder in Finder, so that the person sees their sessions.
    private func reveal() {
        let url = store.settings.sessionsRootURL
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    static func abbreviated(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
}

/// What stays on this Mac when Drive holds a verified copy.
private struct StorageSection: View {
    let store: SettingsStore

    var body: some View {
        Section {
            ChoiceRow("Keep sessions on this Mac for", selection: store.binding(\.storageKeepDays)) {
                ForEach(choices, id: \.self) { days in
                    Text(Self.label(days)).tag(days)
                }
            }
            Toggle(isOn: store.binding(\.storageAutoOffload)) {
                Text("Move older recordings to Google Drive")
                Text("Big files of older sessions. They come back from Drive on demand.")
            }
        } header: { Text("Storage on this Mac") } footer: {
            Text(footer)
        }
        .disabled(syncIsOff)
    }

    private var syncIsOff: Bool { store.settings.syncMode == .off }

    /// The standard periods, and the current value when the CLI set another one.
    private var choices: [Int] {
        let current = store.settings.storageKeepDays
        return Self.periods.contains(current) ? Self.periods : (Self.periods + [current]).sorted()
    }

    static let periods: [Int] = [7, 14, 30, 90, 365]

    static func label(_ days: Int) -> String {
        switch days {
        case 7: return "1 week"
        case 14: return "2 weeks"
        case 365: return "1 year"
        default: return "\(days) days"
        }
    }

    private var footer: String {
        syncIsOff
            ? "With sync off, every file stays on this Mac."
            : "A file leaves this Mac only after Drive has a verified copy."
    }
}

/// The Google account of Drive sync: Connect, or the address and Sign Out.
private struct GoogleAccountRow: View {
    let store: SettingsStore
    @State private var available = GoogleConnect.isAvailable
    @State private var account: GoogleConnect.Account?
    @State private var busy = false
    @State private var problem: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            LabeledContent("Account") {
                HStack(spacing: 8) {
                    Text(status).foregroundStyle(Palette.textSecondary).lineLimit(1).truncationMode(.middle)
                    accountButton
                }
            }
            if let problem {
                Text(problem).font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
            } else if !available {
                Text(Self.noClient).font(.system(size: 12)).foregroundStyle(Palette.textSecondary).textSelection(.enabled)
            }
        }
        .whileShown { await reload() }
    }

    static let noClient: String = "This build has no Google client id. Use the Google Drive for desktop folder, "
        + "or run: annotate sync config --mode google --client-id ID --client-secret SECRET"

    @ViewBuilder private var accountButton: some View {
        if account != nil {
            Button("Sign out", action: signOut).disabled(busy)
        } else {
            Button(busy ? "Open sign-in again" : "Connect…", action: connect).disabled(!available)
        }
    }

    private var status: String {
        if let account { return account.email ?? "Connected" }
        return busy ? "Finish the sign-in in your browser." : "Not connected"
    }

    private func reload() async {
        available = GoogleConnect.isAvailable
        account = await GoogleConnect.account()
    }

    /// Each press opens the consent page again. Only the last attempt changes the row.
    private func connect() {
        attempt += 1
        let mine = attempt
        busy = true
        problem = nil
        let calendar = GoogleConnect.wantsCalendar(store.settings)
        Task { @MainActor in
            do {
                let result = try await GoogleConnect.signIn(calendar: calendar)
                guard mine == attempt else { return }
                account = result
                SettingsWindow.show(.sync)
            } catch {
                guard mine == attempt else { return }
                problem = "The sign-in did not finish. Try again."
            }
            busy = false
        }
    }

    private func signOut() {
        attempt += 1
        busy = true
        Task { @MainActor in
            await GoogleConnect.signOut()
            account = await GoogleConnect.account()
            busy = false
        }
    }
}

/// Finds `~/Library/CloudStorage/GoogleDrive-*/My Drive`.
@MainActor
enum DriveFolderLocator {
    /// Where macOS mounts cloud drives. Tests replace it.
    static var cloudStorage: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/CloudStorage")

    static func myDrive() -> URL? {
        let cloud = cloudStorage
        let entries = (try? FileManager.default.contentsOfDirectory(at: cloud, includingPropertiesForKeys: nil)) ?? []
        return entries
            .filter { $0.lastPathComponent.hasPrefix("GoogleDrive-") }
            .map { $0.appendingPathComponent("My Drive", isDirectory: true) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

// MARK: Permissions

private struct PermissionsPane: View {
    @State private var center = PermissionCenter.shared
    @State private var browsers = BrowserAutomation.shared

    var body: some View {
        Form {
            Section {
                PermissionRow(kind: .screenRecording, center: center)
                PermissionRow(kind: .microphone, center: center)
                SystemAudioRow(center: center)
            } header: { Text("Screen and sound") } footer: {
                Text(Self.footer)
            }
            Section {
                ForEach(browsers.installed) { browser in BrowserPermissionRow(browser: browser, automation: browsers) }
            } header: { Text("Web pages") } footer: {
                Text("Automation lets a moment save the address of the page in each browser.")
            }
            Section {
                HoverMenusRow()
            } header: { Text("Pen") }
        }
        .whileShown {
            // The page shows first. Asking macOS for the state takes longer than a frame.
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            center.beginWatching()
            browsers.refresh()
            // The task ends with the page, also when its window goes away.
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(600)) }
            center.endWatching()
        }
    }

    static let footer: String = "Drawing needs no permission. Recording needs Screen Recording. Your voice needs Microphone. "
        + "The sound of the call needs System Audio Recording. macOS does not tell Annotate if that one is on, "
        + "so click Check and play any sound. Annotate plays no sound."
}

/// System Audio Recording. macOS does not tell its state, so the row offers a check with a sound.
struct SystemAudioRow: View {
    let center: PermissionCenter

    private var state: SystemAudioState { center.systemAudio }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: PermissionKind.systemAudio.symbol).font(.title3).frame(width: 28).foregroundStyle(Palette.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(PermissionKind.systemAudio.title)
                Text(detail).font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            StateLabel(text: state.label, good: state == .heard)
            actionButton
        }
        
        .onPageHide { center.stopSystemAudioCheck() }
    }

    private var detail: String {
        state == .listening
            ? "Play any sound. The state changes when Annotate hears your Mac."
            : PermissionKind.systemAudio.purpose
    }

    @ViewBuilder private var actionButton: some View {
        switch state {
        case .unknown: Button("Check") { center.startSystemAudioCheck() }
        case .listening, .failed: Button("Open System Settings") { PermissionGuide.show(.system(.systemAudio)) }
        case .heard: EmptyView()
        }
    }
}

struct BrowserPermissionRow: View {
    let browser: BrowserAutomation.Browser
    let automation: BrowserAutomation

    var body: some View {
        let status = automation.status(browser)
        let granted = status == .granted
        HStack(spacing: 12) {
            Image(nsImage: automation.icon(browser)).resizable().frame(width: 24, height: 24)
            Text(browser.name)
            Spacer()
            StateLabel(text: status.label, good: granted)
            if status == .denied {
                Button("Open System Settings") { PermissionGuide.show(.browsers) }
            } else if !granted {
                Button("Allow") { Task { await automation.request([browser]) } }
            }
        }
        
    }
}

struct PermissionRow: View {
    let kind: PermissionKind
    let center: PermissionCenter

    var body: some View {
        let status = center.status(kind)
        HStack(spacing: 12) {
            Image(systemName: kind.symbol).font(.title3).frame(width: 28).foregroundStyle(Palette.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                Text(kind.purpose).font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            StateLabel(text: status.label, good: status == .granted)
            switch status {
            case .granted: EmptyView()
            case .needsRestart: Button("Restart Annotate") { center.relaunch() }
            case .notAsked: Button("Allow") { Task { await center.request(kind) } }
            case .denied: Button("Open System Settings") { Task { await center.request(kind) } }
            }
        }
        
    }
}

// MARK: Updates

/// Dev builds of the main line: the running build, the switch for automatic builds, "Check now".
private struct UpdatesSection: View {
    let updates: DevUpdates

    var body: some View {
        Section {
            LabeledContent("Running") {
                Text(updates.installedText).monospacedDigit().foregroundStyle(Palette.textSecondary).textSelection(.enabled)
            }
            Toggle(isOn: Binding(get: { updates.automatic }, set: { updates.setAutomatic($0) })) {
                Text("Build updates automatically")
                Text("While Annotate is open, it checks the main line every 2 minutes and builds new versions. Nothing installs without your click.")
            }
            .disabled(updates.stageScript == nil)
            if let offer = updates.offer {
                LabeledContent {
                    Button("Restart") { updates.install() }.buttonStyle(CoralButton(size: .small))
                } label: {
                    Text("Update ready")
                    Text(offer.summary)
                }
            } else {
                LabeledContent {
                    Button(updates.checking ? "Checking…" : "Check now") { updates.checkNow() }
                        .disabled(updates.checking || updates.stageScript == nil)
                } label: {
                    Text("Up to date")
                    if let line = updates.lastLog { Text(line).lineLimit(2) }
                }
            }
            if let problem = updates.problem {
                Text(problem).font(.system(size: 12)).foregroundStyle(Palette.coralText)
            }
        } header: { Text("Dev builds") } footer: {
            if updates.stageScript == nil {
                Text("Run scripts/dev/stage.sh once from your clone of Annotate. Then this switch works.")
            } else {
                Text("Builds come from the main line, signed with your Developer ID. The old copy is kept.")
            }
        }
        .onAppear { updates.refresh() }
    }
}

/// Menus that open on hover stay open when the pen starts. That needs Accessibility: see `PenTap`.
private struct HoverMenusRow: View {
    @State private var allowed = PenTap.isAllowed

    var body: some View {
        LabeledContent {
            if allowed {
                Text("On").foregroundStyle(Palette.textSecondary)
            } else {
                Button("Allow") { PenTap.askForPermission() }
            }
        } label: {
            Text("Keep hover menus open")
            Text("The pen starts without closing a menu that opens on hover. Needs Accessibility.")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            allowed = PenTap.isAllowed
        }
    }
}
