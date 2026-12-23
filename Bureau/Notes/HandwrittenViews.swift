import BureauKit
import SwiftUI

/// Under a handwritten note's text: the to-dos that were found on the page. On an iPhone it's said in a sentence, with the to-dos
/// a tap away.
struct PageTodosBox: View {
    let id: UUID
    let model: ScreenModel
    let isWide: Bool
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOpen = false

    static func isWanted(_ note: Note?, in s: LibrarySnapshot) -> Bool { note.map { !s.pageTodos(of: $0).isEmpty } ?? false }

    /// The note's other to-dos, which are under its title.
    static func others(_ note: Note, in s: LibrarySnapshot) -> [Todo] {
        let found = Set(s.pageTodos(of: note).map(\.id))
        // One I turned down is still linked, and isn't one of mine.
        return s.linkedTodos(of: note.ref).filter { !found.contains($0.id) && $0.state != .dismissed }
    }

    /// "2 to-dos on this page. 1 is the same as one you already have; add the other."
    /// - Returns: what's said, and the last words, which add the rest.
    static func words(_ n: Int, same: Int, new: Int) -> (said: String, add: String?) {
        let added = n - same - new
        let start = "\(n) to-do\(n == 1 ? "" : "s") on this page."
        let add = new == 0 ? nil : new == n ? (n == 1 ? "Add it" : "Add \(n == 2 ? "both" : "all \(n)")") : new == 1 ? "add the other" : "add the other \(new)"
        if new == n { return (start, add) }
        let have = same == 0 ? nil : same == n ? (n == 1 ? "You already have it" : "You already have \(n == 2 ? "both" : "them all")")
            : same == 1 ? "1 is the same as one you already have" : "\(same) are the same as ones you already have"
        let done = added == 0 ? nil : added == n ? (n == 1 ? "It’s in your lists" : "They’re in your lists") : "\(added) \(added == 1 ? "is" : "are") in your lists"
        return (start + " " + [have, done].compactMap(\.self).joined(separator: ", ") + (add == nil ? "." : ";"), add)
    }

    var body: some View {
        if let note = library.snapshot.note(id) {
            let todos = library.snapshot.pageTodos(of: note)
            Group {
                if isWide {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("To-dos on this page").type(15, .semibold).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                        rows(todos, note)
                    }
                    .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        sentence(todos)
                        if isOpen { rows(todos, note).transition(.opacity) }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.tray))
            .animation(Motion.rows(reduce: reduceMotion), value: todos)
        }
    }

    private func sentence(_ todos: [PageTodo]) -> some View {
        let (said, add) = Self.words(todos.count, same: todos.count(where: \.isSame), new: todos.count(where: \.isSuggested))
        var words = AttributedString(said + (add == nil ? "" : " "))
        if let add {
            var link = AttributedString(add)
            link.link = URL(string: "add:")
            link.foregroundColor = Palette.textButton
            words += link + AttributedString(".")
        }
        return HStack(alignment: .top, spacing: 8) {
            Text(words).type(16).foregroundStyle(Palette.ink).lineSpacing(3)
                .environment(\.openURL, OpenURLAction { _ in addAll(todos); return .handled })
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement()
                .accessibilityLabel(said + (add.map { " " + $0 } ?? ""))
                .accessibilityAddTraits(add == nil ? [] : .isButton)
                .accessibilityAction { if add != nil { addAll(todos) } }
            Button { withAnimation(Motion.rows(reduce: reduceMotion)) { isOpen.toggle() } } label: {
                Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted)
                    .rotationEffect(.degrees(isOpen ? 180 : 0)).frame(width: 28, height: 24).contentShape(Rectangle().inset(by: -10))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isOpen ? "Hide To-Dos" : "Show To-Dos")
        }
    }

    private func addAll(_ todos: [PageTodo]) { ScreenModel.animated { library.acceptAll(todos, undo: model.undo) } }

    private func rows(_ todos: [PageTodo], _ note: Note) -> some View {
        ForEach(todos) { t in
            PageTodoRow(item: t, note: note, model: model) { ScreenModel.animated { remove(t, note) } }
                .contextMenu {
                    if t.isSuggested { Button("Add", systemImage: "plus") { ScreenModel.animated { library.accept(t.id, undo: model.undo) } } }
                    Button(t.isSame ? "Remove Link" : t.isSuggested ? "Not Now" : "Remove Link", systemImage: "xmark") { ScreenModel.animated { remove(t, note) } }
                }
        }
    }

    private func remove(_ t: PageTodo, _ note: Note) {
        // One that has been added is mine now: only its link to the page goes.
        if t.isSame || t.isSuggested { library.dismiss(t, from: note, undo: model.undo) } else { library.unlink(note.ref, t.todo.ref, undo: model.undo) }
    }
}

