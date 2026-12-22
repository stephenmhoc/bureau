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
        /// Another device published the note there first.
        case postedElsewhere
        /// The post is no longer on the site.
        case gone
        /// The site refused the key.
        case key
        /// The site isn't set up on this device.
        case noSite
        case other
    }

    /// An attempt to make a post that may have reached the site.
    public struct Attempt: Codable, Sendable, Equatable {
        public var job: UUID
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
    public var isDraft: Bool
    public var tags: [String]
    public var slug: String?
    public var excerpt: String?
    public var form = Form.whole
    /// When Publish was tapped, which is the date a new post gets even if it waits.
    public var date: Date

    /// The post to update, or nil to make a new one.
    public var post: String?
    /// The version of it that's known here.
    public var version: String?
    /// Send even if the post changed on the site.
    public var replaces = false

    public var failures = 0
    /// Not before this. Nil is as soon as possible.
    public var nextTry: Date?
    /// Not before this whatever happens, the network coming back and Retry included: the site may still be working on a
    /// request it hasn't answered.
    public var notBefore: Date?
    /// Attempts at making the post whose answer never came, this job's and those of ones cancelled before it.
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

    public init(note: UUID, site: PublishSite, title: String, body: String, isDraft: Bool = false, tags: [String] = [], date: Date = .now) {
        self.note = note
        self.site = site.id
        siteName = site.name
        self.title = title
        self.body = body
        self.isDraft = isDraft
        self.tags = tags
        // Micropub's dates are whole seconds, and this one is compared with what comes back.
        self.date = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    /// The images that go with it: all of the note's, or for a link only those in the first paragraph.
    var images: [UUID] {
        guard action == .post else { return [] }
        return PublishText.attachments(in: form == .whole ? body : PublishText.firstParagraph(body))
    }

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
    var isDraft: Bool
    var slug: String?
}
