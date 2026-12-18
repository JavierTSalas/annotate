import AnnotateCore
import AVKit
import SwiftUI

/// One session over the whole window: the recording at the left, and the summary,
/// the transcript and the moments at the right. In a narrow window the panel goes below.
struct ReviewView: View {
    @Bindable var model: ReviewModel
    let state: SessionsState
    @FocusState.Binding var transcriptSearchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The width from which the side panel gets its own column.
    static let wideWidth: CGFloat = 900

    var body: some View {
        VStack(spacing: 0) {
            ReviewHeader(model: model, state: state)
            GeometryReader { g in
                let wide = Self.beside(g.size, guide: showsGuide, panel: state.showTranscript)
                if wide {
                    HStack(spacing: 0) {
                        if state.showTranscript {
                            // The guide stands at the top of the side panel, so the stage keeps its width.
                            stage(g.size.height)
                            VDivider()
                            VStack(spacing: 0) {
                                panel
                                if showsGuide {
                                    // Below the tabs, not over them: as tall as the card, up to a share of the height.
                                    Rectangle().fill(Palette.hairline).frame(height: 1)
                                    CappedHeight(cap: g.size.height * Self.guideShare) {
                                        guide.padding(AgentGuideCard.gap)
                                    }
                                }
                            }
                            .frame(width: SessionsMetrics.panelWidth)
                        } else {
                            stageRow(g.size.height)
                        }
                    }
                } else {
                    VStack(spacing: 0) {
                        if state.showTranscript {
                            let height = g.size.height * Self.stageShare(g.size.height, guide: showsGuide)
                            stage(height).frame(height: height)
                            Rectangle().fill(Palette.hairline).frame(height: 1)
                            // The guide stands beside the side panel, below the stage, so the stage keeps the full width.
                            HStack(alignment: .top, spacing: 0) {
                                panel
                                if showsGuide {
                                    VDivider()
                                    guide.padding(AgentGuideCard.gap)
                                        .frame(maxHeight: .infinity, alignment: .top)
                                }
                            }
                        } else {
                            stageRow(g.size.height)
                        }
                    }
                }
            }
            .animation(BrandTokens.stepChange(reduceMotion: reduceMotion), value: showsGuide)
        }
        .background(Palette.ground, ignoresSafeAreaEdges: [])
        .onAppear { if state.focus == .transcript { model.tab = .transcript } }
        .onChange(of: state.focus) { _, f in if f == .transcript { model.tab = .transcript } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Session: \(model.entry.displayTitle)")
    }

    /// The least height of the side panel below the recording: its tabs and some lines of their page.
    static let panelMinHeight: CGFloat = 260
    /// The least width of the recording beside the side panel.
    static let stageMinWidth: CGFloat = 400

    /// True when the side panel stands beside the recording: always in a wide window, and in a
    /// low one too, where the panel below the recording would keep the room of one line.
    /// With no side panel the guide stands beside the stage, so it needs the room of its own column.
    static func beside(_ size: CGSize, guide: Bool, panel: Bool) -> Bool {
        if size.width >= wideWidth + (guide && !panel ? AgentGuideCard.columnWidth : 0) { return true }
        guard panel else { return false }
        return panelHeightBelow(size.height, guide: guide) < panelMinHeight && size.width - SessionsMetrics.panelWidth >= stageMinWidth
    }

    /// The height that the side panel gets below the recording.
    static func panelHeightBelow(_ height: CGFloat, guide: Bool) -> CGFloat { height * (1 - stageShare(height, guide: guide)) }

    /// The share of the height for the recording when the side panel is below it. A low window
    /// gives it more: the title, the controls and the timeline take the same room in each window.
    static func stageShare(_ height: CGFloat, guide: Bool) -> CGFloat { guide ? 0.62 : height < 620 ? 0.66 : 0.6 }

    /// Below this height the recording needs the room of the speaker rows.
    static let lowStage: CGFloat = 520

    private func stage(_ height: CGFloat) -> some View {
        ReviewStage(model: model, state: state, low: height < Self.lowStage)
    }

    private var showsGuide: Bool { model.entry.isDemo == true && state.demo.showGuide }

    /// The share of the height that the guide may take at the top of the side panel. It scrolls
    /// when it needs more, so the Work tab below it stays in view.
    static let guideShare: CGFloat = 0.58

    /// The agent guide on the demo. It never lies over the stage: it has a place of its own in
    /// the layout, so the title and the drawing stay in view.
    @ViewBuilder private var guide: some View {
        if showsGuide {
            AgentGuideCard(state: state).transition(.opacity)
        }
    }

    /// The stage, and with no side panel the guide in a column at its right.
    private func stageRow(_ height: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 0) {
            stage(height)
            if showsGuide {
                guide
                    .padding(.top, 18).padding(.bottom, 18).padding(.trailing, AgentGuideCard.gap)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
    }

    private var panel: some View {
        ReviewPanel(model: model, state: state, transcriptSearchFocused: $transcriptSearchFocused)
            .place("session panel")
    }
}

// MARK: Header

struct ReviewHeader: View {
    let model: ReviewModel
    let state: SessionsState

    private var e: LibraryEntry { model.entry }

    var body: some View {
        HeaderRow {
            Color.clear.frame(width: SessionsMetrics.windowButtons - 16, height: 1)
            Button { state.closeSession() } label: { Label("Library", systemImage: "chevron.left") }
                .buttonStyle(QuietButton())
                .help("Back to the library (Esc)")
            IconButton(symbol: "chevron.up", help: "Newer session (⌘↑)") { state.step(-1) }
                .disabled(state.library.neighbour(of: e.id, by: -1) == nil)
            IconButton(symbol: "chevron.down", help: "Older session (⌘↓)") { state.step(1) }
                .disabled(state.library.neighbour(of: e.id, by: 1) == nil)
            Spacer(minLength: 8)
            AgentHeaderItems(model: model, state: state)
            SyncMark(sync: e.sync)
            IconButton(symbol: state.library.isPinned(e.id) ? "pin.fill" : "pin", help: state.library.isPinned(e.id) ? "Unpin" : "Pin",
                       active: state.library.isPinned(e.id)) { state.library.togglePin(e.id) }
            IconButton(symbol: "sidebar.right", help: state.showTranscript ? "Hide the side panel (⌥⌘T)" : "Show the side panel (⌥⌘T)",
                       active: state.showTranscript) { state.showTranscript.toggle() }
            ShareButton(entry: e) { state.sheet = .agents }.padding(.leading, 6)
        }
    }
}

struct SyncMark: View {
    let sync: LibrarySync

    var body: some View {
        Image(systemName: SessionsStyle.syncSymbol(sync.state)).font(.system(size: 13))
            .foregroundStyle(sync.state == .failed ? Palette.coralText : Palette.textTertiary)
            .frame(width: 28, height: 28)
            .help(SessionsStyle.syncLabel(sync))
            .accessibilityLabel(SessionsStyle.syncLabel(sync))
    }
}

/// The name of the session. A click edits it. A spark marks a name that Annotate wrote.
struct EditableTitle: View {
    let entry: LibraryEntry
    let onRename: (String) -> Void
    @State private var editing = false
    @State private var draft = ""
    @State private var hover = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if editing {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain).font(BrandTokens.title)
                    .focused($focused)
                    .onSubmit(save)
                    .onExitCommand { editing = false }
                    .onChange(of: focused) { _, on in if !on && editing { save() } }
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.field))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.coral, lineWidth: 2))
                    .padding(.leading, -8)
                    .onAppear { focused = true }
            } else {
                Button {
                    draft = entry.displayTitle
                    editing = true
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(entry.displayTitle).font(BrandTokens.title).tracking(-22 * 0.015)
                            .foregroundStyle(Palette.text).lineLimit(2).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "pencil").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.textTertiary)
                            .opacity(hover ? 1 : 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hover = $0 }
                .help(entry.titleSource.explanation.map { "\($0). Click to rename." } ?? "Click to rename")
                .accessibilityLabel("\(entry.displayTitle). \(entry.titleSource.explanation ?? "")")
                .accessibilityHint("Renames the session")
            }
        }
        .foregroundStyle(Palette.text)
    }

    private func save() {
        guard editing else { return }
        editing = false
        if draft.trimmingCharacters(in: .whitespaces) != entry.displayTitle { onRename(draft) }
    }
}

