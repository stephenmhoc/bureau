import BureauCore
import BureauKit
import BureauPublish
import UniformTypeIdentifiers
import WebKit

/// What a note can be made into, to export, share or print.
nonisolated enum NoteFileKind: CaseIterable {
    case pdf, markdown, html

    var ending: String {
        switch self {
        case .pdf: "pdf"
        case .markdown: "md"
        case .html: "html"
        }
    }

    var name: String {
        switch self {
        case .pdf: "PDF"
        case .markdown: "Markdown"
        case .html: "HTML"
        }
    }

    var type: UTType? { UTType(filenameExtension: ending) }
}

/// Makes files of notes. What's in a note is never run and fetches nothing: see `NoteExport`.
enum NoteFileMaker {
    enum Trouble: LocalizedError {
        case notDrawn
        var errorDescription: String? { "The page couldn’t be made. Try again in a moment." }
    }

    static func title(of note: Note) -> String { RecordLink.withoutAddresses(note.displayTitle) }
    static func name(of note: Note) -> String { NoteExport.fileName(title(of: note)) }

    /// Puts the file in `folder`, named after the note. Markdown with images or files is a folder with them in it, or one zip.
    /// - Returns: the file, and how many images or files couldn't be had.
    static func make(_ kind: NoteFileKind, of note: Note, files: AttachmentStore?, in folder: URL, zipped: Bool = false) async throws -> (url: URL, missing: Int) {
        let name = name(of: note), url = folder.appending(path: name + "." + kind.ending)
        switch kind {
        case .pdf:
            let page = await NoteExport.page(note, files: files)
            try await write(try await NotePDF().draw(page.html), to: url)
            return (url, page.missing)
        case .html:
            let page = await NoteExport.page(note, files: files)
            try await write(Data(page.html.utf8), to: url)
            return (url, page.missing)
        case .markdown:
            let markdown = await NoteExport.markdown(note, files: files)
            guard !AttachmentLink.ids(in: note.body).isEmpty else {
                try await write(Data(markdown.text.utf8), to: url)
                return (url, markdown.missing)
            }
            let whole = folder.appending(path: name, directoryHint: .isDirectory)
            try await Task.detached {
                // One after the other: if `folder` is gone, this device's copy was erased meanwhile, and it mustn't come back.
                try FileManager.default.createDirectory(at: whole, withIntermediateDirectories: false)
                try FileManager.default.createDirectory(at: whole.appending(path: NoteExport.folder), withIntermediateDirectories: false)
                try Data(markdown.text.utf8).write(to: whole.appending(path: name + "." + kind.ending), options: options)
                for file in markdown.files { try file.data.write(to: whole.appending(path: file.path), options: options) }
            }.value
            return (zipped ? try await zip(whole) : whole, markdown.missing)
        }
    }

    /// As it looks, for pasting into a message or another app's page.
    static func text(of note: Note, files: AttachmentStore?) async throws -> (text: NSAttributedString, missing: Int) {
        let page = await NoteExport.text(note, files: files)
        let text = try NSMutableAttributedString(data: Data(page.html.utf8), options: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil)
        // A box is mark enough: it needs no bullet too.
        for m in try! NSRegularExpression(pattern: "[•◦▪]\t(?=[☐☑])").matches(in: text.string, range: NSRange(location: 0, length: text.length)).reversed() { text.deleteCharacters(in: m.range) }
        return (text, page.missing)
    }

    static func missing(_ n: Int) -> String { n == 1 ? "One image or file isn’t on this device and couldn’t be downloaded, so it was left out." : "\(n) images and files aren’t on this device and couldn’t be downloaded, so they were left out." }

    #if os(iOS)
    private nonisolated static let options: Data.WritingOptions = [.atomic, .completeFileProtectionUnlessOpen]
    #else
    private nonisolated static let options: Data.WritingOptions = .atomic
    #endif

    private static func write(_ data: Data, to url: URL) async throws { try await Task.detached { try data.write(to: url, options: options) }.value }

    @concurrent private nonisolated static func zip(_ folder: URL) async throws -> URL {
        let out = folder.deletingLastPathComponent().appending(path: folder.lastPathComponent + ".zip")
        var trouble: NSError?, copied: Result<Void, any Error> = .success(())
        // The archive is only there until this returns.
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &trouble) { made in copied = Result { try FileManager.default.copyItem(at: made, to: out) } }
        if let trouble { throw trouble }
        try copied.get()
        try? FileManager.default.removeItem(at: folder)
        return out
    }
}

/// Lays a page of `NoteExport`'s out on paper. It shows that page and nothing else: no scripts, no cookies, no going anywhere.
final class NotePDF: NSObject, WKNavigationDelegate {
    private let web: WKWebView
    private var loaded: CheckedContinuation<Void, any Error>?
    #if os(macOS)
    /// A web view is only drawn in a window. This one is never shown.
    private let window: NSWindow
    private var saved: CheckedContinuation<Bool, Never>?
    #endif

    override init() {
        let c = WKWebViewConfiguration()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        c.websiteDataStore = .nonPersistent()
        c.suppressesIncrementalRendering = true
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 612, height: 792), configuration: c)
        #if os(macOS)
        window = NSWindow(contentRect: web.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = web
        #endif
        super.init()
        web.navigationDelegate = self
    }

    func draw(_ html: String) async throws -> Data {
        try await withCheckedThrowingContinuation {
            loaded = $0
            web.loadHTMLString(html, baseURL: nil)
        }
        #if os(macOS)
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo, out = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: out) }
        (info.topMargin, info.bottomMargin, info.leftMargin, info.rightMargin) = (54, 54, 54, 54)
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = out
        let op = web.printOperation(with: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.view?.frame = CGRect(origin: .zero, size: info.paperSize)
        let ok = await withCheckedContinuation {
            saved = $0
            op.runModal(for: window, delegate: self, didRun: #selector(printed), contextInfo: nil)
        }
        guard ok, let data = try? Data(contentsOf: out) else { throw NoteFileMaker.Trouble.notDrawn }
        return data
        #else
        let usesLetter = Locale.current.measurementSystem == .us, paper = CGRect(x: 0, y: 0, width: usesLetter ? 612 : 595, height: usesLetter ? 792 : 842)
        let renderer = Paper(paper)
        renderer.addPrintFormatter(web.viewPrintFormatter(), startingAtPageAt: 0)
        let count = renderer.numberOfPages
        guard count > 0 else { throw NoteFileMaker.Trouble.notDrawn }
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: count))
        return UIGraphicsPDFRenderer(bounds: paper).pdfData { context in
            for page in 0..<count {
                context.beginPage()
                renderer.drawPage(at: page, in: paper)
            }
        }
        #endif
    }

    #if os(macOS)
    /// AppKit says so on whichever thread printed.
    @objc private nonisolated func printed(_ op: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        Task { @MainActor in
            saved?.resume(returning: success)
            saved = nil
        }
    }
    #else
    private nonisolated final class Paper: UIPrintPageRenderer {
        private let paper: CGRect
        init(_ paper: CGRect) { self.paper = paper }
        override var paperRect: CGRect { paper }
        override var printableRect: CGRect { paper.insetBy(dx: 54, dy: 54) }
    }
    #endif

    private func finish(_ result: Result<Void, any Error>) {
        loaded?.resume(with: result)
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(.success(())) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish(.failure(error)) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { finish(.failure(error)) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(.failure(NoteFileMaker.Trouble.notDrawn)) }

    /// The page itself, once.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        loaded != nil && action.navigationType == .other && action.targetFrame?.isMainFrame == true && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
    }
}
