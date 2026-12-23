import BureauKit
import UIKit
import UniformTypeIdentifiers

/// Everything another app put in the share sheet, read out of its item providers.
@MainActor
struct SharedInput {
    var title: String?
    var url: URL?
    var text: String?
    var files: [SharedFile] = []
    /// How many couldn't be read, such as a folder.
    var missed = 0

    /// Where the images and files are copied to. The system's own copies go as soon as they've been handed over.
    let folder: URL

    /// Safari gives the page's title and selection through `SharedPage.js`; other apps a link, text, files, or several of these.
    init(_ items: [NSExtensionItem], folder: URL = .temporaryDirectory.appending(path: "Shared-\(UUID().uuidString)")) async {
        self.folder = folder
        for item in items {
            title = title ?? item.attributedTitle?.string
            for provider in item.attachments ?? [] {
                let page = provider.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) ? await Self.page(from: provider) : [:]
                if !page.isEmpty {
                    title = page["title"] ?? title
                    url = page["url"].flatMap(URL.init(string:)) ?? url
                    text = page["selection"] ?? text
                } else if let type = Self.fileType(of: provider) {
                    if let file = await file(from: provider, type) { files.append(file) } else { missed += 1 }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    url = await Self.load(URL.self, from: provider) ?? url
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    text = await Self.load(String.self, from: provider) ?? text
                }
            }
            // With a link, what the app calls the item's text is usually the page's title.
            if let content = item.attributedContentText?.string, !content.isEmpty {
                if url != nil, title?.isEmpty ?? true { title = content } else if text == nil, content != title { text = content }
            }
        }
    }

    /// Clears copies left by a sheet that was swiped away or stopped. One still open is newer.
    static func tidy() {
        let all = (try? FileManager.default.contentsOfDirectory(at: .temporaryDirectory, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for old in all where old.lastPathComponent.hasPrefix("Shared-") && (try? old.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .now < Date() - 3600 {
            try? FileManager.default.removeItem(at: old)
        }
    }

    /// The type to keep it as, when it's an image or a file rather than a link or text.
    private static func fileType(of provider: NSItemProvider) -> UTType? {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        let isFile = types.contains { $0.conforms(to: .fileURL) }
        let kept = types.filter { !$0.conforms(to: .url) && $0.conforms(to: .data) }
        if let image = kept.first(where: { $0.conforms(to: .image) }) { return image }
        if isFile { return kept.first ?? .data }
        guard !types.contains(where: { $0.conforms(to: .url) || $0.conforms(to: .text) || $0.conforms(to: .propertyList) }) else { return nil }
        return kept.first
    }

    private func file(from provider: NSItemProvider, _ type: UTType) async -> SharedFile? {
        let place = Place(folder: folder, name: provider.suggestedName, type: type)
        let copied = await withCheckedContinuation { (done: CheckedContinuation<SharedFile?, Never>) in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in done.resume(returning: url.flatMap(place.copy)) }
        }
        if let copied { return copied }
        // A screenshot just taken is a picture in memory, with no file behind it.
        return await withCheckedContinuation { done in
            // A file of a type this device doesn't know may come only as its address.
            let isFile = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            provider.loadItem(forTypeIdentifier: isFile ? UTType.fileURL.identifier : type.identifier) { value, _ in
                switch value {
                case let url as URL where url.isFileURL: done.resume(returning: place.copy(url))
                case let data as Data where isFile: done.resume(returning: URL(dataRepresentation: data, relativeTo: nil).flatMap { $0.isFileURL ? place.copy($0) : nil })
                case let data as Data: done.resume(returning: place.keep(called: nil) { try data.write(to: $0) })
                case let image as UIImage: done.resume(returning: image.pngData().flatMap { data in place.keep(called: "Image.png") { try data.write(to: $0) } })
                default: done.resume(returning: nil)
                }
            }
        }
    }

    /// Where one file goes, in a folder of its own, since two can have the same name.
    nonisolated struct Place: Sendable {
        let folder: URL
        /// What the other app calls it.
        let name: String?
        let type: UTType

        func copy(_ url: URL) -> SharedFile? {
            let open = url.startAccessingSecurityScopedResource()
            defer { if open { url.stopAccessingSecurityScopedResource() } }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
            return keep(called: url.lastPathComponent) { try FileManager.default.copyItem(at: url, to: $0) }
        }

        /// - Parameter found: the name it came with, which has the right extension.
        func keep(called found: String?, _ save: (URL) throws -> Void) -> SharedFile? {
            // A name is only a name.
            var file = Outside.clean((name ?? found ?? "").replacing("/", with: "-"), limit: 120, lines: false)
            if file.isEmpty || file.hasPrefix(".") { file = type.conforms(to: .image) ? "Image" : "File" }
            let kind = found.map { ($0 as NSString).pathExtension }.flatMap { $0.isEmpty ? nil : $0 } ?? type.preferredFilenameExtension
            if let kind, (file as NSString).pathExtension.lowercased() != kind.lowercased() { file += "." + Outside.clean(kind, limit: 20, lines: false) }
            let own = folder.appending(path: UUID().uuidString), url = own.appending(path: file)
            do {
                try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
                try save(url)
                return SharedFile(url: url, type: type)
            } catch { return nil }
        }
    }

    private static func page(from provider: NSItemProvider) async -> [String: String] {
        await withCheckedContinuation { done in
            provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier) { value, _ in
                let all = value as? [String: Any]
                let page = all?[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any]
                done.resume(returning: (page ?? [:]).compactMapValues { ($0 as? String).flatMap { $0.isEmpty ? nil : $0 } })
            }
        }
    }

    private static func load<T: _ObjectiveCBridgeable & Sendable>(_ type: T.Type, from provider: NSItemProvider) async -> T?
        where T._ObjectiveCType: NSItemProviderReading {
        await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: type) { value, _ in done.resume(returning: value) }
        }
    }
}
