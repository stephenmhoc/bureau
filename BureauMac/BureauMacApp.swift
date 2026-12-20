import SwiftUI

@main
struct BureauMacApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    @State private var selection: ListKind? = .today

    var body: some View {
        NavigationSplitView {
            List(ListKind.allCases, selection: $selection) { list in
                Label(list.title, systemImage: list.systemImage)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } detail: {
            if let selection {
                ContentUnavailableView(selection.title, systemImage: selection.systemImage)
                    .navigationTitle(selection.title)
            }
        }
    }
}
