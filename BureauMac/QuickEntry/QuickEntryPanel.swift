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
    private var hotKeys: [QuickEntryShortcuts.Kind: HotKey] = [:]
    /// Quick Note's shortcut is kept and paused with these, and opens another window.
    @ObservationIgnored private let onQuickNote: () -> Void
    @ObservationIgnored private let library: () -> Library?
    @ObservationIgnored private let reader: any FrontItemReading
    @ObservationIgnored private var capture: Task<Void, Never>?
    /// The panel is open beside macOS's question about the app in front.
    @ObservationIgnored private var isAsking = false

    @ObservationIgnored let shortcuts = QuickEntryShortcuts()

    /// What was typed and not saved, kept for the next time the panel opens, in memory only: a to-do's title is
    /// content, and doesn't belong in a preferences file.
    @ObservationIgnored let draft = QuickEntryDraft()
    /// Autofill's own, so it never replaces what I typed into an ordinary Quick Entry.
    @ObservationIgnored let autofillDraft = QuickEntryDraft()

    init(reader: any FrontItemReading = SystemItemReader(), onQuickNote: @escaping () -> Void = {}, library: @escaping () -> Library?) {
        self.onQuickNote = onQuickNote
        self.reader = reader
        self.library = library
        // Earlier builds kept the draft in UserDefaults.
        UserDefaults.standard.removeObject(forKey: "quickEntryDraft")
        register()
    }

    /// Another shortcut for one of them. When one of the others has it, nothing changes and that one is returned.
    func set(_ kind: QuickEntryShortcuts.Kind, _ combo: HotKey.Combo) -> QuickEntryShortcuts.Kind? {
        let holder = shortcuts.holder(of: combo, besides: kind)
        if shortcuts.set(kind, combo) { register() }
        return holder
    }

    func setAutofillEnabled(_ on: Bool) {
        shortcuts.autofillEnabled = on
        register()
    }

    /// While Settings records a shortcut.
    var shortcutsPaused = false {
        didSet { register() }
    }

    /// The shortcut the menu shows: the one in Settings, and none while Settings records one.
    func menuShortcut(_ kind: QuickEntryShortcuts.Kind) -> KeyboardShortcut? { hotKeys[kind] == nil ? nil : shortcuts.combo(kind).menuShortcut }

    /// Quitting: what was typed and not saved becomes a to-do rather than being lost. What Autofill filled in and I
    /// never touched wasn't typed.
    func saveDrafts() {
        guard let library = library() else { return }
        draft.save(to: library)
        if autofillDraft.isEdited { autofillDraft.save(to: library) }
    }

    /// False when another app holds the shortcut.
    func isRegistered(_ kind: QuickEntryShortcuts.Kind) -> Bool { shortcutsPaused || hotKeys[kind]?.isRegistered ?? false }

    private func register() {
        // The old ones go first, so one can take another's.
        hotKeys = [:]
        guard !shortcutsPaused else { return }
        hotKeys[.quickEntry] = HotKey(shortcuts.quickEntry) { [weak self] in self?.toggle() }
        if shortcuts.autofillEnabled {
            hotKeys[.autofill] = HotKey(shortcuts.autofill) { [weak self] in self?.toggleAutofill() }
        }
        hotKeys[.quickNote] = HotKey(shortcuts.quickNote) { [weak self] in self?.onQuickNote() }
    }

    func toggle() {
        if let panel, panel.isVisible { panel.close() } else { show() }
    }

    func show() { open(draft, note: nil) }

    /// Opens filled in from the app in front, or as an ordinary Quick Entry when there's nothing to read there.
    private func toggleAutofill() {
        // Pressed again after answering macOS, it fills in rather than closes.
        if let panel, panel.isVisible, !isAsking { panel.close(); return }
        guard capture == nil else { return }
        // Asked now, before the panel or anything else can come to the front.
        guard library() != nil, let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { show(); return }
        let app = FrontApp(pid: front.processIdentifier, bundleID: front.bundleIdentifier ?? "", name: front.localizedName ?? "this app")
        capture = Task {
            let result = await Autofill.capture(app, with: reader)
            // Quick Entry was opened meanwhile.
            guard !Task.isCancelled else { return }
            if case .captured(let item) = result {
                autofillDraft.fill(item)
                open(autofillDraft, note: nil)
            } else {
                let asking = if case .asking = result { true } else { false }
                open(draft, note: AutofillNote(result), asking: asking)
            }
        }
    }

    /// While macOS is `asking`, the keyboard stays with its question; the panel would close on losing it.
    private func open(_ draft: QuickEntryDraft, note: AutofillNote?, asking: Bool = false) {
        capture?.cancel()
        capture = nil
        isAsking = asking
        guard let library = library() else { NSApp.activate(); return }
        let panel = self.panel ?? QuickEntryPanel()
        self.panel = panel
        panel.contentView = NSHostingView(rootView: QuickEntryView(library: library, draft: draft, note: note) { [weak panel] in panel?.close() })
        panel.place()
        if asking { panel.showBesideQuestion() } else { panel.makeKeyAndOrderFront(nil) }
    }
}

/// Why Quick Entry with Autofill opened empty, when there's something to do or know about it.
struct AutofillNote: Equatable {
    let text: String
    var opensSettings = false

    init?(_ result: AutofillResult) {
        switch result {
        case .captured, .nothing: return nil
        case .privateWindow: text = "This is a private window, so Bureau didn't read it."
        case .asking(let app): text = "macOS is asking whether Bureau may read from \(app). Allow it, then press the shortcut again."
        case .refused(let app):
            text = "To fill this in from \(app), allow Bureau in Privacy & Security › Automation."
            opensSettings = true
        }
    }

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!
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

