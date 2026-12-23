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

/// The share sheet's form on its own: `-BureauShareForm YES`, or `note`, `text` or `photos` for a note of a page, of text or of
/// pictures. `-BureauShareForm pick` has the notes to add to.
struct ShareFormPreview: View {
    let library: Library
    static var isWanted: Bool { UserDefaults.standard.string(forKey: "BureauShareForm") != nil }
    private let mode = UserDefaults.standard.string(forKey: "BureauShareForm") ?? ""
    private let defaults = UserDefaults(suiteName: "ShareFormPreview")!

    var body: some View {
        let page = ["YES", "note", "pick"].contains(mode)
        let title = page ? "Offsite venues near the coast" : nil, url = page ? URL(string: "https://example.com/venues") : nil
        let text = mode == "note" ? "The Old Lifeboat House sleeps fourteen, with one long table and a wood stove. Ask for the week after Easter." :
            mode == "text" ? "Packing list\nWalking boots, a torch and the good coffee.\n\nAsk Priya about the tent." : nil
        defaults.set(mode != "YES", forKey: "ShareMakesNote")
        return Color.gray.sheet(isPresented: .constant(true)) {
            ShareForm(item: SharedItem(title: title, url: url, text: text), capture: NoteCapture(title: title, url: url, text: text),
                      files: mode == "photos" ? Self.files : [],
                      choices: .init(snapshot: library.snapshot, tags: library.allTags), defaults: defaults,
                      notes: { (try? NoteSummary.notes(in: library.store, matching: $0)) ?? [] }, save: { new in
                switch new {
                case .todo(let todo): _ = try todo.add(to: library)
                case .note(let note): try note.add(to: library)
                }
            }, close: {}, picksNote: mode == "pick")
        }
    }

    private static let files: [SharedFile] = {
        let folder = FileManager.default.temporaryDirectory, sizes = [CGSize(width: 1200, height: 900), CGSize(width: 900, height: 1200)]
        let pictures = sizes.enumerated().map { i, size in
            let url = folder.appending(path: "Sample \(i).jpg")
            let image = UIGraphicsImageRenderer(size: size).image { c in
                let colors = [UIColor(Color(hex: i == 0 ? 0x7FB2D9 : 0xE8B27A)).cgColor, UIColor(Color(hex: i == 0 ? 0xF4D9A8 : 0x8C5A7A)).cgColor]
                c.cgContext.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil)!, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            try? image.jpegData(compressionQuality: 0.8)?.write(to: url)
            return SharedFile(url: url, type: .jpeg)
        }
        let pdf = folder.appending(path: "Floor plan.pdf")
        try? Data("%PDF".utf8).write(to: pdf)
        return pictures + [SharedFile(url: pdf, type: .pdf)]
    }()
}
#endif
