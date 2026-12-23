import BureauKit
import Observation
import UIKit

/// An image in a note, over the room its line leaves: the space at once, then a picture no larger than it's shown, then, quietly,
/// how sending it is getting on.
class NotePictureView: UIView {
    private(set) var id: UUID?
    private(set) var picture: NoteImage?
    /// Where its line starts in the text.
    var location = 0
    var image: UIImage? { imageView.image }
    /// The attachment its image is of, and whether that's still another than the one it should show.
    private var shown: UUID?
    var isLate: Bool { id != nil && shown != id }
    /// Why it isn't shown. A tap tries again.
    private(set) var trouble: String?
    var onTap: (NotePictureView, _ onStatus: Bool) -> Void = { _, _ in }
    var menu: (NotePictureView) -> UIMenu? = { _ in nil }

    /// Whether another picture waits until it's here to take the place of the one that's showing.
    var keepsOld: Bool { false }
    /// How tall the whole picture is.
    var pixelHeight: CGFloat { bounds.height }
    /// Its image, if it has been made before, and making it.
    func known(_ id: UUID, _ pixels: Int, in files: AttachmentStore?) -> CGImage? { files?.knownThumbnail(for: id, maxPixels: pixels) }
    func make(_ id: UUID, _ pixels: Int, from files: AttachmentStore) async throws -> CGImage? { try await files.thumbnail(for: id, maxPixels: pixels) }
    /// A picture is in place.
    func arrived() {}
    func words(for failure: AttachmentStore.Failure) -> String { failure.description }

