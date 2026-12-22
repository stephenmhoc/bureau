import BureauKit
import BureauPublish
import SwiftUI

/// The publish sheet's contents on every device: where to, the options, and the checks. The sheets around it, with their
/// buttons, are each platform's own.
struct PublishForm: View {
    @Bindable var draft: PublishDraft
    let publishing: Publishing
    @State private var showsOptions = false
    @State private var adding: SiteKind?

    static let offlineNote = "If you’re offline, it waits in the Outbox and sends itself."

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if draft.isOutdated { outdated }
            PublishCard(title: "To") {
                let destinations = draft.destinations
                ForEach(destinations) { d in
                    if d.id != destinations.first?.id { PublishDivider() }
                    DestinationRow(draft: draft, destination: d, publishing: publishing)
                }
                if destinations.isEmpty { noSites }
            }
            if !draft.destinations.isEmpty {
                PublishCard { options }
            }
            if !draft.checks.isEmpty {
                PublishCard(title: "Before you publish") {
                    ForEach(draft.checks) { check in
                        if check.id != draft.checks.first?.id { PublishDivider() }
                        CheckRow(check: check)
                    }
                }
            }
        }
        .font(Self.body)
        .foregroundStyle(Palette.ink)
        .sheet(item: $adding) { SiteSheet(kind: $0, site: nil, publishing: publishing) }
    }

    #if os(macOS)
    static let body = Font.system(size: 13), detail = Font.system(size: 11.5)
    #else
    static let body = Font.body, detail = Font.subheadline
    #endif

    private var noSites: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add a blog to publish to. Its key stays on \(thisDevice).").foregroundStyle(Palette.muted)
            HStack { ForEach(SiteKind.allCases) { kind in Button("Add \(kind.title)…") { adding = kind } } }
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
        .padding(.vertical, 12)
    }

    private var outdated: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(Palette.muted).accessibilityHidden(true)
            Text("This note changed after you opened this.").frame(maxWidth: .infinity, alignment: .leading)
            Button("Use New Text") { draft.useNewText() }.buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
        .font(Self.detail)
    }

    // MARK: Options

    private var summary: String {
        let tags = draft.tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return ([draft.isDraft ? "Draft" : "Public"] + (tags.isEmpty ? [] : [tags.joined(separator: ", ")])).joined(separator: " · ")
    }

    @ViewBuilder private var options: some View {
        Button { withAnimation(.snappy(duration: 0.25)) { showsOptions.toggle() } } label: {
            HStack(spacing: 8) {
                Text("Options")
                Spacer(minLength: 12)
                if !showsOptions { Text(summary).foregroundStyle(Palette.muted).lineLimit(1) }
                Image(systemName: "chevron.right").font(Self.detail.weight(.semibold)).foregroundStyle(Palette.metaIcon).rotationEffect(.degrees(showsOptions ? 90 : 0))
            }
            .frame(minHeight: PublishCard<EmptyView>.rowHeight).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(showsOptions ? "Shown" : summary)
        if showsOptions {
            PublishDivider()
            row("Who can see it") {
                Picker("Who can see it", selection: $draft.isDraft) {
                    Text("Public").tag(false)
                    Text("Draft").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 190)
            }
            if draft.canSendLink {
                PublishDivider()
                row("Micro.blog") {
                    Picker("Micro.blog gets", selection: $draft.sendsLink) {
                        Text("Link and first paragraph").tag(true)
                        Text("Whole post").tag(false)
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                }
            }
            PublishDivider()
            field("Tags", "Separated by commas", $draft.tags)
            if draft.hasGhost {
                PublishDivider()
                field("Address", "Made from the title", $draft.slug, isLiteral: true)
                PublishDivider()
                field("Excerpt", "The first words", $draft.excerpt)
            }
        }
    }

    private func row(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 12) { Text(title); Spacer(minLength: 8); content() }.frame(minHeight: PublishCard<EmptyView>.rowHeight)
    }

    private func field(_ title: String, _ prompt: String, _ text: Binding<String>, isLiteral: Bool = false) -> some View {
        HStack(spacing: 12) {
            Text(title).frame(width: 84, alignment: .leading)
            TextField(title, text: text, prompt: Text(prompt).foregroundStyle(Palette.muted), axis: isLiteral ? .horizontal : .vertical)
                .textFieldStyle(.plain).labelsHidden().lineLimit(1...4)
                .modifier(LiteralEntry(isOn: isLiteral))
        }
        .padding(.vertical, 8).frame(minHeight: PublishCard<EmptyView>.rowHeight)
    }
}

