import AnnotateCore
import AVKit
import SwiftUI

/// The review of one session: header, video, speaker timeline, moments, transcript.
struct ReviewView: View {
    @Bindable var model: ReviewModel
    let insights: InsightsWorker
    let storage: StorageModel
    @FocusState.Binding var transcriptSearchFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ReviewHeader(model: model, insights: insights)
                PlayerArea(model: model, storage: storage)
                SpeakerTimeline(model: model)
                if let chapters = model.entry.insights?.chapters, !chapters.isEmpty {
                    ChapterStrip(model: model, chapters: chapters)
                }
                MomentStrip(model: model)
            }
            .padding(20)
            }
            .scrollIndicators(.automatic)
            .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Rectangle().fill(BrandTokens.hairline).frame(width: 1)
            TranscriptPanel(model: model, searchFocused: $transcriptSearchFocused)
                .frame(minWidth: 300, idealWidth: 360, maxWidth: 440)
        }
        .background(BrandTokens.ground)
    }
}

// MARK: Header

struct ReviewHeader: View {
    let model: ReviewModel
    let insights: InsightsWorker

    private var e: LibraryEntry { model.entry }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(e.displayTitle)
                    .font(BrandTokens.title).foregroundStyle(BrandTokens.text)
                    .lineLimit(2).textSelection(.enabled)
                    .layoutPriority(1)
                Spacer(minLength: 8)
                actions.fixedSize()
            }
            HStack(spacing: 6) {
                Text(e.startedAt.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                Text("·")
                Text(SessionsStyle.length(model.review.durationMs))
                if let provider = e.meetingProvider { Text("·"); Text(provider) }
                Text("·")
                Label(SessionsStyle.syncLabel(e.sync), systemImage: SessionsStyle.syncSymbol(e.sync.state))
                    .lineLimit(1)
            }
            .font(.system(size: 12)).foregroundStyle(BrandTokens.textSecondary)
            .lineLimit(1)
            HStack(spacing: 16) {
                if !e.people.isEmpty {
                    HStack(spacing: 8) {
                        PeopleStack(people: e.people, limit: 6, size: 24)
                        Text(peopleLine).font(.system(size: 12)).foregroundStyle(BrandTokens.textSecondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                TalkShareBar(share: model.review.talkShare).frame(width: 220)
            }
            if let ins = e.insights {
                InsightsBlock(insights: ins, onRedo: insights.model == .off ? nil : { insights.redo(e) })
            }
        }
    }

    private var peopleLine: String {
        let names = e.people.prefix(3).map { $0.name ?? $0.email ?? "?" }
        let rest = e.people.count - names.count
        return names.joined(separator: ", ") + (rest > 0 ? " and \(rest) more" : "")
    }

    private var actions: some View {
        HStack(spacing: 6) {
            HeaderButton(title: "", symbol: "folder", help: "Show the session folder in Finder") { model.openInFinder() }
            HeaderButton(title: "", symbol: "arrow.up.forward.app", help: model.driveLink == nil
                         ? "Not in Drive yet" : "Open the session in Google Drive") { model.openInDrive() }
                .disabled(model.driveLink == nil)
            if model.reviewPage != nil {
                HeaderButton(title: "", symbol: "safari", help: "Open review.html in the browser") { model.openReviewPage() }
            }
            HeaderButton(title: "Copy for agent", symbol: "doc.on.clipboard", help: "Copy the session as Markdown for an agent: moments, screenshots, transcript",
                         prominent: true) { model.copyForAgent() }
        }
    }
}

struct HeaderButton: View {
    let title: String
    let symbol: String
    let help: String
    var prominent = false
    let action: () -> Void
    @State private var copied = false

    var body: some View {
        Button {
            action()
            if prominent {
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
            }
        } label: {
            Group {
                if title.isEmpty && !copied {
                    Image(systemName: symbol).frame(width: 14)
                } else {
                    Label(copied ? "Copied" : title, systemImage: copied ? "checkmark" : symbol)
                }
            }
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 10).frame(height: 28)
                .foregroundStyle(prominent ? BrandTokens.onCoral : BrandTokens.text)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(prominent ? BrandTokens.coral : BrandTokens.surface))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(prominent ? .clear : Color.white.opacity(0.12)))
        }
        .buttonStyle(PressStyle())
        .help(help)
        .accessibilityLabel(title.isEmpty ? help : title)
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

struct TalkShareBar: View {
    let share: [Speaker: Double]

    var body: some View {
        let me = share[.me] ?? 0
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                legend(.me, me)
                Spacer()
                legend(.others, share[.others] ?? 0)
            }
            GeometryReader { g in
                HStack(spacing: 2) {
                    if share.isEmpty {
                        Capsule().fill(SessionsStyle.lane)
                    } else {
                        Capsule().fill(SessionsStyle.me).frame(width: max(2, (g.size.width - 2) * me))
                        Capsule().fill(SessionsStyle.others)
                    }
                }
            }
            .frame(height: 5)
        }
        .help(share.isEmpty ? "No transcript yet" : "Talk time")
    }

    private func legend(_ s: Speaker, _ v: Double) -> some View {
        HStack(spacing: 4) {
            Circle().fill(SessionsStyle.color(s)).frame(width: 6, height: 6)
            Text("\(SessionReview.label(s)) \(share.isEmpty ? "–" : "\(Int((v * 100).rounded()))%")")
        }
        .font(.system(size: 11)).foregroundStyle(BrandTokens.textSecondary)
    }
}