    private weak var files: AttachmentStore?
    private var pixels = 0
    private var loading: Task<Void, Never>?, waiting: Task<Void, Never>?
    let imageView = UIImageView()
    private let message = UIButton(configuration: .plain())
    private let status = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial)), statusLabel = UILabel()

    init() {
        super.init(frame: .zero)
        layer.cornerCurve = .continuous
        layer.cornerRadius = 12
        clipsToBounds = true
        backgroundColor = UIColor(Palette.pill)
        imageView.contentMode = .scaleAspectFill
        message.isUserInteractionEnabled = false
        message.configuration?.imagePlacement = .top
        message.configuration?.imagePadding = 6
        message.configuration?.baseForegroundColor = UIColor(Palette.muted)
        message.configuration?.titleTextAttributesTransformer = .init { var a = $0; a.font = .preferredFont(forTextStyle: .footnote); return a }
        message.titleLabel?.numberOfLines = 3
        message.isHidden = true
        status.cornerConfiguration = .capsule()
        status.clipsToBounds = true
        status.isHidden = true
        statusLabel.font = .preferredFont(forTextStyle: .caption1, compatibleWith: UITraitCollection(preferredContentSizeCategory: min(traitCollection.preferredContentSizeCategory, .extraExtraLarge)))
        statusLabel.textColor = .label
        status.contentView.addSubview(statusLabel)
        for v in [imageView, message, status] { addSubview(v) }
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        addInteraction(UIContextMenuInteraction(delegate: self))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func tapped(_ g: UITapGestureRecognizer) { onTap(self, isOnStatus(g.location(in: self))) }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        message.frame = bounds.insetBy(dx: 8, dy: 4)
        let fits = statusLabel.sizeThatFits(CGSize(width: bounds.width - 32, height: 40)), height = fits.height + 10
        status.frame = CGRect(x: 8, y: bounds.maxY - height - 8, width: min(fits.width + 20, bounds.width - 16), height: height)
        statusLabel.frame = CGRect(x: 10, y: 5, width: status.bounds.width - 20, height: fits.height)
    }

    /// Shows an attachment at the view's size. Again and again while scrolling and typing, so it does nothing if it has it already.
    func show(_ picture: NoteImage, from files: AttachmentStore?, scale: CGFloat) {
        defer { self.picture = picture }
        // In steps, so turning or resizing a window finds most of them made already.
        let pixels = Int((max(bounds.width, pixelHeight) * scale / 256).rounded(.up)) * 256
        guard id != picture.id || self.pixels != pixels || self.files !== files else { return }
        let isNew = id != picture.id || self.files !== files
        if id != picture.id, !keepsOld { clear() }
        (id, self.files, self.pixels) = (picture.id, files, pixels)
        load()
        // Watching it goes on by itself.
        if isNew { follow() }
    }

    /// Lets the picture go, for when it's scrolled away.
    func clear() {
        loading?.cancel()
        waiting?.cancel()
        (id, picture, trouble, imageView.image, shown, pixels) = (nil, nil, nil, nil, nil, 0)
        message.isHidden = true
        status.isHidden = true
    }

    func load() {
        guard let id else { return }
        loading?.cancel()
        trouble = nil
        let files = files, pixels = pixels
        if let known = known(id, pixels, in: files) {
            message.isHidden = true
            imageView.image = UIImage(cgImage: known)
            shown = id
            arrived()
            return
        }
        loading = Task { [weak self] in
            // Flicked past, it was never wanted.
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled else { return }
            let began = ContinuousClock.now
            do {
                // Before its turn, so one that's slow to come doesn't hold up those already here.
                try await files?.fetch(id)
                let made = try await PictureQueue.shared.run { () throws -> UIImage in
                    guard let self, let files else { throw AttachmentStore.Failure.missing }
                    guard let image = try await self.make(id, pixels, from: files) else { throw AttachmentStore.Failure.notAnImage }
                    return UIImage(cgImage: image)
                }
                guard let self, self.id == id, !Task.isCancelled else { return }
                self.message.isHidden = true
                let show = { self.imageView.image = made; self.shown = id; self.arrived() }
                if ContinuousClock.now - began < .milliseconds(60) || self.imageView.image != nil { show() } else {
                    UIView.transition(with: self.imageView, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction], animations: show)
                }
            } catch {
                guard let self, self.id == id, !Task.isCancelled, !(error is CancellationError) else { return }
                self.fail((error as? AttachmentStore.Failure) ?? .offline)
            }
        }
    }

    private func fail(_ failure: AttachmentStore.Failure) {
        guard imageView.image == nil else { return retry(failure) }
        trouble = words(for: failure)
        arrived()
        let symbol = switch failure { case .offline, .notUploadedYet: "icloud.slash"; case .missing: "photo"; default: "exclamationmark.triangle" }
        message.configuration?.image = UIImage(systemName: symbol)
        message.configuration?.title = bounds.width > 150 ? trouble : nil
        message.isHidden = false
        retry(failure)
    }

    private func retry(_ failure: AttachmentStore.Failure) {
        guard failure == .offline || failure == .notUploadedYet else { return }
        // Another device may send it any moment, which nothing else would say.
        loading = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { self?.load() }
        }
    }

    // MARK: Sending

    private func follow() {
        guard let id, let files else { return }
        let now = withObservationTracking { files.state(of: id) } onChange: { [weak self] in
            Task { @MainActor in if self?.id == id { self?.follow() } }
        }
        waiting?.cancel()
        switch now {
        case .stored: say(nil)
        case .failed: say("exclamationmark.circle.fill", "Not sent. Tap to retry", color: UIColor(Palette.due))
        case .waiting, .uploading:
            // Most are sent before there's anything to say.
            waiting = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled else { return }
                self?.say(now == .uploading ? "arrow.up" : "clock", now == .uploading ? "Sending" : "Waiting to send")
            }
        }
    }

    var failure: String? { if let id, case .failed(let why)? = files?.state(of: id) { why } else { nil } }

    /// Whether a point is on the note that it wasn't sent.
    private func isOnStatus(_ p: CGPoint) -> Bool { failure != nil && !status.isHidden && status.frame.insetBy(dx: -10, dy: -10).contains(p) }

    private func say(_ symbol: String?, _ words: String = "", color: UIColor = .secondaryLabel) {
        let hides = symbol == nil
        if let symbol, let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1)) {
            let text = NSMutableAttributedString(attachment: NSTextAttachment(image: image.withTintColor(color, renderingMode: .alwaysOriginal)))
            if bounds.width > 130 { text.append(NSAttributedString(string: " " + words)) }
            statusLabel.attributedText = text
            setNeedsLayout()
        }
        guard status.isHidden != hides else { return }
        UIView.transition(with: status, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction]) { self.status.isHidden = hides }
    }
}

extension NotePictureView: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard image != nil, let menu = menu(self) else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in menu })
    }
}

/// Two pictures are read at a time, the newest asked for first: each may be a photo of many megabytes to open and shrink.
final class PictureQueue {
    static let shared = PictureQueue()
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func run<T>(_ work: () async throws -> T) async throws -> T {
        if running >= 2 { await withCheckedContinuation { waiting.append($0) } } else { running += 1 }
        defer { if let next = waiting.popLast() { next.resume() } else { running -= 1 } }
        // Scrolled away while it waited.
        try Task.checkCancellation()
        return try await work()
    }
}
