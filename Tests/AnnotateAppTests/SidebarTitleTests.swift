import AnnotateCore
import AppKit
import SwiftUI
import XCTest
@testable import AnnotateApp

/// The head of the sidebar while a recording runs. The person saw the name broken in two
/// lines, "Annota" and "te", beside the button "Stop 00:18": the button was wider than
/// "Record", and the name gave way.
@MainActor
final class SidebarTitleTests: XCTestCase {
    /// The row of the sidebar: 240 pt less 14 pt at each side.
    private let row = SessionsMetrics.sidebarWidth - 28

    override func tearDown() async throws {
        RecordingStatus.shared.update(since: nil, folder: nil)
    }

    private func size<V: View>(_ view: V) -> CGSize {
        let host = NSHostingView(rootView: view)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    private var title: some View {
        Text("Annotate").font(.system(size: 15, weight: .semibold))
    }

    /// The width of the button inside the title row of a given width.
    private func buttonWidth(in width: CGFloat) async throws -> CGFloat {
        let box = WidthBox()
        let view = SidebarTitleRow {
            RecordButton().background(GeometryReader { g in Color.clear.preference(key: WidthKey.self, value: g.size.width) })
        }
        .frame(width: width)
        .onPreferenceChange(WidthKey.self) { box.width = $0 }
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: width, height: 60)
        host.layoutSubtreeIfNeeded()
        for _ in 0..<50 where box.width == 0 { try await Task.sleep(for: .milliseconds(5)) }
        host.layoutSubtreeIfNeeded()
        return box.width
    }

    func testTheNameStaysInOneLineWhileARecordingRuns() async throws {
        let oneLine = size(title.fixedSize()).height
        let button = ButtonSize.small.height
        for seconds in [0, 18, 12 * 60 + 4, 134 * 60 + 5] {
            RecordingStatus.shared.update(since: seconds == 0 ? nil : Date().addingTimeInterval(TimeInterval(-seconds)), folder: nil)
            let height = size(SidebarTitleRow { RecordButton() }.frame(width: row)).height
            XCTAssertEqual(height, max(oneLine, button), accuracy: 1, "after \(seconds) s the row is higher than one line")
            // The name has its whole width, and the button is in the row with it.
            let nameWidth = size(title.fixedSize()).width
            let used = 24 + 8 + nameWidth + 8 + (try await buttonWidth(in: row))
            XCTAssertLessThanOrEqual(used, row + 0.5, "after \(seconds) s the row is \(used) pt wide, the sidebar has \(row)")
        }
    }

    func testTheRowAsItWasBrokeTheName() {
        RecordingStatus.shared.update(since: Date().addingTimeInterval(-18), folder: nil)
        // The row before the fix: the button kept its width, the name took what was left.
        let before = HStack(spacing: 8) {
            AnnotateMark(lineWidth: 3.2).frame(width: 24, height: 24)
            title
            Spacer(minLength: 4)
            RecordButton().fixedSize()
        }
        let oneLine = size(title.fixedSize()).height
        XCTAssertGreaterThan(size(before.frame(width: row)).height, oneLine * 1.5, "this measure sees a name in two lines")
        XCTAssertLessThan(size(SidebarTitleRow { RecordButton() }.frame(width: row)).height, oneLine * 1.5 + 8)
    }

    func testTheButtonSaysStopWhereThereIsRoom() async throws {
        RecordingStatus.shared.update(since: Date().addingTimeInterval(-18), folder: nil)
        // With no limit the button takes its long label, "Stop 00:18".
        let long = size(RecordButton().fixedSize()).width
        let wide = try await buttonWidth(in: 320)
        XCTAssertEqual(wide, long, accuracy: 1, "a wide row shows Stop and the time")
        // The sidebar is shorter: the square and the time stay, the word goes.
        let short = try await buttonWidth(in: row)
        XCTAssertLessThan(short, long - 20)
        XCTAssertGreaterThan(short, 50, "the time and the square still show")
        // With no recording the button reads Record, whole.
        RecordingStatus.shared.update(since: nil, folder: nil)
        let record = try await buttonWidth(in: row)
        XCTAssertEqual(record, size(RecordButton().fixedSize()).width, accuracy: 1)
    }

    func testTheSidebarWithARunningRecording() async throws {
        RecordingStatus.shared.update(since: Date().addingTimeInterval(-18), folder: nil)
        let root = tempFolder()
        setenv("ANNOTATE_SETTINGS_FILE", root.appendingPathComponent("settings.json").path, 1)
        let library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil),
                                   defaults: UserDefaults(suiteName: "annotate.tests.\(UUID().uuidString)")!)
        let state = SessionsState(library: library, settings: SettingsStore(url: root.appendingPathComponent("settings.json")),
                                  calendarAccess: nil, storageBackend: FakeStorage(), background: false, dictionaryStore: nil)
        await state.library.refresh()
        for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            let png = try SessionsWindowTests.png(SessionsWindowTests.host(SessionsRootView(state: state), size: CGSize(width: 820, height: 560),
                                                                       appearance: appearance))
            XCTAssertLessThan(try SessionsWindowTests.holes(png), 0.02, look)
            guard let dir = ProcessInfo.processInfo.environment["ANNOTATE_SNAPSHOT_DIR"] else { continue }
            let url = URL(fileURLWithPath: dir).appendingPathComponent("sidebar-recording-\(look).png")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: url)
        }
        try? FileManager.default.removeItem(at: root)
    }
}

private final class WidthBox: @unchecked Sendable { var width: CGFloat = 0 }

private struct WidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
