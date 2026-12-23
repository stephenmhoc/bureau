import BureauCore
import BureauKit
import UIKit

extension PageMode {
    /// In the menu bar.
    var command: String { switch self { case .both: "Page and Text"; case .page: "Page Only"; case .text: "Text Only" } }

    /// The one chosen last is what the next note opens with.
    static func save(_ mode: PageMode) { UserDefaults.standard.set(mode.rawValue, forKey: key) }
}

extension Note {
    /// Its page, called what the page is.
    var pageImage: NoteImage? { page.map { NoteImage(id: $0, alt: scan?.pageName ?? "") } }
}

/// The page a note was written on: its image, called what the page is, and its height for a width of 1.
struct NotePaper: Equatable {
    var image: NoteImage
    var ratio: CGFloat

    /// A tablet's page, until its record says otherwise.
    static let usual: CGFloat = 1872 / 1404

    init(_ image: NoteImage, width: Int?, height: Int?) {
        self.image = image
        ratio = if let width, let height, width > 0, height > 0 { min(max(CGFloat(height) / CGFloat(width), 0.3), 4) } else { Self.usual }
    }
}

/// Where a handwritten note's page and its text go, across.
struct PaperPlan: Equatable {
    /// The margin, and the width of everything between the two.
    var side: CGFloat, column: CGFloat
    /// The page as it's shown. Cut off below when it's over the text, which would otherwise start off the screen.
    var page: CGSize?
    var isBeside = false
    static let gap: CGFloat = 28

    /// Where the text starts and how wide it is.
    var textLeft: CGFloat { isBeside ? side + (page?.width ?? 0) + Self.gap : side }
    var textWidth: CGFloat { isBeside ? column - (page?.width ?? 0) - Self.gap : column }

    init(in size: CGSize, bodySize: CGFloat, ratio: CGFloat?, shows: PageMode) {
        let margin: CGFloat = size.width < 500 ? 20 : 40, room = max(0, size.width - margin * 2)
        // The longest line that's comfortable to read, and what's in sight under the buttons.
        let line = bodySize * 40, sight = max(240, size.height - 160)
        func centre() { side = max(margin, (size.width - column) / 2) }
        (side, column) = (margin, min(room, line))
        defer { centre() }
        guard let ratio, shows != .text, room > 0 else { return }
        if shows == .page {
            let width = min(room, max(sight * 0.94 / ratio, 280))
            page = CGSize(width: width, height: (width * ratio).rounded())
            column = max(width, min(room, 320))
            return
        }
        let width = min(room * 0.44, sight * 0.94 / ratio, 560).rounded()
        if room >= 540, width >= 200, room - width - Self.gap >= max(280, bodySize * 14) {
            isBeside = true
            page = CGSize(width: width, height: (width * ratio).rounded())
            column = min(room, width + Self.gap + line)
        } else {
            page = CGSize(width: column, height: min(column * ratio, max(column * 0.72, sight * (size.width < 500 ? 0.36 : 0.5))).rounded())
        }
    }
}

/// A handwritten page in its note, on dark paper in the dark. One that has been written on again takes the place of the
/// old one only once it's here.
final class NotePaperView: NotePictureView {
    /// The whole page's height at this width, which can be more than there's room for.
    var whole: CGFloat = 0 { didSet { if whole != oldValue { setNeedsLayout() } } }
    private let fade = CAGradientLayer(), spinner = UIActivityIndicatorView(style: .medium), glow = UIView()
    private var slow: Task<Void, Never>?

    override init() {
        super.init()
        layer.cornerRadius = 16
        layer.borderWidth = 1 / max(1, traitCollection.displayScale)
        backgroundColor = UIColor(Palette.tray)
        fade.isHidden = true
        layer.insertSublayer(fade, above: imageView.layer)
        spinner.hidesWhenStopped = true
        addSubview(spinner)
        glow.isUserInteractionEnabled = false
        glow.layer.cornerCurve = .continuous
        glow.layer.cornerRadius = 16
        glow.layer.borderWidth = 3
        glow.layer.borderColor = UIColor(Palette.star).cgColor
        glow.alpha = 0
        addSubview(glow)
        hoverStyle = UIHoverStyle(effect: .highlight, shape: .rect(cornerRadius: 16))
        isAccessibilityElement = true
        colour()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: NotePaperView, _) in
            v.colour()
            v.load()
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var isDark: Bool { traitCollection.userInterfaceStyle == .dark }

    private func colour() {
        let paper = UIColor(PagePicture.paper).resolvedColor(with: traitCollection)
        layer.borderColor = UIColor(Palette.rim).resolvedColor(with: traitCollection).cgColor
        fade.colors = [paper.withAlphaComponent(0).cgColor, paper.cgColor]
    }

    override func known(_ id: UUID, _ pixels: Int, in files: AttachmentStore?) -> CGImage? { PageCache.known(id, pixels, dark: isDark, in: files) }
    override func make(_ id: UUID, _ pixels: Int, from files: AttachmentStore) async throws -> CGImage? { try await PageCache.load(id, pixels, dark: isDark, from: files) }

    override var keepsOld: Bool { true }
    override var pixelHeight: CGFloat { max(bounds.height, whole) }

    /// How much of the page there's room for, from its top.
    var shown: CGFloat { whole > 0 ? min(1, bounds.height / whole) : 1 }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height, whole))
        glow.frame = bounds
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = CGRect(x: 0, y: bounds.height - 44, width: bounds.width, height: 44)
        fade.isHidden = shown > 0.995 || image == nil
        CATransaction.commit()
    }

    override func load() {
        slow?.cancel()
        super.load()
        guard image == nil else { return arrived() }
        slow = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled, let self, image == nil, trouble == nil { spinner.startAnimating() }
        }
    }

    override func arrived() {
        slow?.cancel()
        spinner.stopAnimating()
        setNeedsLayout()
    }

    override func words(for failure: AttachmentStore.Failure) -> String {
        switch failure {
        case .offline: "The page will load when you’re back online."
        case .missing, .notUploadedYet: "The page hasn’t arrived yet."
        default: super.words(for: failure)
        }
    }

    /// Something that was searched for is written on it. Where on it nobody knows.
    func light() {
        glow.alpha = 1
        UIView.animate(withDuration: 0.6, delay: 1.6, options: [.curveEaseOut, .allowUserInteraction]) { self.glow.alpha = 0 }
    }

    override var accessibilityLabel: String? {
        get { "Handwritten page" + (picture.map { $0.alt.isEmpty ? "" : ", " + $0.alt } ?? "") }
        set {}
    }
    override var accessibilityValue: String? {
        get { trouble ?? (image == nil ? "Loading" : nil) }
        set {}
    }
    override var accessibilityHint: String? {
        get { trouble != nil ? "Tries again" : image == nil ? nil : "Opens it full screen" }
        set {}
    }
    override var accessibilityTraits: UIAccessibilityTraits {
        get { [.image, .button] }
        set {}
    }
    override func accessibilityActivate() -> Bool { onTap(self, false); return true }
}
