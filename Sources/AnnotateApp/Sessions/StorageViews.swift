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
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Storage").font(BrandTokens.title).foregroundStyle(BrandTokens.text)
                    Spacer()
                    if model.status == .loading { ProgressView().controlSize(.small) }
                }
                summary
                policy
                if let notice = model.notice {
                    Label(notice, systemImage: "info.circle").font(.system(size: 12))
                        .foregroundStyle(BrandTokens.textSecondary)
                }
                if case .failed(let message) = model.status {
                    Label(message, systemImage: "exclamationmark.triangle").font(.system(size: 12))
                        .foregroundStyle(BrandTokens.coralHover)
                }
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 460)
            }
            .padding(20)
            Rectangle().fill(BrandTokens.hairline).frame(height: 1)
            list
        }
        .background(BrandTokens.ground)
        .task { await model.load() }
    }

    // MARK: Summary

    private var summary: some View {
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
            HStack(spacing: 24) {
                stat("On this Mac", StorageModel.bytes(local), SessionsStyle.me)
                stat("Can free now", StorageModel.bytes(free), BrandTokens.coral)
                stat("In Drive only", StorageModel.bytes(drive), SessionsStyle.others)
                if let disk = model.freeDiskBytes { stat("Free on disk", StorageModel.bytes(disk), BrandTokens.textTertiary) }
                Spacer()
                Button { model.syncAll() } label: {
                    Label(model.unsynced.isEmpty ? "Sync now" : "Sync \(model.unsynced.count) now", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(QuietSmallButton())
                .disabled(model.busy["sync"] != nil)
                Button { model.freeUpAll() } label: {
                    Label(free > 0 ? "Free up \(StorageModel.bytes(free))" : "Free up space", systemImage: "icloud.and.arrow.up")
                }
                .buttonStyle(CoralSmallButton())
                .disabled(free == 0 || model.busy["*"] != nil)
                .help("Moves recordings and large files of synced sessions older than \(model.keepDays) days to Drive. Text, transcripts and screenshots stay.")
            }
        }
    }

    private func stat(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(label.uppercased()).font(BrandTokens.label).tracking(1.2).foregroundStyle(BrandTokens.textTertiary)
            }
            Text(value).font(.system(size: 20, weight: .semibold)).foregroundStyle(BrandTokens.text).monospacedDigit()
        }
    }

    private var policy: some View {
        HStack(spacing: 10) {
            Text("Keep recordings on this Mac for").foregroundStyle(BrandTokens.textSecondary)
            Picker("Days", selection: Binding(get: { model.keepDays }, set: { model.setKeepDays($0) })) {
                ForEach(StorageModel.keepChoices, id: \.self) { d in Text(d == 365 ? "1 year" : "\(d) days").tag(d) }
                if !StorageModel.keepChoices.contains(model.keepDays) { Text("\(model.keepDays) days").tag(model.keepDays) }
            }
            .labelsHidden().fixedSize()
            Toggle("Move older ones to Drive automatically", isOn: Binding(get: { model.autoOffload },
                                                                            set: { model.setAutoOffload($0) }))
                .toggleStyle(.switch).controlSize(.small)
                .foregroundStyle(BrandTokens.textSecondary)
            Spacer()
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
        case .unsynced: return all.filter { $0.syncState == nil || $0.syncState == .failed }
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                if rows.isEmpty, model.status == .ready {
                    Text(filter == .all ? "No sessions yet." : "Nothing here.")
                        .font(.system(size: 13)).foregroundStyle(BrandTokens.textSecondary).padding(30)
                }
                ForEach(rows, id: \.sessionId) { s in
                    StorageRow(storage: s, keepDays: model.keepDays, progress: model.busy[s.sessionId],
                               onOpen: { onOpenSession(s.sessionId) },
                               onFree: { model.freeUp(s, force: !s.isOld) },
                               onDownload: { model.download(s) },
                               onCancel: { model.cancelDownload(s.sessionId) })
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
    }
}

struct StorageRow: View {
    let storage: SessionStorage
    let keepDays: Int
    let progress: Double?
    let onOpen: () -> Void
    let onFree: () -> Void
    let onDownload: () -> Void
    let onCancel: () -> Void
    @State private var hover = false

    private var s: SessionStorage { storage }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(s.title ?? s.sessionId).font(.system(size: 13, weight: .semibold)).foregroundStyle(BrandTokens.text).lineLimit(1)
                HStack(spacing: 6) {
                    Text(s.startedAt.date.formatted(.dateTime.month(.abbreviated).day().year()))
                    Text("·")
                    Text(s.ageDays == 0 ? "today" : "\(s.ageDays) days ago")
                    if s.isOld { Chip(text: "Over \(keepDays) days", strong: false).fixedSize() }
                }
                .lineLimit(1)
                .font(.system(size: 11)).foregroundStyle(BrandTokens.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            kinds.frame(width: 200, alignment: .leading)
            syncBadge.frame(width: 120, alignment: .leading)
            VStack(alignment: .trailing, spacing: 1) {
                Text(StorageModel.bytes(s.localBytes)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(BrandTokens.text)
                if s.offloadedBytes > 0 {
                    Text("+ \(StorageModel.bytes(s.offloadedBytes)) in Drive").font(.system(size: 11)).foregroundStyle(SessionsStyle.others)
                }
            }
            .frame(width: 130, alignment: .trailing)
            actions.frame(width: 150, alignment: .trailing)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hover ? BrandTokens.surface : .clear))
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
                        .font(.system(size: 11)).foregroundStyle(BrandTokens.textTertiary).lineLimit(1)
                        .help(Self.name(k))
                }
            }
        }
    }

    @ViewBuilder private var syncBadge: some View {
        let (text, symbol, color): (String, String, Color) = {
            switch s.syncState {
            case .done?: return ("Synced", "checkmark.icloud", SessionsStyle.others)
            case .running?: return ("Syncing", "arrow.triangle.2.circlepath.icloud", BrandTokens.textSecondary)
            case .queued?, .retrying?, .waitingForNetwork?, .waitingForSignIn?: return ("Waiting", "icloud.slash", BrandTokens.textSecondary)
            case .waitingForKeychain?: return ("Needs Keychain access", "key.icloud", BrandTokens.coralHover)
            case .failed?: return ("Sync failed", "exclamationmark.icloud", BrandTokens.coralHover)
            case nil: return ("Not synced", "internaldrive", BrandTokens.textTertiary)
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
                        .foregroundStyle(BrandTokens.textTertiary).help("Stop the download")
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        } else if s.offloadedBytes > 0 {
            Button("Download", action: onDownload).buttonStyle(QuietSmallButton())
                .help("Bring \(StorageModel.bytes(s.offloadedBytes)) back from Drive")
        } else if s.syncState == .done && s.files.contains(where: { $0.kind == .recording || $0.kind == .large }) {
            Button(s.reclaimableBytes > 0 ? "Free \(StorageModel.bytes(s.reclaimableBytes))" : "Free up", action: onFree)
                .buttonStyle(QuietSmallButton())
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

struct QuietSmallButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold)).lineLimit(1)
            .padding(.horizontal, 10).frame(height: 28)
            .foregroundStyle(BrandTokens.text)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(configuration.isPressed ? BrandTokens.raised : BrandTokens.surface))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
            .opacity(enabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? BrandTokens.pressScale : 1)
            .animation(.easeOut(duration: BrandTokens.pressDuration), value: configuration.isPressed)
    }
}

struct CoralSmallButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold)).lineLimit(1)
            .padding(.horizontal, 12).frame(height: 28)
            .foregroundStyle(BrandTokens.onCoral)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(configuration.isPressed ? BrandTokens.coralPress : BrandTokens.coral))
            .opacity(enabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? BrandTokens.pressScale : 1)
            .animation(.easeOut(duration: BrandTokens.pressDuration), value: configuration.isPressed)
    }
}