/// Rows on an opaque card, under a quiet title.
struct PublishCard<Content: View>: View {
    var title: String?
    @ViewBuilder let content: Content

    #if os(macOS)
    static var rowHeight: CGFloat { 34 }
    private let inset: CGFloat = 12, radius: CGFloat = 12
    #else
    static var rowHeight: CGFloat { 48 }
    private let inset: CGFloat = 16, radius: CGFloat = 20
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title).font(PublishForm.detail.weight(.semibold)).foregroundStyle(Palette.muted).padding(.leading, 4).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, inset)
                .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Palette.trayRow))
        }
    }
}

struct PublishDivider: View {
    var body: some View { Rectangle().fill(Palette.separator).frame(height: 1).accessibilityHidden(true) }
}

/// The site's initial on its kind's colour, as in the mockup.
struct SiteBadge: View {
    let kind: SiteKind
    var size: CGFloat = 30

    var body: some View {
        Text(kind == .ghost ? "G" : "M")
            .font(.system(size: size * 0.48, weight: .bold))
            .foregroundStyle(kind == .ghost ? .white : .black)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(kind == .ghost ? Color(light: Color(hex: 0x15171A), dark: Color(hex: 0x4A4D52)) : Color(hex: 0xF5A30A)))
            .accessibilityHidden(true)
    }
}

private struct DestinationRow: View {
    let draft: PublishDraft
    let destination: PublishDraft.Destination
    let publishing: Publishing
    @Environment(\.openURL) private var openURL

    private var isChosen: Bool { draft.chosen.contains(destination.id) }

    var body: some View {
        let job = destination.job
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button { draft.toggle(destination.id) } label: {
                    HStack(spacing: 12) {
                        SiteBadge(kind: destination.site.kind)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(destination.site.name)
                            Text(draft.summary(destination)).font(PublishForm.detail).foregroundStyle(job?.problem == nil ? Palette.muted : Palette.due)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        if job == nil, isChosen { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Palette.blue) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // Not disabled, which would dim the words about what's wrong.
                .allowsHitTesting(job == nil)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                if let post = destination.existing, job == nil { menu(post) }
            }
            if let job { OutboxButtons(job: job, publishing: publishing).padding(.leading, 42) }
        }
        .padding(.vertical, 9)
    }

    private func menu(_ post: Publication) -> some View {
        Menu {
            if let url = post.url {
                Button("View Post", systemImage: "safari") { openURL(url) }
                ShareLink(item: url)
            }
            if post.status == .published, let note = post.isOnSite(of: draft, publishing) {
                Button("Revert to Draft", systemImage: "eye.slash") { try? publishing.makeDraft(post, of: note) }
            }
        } label: {
            Image(systemName: "ellipsis").foregroundStyle(Palette.metaIcon).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
        .accessibilityLabel("Post on \(destination.site.name)")
    }
}

private extension Publication {
    @MainActor func isOnSite(of draft: PublishDraft, _ publishing: Publishing) -> Note? { publishing.site(site) == nil ? nil : draft.current }
}

/// What can be done about a post in the outbox.
struct OutboxButtons: View {
    let job: PublishJob
    let publishing: Publishing

