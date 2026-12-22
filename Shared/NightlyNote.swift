import BureauCore
import BureauKit
import SwiftUI

/// "Leave a note for Nightly", at the top of the Agent Journal, or the note once I've left one. It opens where it's written.
struct NightlyNoteRow: View {
    let open: () -> Void
    @Environment(Library.self) private var library
    @Environment(\.dynamicTypeSize) private var textSize
    #if os(macOS)
    private static let title = Font.system(size: 13, weight: .semibold), detail = Font.system(size: 12), icon: CGFloat = 14, corner: CGFloat = 10
    #else
    private static let title = Font.body.weight(.semibold), detail = Font.subheadline, icon: CGFloat = 18, corner: CGFloat = 18
    #endif

    var body: some View {
        // The night turns at 7am, which nothing else would show.
        TimelineView(.everyMinute) { _ in
            let left = library.nightlyNote
            Button(action: open) {
                HStack(spacing: 12) {
                    Image(systemName: "moon.fill").font(.system(size: Self.icon)).foregroundStyle(Color(hex: 0xA9A6F5)).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(left == nil ? "Leave a note for Nightly" : "Your note for tonight").font(Self.title).foregroundStyle(.white)
                        Text(left.map { $0.body.split(whereSeparator: \.isNewline).joined(separator: " ") } ?? "It reads this first when it runs tonight")
                            .font(Self.detail).foregroundStyle(Color(hex: 0xC9C4E6)).lineLimit(left == nil ? nil : textSize.isAccessibilitySize ? 4 : 2)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(hex: 0xA5A0B8)).accessibilityHidden(true)
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(RoundedRectangle(cornerRadius: Self.corner, style: .continuous).fill(Color(hex: 0x2B2745)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
        }
    }
}

/// The note as it's being written. Closing without leaving it keeps what was typed for the next time, and Cancel doesn't.
@MainActor
@Observable
final class NightlyDraft {
    @ObservationIgnored let library: Library
    var text: String { didSet { Self.kept = text == left ? nil : Kept(text: text, over: left) } }
    /// What the note said when this opened. Empty when there was none.
    let left: String
    private(set) var failed = false

    init(_ library: Library) {
        self.library = library
        left = library.nightlyNote?.body ?? ""
        // One begun over a note that has since been changed, on another device say, would hide it and replace it.
        text = if let kept = Self.kept, kept.over == left { kept.text } else { left }
    }

    /// What was begun and not left, kept outside the library. Not with sample data, whose library is thrown away. Tests bring their own.
    static var store: UserDefaults? = UserDefaults.standard.bool(forKey: "BureauSampleData") ? nil : .standard
    private static let key = "NightlyDraft"
    struct Kept: Codable {
        var text: String
        /// The note it was begun over.
        var over: String
    }
    static var kept: Kept? {
        get { store?.data(forKey: key).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } }
        set { if let newValue { store?.set(try? JSONEncoder().encode(newValue), forKey: key) } else { store?.removeObject(forKey: key) } }
    }

    var isBlank: Bool { text.allSatisfy(\.isWhitespace) }
    var canSave: Bool { text != left && !(isBlank && left.isEmpty) }

    /// Returns whether it's done.
    func save() -> Bool { leave(text) }
    func takeBack() -> Bool { leave("") }

    private func leave(_ text: String) -> Bool {
        failed = !library.leaveNightlyNote(text)
        if !failed { Self.kept = nil }
        return !failed
    }
}

/// Where the note is written: a popover on the Mac, a sheet on the iPhone and iPad.
struct NightlyNoteForm: View {
    let close: () -> Void
    @State private var draft: NightlyDraft
    @FocusState private var focused: Bool

    init(library: Library, close: @escaping () -> Void) {
        self.close = close
        _draft = State(initialValue: NightlyDraft(library))
    }

    private static let why = "Nightly reads this before it writes tonight’s entry."
    private var saveTitle: String { draft.left.isEmpty ? "Leave Note" : "Save" }

    #if os(macOS)
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                AgentBadge(name: "Nightly")
                Text("A note for tonight").fontWeight(.semibold)
            }
            TextEditor(text: $draft.text).font(.system(size: 13)).scrollContentBackground(.hidden).focused($focused)
                .padding(.horizontal, 5).padding(.vertical, 8).frame(height: 110)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.rim))
                .accessibilityLabel("A note for tonight")
            if draft.failed { Text("The note couldn’t be saved.").foregroundStyle(Palette.due) }
            HStack {
                Text(Self.why).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if !draft.left.isEmpty { Button("Take It Back") { if draft.takeBack() { close() } } }
                Button(saveTitle) { if draft.save() { close() } }.buttonStyle(.borderedProminent).disabled(!draft.canSave)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .font(.system(size: 13))
        .padding(16).frame(width: 380)
        .onAppear { focused = true }
    }
    #else
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Think about…", text: $draft.text, axis: .vertical).lineLimit(5...).focused($focused).accessibilityLabel("A note for tonight")
                } footer: { Text(Self.why) }
                if draft.failed { Text("The note couldn’t be saved.").foregroundStyle(Palette.due) }
                if !draft.left.isEmpty { Button("Take It Back", role: .destructive) { if draft.takeBack() { close() } } }
            }
            .navigationTitle("A note for tonight").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { NightlyDraft.kept = nil; close() } }
                ToolbarItem(placement: .confirmationAction) { Button(saveTitle) { if draft.save() { close() } }.disabled(!draft.canSave) }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { focused = true }
    }
    #endif
}
