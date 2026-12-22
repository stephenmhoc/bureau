import BureauKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The share sheet's Bureau: reads what was shared, shows the form, and saves the to-do into the replica the app
/// uses, so it works offline and with the app closed.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(Palette.pane)
        let context = extensionContext
        Task {
            let item = await sharedItem()
            let choices = try? Replica.read { s in
                ShareForm.Choices(snapshot: s, tags: Set(s.todos.flatMap(\.tags)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending })
            }
            show(ShareForm(item: item, choices: choices, save: { todo in
                _ = try await Replica.change { try todo.add(to: $0) }
                context?.completeRequest(returningItems: nil)
            }, close: {
                context?.cancelRequest(withError: CocoaError(.userCancelled))
            }))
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

    /// Safari gives the page's title and selection through `SharedPage.js`; other apps a link, text, or both.
    private func sharedItem() async -> SharedItem {
        var title: String?, url: URL?, text: String?
        for item in extensionContext?.inputItems.compactMap({ $0 as? NSExtensionItem }) ?? [] {
            title = title ?? item.attributedTitle?.string
            for provider in item.attachments ?? [] {
                let page = provider.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) ? await page(from: provider) : [:]
                if !page.isEmpty {
                    title = page["title"] ?? title
                    url = page["url"].flatMap(URL.init(string:)) ?? url
                    text = page["selection"] ?? text
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    url = await load(URL.self, from: provider) ?? url
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    text = await load(String.self, from: provider) ?? text
                }
            }
            // With a link, what the app calls the item's text is usually the page's title.
            if let content = item.attributedContentText?.string, !content.isEmpty {
                if url != nil, title?.isEmpty ?? true { title = content } else if text == nil, content != title { text = content }
            }
        }
        return SharedItem(title: title, url: url, text: text)
    }

    private func page(from provider: NSItemProvider) async -> [String: String] {
        await withCheckedContinuation { done in
            provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier) { value, _ in
                let all = value as? [String: Any]
                let page = all?[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any]
                done.resume(returning: (page ?? [:]).compactMapValues { ($0 as? String).flatMap { $0.isEmpty ? nil : $0 } })
            }
        }
    }

    private func load<T: _ObjectiveCBridgeable & Sendable>(_ type: T.Type, from provider: NSItemProvider) async -> T?
        where T._ObjectiveCType: NSItemProviderReading {
        await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: type) { value, _ in done.resume(returning: value) }
        }
    }
}
