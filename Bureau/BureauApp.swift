import SwiftUI

@main
struct BureauApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                List(ListKind.allCases) { list in
                    NavigationLink(value: list) {
                        Label(list.title, systemImage: list.systemImage)
                    }
                }
                .navigationTitle("Bureau")
                .navigationDestination(for: ListKind.self) { list in
                    ContentUnavailableView(list.title, systemImage: list.systemImage)
                }
            }
        }
    }
}