// MARK: Stage

/// The left side: name, picture or recording, controls and timeline.
struct ReviewStage: View {
    @Bindable var model: ReviewModel
    let state: SessionsState
    /// Little height: less air and no speaker rows, so that the recording stays large.
    var low = false

    private var review: SessionReview { model.review }
    private var hasTimeline: Bool { model.player != nil || (!review.transcript.isEmpty || review.markers.count > 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: low ? 10 : 14) {
            VStack(alignment: .leading, spacing: low ? 2 : 5) {
                EditableTitle(entry: model.entry) { state.rename(model.entry, to: $0) }.id(model.entry.id)
                SessionFacts(entry: model.entry, durationMs: review.durationMs)
            }
            picture.fills()
            if hasTimeline {
                VStack(spacing: low ? 6 : 10) {
                    if model.player != nil { PlaybackBar(model: model, state: state) }
                    SpeakerTimeline(model: model, low: low)
                }
            }
        }
        .padding(.horizontal, 24).padding(.vertical, low ? 12 : 18)
    }

    @ViewBuilder private var picture: some View {
        if model.player != nil {
            PlayerArea(model: model, storage: state.storage)
        } else if !review.markers.isEmpty {
            MomentStage(model: model).id(model.entry.id)
        } else if let off = model.offloadedRecording {
            DriveCard(model: model, storage: state.storage, size: off.size)
        } else {
            EmptyMessage(symbol: "waveform", title: review.transcript.isEmpty ? "Nothing was captured" : "Words only",
                         detail: review.transcript.isEmpty ? "This session has no recording, no words and no drawing."
                                                           : "This session has a transcript and no recording.")
        }
    }
}

/// Time, length, people: one quiet line.
struct SessionFacts: View {
    let entry: LibraryEntry
    var durationMs: Int64?

