import AnnotateCore
import AVKit
import SwiftUI

/// The review of one session.
///
/// A fixed layout, so nothing scrolls out of reach: the header, the player
/// and the timeline stay put. Below them a tabbed panel holds the moments,
/// the summary and, in a narrow window, the transcript. In a wide window the
/// transcript is a column at the right.
struct ReviewView: View {
    @Bindable var model: ReviewModel
    let state: SessionsState
    @FocusState.Binding var transcriptSearchFocused: Bool
    @State private var tab: ReviewTab = .moments

    /// The detail width from which the transcript gets its own column.
    static let wideWidth: CGFloat = 780

    var body: some View {
        VStack(spacing: 0) {
            ReviewHeader(model: model, state: state)
            GeometryReader { g in
                let side = state.showTranscript && g.size.width >= Self.wideWidth
                HStack(spacing: 0) {
                    main(size: CGSize(width: side ? g.size.width - SessionsMetrics.transcriptWidth - 1 : g.size.width,
                                      height: g.size.height), side: side)
                    if side {
                        VDivider()
                        TranscriptPanel(model: model, searchFocused: $transcriptSearchFocused)
                            .frame(width: SessionsMetrics.transcriptWidth)
                    }
                }
                .onChange(of: side) { _, isSide in
                    if isSide && tab == .transcript { tab = .moments }
                }
                .onAppear { if !side && state.focus == .transcript { tab = .transcript } }
                .onChange(of: state.focus) { _, f in
                    if f == .transcript && !side { tab = .transcript }
                }
            }
        }
        .background(Palette.ground, ignoresSafeAreaEdges: [])
    }

    private func main(size: CGSize, side: Bool) -> some View {
        let inner = size.width - 32
        let playerHeight = max(140, min(inner * 10 / 16, (size.height - 24) * 0.48))
        let tabs: [ReviewTab] = side ? [.moments, .summary] : [.transcript, .moments, .summary]
        return VStack(alignment: .leading, spacing: 10) {
            PlayerArea(model: model, storage: state.storage)
                .frame(height: playerHeight)
            SpeakerTimeline(model: model)
            ReviewTabs(model: model, insights: state.insights, tabs: tabs, tab: $tab,
                       transcriptSearchFocused: $transcriptSearchFocused)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .frame(width: size.width, height: size.height, alignment: .top)
    }
}

enum ReviewTab: String, Hashable {
    case transcript = "Transcript", moments = "Moments", summary = "Summary"
}

/// The lower panel: a tab bar and the content of one tab.
struct ReviewTabs: View {
    @Bindable var model: ReviewModel
    let insights: InsightsWorker
    let tabs: [ReviewTab]
    @Binding var tab: ReviewTab
    var transcriptSearchFocused: FocusState<Bool>.Binding

