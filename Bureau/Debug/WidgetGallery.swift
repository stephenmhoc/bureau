#if DEBUG
import BureauKit
import SwiftUI
import WidgetKit

/// Every widget at once, from the library shown, to look at without adding them to a Home Screen:
/// `-BureauSampleData YES -BureauWidgetGallery YES`, with `-BureauWidgetMode tinted` or `empty`. Tinted is close, not
/// exact: the system also flattens each colour to one, which `luminanceToAlpha` stands in for.
struct WidgetGallery: View {
    let library: Library
    private let mode = UserDefaults.standard.string(forKey: "BureauWidgetMode")
    private let sizes: [(WidgetFamily, CGSize)] = [
        (.systemSmall, CGSize(width: 158, height: 158)), (.systemMedium, CGSize(width: 338, height: 158)),
        (.systemLarge, CGSize(width: 338, height: 354)), (.systemExtraLarge, CGSize(width: 634, height: 306)),
    ]
    private let accessories: [(WidgetFamily, CGSize)] = [
        (.accessoryCircular, CGSize(width: 72, height: 72)), (.accessoryRectangular, CGSize(width: 160, height: 72)),
        (.accessoryInline, CGSize(width: 230, height: 26)),
    ]

    static var isWanted: Bool { UserDefaults.standard.bool(forKey: "BureauWidgetGallery") }

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) { ForEach(accessories, id: \.0) { accessory($0.0, $0.1) } }
                ForEach(sizes, id: \.0) { family, size in
                    HStack(alignment: .top, spacing: 14) {
                        home(family, size, .today)
                        if family == .systemSmall { home(family, size, .upcoming) }
                    }
                }
            }
            .padding(16)
        }
        .background(LinearGradient(colors: [Color(hex: 0x28506E), Color(hex: 0x7FA3AE), Color(hex: 0xD9B48A)], startPoint: .top, endPoint: .bottom))
    }

    private func glance(_ list: ListID) -> ListGlance {
        let s = mode == "empty" ? LibrarySnapshot() : library.snapshot
        return ListGlance(list, name: list.title(in: s), in: s, at: .now, keeping: .now.addingTimeInterval(-3600))
    }

    @ViewBuilder private func home(_ family: WidgetFamily, _ size: CGSize, _ list: ListID) -> some View {
        let view = ListWidgetView(glance: glance(list), family: family).padding(16).frame(width: size.width, height: size.height)
        if mode == "tinted" {
            view.environment(\.widgetRenderingMode, .accented).environment(\.colorScheme, .dark)
                .luminanceToAlpha().foregroundStyle(.white)
                .colorInvert()
                .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.black.opacity(0.45)))
        } else {
            view.background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Palette.pane))
        }
    }

    private func accessory(_ family: WidgetFamily, _ size: CGSize) -> some View {
        ListWidgetView(glance: glance(.today), family: family).frame(width: size.width, height: size.height)
            .environment(\.widgetRenderingMode, .vibrant).environment(\.colorScheme, .dark)
            .foregroundStyle(.white)
            .background(RoundedRectangle(cornerRadius: 14).fill(.black.opacity(0.18)))
    }
}

/// The share sheet's form on its own: `-BureauShareForm YES`.
struct ShareFormPreview: View {
    let library: Library
    static var isWanted: Bool { UserDefaults.standard.bool(forKey: "BureauShareForm") }

    var body: some View {
        Color.gray.sheet(isPresented: .constant(true)) {
            ShareForm(item: SharedItem(title: "Offsite venues near the coast", url: URL(string: "https://example.com/venues"), text: nil),
                      choices: .init(snapshot: library.snapshot, tags: library.allTags), save: { _ = try $0.add(to: library) }, close: {})
        }
    }
}
#endif