    /// How much the line says. A narrow recording takes the first form that fits, so no word is cut.
    enum Form: String, CaseIterable {
        /// "Thursday, December 17 at 4:08 PM", and the names of the people.
        case long
        /// "Dec 17, 4:08 PM", and the names.
        case short
        /// The short date, and the faces without the names. The names are in the tooltip.
        case faces
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Form.allCases, id: \.self) { line($0) }
        }
        .font(.system(size: 13)).foregroundStyle(Palette.textSecondary).lineLimit(1)
        .help(entry.people.map(\.shortLabel).joined(separator: ", "))
    }

    static func date(_ stamp: UTCStamp, _ form: Form) -> String {
        form == .long ? stamp.date.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute())
                      : stamp.date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }

    private func line(_ form: Form) -> some View {
        HStack(spacing: 6) {
            Text(Self.date(entry.startedAt, form))
            if let ms = entry.durationMs ?? durationMs, ms > 999 { Text("·"); Text(SessionsStyle.length(ms)) }
            if let provider = entry.meetingProvider { Text("·"); Text(provider) }
            if !entry.people.isEmpty {
                Text("·")
                PeopleStack(people: entry.people, limit: 4, size: 18)
                if form != .faces { Text(Self.names(entry.people)) }
            }
        }
        .place("session facts: \(form.rawValue)")
    }

    static func names(_ people: [LibraryPerson], limit: Int = 3) -> String {
        let names = people.prefix(limit).map(\.shortLabel)
        let rest = people.count - names.count
        return names.joined(separator: ", ") + (rest > 0 ? " +\(rest)" : "")
    }
}

/// The player in the shape of the recording, with its first picture under it until it draws.
struct PlayerArea: View {
    let model: ReviewModel
    let storage: StorageModel
    /// The session whose first frame is there. The player view stays from one session to the next.
    @State private var readyId: String?
    private var ready: Bool { readyId == model.entry.id }

    private var ratio: CGFloat {
        guard let r = model.review.recording, let w = r.widthPx, let h = r.heightPx, w > 0, h > 0 else { return 16 / 10 }
        return CGFloat(w) / CGFloat(h)
    }

    var body: some View {
        ZStack {
            Rectangle().fill(Palette.well)
            if !ready, let poster = PosterStore.shared.cached(model.entry) {
                Image(nsImage: poster).resizable().aspectRatio(contentMode: .fit)
            }
            if let player = model.player { PlayerView(player: player) { readyId = model.entry.id } }
        }
        .overlay(alignment: .bottom) {
            if let text = model.caption {
                Text(text).font(.system(size: 17, weight: .medium)).foregroundStyle(.white)
                    .multilineTextAlignment(.center).lineLimit(3)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.black.opacity(0.72)))
                    .padding(.horizontal, 32).padding(.bottom, 18)
            }
        }
        .overlay(alignment: .top) { if let problem = model.problem { notice(problem) } }
        .contentShape(Rectangle())
        .onTapGesture { model.togglePlay() }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline))
        .aspectRatio(ratio, contentMode: .fit)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording")
    }

    private func notice(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "icloud.slash")
            Text(text).font(.system(size: 12.5, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            if model.isStreaming {
                Button("Download") { storage.download(id: model.entry.id, folder: model.review.folder, title: model.entry.displayTitle) }
                    .buttonStyle(QuietButton())
            }
        }
        .foregroundStyle(.white).padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black.opacity(0.75)))
        .padding(12)
    }
}

/// AVKit's player view without its own controls: the bar below has them.
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    let onReady: () -> Void

    @MainActor final class Coordinator {
        var watch: NSKeyValueObservation?
        var onReady: () -> Void = {}
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = .none
        v.videoGravity = .resizeAspect
        // Clear until the first frame, so that the picture under it shows and nothing flashes.
        v.wantsLayer = true
        v.layer?.backgroundColor = .clear
        let coordinator = context.coordinator
        coordinator.onReady = onReady
        coordinator.watch = v.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak coordinator] view, _ in
            Task { @MainActor in if view.isReadyForDisplay { coordinator?.onReady() } }
        }
        return v
    }

    func updateNSView(_ v: AVPlayerView, context: Context) {
        context.coordinator.onReady = onReady
        if v.player !== player { v.player = player }
    }

    /// The watch ends before the view goes. AVKit throws when its layer goes away watched.
    static func dismantleNSView(_ v: AVPlayerView, coordinator: Coordinator) {
        coordinator.watch?.invalidate()
        coordinator.watch = nil
        v.player = nil
    }
}

/// A session with drawings and no recording: the drawing, large.
struct MomentStage: View {
    @Bindable var model: ReviewModel

    var body: some View {
        let markers = model.review.markers
        let marker = markers[min(model.shownMoment, markers.count - 1)]
        VStack(spacing: 10) {
            BigScreenshot(url: marker.screenshot)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("Moment \(marker.number): \(SessionsStyle.drawing(marker.moment.strokes))")
            HStack(spacing: 8) {
                IconButton(symbol: "chevron.left", help: "Previous moment") { step(-1) }.disabled(model.shownMoment == 0)
                Text("Moment \(marker.number) of \(markers.count)").font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(Palette.text)
                IconButton(symbol: "chevron.right", help: "Next moment") { step(1) }.disabled(model.shownMoment >= markers.count - 1)
            }
            .opacity(markers.count > 1 ? 1 : 0)
        }
    }

    private func step(_ d: Int) {
        let markers = model.review.markers
        model.show(markers[min(max(0, model.shownMoment + d), markers.count - 1)])
    }
}

