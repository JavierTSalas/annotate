import AnnotateCore
import AppKit
import SwiftUI

/// A week of meetings. Recorded meetings carry a coral edge and open their
/// session. Others show who was invited and the join link.
struct CalendarWeekView: View {
    let state: SessionsState
    /// At 7 from the first frame: a page that is drawn at midnight first would jump.
    @State private var place = ScrollPosition(y: 7 * Self.hourHeight - Self.labelRoom)
    @State private var height: CGFloat = 0

    private var model: CalendarModel { state.calendar }
    private static let hourHeight: CGFloat = 52
    /// The label of an hour starts a little above its line.
    private static let labelRoom: CGFloat = 10
    private var hourHeight: CGFloat { Self.hourHeight }
    private let gutter: CGFloat = 52

    var body: some View {
        VStack(spacing: 0) {
            header
            dayHeader
            ScrollView {
                grid
                    .frame(height: hourHeight * 24)
            }
            .scrollPosition($place)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                height = $0
                if !place.isPositionedByUser { openAtTheWorkDay() }
            }
            .fills()
        }
        .background(Palette.ground, ignoresSafeAreaEdges: [])
        .whileShown {
            // Where the person scrolled to stays, also when the page opens again.
            if !place.isPositionedByUser { openAtTheWorkDay() }
            await model.load()
            if !place.isPositionedByUser { openAtTheWorkDay() }
        }
    }

    private func openAtTheWorkDay() {
        let now = Date(), showsToday = model.days.contains { model.calendar.isDate($0, inSameDayAs: now) }
        let hour = Self.openingHour(events: model.items.map { model.calendar.component(.hour, from: $0.start.date) },
                                    now: showsToday ? model.calendar.component(.hour, from: now) : nil,
                                    visible: Int(height / hourHeight))
        place.scrollTo(y: max(0, CGFloat(hour) * hourHeight - Self.labelRoom))
    }

    /// The first hour on screen: 7, or earlier for an early meeting. The present hour is always
    /// in view, with the next one. A recording in the middle of the night does not move the day.
    static func openingHour(events: [Int], now: Int?, visible: Int) -> Int {
        var first = min(7, events.filter { $0 >= 4 }.min() ?? 7, now ?? 7)
        if let now, visible > 2 { first = max(first, now + 2 - visible) }
        return max(0, min(first, 24 - max(1, visible)))
    }

    private var header: some View {
        HeaderRow {
            WindowButtonsSpace()
            Text(model.weekLabel).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text)
            Spacer()
            statusView
            HStack(spacing: 2) {
                navButton("chevron.left", "Previous week") { model.move(weeks: -1) }
                Button("Today") { model.today(); openAtTheWorkDay() }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text)
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Palette.surface))
                navButton("chevron.right", "Next week") { model.move(weeks: 1) }
            }
        }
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
        case .locked:
            HStack(spacing: 8) {
                Label(GoogleSignInState.needsOKText, systemImage: "lock")
                    .font(.system(size: 12)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                Button { model.allow() } label: {
                    Text("Allow")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12).frame(height: 26)
                        .foregroundStyle(BrandTokens.onCoral)
                        .background(RoundedRectangle(cornerRadius: 7).fill(BrandTokens.coral))
                }
                .buttonStyle(PressStyle())
                .disabled(model.asking)
                .help("Annotate explains why, then macOS asks for your login password once")
            }
        case .noClient:
            Text("Set up Google sign-in in Settings > Sync to see all meetings.")
                .font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.system(size: 12)).foregroundStyle(Palette.coralText).lineLimit(1)
                .help(message)
        case .idle, .ready:
            EmptyView()
        }
    }

    private func navButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(Palette.surface))
                .foregroundStyle(Palette.text)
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
                        .foregroundStyle(today ? Palette.coralText : Palette.textTertiary)
                    Text(day.formatted(.dateTime.day()))
                        .font(.system(size: 18, weight: today ? .bold : .regular))
                        .foregroundStyle(today ? Palette.text : Palette.textSecondary)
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
                            .font(.system(size: 10.5, weight: .medium)).monospacedDigit().foregroundStyle(Palette.textTertiary)
                            .lineLimit(1).frame(width: gutter - 8, alignment: .trailing)
                            .offset(y: -6)
                        Rectangle().fill(Palette.hairline).frame(height: 1).padding(.leading, 8)
                    }
                    .frame(height: hourHeight, alignment: .top)
                    .offset(y: CGFloat(h) * hourHeight)
                    .accessibilityHidden(true)
                }
                ForEach(1..<7, id: \.self) { i in
                    Rectangle().fill(Palette.hairline).frame(width: 1, height: hourHeight * 24)
                        .offset(x: gutter + CGFloat(i) * colWidth)
                }
                nowLine(colWidth: colWidth)
                ForEach(layout(), id: \.item.id) { placed in
                    EventBlock(item: placed.item, state: state, height: max(22, placed.height))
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
        let hours: Int = c.hour ?? 0, rest: Int = c.minute ?? 0
        return CGFloat(hours * 60 + rest)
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
    let state: SessionsState
    /// The height of the block in the grid. It decides how many lines the block has.
    var height: CGFloat = 52
    @State private var hover = false
    @State private var details = false

    /// What a block shows at its height. A line of the title takes 13 points, the time 12, the inset 6.
    enum Rows: Equatable {
        /// One line: the title, and the time beside it where the day is wide enough for both.
        case title
        /// Two lines: the title and the time, or the title alone on both lines when it is too long for one.
        case twoLines
        /// The title on up to two lines, and the time.
        case twoLinesAndTime
    }

    static func rows(height: CGFloat) -> Rows { height >= 45 ? .twoLinesAndTime : height >= 32 ? .twoLines : .title }

    var body: some View {
        Button {
            if let id = item.sessionIds.first { state.openFromCalendar(id) } else { details = true }
        } label: {
            HStack(spacing: 0) {
                Rectangle().fill(item.isRecorded ? BrandTokens.coral : SessionsStyle.me.opacity(0.6)).frame(width: 3)
                lines
                    .foregroundStyle(item.declined ? Palette.textTertiary : Palette.text)
                    .padding(.horizontal, 5).padding(.vertical, 3)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(item.isRecorded ? Palette.raised : Palette.surface).opacity(hover ? 1 : 0.92))
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .onHover { hover = $0 }
        .help("\(item.title), \(time)" + (item.isRecorded ? ". Click to open the recording." : ""))
        .accessibilityLabel("\(item.title), \(item.start.date.formatted(.dateTime.weekday(.wide))) \(time)" + (item.isRecorded ? ", recorded" : ""))
        .popover(isPresented: $details, arrowEdge: .trailing) { InviteCard(item: item, state: state) }
        .contextMenu {
            if let id = item.sessionIds.first { Button("Open the recording") { state.openFromCalendar(id) } }
            Button("Details") { details = true }
        }
    }

    private var time: String { item.start.date.formatted(date: .omitted, time: .shortened) }

    /// The text of the block. In a narrow day a long title takes the line of the time: the place
    /// of the block in the grid already says when it is, and the tooltip has the time.
    @ViewBuilder private var lines: some View {
        switch Self.rows(height: height) {
        case .twoLinesAndTime:
            VStack(alignment: .leading, spacing: 1) {
                title(lines: 2)
                timeRow
            }
        case .twoLines:
            ViewThatFits(in: .horizontal) {
                VStack(alignment: .leading, spacing: 1) {
                    title(lines: 1)
                    timeRow
                }
                title(lines: 2)
            }
        case .title:
            // A wide day has the time beside the title. A narrow one gives the line to the title.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    title(lines: 1)
                    timeRow
                }
                title(lines: 1)
            }
        }
    }

    private func title(lines: Int) -> some View {
        Text(item.title).font(.system(size: 11, weight: .semibold)).lineLimit(lines)
            .multilineTextAlignment(.leading)
            .strikethrough(item.declined)
            .place("event title")
    }

    private var timeRow: some View {
        HStack(spacing: 3) {
            // Beside the time, so that a narrow day shows more of the title.
            if item.isRecorded { Image(systemName: "record.circle").font(.system(size: 9)).foregroundStyle(Palette.coralText) }
            Text(time).font(.system(size: 10)).foregroundStyle(Palette.textSecondary).lineLimit(1)
        }
        .place("event time")
    }
}
