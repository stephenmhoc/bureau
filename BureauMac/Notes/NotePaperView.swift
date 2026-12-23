import AppKit
import BureauCore
import BureauKit
import BureauPublish
import SwiftUI
import UniformTypeIdentifiers

/// A handwritten note's page, among its text. A click shows it large, and it can be dragged out.
final class NotePaperView: NSView, NSDraggingSource {
    private weak var page: NoteTextView?
    private(set) var id: UUID?
    private let load = PageLoad()
    private var picture: NSHostingView<AnyView>?
    /// As it is on the tablet.
    private(set) var shape = CGSize(width: 1404, height: 1872)

    init(page: NoteTextView) {
        self.page = page
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityIdentifier("notePage")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Something that was searched for is written on it. Where on it nobody knows.
    func light() {
        guard !isHidden else { return }
        let glow = NSHostingView(rootView: RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.star, lineWidth: 3))
        glow.sizingOptions = []
        glow.safeAreaRegions = []
        glow.frame = bounds
        glow.autoresizingMask = [.width, .height]
        glow.setAccessibilityIdentifier("pageMatch")
        addSubview(glow)
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            await NSAnimationContext.runAnimationGroup { $0.duration = 0.6; glow.animator().alphaValue = 0 }
            glow.removeFromSuperview()
        }
    }

    func show(_ id: UUID) {
        guard id != self.id, let files = page?.editor?.files, let app = files.app else { return }
        self.id = id
        shape = PagePicture.size(id, in: files.store)
        let view = AnyView(NotePaper(id: id, load: load) { [weak self] size in
            // Its record didn't say, or came after the note.
            guard let self, self.id == id, abs(size.height / size.width - shape.height / shape.width) > 0.01 else { return }
            shape = size
            self.page?.layOutPage()
        }.environment(app))
        if let picture { picture.rootView = view; return }
        let picture = NSHostingView(rootView: view)
        picture.sizingOptions = []
        picture.safeAreaRegions = []
        picture.frame = bounds
        picture.autoresizingMask = [.width, .height]
        addSubview(picture)
        self.picture = picture
    }

    private var spot: NoteFileSpot? {
        guard let id, let note = page?.editor?.note else { return nil }
        return NoteFileSpot(id: id, words: NoteExport.pageWords(note), isImage: true, range: NSRange(), rect: frame)
    }

    override var isFlipped: Bool { true }
    /// All of it is one thing to click.
    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    override func mouseDown(with event: NSEvent) {
        let from = event.locationInWindow
        while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            guard next.type == .leftMouseDragged else { return open() }
            if hypot(next.locationInWindow.x - from.x, next.locationInWindow.y - from.y) > 4 { return drag(event) }
        }
    }

    /// Quick Look, or another go when it couldn't be loaded.
    @objc func open() {
        // Hidden, it has no way to say how that went.
        if load.trouble != nil, !isHidden { return load.retry() }
        if let spot { page?.quickLook(spot) }
    }

    private func drag(_ event: NSEvent) {
        guard load.image != nil, let spot, let files = page?.editor?.files else { return }
        // For another app only: the page is this note's, and nothing in its text.
        let item = NSDraggingItem(pasteboardWriter: NoteFilePromise.make(spot, files: files, markdown: nil)), scale = min(1, 220 / max(bounds.height, 1))
        let size = NSSize(width: bounds.width * scale, height: bounds.height * scale), at = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height), contents: load.image.map { NSImage(cgImage: $0, size: size) })
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { context == .outsideApplication ? .copy : [] }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self }
        if let trouble = load.trouble {
            menu.addItem(withTitle: trouble, action: nil, keyEquivalent: "")
            add("Try Again", #selector(open))
        } else {
            add("Quick Look", #selector(open))
            add("Save Page…", #selector(save))
            add("Copy Page", #selector(copyItem))
            add("Share Page…", #selector(share))
            menu.addItem(.separator())
            add("Print Page…", #selector(printPage))
        }
        return menu
    }

    @objc private func save() { if let spot { page?.save(spot) } }
    @objc private func copyItem() { copyPage(to: .general) }
    @objc private func share() { if let editor = page?.editor { NoteSharing.share(.page, editor) } }
    @objc private func printPage() { if let editor = page?.editor, let note = editor.note { NotePrint.print(note, pageOnly: true, app: editor.files.app, window: window) } }

    /// The picture alone. Its address would be of an image the note it's pasted in doesn't have.
    func copyPage(to board: NSPasteboard) {
        guard let spot, let editor = page?.editor, let store = editor.files.store else { return }
        let mine = board.changeCount
        Task {
            do {
                let data = try await store.data(for: spot.id), type = store.attachment(spot.id).flatMap { UTType(mimeType: $0.mime) } ?? .png
                // Unless something else has been copied while it loaded.
                guard board.changeCount == mine else { return }
                board.clearContents()
                board.setData(data, forType: .init(type.identifier))
            } catch { editor.problem = NoteFiles.words(error) }
        }
    }

    // MARK: VoiceOver

    override func accessibilityLabel() -> String? { (page?.editor?.note?.scan).map { "Handwritten page, \($0.pageName)" } }
    override func accessibilityHelp() -> String? { load.trouble ?? "Shows the page large" }
    override func accessibilityPerformPress() -> Bool { open(); return true }
}

private struct NotePaper: View {
    let id: UUID
    let load: PageLoad
    let loaded: (CGSize) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        PagePicture(id: id, load: load)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Palette.rim, lineWidth: 0.5))
            .onChange(of: load.image.map { CGSize(width: $0.width, height: $0.height) }) { _, size in if let size { loaded(size) } }
    }
}

/// After a handwritten note's page and text: the to-dos found on it, to add or not, and those I had already.
struct NotePageTodos: View {
    let editor: NoteEditor
    @Environment(Library.self) private var library

    var body: some View {
        let todos = library.snapshot.note(editor.id).map(library.snapshot.pageTodos) ?? [], new = todos.filter(\.isSuggested)
        VStack(alignment: .leading, spacing: 0) {
            if !todos.isEmpty {
                HStack {
                    Text("To-dos on this page").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.muted).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if new.count > 1 {
                        Button("Add All") { withAnimation { library.acceptAll(todos, undo: editor.undoManager()) } }
                            .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.textButton)
                    }
                }
                .padding(.bottom, 6)
            }
            ForEach(todos) { row($0) }
        }
    }

    private func dismiss(_ page: PageTodo) { if let note = library.snapshot.note(editor.id) { library.dismiss(page, from: note, undo: editor.undoManager()) } }

    private func words(_ page: PageTodo) -> some View {
        let t = page.todo
        return VStack(alignment: .leading, spacing: 2) {
            Text(t.title.isEmpty ? "New To-Do" : t.title).font(.system(size: 13.5)).foregroundStyle(t.isDone ? Palette.muted : Palette.ink).lineLimit(2)
            if page.isSame {
                Label(PageWords.same(t, today: library.today, calendar: library.calendar), systemImage: "link").labelStyle(.tightIcon).font(.system(size: 11.5)).foregroundStyle(Palette.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func row(_ page: PageTodo) -> some View {
        let t = page.todo
        return HStack(spacing: 10) {
            TodoCheckbox(state: t.state, size: 16) {
                if page.isSuggested { withAnimation { library.accept(t.id, undo: editor.undoManager()) } } else { library.toggleDone(t.id, undo: editor.undoManager()) }
            }
            // Until it's mine there's no list to show it in.
            if page.isSuggested { words(page) } else { Button { editor.onOpenTodo(t.id) } label: { words(page) }.buttonStyle(.plain).help("Show in List") }
            if page.isSuggested {
                Button("Not Now", systemImage: "xmark") { withAnimation { dismiss(page) } }
                    .labelStyle(.iconOnly).buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.muted)
                    .frame(width: 26, height: 26).contentShape(Rectangle())
                    .help("Not Now")
                Button { withAnimation { library.accept(t.id, undo: editor.undoManager()) } } label: {
                    Text("Add").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink)
                        .padding(.horizontal, 12).frame(height: 26)
                        .background(Capsule().fill(Palette.pill)).contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 7)
        .frame(minHeight: 38)
        .overlay(alignment: .top) { Rectangle().fill(Palette.separator).frame(height: 0.5) }
        .contextMenu {
            if page.isSuggested {
                Button("Add To-Do") { library.accept(t.id, undo: editor.undoManager()) }
                Button("Not Now") { dismiss(page) }
            } else {
                Button("Show in List") { editor.onOpenTodo(t.id) }
                Button("Remove Link") { library.unlink(editor.session.ref, t.ref, undo: editor.undoManager()) }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// View's items for a handwritten note.
struct NotePageItems: View {
    let editor: NoteEditor?

    var body: some View {
        let hasPage = editor?.note?.page != nil
        Menu("Handwritten Notes") {
            ForEach(Array(PageMode.allCases.enumerated()), id: \.element) { i, shows in
                Toggle(shows.command, isOn: Binding(get: { editor?.shows == shows }, set: { _ in NoteEditor.setPageMode(shows) }))
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [.command, .option])
            }
        }
        .disabled(!hasPage)
        Button("Quick Look Page") { editor?.page.paper?.open() }.keyboardShortcut("y").disabled(!hasPage)
    }
}

/// The toolbar's choice of the page, its text or both.
struct NotePageModePicker: View {
    let editor: NoteEditor
    /// How wide the window's page is: a narrow one has room for a menu, or Search would have to make way.
    let room: CGFloat

    var body: some View {
        let choice = Picker("Show", selection: Binding(get: { editor.shows }, set: { NoteEditor.setPageMode($0) })) {
            ForEach(PageMode.allCases) { Text($0.title).tag($0) }
        }
        Group {
            if room < 760 {
                Menu("Show", systemImage: editor.shows.symbol) { choice.pickerStyle(.inline).labelsHidden() }.menuIndicator(.hidden)
            } else { choice.pickerStyle(.segmented) }
        }
        .help("Show the Page, Its Text or Both")
    }
}