/// A screenshot that keeps its shape.
struct BigScreenshot: View {
    let url: URL?
    @State private var image: NSImage?

    var body: some View {
        Group {
            // The small copy is there at once. The sharp one takes its place.
            if let image = image ?? url.flatMap({ ThumbnailCache.shared.cached($0, large: true) ?? ThumbnailCache.shared.cached($0) }) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline))
            } else {
                Color.clear
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            image = ThumbnailCache.shared.cached(url, large: true)
            image = await ThumbnailCache.shared.image(url, large: true)
        }
    }
}

/// The recording is in Drive and cannot stream, for example with no sign-in.
struct DriveCard: View {
    let model: ReviewModel
    let storage: StorageModel
    let size: Int64

    var body: some View {
        let id = model.entry.id
        VStack(spacing: 14) {
            Image(systemName: "icloud").font(.system(size: 30, weight: .light)).foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
            VStack(spacing: 5) {
                Text("The recording is in Google Drive").font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text)
                Text("The words and the moments stay on this Mac.").font(.system(size: 13)).foregroundStyle(Palette.textSecondary)
            }
            if let p = storage.busy[id], p >= 0 {
                HStack(spacing: 10) {
                    ProgressView(value: p).frame(width: 200).accessibilityLabel("Download")
                    Button("Stop") { storage.cancelDownload(id) }.buttonStyle(QuietButton())
                }
            } else {
                HStack(spacing: 8) {
                    Button("Download \(StorageModel.bytes(size))") { storage.download(id: id, folder: model.review.folder, title: model.entry.displayTitle) }
                        .buttonStyle(CoralButton(size: .large))
                    if let file = model.offloadedRecording?.path, let link = storage.streamLink(folder: model.review.folder, path: file) {
                        Button("Play in Drive") { NSWorkspace.shared.open(link) }.buttonStyle(QuietButton(size: .large))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline))
        .aspectRatio(16 / 10, contentMode: .fit)
    }
}

// MARK: Controls

struct PlaybackBar: View {
    @Bindable var model: ReviewModel
    let state: SessionsState

    var body: some View {
        HStack(spacing: 4) {
            IconButton(symbol: "gobackward.10", help: "Back 10 seconds (J)") { model.skip(byMs: -10_000) }
            Button { model.togglePlay() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Palette.ground).frame(width: 34, height: 34).background(Circle().fill(Palette.text))
                    .overlay { if model.isBuffering && model.isPlaying { BufferRing() } }
            }
            .buttonStyle(PressStyle())
            .help(model.isPlaying ? "Pause (Space)" : "Play (Space)").accessibilityLabel(model.isPlaying ? "Pause" : "Play")
            IconButton(symbol: "goforward.10", help: "Forward 10 seconds") { model.skip(byMs: 10_000) }
            PlaybackClock(model: model).padding(.leading, 8)
            Spacer()
            if !model.review.transcript.isEmpty {
                IconButton(symbol: model.showCaptions ? "captions.bubble.fill" : "captions.bubble", help: "Captions (C)",
                           active: model.showCaptions) { model.showCaptions.toggle() }
            }
            IconButton(symbol: model.isMuted ? "speaker.slash.fill" : "speaker.wave.2", help: model.isMuted ? "Sound on (M)" : "Mute (M)",
                       active: model.isMuted) { model.isMuted.toggle() }
            Menu {
                ForEach(ReviewModel.rates, id: \.self) { r in
                    Button { model.setRate(r) } label: {
                        if r == model.rate { Label("\(Self.text(r))×", systemImage: "checkmark") } else { Text("\(Self.text(r))×") }
                    }
                }
            } label: {
                Text("\(Self.text(model.rate))×").font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.textSecondary)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().frame(width: 44, height: 30)
            .help("Playback speed").accessibilityLabel("Playback speed, \(Self.text(model.rate)) times")
        }
    }

    static func text(_ r: Float) -> String { r == r.rounded() ? String(Int(r)) : String(format: "%g", r) }
}

/// A thin ring around Play while Drive sends the next part. It waits a moment, so a short wait shows nothing.
private struct BufferRing: View {
    @State private var shown = false
    @State private var turn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle().trim(from: 0, to: 0.3).stroke(Palette.coral, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .rotationEffect(.degrees(turn ? 360 : 0)).padding(-3).opacity(shown ? 1 : 0)
            .task {
                try? await Task.sleep(for: .milliseconds(350))
                shown = true
                if !reduceMotion { withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { turn = true } }
            }
    }
}

/// The clock is its own view, so that ten ticks a second redraw two numbers and nothing else.
private struct PlaybackClock: View {
    let model: ReviewModel

    var body: some View {
        HStack(spacing: 5) {
            Text(SessionsStyle.clock(model.currentMs)).foregroundStyle(Palette.text)
            Text("/").foregroundStyle(Palette.textTertiary)
            Text(SessionsStyle.clock(model.review.durationMs)).foregroundStyle(Palette.textSecondary)
        }
        .font(.system(size: 13, weight: .medium).monospacedDigit())
        .accessibilityElement(children: .combine)
    }
}

// MARK: Timeline

