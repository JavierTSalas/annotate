import AnnotateCore
import AnnotateDrive
import AppKit
import SwiftUI

/// Space on this Mac, what is in Drive only, and the actions to free or fetch.
struct StorageView: View {
    let model: StorageModel
    let onOpenSession: (String) -> Void
    @State private var filter: Filter = .all

    enum Filter: String, CaseIterable { case all = "All", reclaimable = "Can free", inDrive = "In Drive only", unsynced = "Not synced" }

    var body: some View {
        NarrowPage { narrow in page(narrow) }
            .background(Palette.ground, ignoresSafeAreaEdges: [])
            .whileShown { await model.load() }
    }

    private func page(_ narrow: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HeaderRow(line: false) {
                WindowButtonsSpace()
                Spacer()
                if model.status == .loading { ProgressView().controlSize(.small) }
            }
            VStack(alignment: .leading, spacing: 16) {
                PageTitle("Storage", detail: "What your sessions take on this Mac, and what is in Google Drive.")
                summary(narrow)
                policy(narrow)
                if model.signIn == .needsOK { needsOK }
                if let notice = model.notice {
                    Label(notice, systemImage: "info.circle").font(.system(size: 12))
                        .foregroundStyle(Palette.textSecondary)
                }
                if case .failed(let message) = model.status {
                    Label(message, systemImage: "exclamationmark.triangle").font(.system(size: 12))
                        .foregroundStyle(Palette.coralText)
                }
                SegmentedSwitch(options: Filter.allCases.map { ($0, $0.rawValue, nil, nil) }, selection: $filter)
            }
            .padding(.top, 8).padding(.bottom, 16)
            .pageColumn()
            Rectangle().fill(Palette.hairline).frame(height: 1)
            list(narrow)
        }
    }

    // MARK: Summary

    private func summary(_ narrow: Bool) -> some View {
        let r = model.report
        let local = r?.totalLocalBytes ?? 0, drive = r?.totalOffloadedBytes ?? 0, free = r?.reclaimableBytes ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            GeometryReader { g in
                let total = Double(max(local + drive, 1))
                HStack(spacing: 2) {
                    Capsule().fill(SessionsStyle.me).frame(width: max(2, g.size.width * Double(local - free) / total))
                    if free > 0 { Capsule().fill(BrandTokens.coral.opacity(0.8)).frame(width: max(2, g.size.width * Double(free) / total)) }
                    Capsule().fill(SessionsStyle.others.opacity(0.7))
                }
            }
            .frame(height: 8)
            let line = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout(spacing: 24))
            line {
                HStack(spacing: 24) {
                    stat("On this Mac", StorageModel.bytes(local), SessionsStyle.me)
                    stat("Can free now", StorageModel.bytes(free), BrandTokens.coral)
                    stat("In Drive only", StorageModel.bytes(drive), SessionsStyle.others)
                    if let disk = model.freeDiskBytes { stat("Free on disk", StorageModel.bytes(disk), Palette.textTertiary) }
                }
                if !narrow { Spacer(minLength: 0) }
                HStack(spacing: 10) {
                    Button { model.syncAll() } label: {
                        Label(model.unsynced.isEmpty ? "Sync now" : "Sync \(model.unsynced.count) now", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(QuietButton())
                    .disabled(model.busy["sync"] != nil)
                    Button { model.freeUpAll() } label: {
                        Label(free > 0 ? "Free up \(StorageModel.bytes(free))" : "Free up space", systemImage: "icloud.and.arrow.up")
                    }
                    .buttonStyle(CoralButton())
                    .disabled(free == 0 || model.busy["*"] != nil)
                    .help("Moves recordings and large files of synced sessions older than \(model.keepDays) days to Drive. Text, transcripts and screenshots stay.")
                }
                .fixedSize()
            }
        }
    }

    /// The sign-in is there, but macOS asks the person before Annotate can read it.
    private var needsOK: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.icloud").font(.system(size: 15)).foregroundStyle(Palette.coralText).accessibilityHidden(true)
            Text("\(GoogleSignInState.needsOKText). Your sessions sync after that.")
                .font(.system(size: 13)).foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Allow") { model.allow() }.buttonStyle(CoralButton())
                .disabled(model.busy["sync"] != nil)
                .help("Annotate explains why, then macOS asks for your login password once")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline))
    }

    private func stat(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.textTertiary)
            }
            Text(value).font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.text).monospacedDigit()
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private func policy(_ narrow: Bool) -> some View {
        let line = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 18))
        return line {
            HStack(spacing: 10) {
                Text("Keep recordings on this Mac for").foregroundStyle(Palette.textSecondary)
                ChoiceMenu("Keep recordings on this Mac for", selection: Binding(get: { model.keepDays }, set: { model.setKeepDays($0) })) {
                    ForEach(StorageModel.keepChoices, id: \.self) { d in Text(d == 365 ? "1 year" : "\(d) days").tag(d) }
                    if !StorageModel.keepChoices.contains(model.keepDays) { Text("\(model.keepDays) days").tag(model.keepDays) }
                }
            }
            Toggle("Move older ones to Drive automatically", isOn: Binding(get: { model.autoOffload },
                                                                            set: { model.setAutoOffload($0) }))
                .toggleStyle(InlineToggleStyle()).foregroundStyle(Palette.textSecondary)
        }
        .font(.system(size: 13))
    }

    // MARK: List

    private var rows: [SessionStorage] {
        let all = model.report?.sessions ?? []
        switch filter {
        case .all: return all
        case .reclaimable: return all.filter { $0.reclaimableBytes > 0 }
        case .inDrive: return all.filter { $0.offloadedBytes > 0 }
        case .unsynced: return all.filter { ($0.syncState == nil && $0.offloadedBytes == 0) || $0.syncState == .failed }
        }
    }

    private func list(_ narrow: Bool) -> some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                if rows.isEmpty, model.status == .ready {
                    Text(filter == .all ? "No sessions yet." : "Nothing here.")
                        .font(.system(size: 13)).foregroundStyle(Palette.textSecondary).padding(30)
                }
                ForEach(rows, id: \.sessionId) { s in
                    StorageRow(storage: s, keepDays: model.keepDays, narrow: narrow, progress: model.busy[s.sessionId],
                               onOpen: { onOpenSession(s.sessionId) },
                               onAllow: { model.allow() },
                               onFree: { model.freeUp(s, force: !s.isOld) },
                               onDownload: { model.download(s) },
                               onCancel: { model.cancelDownload(s.sessionId) })
                }
            }
            .padding(.vertical, 8)
            .pageColumn(innerPadding: 12)
        }
        .fills()
    }
}

