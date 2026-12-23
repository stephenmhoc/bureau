import BureauKit
import CoreImage
import SwiftUI

/// How a handwritten note is shown: its page, the words in it, or both. Kept for every note.
enum PageMode: String, CaseIterable, Identifiable {
    case both, page, text

    static let key = "note.pageMode"
    static var saved: PageMode { UserDefaults.standard.string(forKey: key).flatMap(PageMode.init) ?? .both }

    /// The one chosen last is what the next note opens with.
    static func save(_ mode: PageMode) { UserDefaults.standard.set(mode.rawValue, forKey: key) }

    var id: Self { self }
    /// In the menu bar.
    var command: String {
        switch self {
        case .both: "Page and Text"
        case .page: "Page Only"
        case .text: "Text Only"
        }
    }
    var title: String {
        switch self {
        case .both: "Both"
        case .page: "Page"
        case .text: "Text"
        }
    }
    var symbol: String {
        switch self {
        case .both: "rectangle.split.2x1"
        case .page: "scribble.variable"
        case .text: "text.alignleft"
        }
    }
}

/// A page is ink on white paper. By day the paper is a little off white, as the pane is; in Dark Mode it's dark paper with light
/// ink, and coloured ink keeps its colour. Only here: a copy, a file, Quick Look and paper always get the page as it is.
nonisolated enum PageLook {
    private static let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    static func make(_ image: CGImage, dark: Bool) -> CGImage? {
        let paper: [CGFloat] = dark ? [0x2E, 0x2D, 0x2B] : [0xF9, 0xF8, 0xF4], ink: [CGFloat] = dark ? [0xF2, 0xF1, 0xEE] : [0, 0, 0], light: [CGFloat] = [0.299, 0.587, 0.114]
        // How much ink there is goes from 0 on white to 1 on black. In the dark a colour is turned light with its hue kept: twice its
        // lightness less itself.
        func row(_ i: Int) -> CIVector {
            let c = (0..<3).map { j in (paper[i] - ink[i]) / 255 * (dark ? 2 * light[j] - (i == j ? 1 : 0) : i == j ? 1 : 0) }
            return CIVector(x: c[0], y: c[1], z: c[2], w: 0)
        }
        // What isn't drawn on is white too.
        let drawn = CIImage(cgImage: image, options: [.colorSpace: NSNull()])
        let page = drawn.composited(over: CIImage(color: .white).cropped(to: drawn.extent)).applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": row(0), "inputGVector": row(1), "inputBVector": row(2), "inputBiasVector": CIVector(x: ink[0] / 255, y: ink[1] / 255, z: ink[2] / 255, w: 0)])
        return context.createCGImage(page, from: page.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}

/// Pages as they were last shown, so going back to one doesn't blink. Only of the library that's open.
@MainActor
enum PageCache {
    private static let images = { let c = NSCache<NSString, CGImage>(); c.totalCostLimit = 120 << 20; return c }()
    private static weak var store: AttachmentStore?

    private static func key(_ id: UUID, _ pixels: Int, _ dark: Bool) -> NSString { "\(id)/\(pixels)/\(dark)" as NSString }

    static func known(_ id: UUID, _ pixels: Int, dark: Bool, in store: AttachmentStore?) -> CGImage? { store === self.store ? images.object(forKey: key(id, pixels, dark)) : nil }

    static func clear() {
        images.removeAllObjects()
        store = nil
    }

    static func load(_ id: UUID, _ pixels: Int, dark: Bool, from store: AttachmentStore) async throws -> CGImage {
        if let known = known(id, pixels, dark: dark, in: store) { return known }
        guard let page = try await store.thumbnail(for: id, maxPixels: pixels) else { throw AttachmentStore.Failure.notAnImage }
        try Task.checkCancellation()
        guard let shown = await Task.detached(priority: .userInitiated, operation: { PageLook.make(page, dark: dark) }).value else { throw AttachmentStore.Failure.notAnImage }
        if store !== self.store { (self.store, _) = (store, images.removeAllObjects()) }
        images.setObject(shown, forKey: key(id, pixels, dark), cost: shown.bytesPerRow * shown.height)
        return shown
    }
}

/// How the page being shown is getting on, for what's around it.
@Observable
final class PageLoad {
    fileprivate(set) var image: CGImage?
    /// Why it can't be shown.
    fileprivate(set) var trouble: String?
    fileprivate var tries = 0
    func retry() { trouble = nil; tries += 1 }
}

/// A handwritten page. It fills the space it's given, which should have the page's shape.
struct PagePicture: View {
    let id: UUID
    var load: PageLoad
    /// In a list, where there's no room to say what went wrong.
    var isSmall = false
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSlow = false

    static let paper = Color(light: Color(hex: 0xF9F8F4), dark: Color(hex: 0x2E2D2B))

    /// Disconnected: no page stays in memory.
    static func forget() { PageCache.clear() }

    /// The page's own shape, or a tablet's until its record is here.
    static func size(_ id: UUID, in store: AttachmentStore?) -> CGSize {
        guard let a = store?.attachment(id), let w = a.width, let h = a.height, w > 0, h > 0 else { return CGSize(width: 1404, height: 1872) }
        return CGSize(width: w, height: h)
    }

    var body: some View {
        GeometryReader { geo in
            // In steps, so resizing doesn't load it again each time.
            let pixels = geo.size.height < 1 ? 0 : isSmall ? 256 : max(1, Int((max(geo.size.width, geo.size.height) * scale / 512).rounded(.up))) * 512, isDark = scheme == .dark
            let shown = PageCache.known(id, pixels, dark: isDark, in: app.attachments) ?? load.image
            ZStack {
                Self.paper
                if let shown {
                    Image(decorative: shown, scale: 1).resizable().interpolation(.high).scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                        .id(ObjectIdentifier(shown)).transition(.opacity)
                } else if isSmall {
                } else if let trouble = load.trouble {
                    VStack(spacing: 8) {
                        Image(systemName: "scribble.variable").font(.system(size: 28, weight: .light)).foregroundStyle(.tertiary)
                        Text(trouble).multilineTextAlignment(.center).foregroundStyle(Palette.muted)
                        Button("Try Again") { load.retry() }.buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(Palette.textButton)
                    }
                    .font(.system(size: 12.5))
                    .padding(20)
                } else if isSlow {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: shown.map(ObjectIdentifier.init))
            // Again once it has synced, if it couldn't be had before.
            .task(id: [AnyHashable(id), AnyHashable(pixels), AnyHashable(isDark), AnyHashable(load.tries), load.trouble == nil ? nil : AnyHashable(app.syncStatus.lastSynced)]) {
                await show(pixels, isDark)
            }
        }
    }

    private func show(_ pixels: Int, _ isDark: Bool) async {
        // Not laid out, such as while only the text is showing.
        guard pixels > 0 else { return }
        let waiting = Task {
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { isSlow = true }
        }
        defer { waiting.cancel(); isSlow = false }
        do {
            guard let store = app.attachments else { throw AttachmentStore.Failure.offline }
            let image = try await PageCache.load(id, pixels, dark: isDark, from: store)
            guard !Task.isCancelled else { return }
            (load.image, load.trouble) = (image, nil)
        } catch {
            guard !Task.isCancelled else { return }
            // The one before stays only while this one is coming.
            (load.image, load.trouble) = (nil, (error as? AttachmentStore.Failure)?.description ?? "This couldn’t be opened.")
        }
    }
}

/// The page small, in a row: the top of it, where there's most to know it by.
struct PageThumbnail: View {
    let id: UUID
    @State private var load = PageLoad()

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        Color.clear.overlay(alignment: .top) { PagePicture(id: id, load: load, isSmall: true).aspectRatio(3 / 4, contentMode: .fill) }
            .frame(width: 36, height: 46)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Palette.rim, lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

enum PageWords {
    /// Beside a to-do that was mine before its page was read: "Same as your to-do from 8:20am".
    static func same(_ t: Todo, today: Day, calendar: Calendar) -> String {
        t.createdAt == .distantPast ? "Same as a to-do of yours" : "Same as your to-do from " + DayText.edited(t.createdAt, today: today, calendar: calendar).replacing("Yesterday", with: "yesterday")
    }
}