/// Moments, the playhead, and who spoke when. Click or drag to seek.
/// In a low stage the speaker rows go away: the moments and the playhead stay.
struct SpeakerTimeline: View {
    let model: ReviewModel
    var low = false
    @State private var hoverMs: Int64?
    @State private var hoverMarker: String?

    private let lane: CGFloat = 8
    private var hasLanes: Bool { !low && !model.review.transcript.isEmpty }
    private var labelWidth: CGFloat { hasLanes ? 132 : 0 }

    var body: some View {
        let review = model.review
        VStack(spacing: 7) {
            if !review.markers.isEmpty { markers }
            track
            if hasLanes {
                ForEach([Speaker.me, .others], id: \.self) { s in
                    HStack(spacing: 0) {
                        label(s)
                        LaneCanvas(spans: review.lanes[s] ?? [], durationMs: review.durationMs, color: SessionsStyle.color(s)).frame(height: lane)
                    }
                }
            }
        }
        .overlay(alignment: .topLeading) { seekSurface }
        .padding(.horizontal, 14).padding(.vertical, low ? 8 : 12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Timeline")
    }

    private var markers: some View {
        GeometryReader { g in
            let width = g.size.width - labelWidth
            ForEach(model.review.markers) { m in
                MarkerDot(marker: m, hovered: hoverMarker == m.id) { model.show(m) }
                    .position(x: labelWidth + min(max(9, x(m.positionMs, width)), width - 9), y: 9)
                    .onHover { hoverMarker = $0 ? m.id : (hoverMarker == m.id ? nil : hoverMarker) }
                    .popover(isPresented: Binding(get: { hoverMarker == m.id }, set: { if !$0 { hoverMarker = nil } }), arrowEdge: .top) {
                        MarkerPreview(marker: m, names: model.entry.speakers)
                    }
            }
        }
        .frame(height: 18)
        .zIndex(1)
    }

    private var track: some View {
        HStack(spacing: 0) {
            if hasLanes {
                Text(hoverMs.map(SessionsStyle.clock) ?? "").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Palette.textTertiary)
                    .frame(width: labelWidth, alignment: .leading)
            }
            PlayTrack(model: model, hoverMs: hoverMs)
        }
        .frame(height: 14)
    }

    private func label(_ s: Speaker) -> some View {
        HStack(spacing: 6) {
            Circle().fill(SessionsStyle.color(s)).frame(width: 7, height: 7)
            Text(model.speaker(s)).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.tail)
            Text(share(s)).foregroundStyle(Palette.textTertiary).monospacedDigit().fixedSize()
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.trailing, 10)
        .frame(width: labelWidth, alignment: .leading)
        .help("\(model.speaker(s)): \(share(s)) of the talk time")
        .accessibilityElement(children: .combine)
    }

    private var seekSurface: some View {
        GeometryReader { g in
            let width = g.size.width - labelWidth
            let top: CGFloat = model.review.markers.isEmpty ? 0 : 25
            Color.clear.contentShape(Rectangle())
                .frame(width: width, height: max(14, g.size.height - top)).offset(x: labelWidth, y: top)
                .gesture(DragGesture(minimumDistance: 0).onChanged { model.seek(toMs: ms($0.location.x, width)) })
                .onContinuousHover { phase in
                    if case .active(let p) = phase { hoverMs = ms(p.x, width) } else { hoverMs = nil }
                }
        }
    }

    private func share(_ speaker: Speaker) -> String {
        let share = model.review.talkShare
        return share.isEmpty ? "" : "\(Int(((share[speaker] ?? 0) * 100).rounded()))%"
    }

    private func x(_ ms: Int64, _ width: CGFloat) -> CGFloat {
        let whole = Double(max(model.review.durationMs, 1))
        let share: Double = Double(ms) / whole
        return CGFloat(share) * width
    }
    private func ms(_ x: CGFloat, _ width: CGFloat) -> Int64 {
        let inside: CGFloat = min(max(0, x), width)
        let share = Double(inside / max(width, 1))
        return Int64(share * Double(model.review.durationMs))
    }
}

/// The talk spans of one speaker. It draws once: nothing in it changes during playback.
private struct LaneCanvas: View, Equatable {
    let spans: [SessionReview.TalkSpan]
    let durationMs: Int64
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 3), with: .color(Palette.lane))
            for span in spans {
                let x0 = CGFloat(Double(span.startMs) / Double(max(durationMs, 1))) * size.width
                let x1 = CGFloat(Double(span.endMs) / Double(max(durationMs, 1))) * size.width
                ctx.fill(Path(roundedRect: CGRect(x: x0, y: 0, width: max(2, x1 - x0), height: size.height), cornerRadius: 2), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The bar with the playhead.
private struct PlayTrack: View {
    let model: ReviewModel
    let hoverMs: Int64?

    var body: some View {
        GeometryReader { g in
            let total = Double(max(model.review.durationMs, 1))
            let at = CGFloat(Double(model.currentMs) / total) * g.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.lane).frame(height: 5)
                if let hoverMs { Capsule().fill(Palette.lane).frame(width: CGFloat(Double(hoverMs) / total) * g.size.width, height: 5) }
                Capsule().fill(Palette.coral).frame(width: max(5, at), height: 5)
                Circle().fill(Palette.coral).frame(width: 12, height: 12).shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                    .offset(x: min(max(0, at - 6), g.size.width - 12))
            }
            .frame(maxHeight: .infinity)
        }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(SessionsStyle.clock(model.currentMs)) of \(SessionsStyle.clock(model.review.durationMs))")
        .accessibilityAdjustableAction { model.skip(byMs: $0 == .increment ? 5_000 : -5_000) }
    }
}