struct StorageRow: View {
    let storage: SessionStorage
    let keepDays: Int
    /// With little width, what the files are goes, and the state of the sync stands beside the day.
    var narrow = false
    let progress: Double?
    let onOpen: () -> Void
    var onAllow: () -> Void = {}
    let onFree: () -> Void
    let onDownload: () -> Void
    let onCancel: () -> Void
    @State private var hover = false

    private var s: SessionStorage { storage }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(s.title ?? s.sessionId).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                HStack(spacing: 6) {
                    Text(s.startedAt.date.formatted(.dateTime.month(.abbreviated).day().year()))
                    Text("·")
                    Text(SessionsStyle.daysAgo(s.startedAt))
                    if narrow { syncBadge }
                    if s.isOld, !narrow { Chip(text: "Over \(keepDays) days", strong: false).fixedSize() }
                }
                .lineLimit(1)
                .font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            if !narrow {
                kinds.frame(width: 200, alignment: .leading)
                syncBadge.frame(width: 120, alignment: .leading)
            }
            VStack(alignment: .trailing, spacing: 1) {
                Text(StorageModel.bytes(s.localBytes)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(Palette.text)
                if s.offloadedBytes > 0 {
                    Text("+ \(StorageModel.bytes(s.offloadedBytes)) in Drive").font(.system(size: 11)).foregroundStyle(SessionsStyle.others)
                }
            }
            .frame(width: narrow ? 112 : 130, alignment: .trailing)
            // A row with no button keeps the place of one, so the columns of all rows stand in line.
            HStack(spacing: 0) { actions }.frame(width: narrow ? 104 : 150, alignment: .trailing)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hover ? Palette.surface : .clear))
        .onHover { hover = $0 }
        .contextMenu {
            Button("Open session", action: onOpen)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: s.folder)]) }
            if let link = s.link.flatMap(URL.init(string:)) { Button("Open in Drive") { NSWorkspace.shared.open(link) } }
        }
    }

    private var kinds: some View {
        let byKind = Dictionary(grouping: s.files.filter { $0.location != .offloaded }, by: \.kind)
            .mapValues { $0.reduce(Int64(0)) { $0 + $1.size } }
        return HStack(spacing: 8) {
            ForEach(StoredFile.Kind.allCases, id: \.self) { k in
                if let n = byKind[k], n > 0 {
                    Label(StorageModel.bytes(n), systemImage: Self.symbol(k))
                        .font(.system(size: 11)).foregroundStyle(Palette.textTertiary).lineLimit(1)
                        .help(Self.name(k))
                }
            }
        }
    }

    @ViewBuilder private var syncBadge: some View {
        let (text, symbol, color): (String, String, Color) = {
            switch s.syncState {
            case .done?: return ("Synced", "checkmark.icloud", SessionsStyle.others)
            case .running?: return ("Syncing", "arrow.triangle.2.circlepath.icloud", Palette.textSecondary)
            case .queued?, .retrying?, .waitingForNetwork?, .waitingForSignIn?: return ("Waiting", "icloud.slash", Palette.textSecondary)
            case .waitingForKeychain?: return ("Needs your OK", "lock.icloud", Palette.coralText)
            case .failed?: return ("Sync failed", "exclamationmark.icloud", Palette.coralText)
            // No job in the list of the sync, but files that are in Drive: they were synced before.
            case nil where s.offloadedBytes > 0: return ("In Drive", "checkmark.icloud", SessionsStyle.others)
            case nil: return ("Not synced", "internaldrive", Palette.textTertiary)
            }
        }()
        Label(text, systemImage: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
    }

    @ViewBuilder private var actions: some View {
        if let progress {
            HStack(spacing: 6) {
                if progress >= 0 {
                    ProgressView(value: progress).frame(width: 80)
                    Button(action: onCancel) { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                        .foregroundStyle(Palette.textTertiary).help("Stop the download")
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        } else if s.syncState == .waitingForKeychain {
            Button("Allow", action: onAllow).buttonStyle(QuietButton())
                .help("Let Annotate read its Google sign-in, so that this session can sync")
        } else if s.offloadedBytes > 0 {
            Button("Download", action: onDownload).buttonStyle(QuietButton())
                .help("Bring \(StorageModel.bytes(s.offloadedBytes)) back from Drive")
        } else if s.syncState == .done && s.files.contains(where: { $0.kind == .recording || $0.kind == .large }) {
            Button(s.reclaimableBytes > 0 ? "Free \(StorageModel.bytes(s.reclaimableBytes))" : "Free up", action: onFree)
                .buttonStyle(QuietButton())
                .help(s.isOld ? "Move the recording to Drive" : "Move the recording to Drive now, before \(keepDays) days")
        }
    }

    static func symbol(_ k: StoredFile.Kind) -> String {
        switch k {
        case .recording: return "film"
        case .large: return "shippingbox"
        case .screenshot: return "photo"
        case .text: return "doc.text"
        }
    }

    static func name(_ k: StoredFile.Kind) -> String {
        switch k {
        case .recording: return "Recordings"
        case .large: return "Large files"
        case .screenshot: return "Screenshots"
        case .text: return "Text and transcript"
        }
    }
}
