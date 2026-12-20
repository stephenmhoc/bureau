import AppKit
import BureauCore
import BureauKit
import Observation
import SwiftUI

/// Quick Entry: a floating panel over whatever app is in front, opened with a global shortcut. Typing
/// "Call the bank tomorrow 9am #Personal @errand !fri" files it in one go; Return saves, Esc cancels.
@MainActor
@Observable
final class QuickEntryController {
    @ObservationIgnored private var panel: QuickEntryPanel?
    private var hotKey: HotKey?
    @ObservationIgnored private let library: () -> Library?

    static let comboKey = "quickEntryShortcut"

    /// What was typed and not saved, kept for the next time the panel opens, in memory only: a to-do's title is
    /// content, and doesn't belong in a preferences file.
    @ObservationIgnored let draft = QuickEntryDraft()

    init(library: @escaping () -> Library?) {
        self.library = library
        // Earlier builds kept the draft in UserDefaults.
        UserDefaults.standard.removeObject(forKey: "quickEntryDraft")
        register()
    }

    var combo: HotKey.Combo {
        get {
            UserDefaults.standard.data(forKey: Self.comboKey).flatMap { try? JSONDecoder().decode(HotKey.Combo.self, from: $0) } ?? .quickEntry
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Self.comboKey)
            register()
        }
    }

    /// False when another app holds the shortcut.
    var isRegistered: Bool { hotKey?.isRegistered ?? false }

    private func register() {
        hotKey = nil
        hotKey = HotKey(combo) { [weak self] in self?.toggle() }
    }

    func toggle() {
        if let panel, panel.isVisible { panel.close() } else { show() }
    }

    func show() {
        guard let library = library() else { NSApp.activate(); return }
        let panel = self.panel ?? QuickEntryPanel()
        self.panel = panel
        panel.contentView = NSHostingView(rootView: QuickEntryView(library: library, draft: draft) { [weak panel] in panel?.close() })
        panel.place()
        panel.makeKeyAndOrderFront(nil)
    }
}

final class QuickEntryPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 560, height: 150),
                   styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }

    /// Centred, in the upper third of the screen with the pointer, like Spotlight.
    func place() {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let f = screen.visibleFrame
        let size = frame.size
        setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.maxY - f.height / 3 - size.height / 2))
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func resignKey() {
        super.resignKey()
        // Clicking elsewhere dismisses it, as Spotlight and Things do. Typed text is kept for next time, in memory.
        close()
    }
}

/// Quick Entry's unsaved title and notes, which outlive the panel's view but not the app.
@MainActor
@Observable
final class QuickEntryDraft {
    var text = ""
    var notes = ""
}

struct QuickEntryView: View {
    let library: Library
    @Bindable var draft: QuickEntryDraft
    let dismiss: () -> Void

    private var text: String { draft.text }
    @FocusState private var focused: Bool

    private var parsed: QuickEntry {
        QuickEntryParser.parse(text, containers: containerNames, tags: library.allTags, today: library.today, calendar: library.calendar)
    }

    private var containerNames: [String] {
        library.snapshot.projects.filter(\.isOpen).map(\.title) + library.snapshot.areas.map(\.title)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "square")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                TextField("New To-Do", text: $draft.text)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onSubmit(save)
            }
            TextField("Notes", text: $draft.notes, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1...4)
                .padding(.leading, 30)
            HStack(spacing: 6) {
                let p = parsed
                if let when = p.when {
                    Chip(icon: when.evening ? "moon.fill" : (when.when == .someday ? "archivebox" : "calendar"),
                         text: WhenParser.label(when, today: library.today, calendar: library.calendar), tint: .yellow)
                }
                if let c = p.container { Chip(icon: "list.bullet", text: c, tint: .blue) }
                ForEach(p.tags, id: \.self) { Chip(icon: "tag", text: $0, tint: .gray) }
                if let d = p.deadline {
                    Chip(icon: "flag.fill", text: WhenParser.label(ParsedWhen(when: .day(d), evening: false, reminder: nil),
                                                                    today: library.today, calendar: library.calendar), tint: .red)
                }
                Spacer()
                Text(destination(p))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.leading, 30)
            .frame(minHeight: 22)
        }
        .padding(16)
        .frame(width: 560)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .onAppear { focused = true }
        .onExitCommand(perform: dismiss)
    }

    /// Settings › General › Quick Entry saves to: where a to-do goes when nothing typed says otherwise.
    @AppStorage(GeneralPreferences.quickEntryDestinationKey) private var saveTo: QuickEntryDestination = .inbox

    private func destination(_ p: QuickEntry) -> String {
        if p.container != nil || p.when != nil { return "↩ to save" }
        return "↩ to save to \(saveTo.title)"
    }

    private func save() {
        let p = parsed
        let title = p.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        // A typed date decides When by itself; otherwise the setting does.
        var placement: TodoPlacement = switch (p.when == nil ? saveTo : .inbox) {
        case .inbox: .inbox
        case .today: .today(evening: false)
        case .anytime: .anytime
        }
        if let c = p.container {
            if let project = library.snapshot.projects.first(where: { $0.isOpen && $0.title == c }) {
                placement = .project(project.id)
            } else if let area = library.snapshot.areas.first(where: { $0.title == c }) {
                placement = .area(area.id)
            }
        }
        var fields: Fields = [:]
        let notes = draft.notes
        if !notes.isEmpty { fields["notes"] = .string(notes) }
        if !p.tags.isEmpty { fields["tags"] = .array(p.tags.map { .string($0) }) }
        if let d = p.deadline { fields["deadline"] = .string(d.description) }
        // Saving to Today keeps a typed #project or area in Today too, as Things' Quick Entry starts with When set.
        if saveTo == .today, p.when == nil, p.container != nil { fields["when"] = .string(library.today.description) }
        if let w = p.when {
            switch w.when {
            case .someday: fields["when"] = "someday"
            case .day(let d):
                fields["when"] = .string(d.description)
                if w.evening { fields["evening"] = true }
                if let r = w.reminder,
                   let at = library.calendar.date(bySettingHour: r.hour, minute: r.minute, second: 0, of: d.date(calendar: library.calendar)) {
                    fields["reminder"] = .string(ISO8601DateFormatter().string(from: at))
                }
            }
        }
        // Without a Today order of its own, it sorts after the to-dos I've arranged: the end of Today.
        guard library.addTodo(title, at: placement, fields: fields) != nil else { return }
        draft.text = ""
        draft.notes = ""
        dismiss()
    }
}

private struct Chip: View {
    let icon: String
    let text: String
    let tint: Color

    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.15), in: .capsule)
            .foregroundStyle(tint == .gray ? Color.secondary : tint)
    }
}