struct MarkerDot: View {
    let marker: SessionReview.Marker
    let hovered: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("\(marker.number)").font(.system(size: 10, weight: .bold)).foregroundStyle(BrandTokens.onCoral)
                .frame(width: 18, height: 18)
                .background(Circle().fill(hovered ? BrandTokens.coralHover : BrandTokens.coral))
                .scaleEffect(hovered ? 1.12 : 1).animation(.easeOut(duration: 0.08), value: hovered)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Moment \(marker.number) at \(SessionsStyle.clock(marker.positionMs))")
    }
}

struct MarkerPreview: View {
    let marker: SessionReview.Marker
    var names = SpeakerNames()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Thumbnail(url: marker.screenshot).frame(width: 300, height: 188).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text("Moment \(marker.number) · \(SessionsStyle.clock(marker.positionMs))").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.text)
            if let line = marker.saidAround.last {
                Text("\(names[line.speaker]): \(line.text)").font(.system(size: 12)).lineLimit(3).foregroundStyle(Palette.textSecondary)
            }
        }
        .padding(12).frame(width: 324)
    }
}

// MARK: Side panel

struct ReviewPanel: View {
    @Bindable var model: ReviewModel
    let state: SessionsState
    var transcriptSearchFocused: FocusState<Bool>.Binding

    var body: some View {
        VStack(spacing: 0) {
            SegmentedSwitch(options: model.tabs.map { ($0, $0.rawValue, nil, count($0)) }, selection: $model.tab)
                .padding(.vertical, 12)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            Group {
                switch model.tab {
                case .work: WorkPanel(model: model.work, review: model, state: state)
                case .summary: SummaryPanel(model: model, state: state)
                case .transcript: TranscriptPanel(model: model, searchFocused: transcriptSearchFocused)
                case .moments: MomentGrid(model: model)
                }
            }
            // Each session starts at the top of its own panel, with no search in it.
            .id(model.entry.id)
            .fills(alignment: .top)
        }
        .background(Palette.sidebar, ignoresSafeAreaEdges: [])
    }

    private func count(_ t: ReviewTab) -> Int? {
        t == .moments && !model.review.markers.isEmpty ? model.review.markers.count : nil
    }
}

/// What the session was about, what to do next, who was there, and where the files are.
struct SummaryPanel: View {
    let model: ReviewModel
    let state: SessionsState

    private var e: LibraryEntry { model.entry }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                summary
                let followUps = model.work.followUps(of: e.insights)
                if !followUps.isEmpty {
                    FollowUps(items: followUps, fresh: model.work.fresh) { model.work.setFollowUp($0, to: $0.isSettled ? .open : .done) }
                }
                if let chapters = e.insights?.chapters, !chapters.isEmpty { ChapterList(model: model, chapters: chapters) }
                if !e.people.isEmpty { PeopleCard(entry: e) }
                if let screens = e.screens, !screens.isEmpty { OnScreen(screens: screens) }
                details
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var summary: some View {
        let ins = e.insights
        VStack(alignment: .leading, spacing: 12) {
            if let text = ins?.summary {
                Text(text).font(.system(size: 14)).lineSpacing(3).foregroundStyle(Palette.text)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } else {
                missing
            }
            let topics = ins?.topics.prefix(4) ?? [], tags = ins?.tags.prefix(5) ?? []
            if !topics.isEmpty || !tags.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(Array(topics), id: \.self) { t in
                        Button { state.closeSession(); state.show(scope: .topic(t)) } label: { Chip(text: t, strong: true) }
                            .buttonStyle(PressStyle()).help("Show sessions about \(t)")
                    }
                    ForEach(Array(tags), id: \.self) { Chip(text: "#" + $0, strong: false) }
                }
            }
        }
    }

    @ViewBuilder private var missing: some View {
        let writing = state.insights.current == e.id
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "text.alignleft").foregroundStyle(Palette.coralText).frame(width: 18)
            VStack(alignment: .leading, spacing: 8) {
                Text(writing ? "Writing the summary…"
                     : state.insights.model == .off ? "Annotate can write a name and a summary for each session."
                     : e.hasTranscript ? state.insights.reason(e)
                     : e.hasRecording ? "The summary comes after the transcript." : "No words, so there is no summary.")
                    .font(.system(size: 13)).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                if state.insights.model == .off, !writing {
                    Button("Turn on") { state.insights.setModel(.device) }.buttonStyle(QuietButton())
                }
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Details")
            Card(padding: 12) {
                VStack(alignment: .leading, spacing: 9) {
                    fact("calendar", e.startedAt.date.formatted(date: .complete, time: .shortened))
                    if let ms = e.durationMs { fact("clock", SessionsStyle.length(ms)) }
                    fact(SessionsStyle.syncSymbol(e.sync.state), SessionsStyle.syncLabel(e.sync))
                    HStack(spacing: 4) {
                        fact("folder", e.folder.lastPathComponent)
                        Spacer(minLength: 0)
                        IconButton(symbol: "doc.on.doc", help: "Copy file path (⌥⌘C)") { SessionActions.copyPath(e); state.say("Copied the file path") }
                        IconButton(symbol: "macwindow", help: "Show in Finder") { SessionActions.showInFinder(e) }
                    }
                }
            }
            if let ins = e.insights {
                HStack(spacing: 6) {
                    Text(ins.writtenBy)
                    Button("Write again") { state.writeAgain(e) }.buttonStyle(.plain).foregroundStyle(Palette.coralText)
                }
                .font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary)
            }
        }
    }

    private func fact(_ symbol: String, _ value: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(Palette.textTertiary).frame(width: 16)
            Text(value).font(.system(size: 12.5)).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled).help(value)
        }
    }
}