    /// What closes the panel while macOS asks its question: it isn't key then, so it can't lose the keyboard.
    private var outside: Any?
    private var activation: (any NSObjectProtocol)?

    /// Shows it without the keyboard, until a click elsewhere (the answer, perhaps) or a change of app.
    func showBesideQuestion() {
        orderFrontRegardless()
        stopWatching()
        outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.closeUnlessKey() }
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                                                                       queue: .main) { [weak self] note in
            // Not macOS's question itself coming forward.
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.activationPolicy == .regular else { return }
            MainActor.assumeIsolated { self?.closeUnlessKey() }
        }
    }

    private func closeUnlessKey() { if !isKeyWindow { close() } }

    private func stopWatching() {
        if let outside { NSEvent.removeMonitor(outside) }
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        outside = nil
        activation = nil
    }

    override func close() {
        stopWatching()
        super.close()
    }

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
    /// What Autofill put in, until it's saved or replaced.
    private(set) var filled: CapturedItem?
    /// The start of `text` that came from another app: a title, never #project, @tag or a date.
    private(set) var literal: String?

    /// Fills in from another app. The same item again keeps what I've changed since, even if its title has moved on,
    /// as "(3) Inbox" does.
    func fill(_ item: CapturedItem) {
        let same = item == filled || (!item.links.isEmpty && item.links == filled?.links)
        guard !same || text.isEmpty else { return }
        text = item.title
        notes = item.notes
        filled = item
        literal = item.title
    }

    var isEdited: Bool { text != filled?.title ?? "" || notes != filled?.notes ?? "" }

    func clear() {
        text = ""
        notes = ""
        filled = nil
        literal = nil
    }

    /// Emptying the field, or typing over all of it, makes the title mine. Undoing that brings the other app's back.
    func textChanged() {
        if let filled, text.hasPrefix(filled.title) {
            literal = filled.title
        } else if let title = filled?.title, let literal {
            // Little of it is left at either end: retyped or pasted over, rather than corrected.
            let kept = text.commonPrefix(with: title).count + String(text.reversed()).commonPrefix(with: String(title.reversed())).count
            if text.count <= 1 || kept * 4 < literal.count { self.literal = nil }
        }
    }

    /// Words added after a filled-in title are read as usual. If the filled-in part itself was edited, nothing is:
    /// what's left of it still isn't mine.
    func parsed(containers: [String], tags: [String], today: Day, calendar: Calendar) -> QuickEntry {
        guard let literal else { return QuickEntryParser.parse(text, containers: containers, tags: tags, today: today, calendar: calendar) }
        return QuickEntryParser.parse(text, literalPrefix: text.hasPrefix(literal) ? literal.count : text.count,
                                      containers: containers, tags: tags, today: today, calendar: calendar)
    }

    func parsed(in library: Library) -> QuickEntry {
        parsed(containers: library.snapshot.projects.filter(\.isOpen).map(\.title) + library.snapshot.areas.map(\.title),
               tags: library.allTags, today: library.today, calendar: library.calendar)
    }

    /// Makes the to-do, where what's typed says or else Settings does, and clears the draft. False when there's no
    /// title or notes to save, or it couldn't be saved.
    @discardableResult
    func save(to library: Library) -> Bool {
        let p = parsed(in: library)
        let title = p.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !(title + notes).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let saveTo = GeneralPreferences.quickEntryDestination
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
        if !notes.isEmpty { fields["notes"] = .string(notes) }
        if !p.tags.isEmpty { fields["tags"] = .array(p.tags.map { .string($0) }) }
        if let d = p.deadline { fields["deadline"] = .string(d.description) }
        // Saving to Today keeps a typed #project or area in Today too, as Things' Quick Entry starts with When set.
        if saveTo == .today, p.when == nil, p.container != nil { fields["when"] = .string(library.today.description) }
        if let w = p.when {
            switch w.when {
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
        guard library.addTodo(title, at: placement, fields: fields) != nil else { return false }
        clear()
        return true
    }
}

struct QuickEntryView: View {
    let library: Library
    @Bindable var draft: QuickEntryDraft
    var note: AutofillNote?
    let dismiss: () -> Void

    @FocusState private var focused: Bool

    private var parsed: QuickEntry { draft.parsed(in: library) }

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
                    .onChange(of: draft.text) { draft.textChanged() }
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
                    Chip(icon: when.evening ? "moon.fill" : "calendar",
                         text: DayText.when(when, today: library.today, calendar: library.calendar), tint: .yellow)
                }
                if let c = p.container { Chip(icon: "list.bullet", text: c, tint: .blue) }
                ForEach(p.tags, id: \.self) { Chip(icon: "tag", text: $0, tint: .gray) }
                if let d = p.deadline {
                    Chip(icon: "flag.fill", text: WhenParser.label(ParsedWhen(when: .day(d), evening: false, reminder: nil),
                                                                    today: library.today, calendar: library.calendar), tint: .red)
                }
                Spacer()
                // ⌘↩ saves from the notes too.
                Button(action: save) { Text(destination(p)).font(.caption).foregroundStyle(.tertiary) }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.leading, 30)
            .frame(minHeight: 22)
            if let note {
                HStack(alignment: .firstTextBaseline) {
                    Text(note.text)
                        .fixedSize(horizontal: false, vertical: true)
                    if note.opensSettings {
                        Spacer()
                        Button("Open Settings…") { NSWorkspace.shared.open(AutofillNote.settingsURL) }
                            .controlSize(.small)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, 30)
            }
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
        let area = saveTo == .anytime ? library.snapshot.area(library.defaultArea)?.title : nil
        return "↩ to save to \(library.unfiledHomeTitle ?? area ?? (saveTo == .anytime ? "Inbox" : saveTo.title))"
    }

    private func save() {
        guard !parsed.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, draft.save(to: library) else { return }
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