    private var current: ReviewTab { tabs.contains(tab) ? tab : tabs[0] }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(tabs, id: \.self) { t in
                    TabButton(title: t.rawValue, count: count(t), selected: t == current) { tab = t }
                }
                Spacer(minLength: 0)
            }
            .padding(.bottom, 6)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.hairline).frame(height: 1) }
            Group {
                switch current {
                case .transcript:
                    TranscriptPanel(model: model, searchFocused: transcriptSearchFocused, inset: false)
                case .moments:
                    MomentGrid(model: model)
                case .summary:
                    SummaryPanel(model: model, insights: insights)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func count(_ t: ReviewTab) -> Int? {
        switch t {
        case .transcript: return model.review.transcript.isEmpty ? nil : model.review.transcript.count
        case .moments: return model.review.markers.count
        case .summary: return nil
        }
    }
}

struct TabButton: View {
    let title: String
    let count: Int?
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Palette.text : Palette.textSecondary)
                if let count {
                    Text("\(count)").font(.system(size: 11).monospacedDigit()).foregroundStyle(Palette.textTertiary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(selected ? Palette.raised : hover ? Palette.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: Header

/// Title and one line of facts at the left, the actions at the right.
struct ReviewHeader: View {
    let model: ReviewModel
    let state: SessionsState

    private var e: LibraryEntry { model.entry }

    var body: some View {
        HeaderRow {
            VStack(alignment: .leading, spacing: 2) {
                Text(e.displayTitle)
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
                    .lineLimit(1).truncationMode(.tail)
                    .textSelection(.enabled)
                facts
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            actions.fixedSize()
        }
    }

    private var facts: some View {
        HStack(spacing: 5) {
            Text(e.startedAt.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
            Text("·")
            Text(SessionsStyle.length(model.review.durationMs))
            if let provider = e.meetingProvider { Text("·"); Text(provider) }
            if !e.people.isEmpty {
                Text("·")
                PeopleStack(people: e.people, limit: 4, size: 14)
                Text(peopleLine)
            }
        }
        .font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
        .lineLimit(1)
    }

    private var peopleLine: String {
        let names = e.people.prefix(2).map { $0.name ?? $0.email ?? "?" }
        let rest = e.people.count - names.count
        return names.joined(separator: ", ") + (rest > 0 ? " +\(rest)" : "")
    }

    private var actions: some View {
        HStack(spacing: 2) {
            Image(systemName: SessionsStyle.syncSymbol(e.sync.state))
                .font(.system(size: 12))
                .foregroundStyle(e.sync.state == .failed ? Palette.coralText : Palette.textTertiary)
                .frame(width: 24)
                .help(SessionsStyle.syncLabel(e.sync))
            IconButton(symbol: state.library.isPinned(e.id) ? "pin.fill" : "pin",
                       help: state.library.isPinned(e.id) ? "Unpin" : "Pin to the sidebar",
                       active: state.library.isPinned(e.id)) { state.library.togglePin(e.id) }
            IconButton(symbol: "folder", help: "Show the session folder in Finder") { model.openInFinder() }
            IconButton(symbol: "arrow.up.forward.app", help: model.driveLink == nil
                       ? "Not in Drive yet" : "Open the session in Google Drive") { model.openInDrive() }
                .disabled(model.driveLink == nil)
            if model.reviewPage != nil {
                IconButton(symbol: "safari", help: "Open review.html in the browser") { model.openReviewPage() }
            }
            CopyButton(title: "Copy for agent",
                       help: "Copy the session as Markdown for an agent: moments, screenshots, transcript") { model.copyForAgent() }
                .padding(.leading, 4)
            IconButton(symbol: "sidebar.right", help: state.showTranscript ? "Hide the transcript column (⌥⌘T)"
                                                                            : "Show the transcript column (⌥⌘T)",
                       active: state.showTranscript) { state.showTranscript.toggle() }
                .padding(.leading, 2)
        }
    }
}

/// The one filled button of the header. Says "Copied" for a moment.
struct CopyButton: View {
    let title: String
    let help: String
    let action: () -> Void
    @State private var copied = false

    var body: some View {
        Button {
            action()
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
        } label: {
            Label(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "doc.on.clipboard")
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 10).frame(height: 26)
                .foregroundStyle(BrandTokens.onCoral)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Palette.coral))
        }
        .buttonStyle(PressStyle())
        .help(help)
        .accessibilityLabel(title)
    }
}

/// Scale 0.96 for 80 ms on press, as the brand motion tokens say.
struct PressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(enabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? BrandTokens.pressScale : 1)
            .animation(.easeOut(duration: BrandTokens.pressDuration), value: configuration.isPressed)
    }
}

// MARK: Player

struct PlayerArea: View {
    let model: ReviewModel
    let storage: StorageModel

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.well)
            if let player = model.player {
                PlayerView(player: player)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else if let off = model.offloadedRecording {
                InDrivePlaceholder(model: model, storage: storage, path: off.path, size: off.size)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "video.slash").font(.system(size: 26))
                    Text("No recording on this Mac").font(.system(size: 13, weight: .semibold))
                    Text("Moments and words still line up on the timeline.").font(.system(size: 12))
                }
                .foregroundStyle(Color.white.opacity(0.6))
            }
        }
        .aspectRatio(16 / 10, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottomTrailing) {
            if model.player != nil { RateMenu(model: model).padding(10) }
        }
    }
}

struct RateMenu: View {
    let model: ReviewModel

    var body: some View {
        Menu {
            ForEach(ReviewModel.rates, id: \.self) { r in
                Button("\(Self.text(r))×") { model.setRate(r) }
            }
        } label: {
            Text("\(Self.text(model.rate))×").font(.system(size: 12, weight: .semibold, design: .monospaced))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 8).frame(height: 24)
        .background(Capsule().fill(.black.opacity(0.55)))
        .help("Playback speed")
    }

    static func text(_ r: Float) -> String {
        r == r.rounded() ? String(Int(r)) : String(format: "%g", r)
    }
}