/// Who was invited, what they answered, and the event.
struct PeopleCard: View {
    let entry: LibraryEntry

    private var invite: String? {
        guard let start = entry.scheduledStart else { return nil }
        let from: String = start.date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        guard let end = entry.scheduledEnd else { return "Invite: " + from }
        let to: String = end.date.formatted(date: .omitted, time: .shortened)
        return "Invite: \(from) – \(to)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(entry.people.count == 1 ? "With" : "People")
            Card(padding: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    PeopleRows(people: entry.people)
                    if let invite {
                        Rectangle().fill(Palette.hairline).frame(height: 1)
                        HStack(spacing: 9) {
                            Image(systemName: "calendar").font(.system(size: 12)).foregroundStyle(Palette.textTertiary).frame(width: 22)
                            Text(invite).font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary)
                        }
                    }
                }
            }
        }
    }
}

struct PeopleRows: View {
    let people: [LibraryPerson]
    var limit = 12

    var body: some View {
        ForEach(Array(people.prefix(limit).enumerated()), id: \.offset) { _, p in
            HStack(spacing: 9) {
                PersonAvatar(person: p, size: 22)
                VStack(alignment: .leading, spacing: 0) {
                    Text(p.shortLabel).font(.system(size: 13)).foregroundStyle(Palette.text).lineLimit(1)
                    if let email = p.email, email != p.shortLabel {
                        Text(email).font(.system(size: 11)).foregroundStyle(Palette.textTertiary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 4)
                if let a = Self.answer(p) { Text(a).font(.system(size: 11.5)).foregroundStyle(Palette.textSecondary) }
            }
            .accessibilityElement(children: .combine)
        }
        if people.count > limit { Text("and \(people.count - limit) more").font(.system(size: 12)).foregroundStyle(Palette.textSecondary) }
    }

    static func answer(_ p: LibraryPerson) -> String? {
        if p.organizer { return "Organizer" }
        switch p.response {
        case "accepted": return "Accepted"
        case "declined": return "Declined"
        case "tentative": return "Maybe"
        case "needsAction": return "No answer"
        default: return nil
        }
    }
}

/// The windows and pages that were on screen.
struct OnScreen: View {
    let screens: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("On screen")
            FlowLayout(spacing: 6) { ForEach(screens.prefix(8), id: \.self) { Chip(text: String($0.prefix(44)), strong: false).help($0) } }
        }
    }
}

/// The chapters as rows. Click to seek.
struct ChapterList: View {
    let model: ReviewModel
    let chapters: [SessionInsights.Chapter]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionTitle("Chapters").padding(.bottom, 4)
            ForEach(Array(chapters.enumerated()), id: \.offset) { i, c in
                let active = model.currentMs >= c.offsetMs && (i + 1 == chapters.count || model.currentMs < chapters[i + 1].offsetMs)
                Button { model.seek(toMs: c.offsetMs) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(SessionsStyle.clock(c.offsetMs)).font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(active ? Palette.coralText : Palette.textTertiary).frame(width: 42, alignment: .trailing)
                        Text(c.title).font(.system(size: 13, weight: active ? .semibold : .regular)).foregroundStyle(Palette.text)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(active ? Palette.selection : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
            }
        }
    }
}

// MARK: Moments

/// Every moment as a card, in rows that fill the width.
struct MomentGrid: View {
    let model: ReviewModel

    var body: some View {
        if model.review.markers.isEmpty {
            EmptyMessage(symbol: "scribble.variable", title: "No moments", detail: "Draw on the screen while you record. Each drawing is saved here with what was said.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 156, maximum: 260), spacing: 12)], spacing: 12) {
                    ForEach(model.review.markers) { m in
                        MomentCard(marker: m, names: model.entry.speakers, active: abs(model.currentMs - m.positionMs) < 1_500,
                                   onSeek: { model.show(m) }, onCopy: { model.copyMoment(m) })
                    }
                }
                .padding(16)
            }
        }
    }
}

struct MomentCard: View {
    let marker: SessionReview.Marker
    var names = SpeakerNames()
    let active: Bool
    let onSeek: () -> Void
    let onCopy: () -> Void
    @State private var hover = false
    @State private var copied = false

