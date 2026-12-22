import AppKit
import SwiftUI
import Testing
@testable import BureauMac

/// The tuned table under a real SwiftUI `List`. Asking it for a row that has just left raises an AppKit exception,
/// which ends the app: going from a longer list to a shorter one crashed the first release.
@MainActor
struct TableTunerTests {
    @Observable final class Rows { var ids = Array(0..<12); var card: Int? = nil }

    private struct Sample: View {
        let rows: Rows
        var body: some View {
            List {
                Text("Title").background(TableHighlightOff())
                ForEach(rows.ids, id: \.self) { id in
                    Text("Row \(id)").frame(height: rows.card == id ? 80 : 20).background { if rows.card == id { CardMarker() } }
                }
            }
            .animation(.default, value: rows.ids)
        }
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(350)) }

    @Test func rowsLeavingFromTheEndDontCrash() async throws {
        let rows = Rows()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Sample(rows: rows))
        window.orderBack(nil)
        defer { window.close() }
        try await settle()
        rows.card = 11
        try await settle()
        let table = try #require(window.contentView.flatMap(Self.table))
        let others = table.numberOfRows - rows.ids.count
        for ids in [Array(0..<11), Array(0..<3), [], Array(0..<9), [8], []] {
            rows.ids = ids
            try await settle()
            #expect(table.numberOfRows == ids.count + others)
        }
        #expect(GapDragFeedback.isTuned(table) && table.draggingDestinationFeedbackStyle == .gap, "the table wasn't tuned, so this tested nothing")
    }

    private static func table(in view: NSView) -> NSTableView? {
        (view as? NSTableView) ?? view.subviews.lazy.compactMap { table(in: $0) }.first
    }
}