/// AVKit's player view with the floating controls of macOS.
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = .floating
        v.showsFullScreenToggleButton = true
        v.videoGravity = .resizeAspect
        return v
    }

    func updateNSView(_ v: AVPlayerView, context: Context) {
        if v.player !== player { v.player = player }
    }
}

// MARK: Timeline

/// One lane for each speaker, a marker for each moment, and the playhead.
/// Click or drag to seek. Hover over a marker to see its screenshot.
struct SpeakerTimeline: View {
    let model: ReviewModel
    @State private var hoverMs: Int64?
    @State private var hoverMarker: String?

    private let laneHeight: CGFloat = 10
    private let labelWidth: CGFloat = 78

    var body: some View {
        let review = model.review
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                Color.clear.frame(width: labelWidth, height: 16)
                GeometryReader { g in
                    ZStack(alignment: .topLeading) {
                        ForEach(review.markers) { m in
                            MarkerDot(marker: m, hovered: hoverMarker == m.id)
                                .position(x: x(m.positionMs, g.size.width), y: 8)
                                .onHover { hoverMarker = $0 ? m.id : (hoverMarker == m.id ? nil : hoverMarker) }
                                .onTapGesture { model.seek(toMs: m.positionMs) }
                                .popover(isPresented: Binding(get: { hoverMarker == m.id }, set: { if !$0 { hoverMarker = nil } }),
                                         arrowEdge: .top) {
                                    MarkerPreview(marker: m)
                                }
                        }
                    }
                }
                .frame(height: 16)
            }
            ForEach([Speaker.me, .others], id: \.self) { speaker in
                HStack(spacing: 0) {
                    HStack(spacing: 4) {
                        Circle().fill(SessionsStyle.color(speaker)).frame(width: 6, height: 6)
                        Text(SessionReview.label(speaker)).foregroundStyle(Palette.textSecondary)
                        Text(share(speaker)).foregroundStyle(Palette.textTertiary).monospacedDigit()
                    }
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: labelWidth, alignment: .leading)
                    .help("Talk time")
                    Canvas { ctx, size in
                        ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 3), with: .color(SessionsStyle.lane))
                        let color = SessionsStyle.color(speaker)
                        for span in review.lanes[speaker] ?? [] {
                            let x0 = x(span.startMs, size.width), x1 = x(span.endMs, size.width)
                            ctx.fill(Path(roundedRect: CGRect(x: x0, y: 0, width: max(2, x1 - x0), height: size.height), cornerRadius: 2),
                                     with: .color(color))
                        }
                    }
                    .frame(height: laneHeight)
                }
            }
            HStack(spacing: 0) {
                Color.clear.frame(width: labelWidth, height: 1)
                HStack {
                    Text(SessionsStyle.clock(model.currentMs))
                    Spacer()
                    if let hoverMs { Text(SessionsStyle.clock(hoverMs)).foregroundStyle(Palette.textSecondary) }
                    Spacer()
                    Text(SessionsStyle.clock(review.durationMs))
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Palette.textTertiary)
            }
        }
        .overlay(alignment: .topLeading) {
            GeometryReader { g in
                let width = g.size.width - labelWidth
                let px = labelWidth + x(model.currentMs, width)
                ZStack(alignment: .topLeading) {
                    // The seek surface over the lanes.
                    Color.clear.contentShape(Rectangle())
                        .frame(width: width, height: laneHeight * 2 + 6 + 6)
                        .offset(x: labelWidth, y: 22)
                        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                            model.seek(toMs: ms(v.location.x, width))
                        })
                        .onContinuousHover { phase in
                            if case .active(let p) = phase { hoverMs = ms(p.x, width) } else { hoverMs = nil }
                        }
                    Rectangle().fill(BrandTokens.coral).frame(width: 2, height: laneHeight * 2 + 26)
                        .offset(x: px - 1, y: 16)
                        .allowsHitTesting(false)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.surface))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Speaker timeline")
    }

    private func share(_ speaker: Speaker) -> String {
        let share = model.review.talkShare
        guard !share.isEmpty else { return "" }
        return "\(Int(((share[speaker] ?? 0) * 100).rounded()))%"
    }

    private func x(_ ms: Int64, _ width: CGFloat) -> CGFloat {
        CGFloat(Double(ms) / Double(max(model.review.durationMs, 1))) * width
    }

    private func ms(_ x: CGFloat, _ width: CGFloat) -> Int64 {
        Int64((Double(min(max(0, x), width)) / Double(max(width, 1))) * Double(model.review.durationMs))
    }
}

