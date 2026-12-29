import AppKit
import BureauCore
import BureauKit
import SwiftUI

/// Things' Quick Find (Type Travel): start typing anywhere in the window that isn't a text field, or press ⌘F, and a
/// small floating panel finds lists, areas, projects, to-dos and notes by name. Return goes there; the last row searches
/// everything instead.
@MainActor
@Observable
final class QuickFind {
    var isPresented = false
    var text = ""
    /// The highlighted result's index.
    var highlighted = 0

    func show(_ initial: String = "") {
        text = initial
        highlighted = 0
        isPresented = true
    }

    func dismiss() {
        isPresented = false
        text = ""
        highlighted = 0
    }

    /// A key typed in the window while nothing is being typed in starts Quick Find with it, and keys typed before its
    /// field has taken focus are added to it. Returns true when the key was used.
    func handle(_ event: NSEvent, in model: WindowModel) -> Bool {
        guard event.type == .keyDown, let window = model.window, event.window === window,
              window.attachedSheet == nil, !model.isEditing, model.popover == nil else { return false }
        // Typing goes to a text field when one has focus (its field editor is an NSText), and shortcuts aren't text.
        // A note with only its page showing has the keyboard for Quick Look, and nothing to type in.
        if window.firstResponder is NSText, (window.firstResponder as? NoteTextView)?.hidesText != true { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .function])
        guard mods.isEmpty, event.specialKey == nil, let chars = event.characters, !chars.isEmpty else { return false }
        // Space and Return keep their list meanings (a new to-do below, open the selection).
        let typed = chars.unicodeScalars.allSatisfy { s in
            !CharacterSet.whitespacesAndNewlines.contains(s) && !CharacterSet.controlCharacters.contains(s)
        }
        guard typed else { return false }
        if isPresented { text += chars } else { show(chars) }
        return true
    }
}

extension FocusedValues {
    /// The key window's Quick Find, for ⌘F.
    @Entry var quickFind: QuickFind?
}

/// One thing Quick Find can go to.
struct QuickFindResult: Identifiable, Equatable {
    enum Target: Equatable { case list(ListID), todo(UUID), note(UUID), search(String) }
    var target: Target
    var title: String
    var symbol: String
    var tint: Color
    /// Where it lives, for to-dos and projects.
    var context: String?

    var id: String {
        switch target {
        case .list(let l): "list-\(l)"
        case .todo(let t): "todo-\(t)"
        case .note(let n): "note-\(n)"
        case .search: "search"
        }
    }

    /// Lists first (built-in, then areas, projects and folders), then to-dos, notes, then "Search for…". Names starting with the
    /// text come before names that only contain it.
    static func make(_ text: String, library: Library) -> [QuickFindResult] {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        let s = library.snapshot
        func rank(_ name: String) -> Int? {
            if name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil { return 0 }
            // A word inside the name starting with the text ("rev" finds "Roadmap Review").
            if name.range(of: "\\b" + NSRegularExpression.escapedPattern(for: q), options: [.regularExpression, .caseInsensitive, .diacriticInsensitive]) != nil { return 1 }
            if name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return 2 }
            return nil
        }
        var lists: [(Int, QuickFindResult)] = []
        for id in ListID.builtIn + ListID.noteLists(in: s) + ListID.goToOnly where id.exists(in: library) {
            let name = id.title(in: s)
            if let r = rank(name) { lists.append((r, QuickFindResult(target: .list(id), title: name, symbol: id.symbol, tint: id.tint))) }
        }
        for a in s.areas {
            if let r = rank(a.title) {
                lists.append((r, QuickFindResult(target: .list(.area(a.id)), title: a.title, symbol: areaSymbol(a.title), tint: Palette.metaIcon)))
            }
        }
        for p in s.projects where p.isOpen {
            if let r = rank(p.title) {
                lists.append((r, QuickFindResult(target: .list(.project(p.id)), title: p.title, symbol: "circle", tint: Palette.blue,
                                                 context: s.area(p.area)?.title)))
            }
        }
        for f in s.folders {
            if let r = rank(f.title) {
                lists.append((r, QuickFindResult(target: .list(.folder(f.id)), title: f.name, symbol: "folder", tint: Palette.note, context: s.inside(f))))
            }
        }
        var out = lists.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map(\.element.1)
        let todos = library.search(q).filter { $0.state != .dismissed && $0.state != .suggested }.prefix(8)
        for t in todos {
            let where_: String? = s.project(s.projectID(of: t))?.title ?? s.area(t.area)?.title
            out.append(QuickFindResult(target: .todo(t.id), title: t.title, symbol: t.isDone ? "checkmark.square" : "square",
                                       tint: Palette.metaIcon, context: where_))
        }
        for n in library.searchNotes(q, limit: 30).filter({ $0.kind != .nightlyNote }).prefix(6) {
            out.append(QuickFindResult(target: .note(n.id), title: n.displayTitle, symbol: n.kind == .journal ? "moon" : "note.text",
                                       tint: n.kind == .journal ? Palette.journal : Palette.note, context: s.place(of: n)?.name))
        }
        out.append(QuickFindResult(target: .search(q), title: "Search for “\(q)”", symbol: "magnifyingglass", tint: Palette.muted))
        return out
    }
}

