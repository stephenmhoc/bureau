import BureauKit
import BureauPublish
import SwiftUI

/// Settings › Publishing, inside each platform's own form: this device's blogs, and what's waiting to go to them.
struct PublishingSettings: View {
    @Environment(AppModel.self) private var app
    @State private var request: Request?
    @State private var confirmsRemoval = false
    @State private var removalFailed = false

    /// A blog to add, or one to change.
    private struct Request: Identifiable {
        var kind: SiteKind
        var site: PublishSite?
        var id: String { site?.id ?? kind.rawValue }
    }

    var body: some View {
        let publishing = app.publishing
        Section {
            ForEach(publishing.sites) { site in
                Button { request = Request(kind: site.kind, site: site) } label: {
                    HStack(spacing: 12) {
                        SiteBadge(kind: site.kind)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(site.name).foregroundStyle(Palette.ink)
                            Text(site.host).font(PublishForm.detail).foregroundStyle(Palette.muted)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Menu("Add a Blog") { ForEach(SiteKind.allCases) { kind in Button("\(kind.title)…") { request = Request(kind: kind) } } }
                .fixedSize()
                #if os(macOS)
                .menuStyle(.button).buttonStyle(.bordered)
                #endif
            if let failure = publishing.failure { Text(failure).foregroundStyle(Palette.due) }
            if publishing.keepsBlogs {
                Button("Remove All Blogs…", role: .destructive) { confirmsRemoval = true }
                    #if os(macOS)
                    .buttonStyle(.bordered)
                    #endif
                    .confirmationDialog("Remove all blogs from \(thisDevice)?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                        Button("Remove All", role: .destructive) { removalFailed = (try? publishing.removeAllSites()) == nil }
                    } message: { Text("Their keys are deleted from \(thisDevice). Nothing changes on the blogs.") }
            }
            if removalFailed { Text("The keys couldn’t be deleted from the Keychain. Try again.").foregroundStyle(Palette.due) }
        } header: {
            Text("Blogs")
        } footer: {
            Text("Each blog’s key is kept only in \(thisDevice)’s Keychain. It isn’t synced, and your Bureau server never sees it, so add your blogs on each device you publish from.")
        }
        .sheet(item: $request) { SiteSheet(kind: $0.kind, site: $0.site, publishing: publishing) }
        if !publishing.jobs.isEmpty {
            Section {
                ForEach(publishing.jobs) { job in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(job.title.allSatisfy(\.isWhitespace) ? "Untitled note" : job.title).foregroundStyle(Palette.ink)
                        Text(job.message ?? job.words(isSending: publishing.sending == job.id))
                            .font(PublishForm.detail).foregroundStyle(job.problem == nil ? Palette.muted : Palette.due)
                        OutboxButtons(job: job, publishing: publishing)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("Outbox")
            } footer: {
                Text("Each goes out as the note was when you published it.")
            }
        }
    }
}

/// Adds a blog, or changes the key or name of one. The key is tried on the site before it's kept.
struct SiteSheet: View {
    let kind: SiteKind
    let site: PublishSite?
    let publishing: Publishing
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var key = ""
    @State private var name = ""
    @State private var blogs: [SiteSetup.Blog] = []
    @State private var blog: String?
    @State private var isChecking = false
    @State private var checking: Task<Void, Never>?
    @State private var result: (text: String, isGood: Bool)?
    @State private var confirmsRemoval = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if kind == .ghost {
                        if let site { LabeledContent("Address", value: site.address.absoluteString) }
                        else { TextField("Address", text: $address, prompt: Text("https://blog.example.com")).modifier(LiteralEntry(isAddress: true)) }
                    }
                    SecureField(kind == .ghost ? "Key" : "Token", text: $key, prompt: Text(site == nil ? (kind == .ghost ? "Staff access token" : "App token") : "Leave empty to keep the one here"))
                        .modifier(LiteralEntry())
                        .onChange(of: key) { (blogs, blog) = ([], nil) }
                    if blogs.count > 1 {
                        Picker("Blog", selection: $blog) {
                            Text("Choose…").tag(String?.none)
                            ForEach(blogs) { Text($0.name).tag(Optional($0.id)) }
                        }
                    }
                    TextField("Name", text: $name, prompt: Text("Uses the blog’s own"))
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(kind == .ghost ? "In Ghost, open your profile and copy the Staff access token." : "On Micro.blog, open Account › App tokens and make one for Bureau. Public posts there also go anywhere your blog cross-posts to.")
                        Text("It stays in \(thisDevice)’s Keychain.")
                    }
                }
                if let result {
                    Section { Label(result.text, systemImage: result.isGood ? "checkmark.circle" : "exclamationmark.triangle").foregroundStyle(result.isGood ? Palette.logbook : Palette.due) }
                }
                if let site {
                    Section {
                        Button("Test Connection") { test(site) }.disabled(isChecking)
                        Button("Remove from \(thisDevice.capitalizedFirst)…", role: .destructive) { confirmsRemoval = true }
                            .disabled(isChecking)
                            .confirmationDialog("Remove \(site.name)?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                                Button("Remove", role: .destructive) { remove(site) }
                            } message: { Text("Its key is deleted from \(thisDevice). Nothing changes on the blog.") }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(site?.name ?? "Add \(kind.title)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if isChecking { ProgressView().controlSize(.small) } else { Button(site == nil ? "Add" : "Save") { save() }.disabled(!canSave) }
                }
            }
        }
        #if os(macOS)
        .frame(width: 440, height: site == nil ? 300 : 400)
        #endif
        // A swipe would lose the key that was typed.
        .interactiveDismissDisabled(isChecking || !key.isEmpty)
        .onAppear { name = site?.name ?? "" }
        // Cancelled while it was checking, nothing is kept.
        .onDisappear { checking?.cancel() }
    }

    private var canSave: Bool {
        if let site { return !key.isEmpty || (name != site.name && !name.allSatisfy(\.isWhitespace)) }
        return !key.isEmpty && (kind == .microblog || !address.isEmpty) && (blogs.count < 2 || blog != nil)
    }

    private func check(_ body: @escaping () async throws -> Void) {
        (isChecking, result) = (true, nil)
        checking = Task {
            do { try await body() } catch { result = (Publishing.words(for: error, kind), false) }
            isChecking = false
        }
    }

    private func test(_ site: PublishSite) {
        check { try await publishing.test(site); result = ("Connected", true) }
    }

    private func save() {
        check {
            var new: PublishSite
            if key.isEmpty, let site {
                new = site
                new.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if kind == .ghost {
                new = try await publishing.ghost(address: site?.address.absoluteString ?? address, key: key, name: name)
            } else {
                let found = try await publishing.blogs(token: key)
                if let site {
                    guard let same = found.first(where: { site.isFor($0) }) else { result = ("That token is for another blog.", false); return }
                    new = try SiteSetup.microblog(same, token: key, name: name)
                } else {
                    guard !found.isEmpty else { result = ("This account has no blog yet.", false); return }
                    if found.count > 1, blog == nil { blogs = found; result = ("This account has several blogs. Choose one.", true); return }
                    guard let chosen = blog == nil ? found.first : found.first(where: { $0.id == blog }) else { (blogs, blog) = (found, nil); return }
                    new = try SiteSetup.microblog(chosen, token: key, name: name)
                }
            }
            guard !Task.isCancelled else { return }
            try publishing.add(new)
            dismiss()
        }
    }

    private func remove(_ site: PublishSite) {
        do { try publishing.remove(site); dismiss() } catch { result = ("Its key couldn’t be deleted from the Keychain. Try again.", false) }
    }
}

extension Publishing {
    /// What disconnecting leaves behind, for the question before it.
    var erasingKeeps: String { keepsBlogs ? " The keys of your blogs stay in \(thisDevice)’s Keychain unless you remove them too." : "" }
}