    var body: some View {
        Button(action: onSeek) {
            VStack(alignment: .leading, spacing: 7) {
                Thumbnail(url: marker.screenshot).aspectRatio(16 / 10, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(alignment: .topLeading) {
                        Text("\(marker.number)").font(.system(size: 11, weight: .bold)).foregroundStyle(BrandTokens.onCoral)
                            .frame(width: 20, height: 20).background(Circle().fill(Palette.coral)).padding(6)
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(SessionsStyle.clock(marker.positionMs)).font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(active ? Palette.coralText : Palette.text)
                    Text(marker.saidAround.last?.text ?? SessionsStyle.drawing(marker.moment.strokes))
                        .font(.system(size: 12)).foregroundStyle(Palette.textSecondary).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                }
                .padding(.horizontal, 4).padding(.bottom, 3)
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hover ? Palette.raised : Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(active ? Palette.coral : Palette.hairline, lineWidth: active ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .overlay(alignment: .topTrailing) {
            if hover || copied {
                Button {
                    onCopy()
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 24, height: 24).background(Circle().fill(.black.opacity(0.65)))
                }
                .buttonStyle(PressStyle()).padding(12)
                .help("Copy this moment for an agent").accessibilityLabel("Copy moment \(marker.number)")
            }
        }
        .onHover { hover = $0 }
        .help(marker.saidAround.last.map { "\(names[$0.speaker]): \($0.text)" } ?? "Moment \(marker.number)")
        .accessibilityLabel("Moment \(marker.number) at \(SessionsStyle.clock(marker.positionMs)). \(marker.saidAround.last?.text ?? "")")
        .contextMenu { Button("Copy for an AI Agent", action: onCopy) }
    }
}

// MARK: Transcript

struct TranscriptPanel: View {
    @Bindable var model: ReviewModel
    var searchFocused: FocusState<Bool>.Binding

    var body: some View {
        if model.review.transcript.isEmpty {
            EmptyMessage(symbol: "text.quote", title: "No transcript",
                         detail: model.entry.hasRecording ? "Annotate writes the words down on this Mac after the recording stops. Silence gives no words."
                                                          : "This session has no recording.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    SearchField(text: $model.transcriptQuery, prompt: "Find in this transcript", focused: searchFocused) { model.nextMatch() }
                    if !model.transcriptQuery.isEmpty {
                        Text("\(model.matches.count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(Palette.textSecondary)
                            .padding(.leading, 4).accessibilityLabel("\(model.matches.count) matches")
                        IconButton(symbol: "chevron.up", help: "Previous match") { model.nextMatch(backward: true) }.disabled(model.matches.isEmpty)
                        IconButton(symbol: "chevron.down", help: "Next match (Return)") { model.nextMatch() }.disabled(model.matches.isEmpty)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                lines
            }
        }
    }

    private var lines: some View {
        let matchSet = Set(model.matches)
        let words = model.transcriptQuery.split(whereSeparator: \.isWhitespace).map(String.init)
        let transcript = model.review.transcript, names = model.entry.speakers
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(transcript.enumerated()), id: \.offset) { i, seg in
                        TranscriptLine(segment: seg, speaker: i == 0 || transcript[i - 1].speaker != seg.speaker ? names[seg.speaker] : nil,
                                       active: i == model.activeLine, words: matchSet.contains(i) ? words : []) { model.seek(toMs: seg.offsetMs) }
                            .id(i)
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 20)
            }
            .onScrollPhaseChange { _, phase in if phase == .interacting { model.follow = false } }
            .onChange(of: model.activeLine) { _, line in
                guard model.follow, let line else { return }
                withAnimation(BrandTokens.easeOut) { proxy.scrollTo(line, anchor: .center) }
            }
            .onChange(of: model.matches) { _, matches in if let first = matches.first { proxy.scrollTo(first, anchor: .center) } }
            .onAppear { if let line = model.activeLine { proxy.scrollTo(line, anchor: .center) } }
            .overlay(alignment: .bottom) {
                if !model.follow && model.isPlaying {
                    Button {
                        model.follow = true
                        if let line = model.activeLine { proxy.scrollTo(line, anchor: .center) }
                    } label: { Label("Follow playback", systemImage: "arrow.down.to.line") }
                    .buttonStyle(QuietButton()).padding(12)
                }
            }
        }
    }
}

/// One line: the speaker when it changes, the time, the words. A click plays from there.
struct TranscriptLine: View {
    let segment: TranscriptSegment
    /// The name to show. Nil when the same person goes on.
    let speaker: String?
    let active: Bool
    let words: [String]
    let onSeek: () -> Void
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let speaker {
                Text(speaker).font(.system(size: 12, weight: .semibold)).foregroundStyle(SessionsStyle.color(segment.speaker)).padding(.leading, 48)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(SessionsStyle.clock(segment.offsetMs)).font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(active ? Palette.coralText : Palette.textTertiary).frame(width: 40, alignment: .trailing)
                Text(Highlighter.mark(segment.text, words: words)).font(.system(size: 13.5)).lineSpacing(2)
                    .foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4).padding(.trailing, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(active ? Palette.selection : hover ? Palette.hover : .clear))
        }
        .padding(.top, speaker == nil ? 0 : 10)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: onSeek)
        .contextMenu {
            Button("Copy Line") { copyToClipboard(segment.text) }
            Button("Play From Here", action: onSeek)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(speaker.map { $0 + ", " } ?? "")\(segment.text)")
        .accessibilityValue(SessionsStyle.clock(segment.offsetMs))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onSeek)
    }
}
