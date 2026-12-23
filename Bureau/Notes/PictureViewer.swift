import BureauKit
import BureauPublish
import Photos
import QuickLook
import UIKit

/// One image, full screen: pinch or double-tap to zoom, drag down to put it back.
final class PictureViewer: UIViewController, UIScrollViewDelegate {
    private let picture: NoteImage, files: AttachmentStore
    private let scroll = UIScrollView(), imageView = UIImageView()
    /// nil when the note can't be changed.
    private let describe: ((String) -> Void)?, delete: (() -> Void)?
    private var words: String
    private var fitted = CGSize.zero
    private var hidesBars = false
    private var isPaper = false
    private var loading: Task<Void, Never>?

    /// - Parameters:
    ///   - source: where it is in the page now, to grow out of and go back to.
    ///   - shown: how much of the image that shows, from its top.
    ///   - isPaper: a handwritten page, on dark paper in the dark. What's shared and saved is the page as it is.
    static func present(_ picture: NoteImage, _ thumbnail: UIImage?, from presenter: UIViewController, files: AttachmentStore,
                        source: @escaping () -> UIView?, shown: @escaping () -> CGFloat = { 1 }, isPaper: Bool = false, describe: ((String) -> Void)?, delete: (() -> Void)?) {
        let viewer = PictureViewer(picture, thumbnail, files, describe, delete), nav = UINavigationController(rootViewController: viewer)
        viewer.isPaper = isPaper
        nav.isToolbarHidden = false
        nav.modalPresentationStyle = .fullScreen
        let options = UIViewController.Transition.ZoomOptions()
        // Zoomed in, a drag moves the image instead.
        options.interactiveDismissShouldBegin = { [weak viewer] context in
            guard let viewer else { return true }
            return context.willBegin && viewer.scroll.zoomScale <= viewer.scroll.minimumZoomScale + 0.01
        }
        // The image lands on itself, not on the whole screen.
        options.alignmentRectProvider = { [weak viewer] context in viewer?.place(of: shown(), in: context.zoomedViewController.view) }
        nav.preferredTransition = .zoom(options: options) { _ in source() }
        presenter.present(nav, animated: true)
    }