// MARK: Player

struct PlayerArea: View {
    let model: ReviewModel
    let storage: StorageModel

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black)
            if let player = model.player {
                PlayerView(player: player)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if let off = model.offloadedRecording {
                InDrivePlaceholder(model: model, storage: storage, path: off.path, size: off.size)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "video.slash").font(.system(size: 26))
                    Text("No recording on this Mac").font(.system(size: 13, weight: .semibold))
                    Text("Moments and words still line up on the timeline.").font(.system(size: 12))
                }
                .foregroundStyle(BrandTokens.textSecondary)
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

    private let laneHeight: CGFloat = 14
    private let labelWidth: CGFloat = 54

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
                    Text(SessionReview.label(speaker))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(BrandTokens.textSecondary)
                        .frame(width: labelWidth, alignment: .leading)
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
                    if let hoverMs { Text(SessionsStyle.clock(hoverMs)).foregroundStyle(BrandTokens.textSecondary) }
                    Spacer()
                    Text(SessionsStyle.clock(review.durationMs))
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(BrandTokens.textTertiary)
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
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(BrandTokens.surface))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Speaker timeline")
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
            .background(Circle().fill(hovered ? BrandTokens.coralHover : BrandTokens.coral))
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

struct MomentStrip: View {
    let model: ReviewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("MOMENTS · \(model.review.markers.count)")
                .font(BrandTokens.label).tracking(1.4).foregroundStyle(BrandTokens.textTertiary)
            if model.review.markers.isEmpty {
                Text("No ink in this session.").font(.system(size: 12)).foregroundStyle(BrandTokens.textSecondary)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(model.review.markers) { m in
                            MomentCard(marker: m, active: isActive(m),
                                       onSeek: { model.seek(toMs: m.positionMs) },
                                       onCopy: { model.copyMoment(m) })
                        }
                    }
                    .padding(.bottom, 4)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private func isActive(_ m: SessionReview.Marker) -> Bool {
        abs(model.currentMs - m.positionMs) < 1_500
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
        VStack(alignment: .leading, spacing: 6) {
            Thumbnail(url: marker.screenshot)
                .frame(width: 200, height: 125)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if hover {
                        Button {
                            onCopy()
                            copied = true
                            Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
                        } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.clipboard")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 24, height: 24)
                                .background(Circle().fill(.black.opacity(0.6)))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(PressStyle())
                        .padding(6)
                        .help("Copy this moment for an agent")
                    }
                }
            HStack(spacing: 6) {
                Text("\(marker.number)")
                    .font(.system(size: 10, weight: .bold)).foregroundStyle(BrandTokens.onCoral)
                    .frame(width: 16, height: 16).background(Circle().fill(BrandTokens.coral))
                Text(SessionsStyle.clock(marker.positionMs)).font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(BrandTokens.text)
            }
            Text(marker.saidAround.last?.text ?? SessionMarkdown.describeInk(marker.moment.strokes))
                .font(.system(size: 11)).foregroundStyle(BrandTokens.textSecondary)
                .lineLimit(2, reservesSpace: true)
                .frame(width: 200, alignment: .leading)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hover || active ? BrandTokens.raised : BrandTokens.surface))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(active ? BrandTokens.coral.opacity(0.8) : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: onSeek)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Moment \(marker.number) at \(SessionsStyle.clock(marker.positionMs))")
    }
}

// MARK: Transcript

struct TranscriptPanel: View {
    @Bindable var model: ReviewModel
    var searchFocused: FocusState<Bool>.Binding

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                SearchField(text: $model.transcriptQuery, prompt: "Search the transcript", focused: searchFocused) {
                    model.nextMatch()
                }
                if !model.transcriptQuery.isEmpty {
                    Text(model.matches.isEmpty ? "0" : "\(model.matches.count)")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(BrandTokens.textTertiary)
                }
            }
            .padding(12)
            if model.review.transcript.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Image(systemName: "text.quote").font(.system(size: 24))
                    Text("No transcript yet").font(.system(size: 13, weight: .semibold))
                    Text("Annotate transcribes on this Mac after the recording stops.")
                        .font(.system(size: 12)).multilineTextAlignment(.center)
                    Spacer()
                }
                .foregroundStyle(BrandTokens.textSecondary)
                .padding(24)
            } else {
                lines
            }
        }
        .background(BrandTokens.surface)
    }

    private var lines: some View {
        let matchSet = Set(model.matches)
        let words = model.transcriptQuery.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(model.review.transcript.enumerated()), id: \.offset) { i, seg in
                        TranscriptLine(segment: seg, active: i == model.activeLine, match: matchSet.contains(i), words: words)
                            .id(i)
                            .onTapGesture { model.seek(toMs: seg.offsetMs) }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 16)
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { model.follow = false }
            }
            .onChange(of: model.activeLine) { _, line in
                guard model.follow, let line else { return }
                withAnimation(.timingCurve(0.2, 0.9, 0.25, 1, duration: 0.15)) { proxy.scrollTo(line, anchor: .center) }
            }
            .onChange(of: model.matches) { _, matches in
                if let first = matches.first { proxy.scrollTo(first, anchor: .center) }
            }
            .overlay(alignment: .bottom) {
                if !model.follow && model.isPlaying {
                    Button {
                        model.follow = true
                        if let line = model.activeLine { proxy.scrollTo(line, anchor: .center) }
                    } label: {
                        Label("Follow playback", systemImage: "arrow.down.to.line")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12).frame(height: 28)
                            .background(Capsule().fill(BrandTokens.raised))
                            .foregroundStyle(BrandTokens.text)
                    }
                    .buttonStyle(PressStyle())
                    .padding(12)
                }
            }
        }
    }
}

