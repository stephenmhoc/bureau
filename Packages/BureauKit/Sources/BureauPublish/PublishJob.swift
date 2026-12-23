import BureauKit
import Foundation
import GhostKit

/// One post on its way to one site: everything that will be sent, copied when Publish was tapped. Nothing here is read
/// from the note again, so an edit that arrives later, from an agent or another device, isn't sent.
public struct PublishJob: Codable, Sendable, Identifiable, Equatable {
    /// What the post is made of.
    public enum Form: Codable, Sendable, Equatable {
        case whole
        /// A link to the post elsewhere, and the first paragraph.
        case link(URL)
        /// The same, once that job has sent the post it links to.
        case linkAfter(UUID)
    }

    public enum Action: String, Codable, Sendable {
        case post
        /// Only takes a public post back to a draft. What's in it stays as it is.
        case makeDraft
    }

    /// What needs a decision from me.
    public enum Problem: String, Codable, Sendable {
        /// The post was changed on the site since it was last sent.
        case changedThere
        /// The note is there already, though this device didn't know.
        case postedElsewhere
        /// A post there may be this note's.
        case looksPosted
        /// The note was deleted after Publish was tapped.
        case noteDeleted
        /// The post couldn't be found on the site.
        case gone
        /// The site refused the key, or doesn't let it do this.
        case key
        /// The site isn't set up on this device.
        case noSite
        case other
    }

    /// A request to change something that may have reached the site.
    public struct Attempt: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case make, update, makeDraft }
        public var job: UUID
        public var kind = Kind.make
        /// The publish id the post carries.
        public var mark: UUID
        public var title: String
        public var content: String
        /// The date given to the post, to the second.
        public var date: Date
        public var at: Date
    }

    public var id = UUID()
    public var note: UUID
    /// `PublishSite.id`.
    public var site: String
    public var siteName: String
    public var action = Action.post

    public var title: String
    public var body: String
    /// `Publication.digest` of the note, when the body isn't quite the note's: its links into Bureau don't go out.
    public var digest: String?
    /// What the post is to be. Nil leaves one that's there as it is there: public, a draft or scheduled.
    public var status: Publication.Status?
    /// Nil leaves those of a post that's there alone.
    public var tags: [String]?
    /// Those it had when last heard of.
    public var knownTags: [String]?
    public var slug: String?
    public var excerpt: String?
    public var form = Form.whole
    /// When Publish was tapped, which is the date a new post gets even if it waits.
    public var date: Date

    /// The post to update, or nil to make a new one.
    public var post: String?
    /// The version of it that's known here.
    public var version: String?
    /// What it was when last heard of.
    public var knownStatus: Publication.Status?
    /// The date the post was given when it was made, if it's there or was.
    public var madeAt: Date?
    /// The note's id in its posts: random, so it says nothing about the note.
    public var mark = UUID()
    /// Send even if the post changed on the site.
    public var replaces = false
    /// A post on the site that may be this note's.
    public var lookalike: String?
    /// Make the post even though one like it is there.
    public var isNewAnyway = false
    /// Send it even though the note was deleted since.
    public var goesWithoutNote = false
    /// I've agreed to scripts and the like in this text.
    public var allowsActiveHTML = false
    /// Cancelled when it might already be on the site: nothing more is sent, but it's looked for there.
    public var isCancelled = false

    public var failures = 0
    /// Not before this. Nil is as soon as possible.
    public var nextTry: Date?
    /// Not before this whatever happens, the network coming back and Retry included: the site may still be working on a
    /// request it hasn't answered.
    public var notBefore: Date?
    /// Requests whose answer never came, this job's and those of ones cancelled before it.
    public var attempts: [Attempt] = []
    /// Images already on the site, by attachment, so a retry or an update doesn't upload them twice.
    public var uploaded: [UUID: URL] = [:]
    /// Why it hasn't been sent yet, in words.
    public var message: String?
    /// Set when it won't be tried again until I say so.
    public var problem: Problem?

    /// Goes after the post it links to.
    public var waitsForAnother: Bool { if case .linkAfter = form { true } else { false } }
    /// When it can go, or nil for at once.
    var due: Date? { [nextTry, notBefore].compactMap(\.self).max() }
    public var isWaiting: Bool { problem == nil }
    /// Whether the post may be on the site although no answer came.
    public var mayHaveLanded: Bool { attempts.contains { $0.job == id } }

    /// The state it's in, when there's nothing particular to say about it.
    public func words(isSending: Bool) -> String {
        if isCancelled { return isSending ? "Checking whether it got to \(siteName)…" : "It may already be on \(siteName). Bureau looks when it can." }
        if action == .makeDraft { return isSending ? "Making it a draft on \(siteName)…" : "Waiting to be made a draft on \(siteName)" }
        return isSending ? "Sending to \(siteName)…" : "Waiting to go to \(siteName)"
    }

    public init(note: UUID, site: PublishSite, title: String, body: String, status: Publication.Status? = .published, tags: [String]? = [], date: Date = .now) {
        self.note = note
        self.site = site.id
        siteName = site.name
        self.title = title
        self.body = body
        self.status = status
        self.tags = tags
        // Micropub's dates are whole seconds, and this one is compared with what comes back.
        self.date = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    /// The images that go with it: all of the note's, or for a link only those in the first paragraph.
    var images: [UUID] {
        guard action == .post else { return [] }
        return PublishText.attachments(in: sentText)
    }

    /// The part of the text that goes.
    var sentText: String { form == .whole ? body : PublishText.firstParagraph(body) }
    /// That and the title, when it goes too, as a site that makes the page itself would read them.
    var rawText: String { PublishText.withoutOwnImages(form == .whole ? title + "\n\n" + body : sentText) }
    /// The site gets that as Markdown and makes the page itself. Ghost gets the page.
    var isSentAsMarkdown: Bool { action == .post && !site.hasPrefix("ghost:") }

    /// What I typed for it, rather than what the note says.
    var fields: [String] { [slug, excerpt].compactMap(\.self) + (tags ?? []) }

    /// The title and Markdown that go to the site.
    func content() -> (title: String, markdown: String) {
        let text = PublishText.replacingImages(uploaded, in: body)
        guard case .link(let url) = form else { return (title.trimmingCharacters(in: .whitespacesAndNewlines), text) }
        return ("", PublishText.link(to: url, title: title, body: text))
    }
}

/// What the site has now.
struct Landed: Sendable, Equatable {
    var post: String
    var url: URL?
    var version: String?
    var status: Publication.Status
    var slug: String?
    /// The publish id it carries.
    var mark: UUID?
    /// It should carry one, and doesn't.
    var isUnmarked = false
    /// The date the post has on the site, and its tags, when that's known.
    var madeAt: Date?
    var tags: [String]?
}
