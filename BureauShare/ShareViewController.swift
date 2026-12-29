import BureauKit
import SwiftUI
import UIKit

/// The share sheet's Bureau: reads what was shared, shows the form, and saves the to-do or note into the replica the
/// app uses, so it works offline and with the app closed.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    /// The copies of what was shared, and whether they're being read.
    private var folder: URL?
    private var isSaving = false, hasGone = false

    /// Swiped away, which nothing else says.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard presentedViewController == nil else { return }
        hasGone = true
        tidy()
    }

    private func tidy() {
        guard !isSaving, let folder else { return }
        try? FileManager.default.removeItem(at: folder)
        self.folder = nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(Palette.pane)
        let context = extensionContext, items = context?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        // Photos can take a moment, when they come from iCloud.
        let waiting = UIActivityIndicatorView(style: .medium)
        waiting.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        waiting.autoresizingMask = [.flexibleTopMargin, .flexibleBottomMargin, .flexibleLeftMargin, .flexibleRightMargin]
        view.addSubview(waiting)
        waiting.startAnimating()
        SharedInput.tidy()
        Task {
            let input = await SharedInput(items)
            folder = input.folder
            guard !hasGone else { return tidy() }
            let hasInbox = Replica.hasInbox(), choices = try? Replica.read { s in
                ShareForm.Choices(snapshot: s, tags: Set(s.todos.flatMap(\.tags)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }, hasInbox: hasInbox)
            }
            @MainActor func finish(_ error: CocoaError? = nil) {
                tidy()
                if let error { context?.cancelRequest(withError: error) } else { context?.completeRequest(returningItems: nil) }
            }
            waiting.removeFromSuperview()
            show(ShareForm(item: SharedItem(title: input.title, url: input.url, text: input.text),
                           capture: NoteCapture(title: input.title, url: input.url, text: input.text), files: input.files, missed: input.missed, choices: choices,
                           defaults: Replica.group.flatMap(UserDefaults.init(suiteName:)) ?? .standard,
                           notes: { (try? await Replica.notes(matching: $0)) ?? [] },
                           save: { new in
                self.isSaving = true
                defer { self.isSaving = false; if self.hasGone { self.tidy() } }
                switch new {
                case .todo(let todo): _ = try await Replica.change { try todo.add(to: $0) }
                case .note(let note): try await Replica.add(note)
                }
                self.isSaving = false
                finish()
            }, close: { finish(CocoaError(.userCancelled)) }))
        }
    }

    private func show(_ form: ShareForm) {
        let host = UIHostingController(rootView: form)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}