private struct PageTodoRow: View {
    let item: PageTodo
    let note: Note
    let model: ScreenModel
    let remove: () -> Void
    @Environment(Library.self) private var library
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let t = item.todo, title = t.title.isEmpty ? "New To-Do" : t.title
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if item.isSuggested {
                    // Not one of mine yet, so there's nothing to tick.
                    Circle().stroke(Palette.checkBorder, style: StrokeStyle(lineWidth: 1.4, dash: [3, 2.4])).frame(width: 20, height: 20)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 4 }.accessibilityHidden(true)
                    Text(title).foregroundStyle(Palette.ink).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TodoCheckbox(state: t.state, size: 20) { model.toggleDone(t.id) }.alignmentGuide(.firstTextBaseline) { $0[.bottom] - 4 }
                    Button { model.reveal(t.id) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).foregroundStyle(t.isDone ? Palette.muted : Palette.ink)
                            if item.isSame { Label(PageWords.same(t, today: library.today, calendar: library.calendar), systemImage: "link").labelStyle(.tightIcon).type(13).foregroundStyle(Palette.muted) }
                        }
                        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows it in its list")
                }
            }
            if item.isSuggested {
                HStack(spacing: 2) {
                    Button(action: remove) {
                        Image(systemName: "xmark").font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.muted)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("Not Now, \(title)")
                    Button { ScreenModel.animated { library.accept(t.id, undo: model.undo) } } label: {
                        Text("Add").type(15, .semibold).foregroundStyle(Palette.ink).padding(.horizontal, 14).padding(.vertical, 6)
                            .background(Capsule().fill(Palette.pill)).contentShape(Capsule().inset(by: -6))
                    }
                    .buttonStyle(ChipStyle())
                    .accessibilityLabel("Add \(title)")
                }
                // As tall as a finger, in a row no taller for it.
                .padding(.vertical, -7)
            }
        }
        .type(16)
        .padding(.vertical, 9)
    }
}

/// Along the bottom of a handwritten note: what to show, and sharing it.
struct PageBar: View {
    let editor: NoteEditor
    let share: (NoteShare.Kind, CGRect) -> Void
    @State private var place = CGRect.zero

    static let height: CGFloat = 56
    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// As the mockup draws it. The system's segmented control loses taps inside glass that answers to them itself.
    private var choice: some View {
        HStack(spacing: 0) {
            ForEach(PageMode.allCases, id: \.self) { shows in
                let isOn = editor.shows == shows
                Button { editor.show(shows) } label: {
                    Text(shows.title).font(.subheadline.weight(isOn ? .semibold : .medium)).foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if isOn {
                                Capsule().fill(Color(light: .white, dark: .white.opacity(0.26))).shadow(color: .black.opacity(0.12), radius: 2, y: 1).matchedGeometryEffect(id: "on", in: pill)
                            }
                        }
                        .contentShape(Rectangle().inset(by: -6))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
                .accessibilityHint("Changes what the note shows")
            }
        }
        .padding(3)
        .frame(maxWidth: 232).frame(height: 40)
        .background(Capsule().fill(Palette.pill))
        .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: editor.shows)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Show")
    }

    var body: some View {
        HStack(spacing: 12) {
            choice
            Spacer(minLength: 0)
            Menu { PageShareItems { share($0, place) } } label: {
                Image(systemName: "square.and.arrow.up").font(.system(size: 19, weight: .medium)).foregroundStyle(Palette.ink)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityLabel("Share")
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { place = $0 }
        }
        .padding(.leading, 10).padding(.trailing, 8)
        .frame(height: Self.height)
        .frame(maxWidth: 420)
        .modifier(MockupGlass(shape: .capsule))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// The page, what it says, or the two on paper.
struct PageShareItems: View {
    let share: (NoteShare.Kind) -> Void

    var body: some View {
        Button("Page Image", systemImage: "photo") { share(.page) }
        Button("Text", systemImage: "text.alignleft") { share(.words) }
        Button("Page and Text (PDF)", systemImage: "doc.richtext") { share(.pdf) }
    }
}

/// A handwritten page beside its row, small. It leaves the same room before it has come.
struct PageThumb: View {
    let page: UUID
    /// What was searched for is written on it.
    var isFound = false
    var width: CGFloat = 46
    @Environment(AppModel.self) private var app
    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme
    /// And the page it's of: a page written on again keeps its old picture until the new one is here.
    @State private var shown: (page: UUID, isDark: Bool, image: CGImage)?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous), height = width * NotePaper.usual
        ZStack {
            shape.fill(Palette.tray)
            if let shown { Image(decorative: shown.image, scale: scale).resizable().aspectRatio(contentMode: .fill).frame(width: width, height: height, alignment: .top).transition(.opacity) }
            else { Glyph("pencil", size: 16).foregroundStyle(Palette.checkBorder) }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(isFound ? Palette.star : Palette.rim, lineWidth: isFound ? 2 : 0.5) }
        .accessibilityHidden(true)
        .task(id: [page.uuidString, "\(scheme)", app.syncStatus.lastSynced.map { shown?.page == page ? "" : $0.description } ?? ""]) { await load() }
    }

    private func load() async {
        guard let files = app.attachments else { return }
        let pixels = Int(width * NotePaper.usual * scale), isDark = scheme == .dark
        if let known = PageCache.known(page, pixels, dark: isDark, in: files) { shown = (page, isDark, known); return }
        // Flicked past, it was never wanted.
        try? await Task.sleep(for: .milliseconds(60))
        guard !Task.isCancelled else { return }
        // Another sync tries again.
        guard (try? await files.fetch(page)) != nil, let made = try? await PictureQueue.shared.run({ try await PageCache.load(page, pixels, dark: isDark, from: files) }), !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.15)) { shown = (page, isDark, made) }
    }
}