struct MarkerDot: View {
    let marker: SessionReview.Marker
    let hovered: Bool

    var body: some View {
        Text("\(marker.number)")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(BrandTokens.onCoral)
            .frame(width: 16, height: 16)
            .background(Circle().fill(hovered ? Palette.coralText : BrandTokens.coral))
            .scaleEffect(hovered ? 1.15 : 1)
            .animation(.easeOut(duration: 0.08), value: hovered)
            .help("Moment \(marker.number) at \(SessionsStyle.clock(marker.positionMs))")
    }
}

struct MarkerPreview: View {
    let marker: SessionReview.Marker

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Thumbnail(url: marker.screenshot).frame(width: 280, height: 175)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            Text("Moment \(marker.number) · \(SessionsStyle.clock(marker.positionMs))")
                .font(.system(size: 12, weight: .semibold))
            if let line = marker.saidAround.last {
                Text("\(SessionReview.label(line.speaker)): \(line.text)").font(.system(size: 11)).lineLimit(2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(width: 300)
    }
}

// MARK: Moments

/// Every moment as a small card, in rows that fill the width.
struct MomentGrid: View {
    let model: ReviewModel

    var body: some View {
        if model.review.markers.isEmpty {
            EmptyMessage(symbol: "scribble", title: "No ink in this session",
                         detail: "Draw during a recording. Each burst of ink becomes a moment.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 156, maximum: 240), spacing: 10)], spacing: 10) {
                    ForEach(model.review.markers) { m in
                        MomentCard(marker: m, active: abs(model.currentMs - m.positionMs) < 1_500,
                                   onSeek: { model.seek(toMs: m.positionMs) },
                                   onCopy: { model.copyMoment(m) })
                    }
                }
                .padding(.vertical, 10)
            }
            .scrollIndicators(.automatic)
        }
    }
}

struct MomentCard: View {
    let marker: SessionReview.Marker
    let active: Bool
    let onSeek: () -> Void
    let onCopy: () -> Void
    @State private var hover = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Thumbnail(url: marker.screenshot)
                .aspectRatio(16 / 10, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(alignment: .topLeading) {
                    Text("\(marker.number)")
                        .font(.system(size: 10, weight: .bold)).foregroundStyle(BrandTokens.onCoral)
                        .frame(width: 18, height: 18).background(Circle().fill(Palette.coral))
                        .padding(5)
                }
                .overlay(alignment: .topTrailing) {
                    if hover {
                        Button {
                            onCopy()
                            copied = true
                            Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
                        } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.clipboard")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: 22, height: 22)
                                .background(Circle().fill(.black.opacity(0.6)))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(PressStyle())
                        .padding(5)
                        .help("Copy this moment for an agent")
                    }
                }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(SessionsStyle.clock(marker.positionMs)).font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(active ? Palette.coralText : Palette.text)
                Text(marker.saidAround.last?.text ?? SessionMarkdown.describeInk(marker.moment.strokes))
                    .font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hover || active ? Palette.raised : Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(active ? Palette.coral.opacity(0.8) : Palette.hairline, lineWidth: active ? 1.5 : 1))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: onSeek)
        .help(marker.saidAround.last.map { "\(SessionReview.label($0.speaker)): \($0.text)" } ?? "Moment \(marker.number)")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Moment \(marker.number) at \(SessionsStyle.clock(marker.positionMs))")
    }
}

// MARK: Summary

/// What Claude Code wrote about the session, the chapters, and where the files are.
struct SummaryPanel: View {
    let model: ReviewModel
    let insights: InsightsWorker

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let ins = model.entry.insights {
                    InsightsBlock(insights: ins, onRedo: insights.model == .off ? nil : { insights.redo(model.entry) })
                    if !ins.chapters.isEmpty { ChapterList(model: model, chapters: ins.chapters) }
                } else {
                    Label(insights.model == .off ? "Turn on Smart search at the bottom of the sidebar for a summary, topics and chapters."
                                                 : "The summary comes after the transcript.",
                          systemImage: "sparkles")
                        .font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                }
                facts
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 6) {
            fact("Sync", SessionsStyle.syncLabel(model.entry.sync), symbol: SessionsStyle.syncSymbol(model.entry.sync.state))
            fact("Talk time", talk, symbol: "waveform")
            fact("Folder", model.review.folder.lastPathComponent, symbol: "folder")
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.surface))
    }

    private var talk: String {
        let share = model.review.talkShare
        guard !share.isEmpty else { return "No transcript yet" }
        return [Speaker.me, .others].map { "\(SessionReview.label($0)) \(Int(((share[$0] ?? 0) * 100).rounded()))%" }
            .joined(separator: " · ")
    }

    private func fact(_ name: String, _ value: String, symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).frame(width: 16).foregroundStyle(Palette.textTertiary)
            Text(name).foregroundStyle(Palette.textTertiary).frame(width: 70, alignment: .leading)
            Text(value).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
        .font(.system(size: 12))
    }
}