    private init(_ picture: NoteImage, _ thumbnail: UIImage?, _ files: AttachmentStore, _ describe: ((String) -> Void)?, _ delete: (() -> Void)?) {
        (self.picture, self.files, self.describe, self.delete, words) = (picture, files, describe, delete, picture.alt)
        super.init(nibName: nil, bundle: nil)
        imageView.image = thumbnail
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        scroll.delegate = self
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.decelerationRate = .fast
        scroll.addSubview(imageView)
        view.addSubview(scroll)
        imageView.isAccessibilityElement = true
        imageView.accessibilityTraits = .image
        showWords()

        let twice = UITapGestureRecognizer(target: self, action: #selector(zoom)), once = UITapGestureRecognizer(target: self, action: #selector(toggleBars))
        twice.numberOfTapsRequired = 2
        once.require(toFail: twice)
        for g in [twice, once] { scroll.addGestureRecognizer(g) }

        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        var items: [UIBarButtonItem] = [button("Share", "square.and.arrow.up") { $0.share($1) }, .flexibleSpace(), button("Save to Photos", "square.and.arrow.down") { $0.save($1) }]
        if describe != nil { items += [.flexibleSpace(), button("Describe Image", "text.below.photo") { v, _ in v.askForWords() }] }
        if delete != nil { items += [.flexibleSpace(), button("Delete", "trash") { $0.confirmDelete($1) }] }
        toolbarItems = items

        if isPaper { registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: PictureViewer, _) in v.load(v.traitCollection) } } else { load(traitCollection) }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        // Only now is it known whether it's dark.
        if isPaper, loading == nil { load(traitCollection) }
    }

    private func load(_ traits: UITraitCollection) {
        loading?.cancel()
        loading = Task { [weak self, files, picture, isPaper, isDark = traits.userInterfaceStyle == .dark] in
            // Enough to zoom into, without holding a camera's whole frame.
            let full = isPaper ? try? await PageCache.load(picture.id, 3072, dark: isDark, from: files) : try? await files.thumbnail(for: picture.id, maxPixels: 3072)
            guard let full, !Task.isCancelled, let self else { return }
            self.imageView.image = UIImage(cgImage: full)
            self.fit(resets: self.scroll.zoomScale <= self.scroll.minimumZoomScale)
        }
    }

    private func button(_ title: String, _ symbol: String, _ action: @escaping (PictureViewer, UIBarButtonItem) -> Void) -> UIBarButtonItem {
        let item = UIBarButtonItem()
        item.primaryAction = UIAction(title: title, image: UIImage(systemName: symbol)) { [weak self, weak item] _ in if let self, let item { action(self, item) } }
        return item
    }

    override var keyCommands: [UIKeyCommand]? {
        let leave = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(leave))
        leave.wantsPriorityOverSystemBehavior = true
        return [leave]
    }
    override var canBecomeFirstResponder: Bool { true }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }
    @objc private func leave() { dismiss(animated: true) }

    override func accessibilityPerformEscape() -> Bool {
        dismiss(animated: true)
        return true
    }

    override var prefersStatusBarHidden: Bool { hidesBars }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }
    override var prefersHomeIndicatorAutoHidden: Bool { hidesBars }

    // MARK: Zooming

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard scroll.frame != view.bounds else { return }
        scroll.frame = view.bounds
        fit(resets: true)
    }

    /// The image fills the screen's width or height at a scale of 1, whichever comes first.
    private func fit(resets: Bool) {
        guard let size = imageView.image?.size, size.width > 0, size.height > 0, scroll.bounds.width > 0 else { return }
        let scale = min(scroll.bounds.width / size.width, scroll.bounds.height / size.height)
        scroll.maximumZoomScale = max(3, 1 / scale)
        guard resets else { return }
        fitted = CGSize(width: size.width * scale, height: size.height * scale)
        scroll.minimumZoomScale = 1
        scroll.zoomScale = 1
        imageView.frame = CGRect(origin: .zero, size: fitted)
        scroll.contentSize = fitted
        centre()
    }

    /// Where the top of the image is on screen.
    private func place(of part: CGFloat, in view: UIView) -> CGRect? {
        guard let size = imageView.image?.size, size.width > 0, size.height > 0, view.bounds.width > 0 else { return nil }
        let scale = min(view.bounds.width / size.width, view.bounds.height / size.height), whole = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: (view.bounds.width - whole.width) / 2, y: (view.bounds.height - whole.height) / 2, width: whole.width, height: whole.height * part)
    }

    private func centre() {
        let x = max(0, (scroll.bounds.width - scroll.contentSize.width) / 2), y = max(0, (scroll.bounds.height - scroll.contentSize.height) / 2)
        scroll.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centre() }

    @objc private func zoom(_ g: UITapGestureRecognizer) {
        guard scroll.zoomScale <= scroll.minimumZoomScale + 0.01 else { return scroll.setZoomScale(1, animated: true) }
        // Up to filling the screen, or half as far again if it nearly does.
        let fill = max(scroll.bounds.width / fitted.width, scroll.bounds.height / fitted.height), scale = min(scroll.maximumZoomScale, max(2, fill))
        let p = g.location(in: imageView), size = CGSize(width: scroll.bounds.width / scale, height: scroll.bounds.height / scale)
        scroll.zoom(to: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }

    @objc private func toggleBars() {
        hidesBars.toggle()
        navigationController?.setNavigationBarHidden(hidesBars, animated: true)
        navigationController?.setToolbarHidden(hidesBars, animated: true)
        UIView.animate(withDuration: 0.25) {
            self.view.backgroundColor = self.hidesBars ? .black : .systemBackground
            self.setNeedsStatusBarAppearanceUpdate()
            self.setNeedsUpdateOfHomeIndicatorAutoHidden()
        }
    }

    // MARK: What can be done with it

    private func showWords() { imageView.accessibilityLabel = words.isEmpty ? "Image" : words }

    private func share(_ item: UIBarButtonItem) {
        Task {
            do { try await NoteFile.share(picture.id, named: words, files: files, from: self) { $0.sourceItem = item } } catch { say("Couldn’t share the image", error) }
        }
    }

    private func save(_ item: UIBarButtonItem) {
        item.isEnabled = false
        Task {
            defer { item.isEnabled = true }
            do {
                try await NoteFile.saveToPhotos(picture.id, files: files)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                item.image = UIImage(systemName: "checkmark")
                try? await Task.sleep(for: .seconds(1.5))
                item.image = UIImage(systemName: "square.and.arrow.down")
            } catch { say("Couldn’t save the image", error) }
        }
    }

    private func askForWords() {
        let alert = UIAlertController(title: "Describe Image", message: "VoiceOver reads this, and it goes with the image when it’s published.", preferredStyle: .alert)
        alert.addTextField { [words] in
            $0.text = words
            $0.placeholder = "What it shows"
            $0.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        let done = UIAlertAction(title: "Done", style: .default) { [weak self, weak alert] _ in
            guard let self, let new = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            words = new
            showWords()
            describe?(new)
        }
        alert.addAction(done)
        alert.preferredAction = done
        present(alert, animated: true)
    }

    private func confirmDelete(_ item: UIBarButtonItem) {
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Delete Image", style: .destructive) { [weak self] _ in self?.dismiss(animated: true) { self?.delete?() } })
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceItem = item
        present(sheet, animated: true)
    }

    private func say(_ title: String, _ error: any Error) {
        present(NoteFile.alert(title, error), animated: true)
    }
}

/// An attachment on its way out of Bureau, as a file: to the share sheet, Photos or Quick Look. The file is a copy no longer
/// encrypted, so it goes as soon as whatever wanted it is done.
enum NoteFile {
    private static let folder = FileManager.default.temporaryDirectory.appending(path: "NoteFiles", directoryHint: .isDirectory)

    /// Counts `tidy`, so a file still being read then isn't written after it.
    private static var tidied = 0

    /// Takes away every copy: at launch, any left behind when Bureau was last stopped, and on disconnecting.
    static func tidy() {
        tidied += 1
        try? FileManager.default.removeItem(at: folder)
    }

    /// A folder of its own for a file being made, for a `Copy` of it.
    static func newFolder() throws -> URL {
        let new = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        return new
    }

    /// The file, there for as long as something holds this.
    final class Copy {
        nonisolated let url: URL
        init(_ url: URL) { self.url = url }
        deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        private static var key: UInt8 = 0
        /// Keeps it until a controller is gone, however it's closed, and even if it's never shown.
        func keep(with controller: UIViewController) { objc_setAssociatedObject(controller, &Self.key, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    static func copy(_ id: UUID, named name: String, files: AttachmentStore) async throws -> Copy {
        guard let a = files.attachment(id) else { throw AttachmentStore.Failure.missing }
        let round = tidied, data = try await files.data(for: id), place = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let url = place.appending(path: NoteExport.fileName(name, for: a))
        guard round == tidied else { throw CancellationError() }
        let copy = Copy(url)
        try await Task.detached {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        }.value
        // Going, the copy takes its file along.
        guard round == tidied else { throw CancellationError() }
        return copy
    }

    static func share(_ id: UUID, named name: String, files: AttachmentStore, from presenter: UIViewController, anchor: (UIPopoverPresentationController) -> Void) async throws {
        let copy = try await copy(id, named: name, files: files)
        let sheet = UIActivityViewController(activityItems: [copy.url], applicationActivities: nil)
        copy.keep(with: sheet)
        if let p = sheet.popoverPresentationController { anchor(p) }
        presenter.present(sheet, animated: true)
    }

    static func saveToPhotos(_ id: UUID, files: AttachmentStore) async throws {
        let data = try await files.data(for: id)
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else { throw Trouble.notAllowed }
        // Asked for off the main thread, so it mustn't belong to it.
        try await PHPhotoLibrary.shared().performChanges { @Sendable in PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil) }
    }

    enum Trouble: LocalizedError {
        case notAllowed
        var errorDescription: String? { "Bureau isn’t allowed to add to your photos. You can change that in Settings." }
    }

    /// Opens a file in Quick Look.
    static func open(_ id: UUID, named name: String, files: AttachmentStore, from presenter: UIViewController) async throws {
        let copy = try await copy(id, named: name, files: files), controller = FilePreview(copy.url)
        copy.keep(with: controller)
        presenter.present(controller, animated: true)
    }

    static func alert(_ title: String, _ error: any Error) -> UIAlertController {
        let why = (error as? AttachmentStore.Failure)?.description ?? (error as? Trouble)?.localizedDescription ?? "Try again in a moment."
        let alert = UIAlertController(title: title, message: why, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        return alert
    }

    private final class FilePreview: QLPreviewController, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
        private let url: URL
        init(_ url: URL) {
            self.url = url
            super.init(nibName: nil, bundle: nil)
            (dataSource, delegate) = (self, self)
        }
        required init?(coder: NSCoder) { fatalError("not used") }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { url as NSURL }
        func previewController(_ controller: QLPreviewController, editingModeFor item: any QLPreviewItem) -> QLPreviewItemEditingMode { .disabled }
    }
}