    var body: some View {
        if publishing.sending == job.id {
            ProgressView().controlSize(.small).accessibilityLabel("Sending")
        } else {
            HStack(spacing: 8) {
                switch job.problem {
                case .changedThere: Button("Replace It") { publishing.retry(job.id, replacing: true) }
                case .postedElsewhere: Button("Update It") { publishing.retry(job.id, replacing: true) }
                case .gone: Button("Publish It Again") { publishing.retry(job.id, replacing: true) }
                default: if !job.waitsForAnother { Button("Retry") { publishing.retry(job.id) } }
                }
                Button("Cancel") { publishing.cancel(job.id) }
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
        }
    }
}

private struct CheckRow: View {
    let check: PublishCheck

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            Image(systemName: symbol).fontWeight(.semibold).foregroundStyle(color).frame(width: 18).accessibilityLabel(label)
            VStack(alignment: .leading, spacing: 2) {
                Text(check.title)
                if let detail = check.detail { Text(detail).font(PublishForm.detail).foregroundStyle(Palette.muted) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let note = check.note { Text(note).font(PublishForm.detail).foregroundStyle(Palette.muted) }
        }
        .padding(.vertical, 8).frame(minHeight: PublishCard<EmptyView>.rowHeight)
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch check.result {
        case .passed: "checkmark"
        case .warning: "exclamationmark.triangle"
        case .blocked: "xmark"
        }
    }
    private var color: Color {
        switch check.result {
        case .passed: Palette.logbook
        case .warning: Palette.star
        case .blocked: Palette.due
        }
    }
    private var label: String {
        switch check.result {
        case .passed: "Passed"
        case .warning: "Check this"
        case .blocked: "Stops publishing"
        }
    }
}

/// On a note's own page: a problem, what's on its way, or where it's published. Opens the publish sheet.
struct PublishStatusLine: View {
    let note: Note
    let publishing: Publishing
    let size: CGFloat
    let open: () -> Void

    var body: some View {
        if let status = publishing.status(of: note) {
            Button(action: open) {
                HStack(spacing: 5) {
                    Image(systemName: symbol(status)).imageScale(.small)
                    Text(text(status))
                    if case .published(_, isBehind: true) = status { Text("Update Post").fontWeight(.semibold).foregroundStyle(Palette.textButton) }
                }
                .foregroundStyle(isProblem(status) ? Palette.due : Palette.muted)
                .contentShape(Rectangle().inset(by: -8))
            }
            .buttonStyle(.plain)
        }
    }

    private func isProblem(_ s: Publishing.NoteStatus) -> Bool { if case .problem = s { true } else { false } }

    private func symbol(_ s: Publishing.NoteStatus) -> String {
        switch s {
        case .problem: "exclamationmark.triangle.fill"
        case .waiting: "paperplane"
        case .published(let posts, _): posts.contains { $0.status == .published } ? "globe" : "doc"
        }
    }

    private func text(_ s: Publishing.NoteStatus) -> String {
        switch s {
        case .problem(let job): return "Not sent to \(job.siteName)"
        case .waiting(let job): return publishing.sending == job.id ? "Sending to \(job.siteName)…" : "Waiting to go to \(job.siteName)"
        case .published(let posts, _):
            let live = posts.filter { $0.status == .published }, shown = live.isEmpty ? posts : live
            let names = shown.map { $0.name ?? $0.site }.formatted(.list(type: .and))
            return live.isEmpty ? "Draft on \(names)" : "Published on \(names)"
        }
    }
}

/// For addresses and keys: nothing corrected or capitalised.
struct LiteralEntry: ViewModifier {
    var isOn = true
    var isAddress = false

    func body(content: Content) -> some View {
        if isOn {
            #if os(iOS)
            content.autocorrectionDisabled().textInputAutocapitalization(.never).keyboardType(isAddress ? .URL : .asciiCapable)
            #else
            content.autocorrectionDisabled()
            #endif
        } else { content }
    }
}
