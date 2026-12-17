import AnnotateCore
import AppKit
import SwiftUI

/// A week of meetings. Recorded meetings carry a coral edge and open their
/// session. Others show who was invited and the join link.
struct CalendarWeekView: View {
    let model: CalendarModel
    let onOpenSession: (String) -> Void

    private let hourHeight: CGFloat = 52
    private let gutter: CGFloat = 52

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(BrandTokens.hairline).frame(height: 1)
            dayHeader
            ScrollViewReader { proxy in
                ScrollView {
                    grid
                        .frame(height: hourHeight * 24)
                }
                .onAppear { proxy.scrollTo(firstHour, anchor: .top) }
            }
        }
        .background(BrandTokens.ground)
        .task { await model.load() }
    }

    private var firstHour: Int {
        let hours = model.items.map { model.calendar.component(.hour, from: $0.start.date) }
        return max(0, min(hours.min() ?? 8, 8) - 1)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(model.weekLabel).font(BrandTokens.title).foregroundStyle(BrandTokens.text)
            Spacer()
            statusView
            HStack(spacing: 2) {
                navButton("chevron.left", "Previous week") { model.move(weeks: -1) }
                Button("Today") { model.today() }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(BrandTokens.text)
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 6).fill(BrandTokens.surface))
                navButton("chevron.right", "Next week") { model.move(weeks: 1) }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    @ViewBuilder private var statusView: some View {
        switch model.status {
        case .loading:
            ProgressView().controlSize(.small)
        case .notConnected:
            Button { model.connect() } label: {
                Label("Connect Google Calendar", systemImage: "calendar.badge.plus")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10).frame(height: 26)
                    .foregroundStyle(BrandTokens.onCoral)
                    .background(RoundedRectangle(cornerRadius: 7).fill(BrandTokens.coral))
            }
            .buttonStyle(PressStyle())
            .help("Show every meeting of your calendar, not only the recorded ones")
        case .noClient:
            Text("Set up Google sign-in in Settings > Sync to see all meetings.")
                .font(.system(size: 12)).foregroundStyle(BrandTokens.textSecondary)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.system(size: 12)).foregroundStyle(BrandTokens.coralHover).lineLimit(1)
                .help(message)
        case .idle, .ready:
            EmptyView()
        }
    }

    private func navButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(BrandTokens.surface))
                .foregroundStyle(BrandTokens.text)
        }
        .buttonStyle(PressStyle())
        .help(help)
    }

    private var dayHeader: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: gutter, height: 1)
            ForEach(model.days, id: \.self) { day in
                let today = model.calendar.isDateInToday(day)
                VStack(spacing: 2) {
                    Text(day.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                        .font(BrandTokens.label).tracking(1.2)
                        .foregroundStyle(today ? BrandTokens.coral : BrandTokens.textTertiary)
                    Text(day.formatted(.dateTime.day()))
                        .font(.system(size: 18, weight: today ? .bold : .regular))
                        .foregroundStyle(today ? BrandTokens.text : BrandTokens.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var grid: some View {
        GeometryReader { g in
            let colWidth = (g.size.width - gutter) / 7
            ZStack(alignment: .topLeading) {
                ForEach(0..<24, id: \.self) { h in
                    HStack(spacing: 0) {
                        Text(h == 0 ? "" : hourLabel(h))
                            .font(.system(size: 10, design: .monospaced)).foregroundStyle(BrandTokens.textTertiary)
                            .frame(width: gutter - 8, alignment: .trailing)
                            .offset(y: -6)
                        Rectangle().fill(BrandTokens.hairline).frame(height: 1).padding(.leading, 8)
                    }
                    .frame(height: hourHeight, alignment: .top)
                    .offset(y: CGFloat(h) * hourHeight)
                    .id(h)
                }
                ForEach(1..<7, id: \.self) { i in
                    Rectangle().fill(BrandTokens.hairline).frame(width: 1, height: hourHeight * 24)
                        .offset(x: gutter + CGFloat(i) * colWidth)
                }
                nowLine(colWidth: colWidth)
                ForEach(layout(), id: \.item.id) { placed in
                    EventBlock(item: placed.item, onOpenSession: onOpenSession)
                        .frame(width: max(20, colWidth / CGFloat(placed.lanes) - 4), height: max(22, placed.height))
                        .offset(x: gutter + CGFloat(placed.day) * colWidth + 2 + CGFloat(placed.lane) * colWidth / CGFloat(placed.lanes),
                                y: placed.y)
                }
            }
        }
    }

    @ViewBuilder private func nowLine(colWidth: CGFloat) -> some View {
        let now = Date()
        if let day = model.days.firstIndex(where: { model.calendar.isDate($0, inSameDayAs: now) }) {
            let y = minutes(now) / 60 * hourHeight
            Rectangle().fill(BrandTokens.coral).frame(width: colWidth, height: 2)
                .offset(x: gutter + CGFloat(day) * colWidth, y: y)
        }
    }

    private func hourLabel(_ h: Int) -> String {
        let date = model.calendar.date(bySettingHour: h, minute: 0, second: 0, of: model.weekStart) ?? model.weekStart
        return date.formatted(.dateTime.hour())
    }

    private func minutes(_ date: Date) -> CGFloat {
        let c = model.calendar.dateComponents([.hour, .minute], from: date)
        return CGFloat((c.hour ?? 0) * 60 + (c.minute ?? 0))
    }

    struct Placed {
        var item: CalendarItem
        var day: Int
        var y: CGFloat
        var height: CGFloat
        var lane: Int
        var lanes: Int
    }

    /// Places each item in its day column. Items that overlap share the width.
    private func layout() -> [Placed] {
        var out: [Placed] = []
        for (d, day) in model.days.enumerated() {
            let dayItems = model.items.filter { model.calendar.isDate($0.start.date, inSameDayAs: day) }
            var group: [Placed] = []
            var groupEnd: CGFloat = -1
            var laneEnds: [CGFloat] = []
            func flush() {
                let lanes = max(1, laneEnds.count)
                out += group.map { var p = $0; p.lanes = lanes; return p }
                group = []
                laneEnds = []
            }
            for item in dayItems {
                let y = minutes(item.start.date) / 60 * hourHeight
                let h = CGFloat(item.end.milliseconds(since: item.start)) / 3_600_000 * hourHeight
                if y >= groupEnd { flush() }
                let lane = laneEnds.firstIndex { $0 <= y } ?? laneEnds.count
                if lane == laneEnds.count { laneEnds.append(y + h) } else { laneEnds[lane] = y + h }
                group.append(Placed(item: item, day: d, y: y, height: h, lane: lane, lanes: 1))
                groupEnd = max(groupEnd, y + max(22, h))
            }
            flush()
        }
        return out
    }
}

struct EventBlock: View {
    let item: CalendarItem
    let onOpenSession: (String) -> Void
    @State private var hover = false
    @State private var details = false

    var body: some View {
        Button {
            if let id = item.sessionIds.first { onOpenSession(id) } else { details = true }
        } label: {
            HStack(spacing: 0) {
                Rectangle().fill(item.isRecorded ? BrandTokens.coral : SessionsStyle.me.opacity(0.6)).frame(width: 3)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        if item.isRecorded { Image(systemName: "record.circle").font(.system(size: 9)).foregroundStyle(BrandTokens.coral) }
                        Text(item.title).font(.system(size: 11, weight: .semibold)).lineLimit(2)
                            .strikethrough(item.declined)
                    }
                    Text(item.start.date.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 10)).foregroundStyle(BrandTokens.textSecondary)
                }
                .foregroundStyle(item.declined ? BrandTokens.textTertiary : BrandTokens.text)
                .padding(.horizontal, 5).padding(.vertical, 3)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(item.isRecorded ? BrandTokens.raised : BrandTokens.surface).opacity(hover ? 1 : 0.92))
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .onHover { hover = $0 }
        .help(item.isRecorded ? "Open the recording" : item.title)
        .popover(isPresented: $details, arrowEdge: .trailing) { EventDetails(item: item) }
        .contextMenu {
            if !item.sessionIds.isEmpty { Button("Open the recording") { onOpenSession(item.sessionIds[0]) } }
            Button("Details") { details = true }
        }
    }
}

struct EventDetails: View {
    let item: CalendarItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.title).font(.system(size: 15, weight: .semibold))
            Text("\(item.start.date.formatted(date: .abbreviated, time: .shortened)) – \(item.end.date.formatted(date: .omitted, time: .shortened))")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            if !item.people.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(item.people.prefix(12).enumerated()), id: \.offset) { _, p in
                        HStack(spacing: 6) {
                            PersonAvatar(person: p, size: 18)
                            Text(p.label + (p.organizer ? " · organizer" : "")).font(.system(size: 12))
                        }
                    }
                    if item.people.count > 12 { Text("and \(item.people.count - 12) more").font(.system(size: 11)).foregroundStyle(.secondary) }
                }
            }
            HStack {
                Text(item.isRecorded ? "Recorded" : "Not recorded").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                if let join = item.joinURL.flatMap(URL.init(string:)) {
                    Button("Open Meet link") { NSWorkspace.shared.open(join) }
                }
            }
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
    }
}