/// The chapters as rows. Click to seek.
struct ChapterList: View {
    let model: ReviewModel
    let chapters: [SessionInsights.Chapter]

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Chapters").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textTertiary)
                .padding(.bottom, 4)
            ForEach(Array(chapters.enumerated()), id: \.offset) { i, c in
                let active = model.currentMs >= c.offsetMs && (i + 1 == chapters.count || model.currentMs < chapters[i + 1].offsetMs)
                Button { model.seek(toMs: c.offsetMs) } label: {
                    HStack(spacing: 10) {
                        Text(SessionsStyle.clock(c.offsetMs)).font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(active ? Palette.coralText : Palette.textTertiary)
                            .frame(width: 44, alignment: .trailing)
                        Text(c.title).font(.system(size: 12, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? Palette.text : Palette.textSecondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6).frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 6).fill(active ? Palette.selection : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: Transcript

/// The transcript with its search. A column in a wide window, a tab in a narrow one.
struct TranscriptPanel: View {
    @Bindable var model: ReviewModel
    var searchFocused: FocusState<Bool>.Binding
    /// True for the column: padding and its own background.
    var inset = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                SearchField(text: $model.transcriptQuery, prompt: "Search the transcript", focused: searchFocused) {
                    model.nextMatch()
                }
                if !model.transcriptQuery.isEmpty {
                    Text(model.matches.isEmpty ? "0" : "\(model.matches.count)")
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(Palette.textTertiary)
                    IconButton(symbol: "chevron.up", help: "Previous match") { model.nextMatch(backward: true) }
                        .disabled(model.matches.isEmpty)
                    IconButton(symbol: "chevron.down", help: "Next match (Return)") { model.nextMatch() }
                        .disabled(model.matches.isEmpty)
                }
            }
            .padding(.horizontal, inset ? 12 : 0)
            .padding(.vertical, inset ? 10 : 8)
            if model.review.transcript.isEmpty {
                EmptyMessage(symbol: "text.quote", title: "No transcript yet",
                             detail: "Annotate transcribes on this Mac after the recording stops.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                lines
            }
        }
        .background(inset ? Palette.list : .clear, ignoresSafeAreaEdges: [])
    }

    private var lines: some View {
        let matchSet = Set(model.matches)
        let words = model.transcriptQuery.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let transcript = model.review.transcript
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(transcript.enumerated()), id: \.offset) { i, seg in
                        TranscriptLine(segment: seg, showSpeaker: i == 0 || transcript[i - 1].speaker != seg.speaker,
                                       active: i == model.activeLine, match: matchSet.contains(i), words: words)
                            .id(i)
                            .onTapGesture { model.seek(toMs: seg.offsetMs) }
                    }
                }
                .padding(.horizontal, inset ? 6 : 0)
                .padding(.bottom, 16)
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { model.follow = false }
            }
            .onChange(of: model.activeLine) { _, line in
                guard model.follow, let line else { return }
                withAnimation(BrandTokens.easeOut) { proxy.scrollTo(line, anchor: .center) }
            }
            .onChange(of: model.matches) { _, matches in
                if let first = matches.first { proxy.scrollTo(first, anchor: .center) }
            }
            .onAppear { if let line = model.activeLine { proxy.scrollTo(line, anchor: .center) } }
            .overlay(alignment: .bottom) {
                if !model.follow && model.isPlaying {
                    Button {
                        model.follow = true
                        if let line = model.activeLine { proxy.scrollTo(line, anchor: .center) }
                    } label: {
                        Label("Follow playback", systemImage: "arrow.down.to.line")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12).frame(height: 28)
                            .background(Capsule().fill(Palette.raised))
                            .overlay(Capsule().strokeBorder(Palette.stroke))
                            .foregroundStyle(Palette.text)
                    }
                    .buttonStyle(PressStyle())
                    .padding(12)
                }
            }
        }
    }
}