/// The Quick Find panel: a glass card near the top of the window with a field and the results under it.
struct QuickFindPanel: View {
    @Bindable var quickFind: QuickFind
    let model: WindowModel
    @Environment(Library.self) private var library
    @FocusState private var focused: Bool
    @State private var caret = CaretPlacer()

    var body: some View {
        let results = QuickFindResult.make(quickFind.text, library: library)
        let highlighted = min(quickFind.highlighted, max(0, results.count - 1))
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Palette.muted)
                TextField("Quick Find", text: $quickFind.text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17))
                    .focused($focused)
                    .onSubmit { if results.indices.contains(highlighted) { go(results[highlighted]) } }
                    .onKeyPress(.downArrow) { move(1, count: results.count); return .handled }
                    .onKeyPress(.upArrow) { move(-1, count: results.count); return .handled }
                    .onKeyPress(.escape) { quickFind.dismiss(); return .handled }
                    .onChange(of: quickFind.text) { quickFind.highlighted = 0 }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)

            if !results.isEmpty {
                Divider().padding(.horizontal, 8)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 1) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { i, r in
                                row(r, highlighted: i == highlighted)
                                    .id(r.id)
                                    .onTapGesture { go(r) }
                                    .accessibilityElement(children: .combine)
                                    .accessibilityAddTraits(i == highlighted ? [.isButton, .isSelected] : .isButton)
                                    .accessibilityAction { go(r) }
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 320)
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: highlighted) { _, i in
                        if results.indices.contains(i) { proxy.scrollTo(results[i].id) }
                    }
                }
            }
        }
        .frame(width: 440)
        // Glass, tinted enough that the rows under it don't show through the results.
        .background(Palette.card.opacity(0.7), in: .rect(cornerRadius: 16))
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .shadow(color: .black.opacity(0.12), radius: 18, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Quick Find")
        .onAppear {
            // Keep what was typed to open it, with the cursor after it, so typing carries on.
            caret.placeAtEnd(whenTextFocusesIn: model.window)
            focused = true
        }
        .onChange(of: focused) { _, f in if !f { quickFind.dismiss() } }
    }

    private func row(_ r: QuickFindResult, highlighted: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: r.symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(highlighted ? .white : r.tint)
                .frame(width: 18)
            Text(r.title)
                .font(.system(size: 13.5))
                .foregroundStyle(highlighted ? .white : Palette.ink)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let c = r.context {
                Text(c)
                    .font(.system(size: 11.5))
                    .foregroundStyle(highlighted ? .white.opacity(0.8) : Palette.muted)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(highlighted ? Color.accentColor : .clear))
        .contentShape(Rectangle())
    }

    private func move(_ by: Int, count: Int) {
        guard count > 0 else { return }
        quickFind.highlighted = (min(quickFind.highlighted, count - 1) + by + count) % count
    }

    private func go(_ r: QuickFindResult) {
        let words = SearchWords(quickFind.text)
        quickFind.dismiss()
        switch r.target {
        case .list(let id): model.go(to: id)
        case .todo(let id): model.reveal(id)
        case .note(let id): model.revealNote(id, finding: words)
        case .search(let q):
            model.searchText = q
            model.searchPresented = true
        }
    }
}