struct TranscriptLine: View {
    let segment: TranscriptSegment
    let active: Bool
    let match: Bool
    let words: [String]
    @State private var hover = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(SessionsStyle.clock(segment.offsetMs))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(BrandTokens.textTertiary)
                .frame(width: 44, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Circle().fill(SessionsStyle.color(segment.speaker)).frame(width: 6, height: 6)
                    Text(SessionReview.label(segment.speaker))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SessionsStyle.color(segment.speaker))
                }
                Text(highlighted)
                    .font(.system(size: 13))
                    .foregroundStyle(active ? BrandTokens.text : BrandTokens.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(active ? BrandTokens.raised : hover ? SessionsStyle.selection : .clear))
        .overlay(alignment: .leading) {
            if active { RoundedRectangle(cornerRadius: 1.5).fill(BrandTokens.coral).frame(width: 3).padding(.vertical, 6) }
        }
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
                    s[lo..<hi].backgroundColor = BrandTokens.coral.opacity(0.35)
                    s[lo..<hi].foregroundColor = BrandTokens.text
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
    @State private var showActions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let summary = insights.summary {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "sparkles").font(.system(size: 11)).foregroundStyle(BrandTokens.textTertiary)
                    Text(summary).font(.system(size: 13)).foregroundStyle(BrandTokens.textSecondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 6) {
                ForEach(insights.topics.prefix(4), id: \.self) { Chip(text: $0, strong: true) }
                ForEach(insights.tags.prefix(5), id: \.self) { Chip(text: "#" + $0, strong: false) }
                Spacer(minLength: 0)
                if !insights.actionItems.isEmpty {
                    Button { showActions.toggle() } label: {
                        Label("\(insights.actionItems.count) follow-ups", systemImage: "checklist")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(BrandTokens.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showActions, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(insights.actionItems, id: \.self) { Label($0, systemImage: "circle").font(.system(size: 12)) }
                        }
                        .padding(12).frame(width: 320, alignment: .leading)
                    }
                }
                if let onRedo {
                    Button(action: onRedo) { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain).foregroundStyle(BrandTokens.textTertiary)
                        .help("Make the insights again with \(insights.model)")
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
            .foregroundStyle(strong ? BrandTokens.text : BrandTokens.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, 8).frame(height: 22)
            .background(Capsule().fill(strong ? BrandTokens.raised : BrandTokens.surface))
            .overlay(Capsule().strokeBorder(BrandTokens.hairline))
    }
}

/// The chapters of the session. Click to seek.
struct ChapterStrip: View {
    let model: ReviewModel
    let chapters: [SessionInsights.Chapter]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(Array(chapters.enumerated()), id: \.offset) { i, c in
                    let active = isActive(i)
                    Button { model.seek(toMs: c.offsetMs) } label: {
                        HStack(spacing: 6) {
                            Text(SessionsStyle.clock(c.offsetMs)).font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(BrandTokens.textTertiary)
                            Text(c.title).font(.system(size: 12, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? BrandTokens.text : BrandTokens.textSecondary)
                        }
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(Capsule().fill(active ? BrandTokens.raised : BrandTokens.surface))
                    }
                    .buttonStyle(PressStyle())
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func isActive(_ i: Int) -> Bool {
        model.currentMs >= chapters[i].offsetMs && (i + 1 == chapters.count || model.currentMs < chapters[i + 1].offsetMs)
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
            Image(systemName: "icloud").font(.system(size: 28)).foregroundStyle(SessionsStyle.others)
            Text("The recording is in Drive").font(.system(size: 14, weight: .semibold)).foregroundStyle(BrandTokens.text)
            Text("Moved off this Mac to save \(StorageModel.bytes(size)). Moments, words and screenshots stay here.")
                .font(.system(size: 12)).foregroundStyle(BrandTokens.textSecondary).multilineTextAlignment(.center)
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