/// One line: the time, the speaker when it changes, the words.
struct TranscriptLine: View {
    let segment: TranscriptSegment
    var showSpeaker = true
    let active: Bool
    let match: Bool
    let words: [String]
    @State private var hover = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(SessionsStyle.clock(segment.offsetMs))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(active ? Palette.coralText : Palette.textTertiary)
                .frame(width: 38, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                if showSpeaker {
                    Text(SessionReview.label(segment.speaker))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SessionsStyle.color(segment.speaker))
                }
                Text(highlighted)
                    .font(.system(size: 12.5))
                    .foregroundStyle(active ? Palette.text : Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(.top, showSpeaker ? 7 : 2)
        .padding(.bottom, 2)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(active ? Palette.selection : hover ? Palette.hover : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    private var highlighted: AttributedString {
        var s = AttributedString(segment.text)
        guard match else { return s }
        let text = segment.text
        for w in words where !w.isEmpty {
            var from = text.startIndex
            while let r = text.range(of: w, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
                if let lo = AttributedString.Index(r.lowerBound, within: s), let hi = AttributedString.Index(r.upperBound, within: s) {
                    s[lo..<hi].backgroundColor = Palette.highlight
                    s[lo..<hi].foregroundColor = Palette.text
                }
                from = r.upperBound
            }
        }
        return s
    }
}

/// The summary, topics, tags and action items that Claude Code made.
struct InsightsBlock: View {
    let insights: SessionInsights
    let onRedo: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let summary = insights.summary {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "sparkles").font(.system(size: 11)).foregroundStyle(Palette.coralText)
                    Text(summary).font(.system(size: 13)).foregroundStyle(Palette.text)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let onRedo {
                        Button(action: onRedo) { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.plain).foregroundStyle(Palette.textTertiary)
                            .help("Make the insights again with \(insights.model)")
                    }
                }
            }
            if !insights.topics.isEmpty || !insights.tags.isEmpty {
                HStack(spacing: 6) {
                    ForEach(insights.topics.prefix(4), id: \.self) { Chip(text: $0, strong: true) }
                    ForEach(insights.tags.prefix(5), id: \.self) { Chip(text: "#" + $0, strong: false) }
                }
            }
            if !insights.actionItems.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Follow-ups").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textTertiary)
                    ForEach(insights.actionItems, id: \.self) { item in
                        Label(item, systemImage: "circle").font(.system(size: 12)).foregroundStyle(Palette.text)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }
}

struct Chip: View {
    let text: String
    let strong: Bool

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: strong ? .semibold : .regular))
            .foregroundStyle(strong ? Palette.text : Palette.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, 8).frame(height: 22)
            .background(Capsule().fill(strong ? Palette.raised : Palette.surface))
            .overlay(Capsule().strokeBorder(Palette.hairline))
    }
}

/// The recording is in Drive only: download it, or play it from Drive.
struct InDrivePlaceholder: View {
    let model: ReviewModel
    let storage: StorageModel
    let path: String
    let size: Int64

    var body: some View {
        let id = model.entry.id
        VStack(spacing: 10) {
            Image(systemName: "icloud").font(.system(size: 28)).foregroundStyle(Color.white.opacity(0.8))
            Text("The recording is in Drive").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
            Text("Moved off this Mac to save \(StorageModel.bytes(size)). Moments, words and screenshots stay here.")
                .font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.65)).multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            if let p = storage.busy[id], p >= 0 {
                HStack(spacing: 8) {
                    ProgressView(value: p).frame(width: 180)
                    Button("Stop") { storage.cancelDownload(id) }.buttonStyle(QuietSmallButton())
                }
            } else {
                HStack(spacing: 8) {
                    Button { storage.download(id: id, folder: model.review.folder, title: model.entry.displayTitle) } label: {
                        Label("Download \(StorageModel.bytes(size))", systemImage: "icloud.and.arrow.down")
                    }
                    .buttonStyle(CoralSmallButton())
                    if let link = storage.streamLink(folder: model.review.folder, path: path) {
                        Button { NSWorkspace.shared.open(link) } label: { Label("Play from Drive", systemImage: "play.circle") }
                            .buttonStyle(QuietSmallButton())
                    }
                }
            }
        }
        .padding(20)
    }
}
