import AnnotateCore
import SwiftUI

/// The sidebar: search, then every session grouped by day.
struct LibrarySidebar: View {
    @Bindable var model: LibraryModel
    let insights: InsightsWorker
    @FocusState.Binding var searchFocused: Bool

    private var groups: [(day: String, hits: [LibraryHit])] {
        var out: [(String, [LibraryHit])] = []
        for hit in model.hits {
            let day = SessionsStyle.day(hit.entry.startedAt)
            if out.last?.0 == day { out[out.count - 1].1.append(hit) } else { out.append((day, [hit])) }
        }
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            SearchField(text: $model.query, prompt: "Search titles, people, words", focused: $searchFocused)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 10)
            if model.loaded && model.hits.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                        ForEach(groups, id: \.day) { group in
                            Section {
                                ForEach(group.hits, id: \.entry.id) { hit in
                                    LibraryRow(hit: hit, selected: hit.entry.id == model.selection)
                                        .onTapGesture { model.select(hit) }
                                }
                            } header: {
                                Text(group.day.uppercased())
                                    .font(BrandTokens.label).tracking(1.4)
                                    .foregroundStyle(BrandTokens.textTertiary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
                                    .background(BrandTokens.surface)
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 12)
                }
            }
            Rectangle().fill(BrandTokens.hairline).frame(height: 1)
            InsightsFooter(worker: insights)
        }
        .background(BrandTokens.surface)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: model.query.isEmpty ? "film.stack" : "magnifyingglass")
                .font(.system(size: 28)).foregroundStyle(BrandTokens.textTertiary)
            Text(model.query.isEmpty ? "No sessions yet." : "No match.")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(BrandTokens.text)
            Text(model.query.isEmpty ? "Record a meeting from the menu bar." : "Search looks in titles, people, transcripts and ink.")
                .font(.system(size: 13)).foregroundStyle(BrandTokens.textSecondary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}

struct LibraryRow: View {
    let hit: LibraryHit
    let selected: Bool
    @State private var hover = false

    private var e: LibraryEntry { hit.entry }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(e.displayTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(BrandTokens.text)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Image(systemName: SessionsStyle.syncSymbol(e.sync.state))
                    .font(.system(size: 11))
                    .foregroundStyle(e.sync.state == .failed ? BrandTokens.coral : BrandTokens.textTertiary)
                    .help(SessionsStyle.syncLabel(e.sync))
            }
            HStack(spacing: 6) {
                Text("\(SessionsStyle.time(e.startedAt)) · \(SessionsStyle.length(e.durationMs))")
                if e.moments > 0 {
                    Label("\(e.moments)", systemImage: "scribble").labelStyle(.titleAndIcon)
                }
                if e.hasTranscript { Image(systemName: "text.quote") }
                Spacer(minLength: 0)
                if !e.people.isEmpty { PeopleStack(people: e.people, limit: 3, size: 18) }
            }
            .font(.system(size: 11))
            .foregroundStyle(BrandTokens.textSecondary)
            if hit.snippet == nil || hit.place == .title, let summary = e.insights?.summary {
                Text(summary).font(.system(size: 11)).foregroundStyle(BrandTokens.textTertiary).lineLimit(2)
            }
            if let snippet = hit.snippet, hit.place != .title {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let ms = hit.offsetMs {
                        Text(SessionsStyle.clock(ms)).font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(BrandTokens.textTertiary)
                    }
                    Text(snippet).font(.system(size: 11)).foregroundStyle(BrandTokens.textSecondary).lineLimit(2)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(selected ? BrandTokens.raised : hover ? SessionsStyle.selection : .clear))
        .overlay(alignment: .leading) {
            if selected {
                RoundedRectangle(cornerRadius: 1.5).fill(BrandTokens.coral).frame(width: 3, height: 18).offset(x: 1)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// A rounded search field with a clear button.
struct SearchField: View {
    @Binding var text: String
    let prompt: String
    var focused: FocusState<Bool>.Binding
    var onSubmit: () -> Void = {}

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(BrandTokens.textTertiary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused(focused)
                .onSubmit(onSubmit)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(BrandTokens.textTertiary)
                    .help("Clear")
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(BrandTokens.text)
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(BrandTokens.ground))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(focused.wrappedValue ? BrandTokens.coral.opacity(0.7) : BrandTokens.hairline))
    }
}

/// Smart search: the model menu and what the worker does now.
struct InsightsFooter: View {
    let worker: InsightsWorker

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if case .running = worker.status {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: worker.model == .off ? "sparkles" : "sparkles")
                        .foregroundStyle(worker.model == .off ? BrandTokens.textTertiary : BrandTokens.text)
                }
            }
            .frame(width: 14)
            Text(worker.statusText)
                .font(.system(size: 11))
                .foregroundStyle(isFailure ? BrandTokens.coralHover : BrandTokens.textSecondary)
                .lineLimit(2)
                .help(worker.statusText)
            Spacer(minLength: 4)
            Menu {
                ForEach(InsightsModel.allCases, id: \.self) { m in
                    Button {
                        worker.setModel(m)
                    } label: {
                        if m == worker.model { Label(m.label, systemImage: "checkmark") } else { Text(m.label) }
                    }
                }
                Divider()
                Text("Claude Code on this Mac reads each transcript and writes insights.json: title, summary, topics, tags, chapters.")
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Smart search model")
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 40)
    }

    private var isFailure: Bool {
        switch worker.status {
        case .failed, .missingClaude: return true
        default: return false
        }
    }
}
