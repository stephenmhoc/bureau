import AppKit
import BureauKit
import SwiftUI
import UniformTypeIdentifiers

/// The skills Bureau brings, on an agent's page: to read, and to hand over in the way that agent takes them.
struct AgentSkillsSection: View {
    let kind: AgentKind
    @State private var reading: AgentSkill?
    @State private var copied: String?
    @State private var problem: String?

    static let command = "\(AgentKind.tool) skills install"

    /// How this agent gets them. Only words, so they can change without the rest.
    static func explanation(_ kind: AgentKind) -> String {
        switch kind {
        case .claudeCode: "Installed by the setup command, and kept up to date. To install them again, paste this in Terminal:"
        case .claudeDuet: "Save them, then add them to Claude. You can also drag one straight out of this list."
        case .muse, .other: "Copy one and paste it where \(kind == .muse ? "Muse" : "the agent") keeps its instructions, or save it as a file."
        }
    }

    var body: some View {
        Section {
            ForEach(AgentSkill.all) { skill in
                if kind == .claudeDuet { row(skill).draggable(SkillArchive(skill: skill)) } else { row(skill) }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(Self.explanation(kind)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if kind == .claudeCode {
                    HStack(alignment: .top, spacing: 10) {
                        Text(verbatim: Self.command).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 2)
                        copyButton(Self.command, id: "command", "Copy")
                    }
                    .padding(.leading, 11).padding([.vertical, .trailing], 8)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.pill))
                }
                if kind == .claudeDuet { Button("Save All…", action: saveAll).controlSize(.small) }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
        } header: { Text("Skills") }
        .sheet(item: $reading) { SkillSheet(skill: $0) }
        #if DEBUG
        .onAppear { if let id = UserDefaults.standard.string(forKey: "BureauSampleSkill") { reading = AgentSkill.all.first { $0.id == id } } }
        #endif
    }

    private func row(_ skill: AgentSkill) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(skill.title).font(.body)
                Text(skill.summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Read") { reading = skill }.accessibilityLabel("Read \(skill.title)")
            switch kind {
            case .claudeCode: EmptyView()
            case .claudeDuet: Button("Save…") { save(skill) }.accessibilityLabel("Save \(skill.title)")
            case .muse, .other:
                copyButton(skill.text, id: skill.id, "Copy as Text")
                Button("Save…") { save(skill) }.accessibilityLabel("Save \(skill.title)")
            }
        }
        .controlSize(.small)
        .contentShape(Rectangle())
    }

    private func copyButton(_ text: String, id: String, _ title: String) -> some View {
        Button(copied == id ? "Copied" : title) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = id
        }
        .controlSize(.small)
        .task(id: copied) {
            guard copied == id else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled, copied == id { copied = nil }
        }
    }

    /// The zip Claude's settings take, and plain text for the rest.
    static func file(_ skill: AgentSkill, for kind: AgentKind) -> (name: String, type: UTType, data: Data) {
        kind == .claudeDuet ? ("\(skill.id).zip", .zip, skill.archive) : ("\(skill.id).md", UTType(filenameExtension: "md") ?? .plainText, Data(skill.text.utf8))
    }

    private func save(_ skill: AgentSkill) {
        guard let window = NSApp.keyWindow else { return }
        let file = Self.file(skill, for: kind), panel = NSSavePanel()
        panel.nameFieldStringValue = file.name
        panel.allowedContentTypes = [file.type]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            write { try file.data.write(to: url, options: .atomic) }
        }
    }

    private func saveAll() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories, panel.canCreateDirectories) = (false, true, true)
        panel.prompt = "Save Here"
        panel.message = "Each skill is saved as a file of its own."
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let folder = panel.url else { return }
            write { try Self.saveAll(in: folder) }
        }
    }

    /// Never over a file that's there: beside it, with a number, as Finder does.
    static func saveAll(in folder: URL) throws {
        for skill in AgentSkill.all {
            var url = folder.appending(path: "\(skill.id).zip"), n = 2
            while FileManager.default.fileExists(atPath: url.path) { (url, n) = (folder.appending(path: "\(skill.id) \(n).zip"), n + 1) }
            try skill.archive.write(to: url, options: .withoutOverwriting)
        }
    }

    private func write(_ body: () throws -> Void) {
        do { try body(); problem = nil } catch { problem = "That couldn’t be saved. \(error.localizedDescription)" }
    }
}

/// A skill dragged out, as the zip Claude's settings take.
nonisolated struct SkillArchive: Transferable {
    let skill: AgentSkill

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .zip) { $0.skill.archive }.suggestedFileName { "\($0.skill.id).zip" }
    }
}

/// A skill to read before installing it, as a note would look.
private struct SkillSheet: View {
    let skill: AgentSkill
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let text = SkillText(skill.text)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(skill.title).font(.headline)
                Text(text.description ?? skill.summary).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            SkillReader(text: text.body).background(Palette.pane)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(width: 560, height: 560)
        .onExitCommand { dismiss() }
    }
}

/// A SKILL.md taken apart: what tells an agent when to use it, and what it then reads.
struct SkillText: Equatable {
    var description: String?, body: String

    init(_ text: String) {
        let lines = text.components(separatedBy: "\n")
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { (description, body) = (nil, text); return }
        description = lines[1..<end].first { $0.hasPrefix("description:") }.map { $0.dropFirst(12).trimmingCharacters(in: CharacterSet(charactersIn: " \"")) }
        body = lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .newlines)
    }
}

private struct SkillReader: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let size: CGFloat = 13, room: CGFloat = 520, marks = NoteLayoutManager(), storage = NSTextStorage(string: text)
        let container = NSTextContainer(size: NSSize(width: room, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        marks.size = size
        storage.addLayoutManager(marks)
        marks.addTextContainer(container)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 560, height: 1), textContainer: container)
        view.isEditable = false
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 20, height: 16)
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.autoresizingMask = [.width]
        let styler = NoteStyler(size: size)
        styler.style(storage, active: nil)
        NoteTables.style(storage, around: NSRange(location: 0, length: storage.length), styler: styler, room: room, fits: true)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {}
}
