import BureauKit
import SwiftUI

/// The skills Bureau brings, on an agent's page.
struct AgentSkillsSection: View {
    let kind: AgentKind

    var body: some View {
        Section {
            ForEach(AgentSkill.all) { skill in
                NavigationLink { AgentSkillPage(skill: skill, kind: kind) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(skill.title).foregroundStyle(Palette.ink)
                        Text(skill.summary).font(.subheadline).foregroundStyle(Palette.muted)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Text(kind.aboutSkills).font(.subheadline).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            if kind == .claudeCode {
                let command = "\(AgentKind.tool) skills install"
                Text(verbatim: command).font(.footnote.monospaced()).foregroundStyle(Palette.muted).textSelection(.enabled)
                HStack(spacing: 24) {
                    CopyButton(title: "Copy", text: command)
                    Spacer(minLength: 0)
                    ShareLink(item: command) { Label("Share", systemImage: "square.and.arrow.up").labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 28, alignment: .trailing) }
                }
                .buttonStyle(.borderless)
            }
        } header: { Text("Skills") }
    }
}

/// What a skill tells the agent, and handing it over where that's done by hand.
private struct AgentSkillPage: View {
    let skill: AgentSkill
    let kind: AgentKind
    @Environment(\.dynamicTypeSize) private var textSize
    /// The zip, for sharing.
    @State private var file: URL?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(skill.summary).font(.callout).foregroundStyle(Palette.muted)
                if kind != .claudeCode { buttons }
                SkillText(text: skill.text).textSelection(.enabled)
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.pane.ignoresSafeArea())
        .navigationTitle(skill.title).navigationBarTitleDisplayMode(.inline)
        .task { if kind == .claudeDuet { file = Self.write(skill) } }
    }

    @ViewBuilder private var buttons: some View {
        FlowLayout(spacing: 10, lineSpacing: 10) {
            if kind == .claudeDuet {
                if let file { ShareLink(item: file) { Label("Share \(file.lastPathComponent)", systemImage: "square.and.arrow.up") } }
            } else {
                CopyButton(title: "Copy as Text", text: skill.text)
                ShareLink(item: skill.text) { Label("Share", systemImage: "square.and.arrow.up") }
            }
        }
        .buttonStyle(.bordered).buttonBorderShape(textSize.isAccessibilitySize ? .roundedRectangle : .capsule)
    }

    /// Always at the same place, so there's only ever one.
    static func write(_ skill: AgentSkill) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Skills"), url = folder.appending(path: "\(skill.id).zip")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try skill.archive.write(to: url, options: .atomic)
            return url
        } catch { return nil }
    }
}

/// A skill's Markdown laid out for reading: headings, lists, code and paragraphs.
struct SkillText: View {
    let text: String

    enum Block: Equatable {
        case heading(String, level: Int), item(String, marker: String, depth: Int), code(String), paragraph(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let t, let level): inline(t).font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline).padding(.top, 8).accessibilityAddTraits(.isHeader)
                case .item(let t, let marker, let depth):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker).foregroundStyle(Palette.muted).monospacedDigit()
                        inline(t)
                    }
                    .padding(.leading, CGFloat(depth) * 18)
                case .code(let t):
                    Text(t).font(.callout.monospaced()).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.tray))
                case .paragraph(let t): inline(t)
                }
            }
        }
        .foregroundStyle(Palette.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ s: String) -> Text {
        Text((try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s))
    }

    static func blocks(_ text: String) -> [Block] {
        var lines = text.components(separatedBy: "\n")[...], out: [Block] = [], code: [String]?
        // The front matter is for the agent's software.
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") { lines = lines[(end + 1)...] }
        var joins = false   // the next plain line goes on with the block above
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                if let done = code { out.append(.code(done.joined(separator: "\n"))); code = nil } else { code = [] }
                joins = false
            } else if code != nil { code?.append(line) }
            else if t.isEmpty { joins = false }
            else if let m = t.wholeMatch(of: /(#{1,6}) +(.+)/) { out.append(.heading(String(m.2), level: m.1.count)); joins = false }
            else if let m = t.wholeMatch(of: /([-*+]|\d+[.)]) +(.+)/) {
                let marker = m.1.first!.isNumber ? String(m.1) : "•"
                out.append(.item(String(m.2), marker: marker, depth: line.prefix { $0 == " " }.count / 2)); joins = true
            } else if joins, let last = out.last {
                switch last {
                case .paragraph(let p): out[out.count - 1] = .paragraph(p + " " + t)
                case .item(let p, let marker, let depth): out[out.count - 1] = .item(p + " " + t, marker: marker, depth: depth)
                default: out.append(.paragraph(t))
                }
            } else { out.append(.paragraph(t)); joins = true }
        }
        if let code { out.append(.code(code.joined(separator: "\n"))) }
        return out
    }
}
