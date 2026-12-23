import Foundation

/// The page behind a `handwritten` note, from its `scan` field. Only the server writes it, as it brings a page in. The
/// note's text is the transcript, mine to correct, and the page's image is an attachment of the note that the text doesn't show.
public struct Scan: Hashable, Sendable {
    /// Everything the field holds, including what a newer server put there.
    public private(set) var fields: [String: Value]

    /// - Parameters:
    ///   - from: what it was written on, as it's shown: `reMarkable`.
    ///   - document: the notebook's name.
    ///   - page: its place in the notebook, from 1.
    ///   - written: the day this version of the page was first seen, `YYYY-MM-DD`.
    ///   - image: the attachment that is the page.
    public init(from: String, document: String, page: Int, pages: Int, written: String?, image: UUID) {
        fields = ["from": .string(from), "document": .string(document), "page": .int(Int64(page)), "pages": .int(Int64(pages)),
                  "image": .string(image.uuidString.lowercased())]
        if let written { fields["written"] = .string(written) }
    }

    public init?(_ value: Value?) {
        guard case .object(let f)? = value, f["image"]?.string.flatMap(UUID.init(uuidString:)) != nil else { return nil }
        fields = f
    }

    public var value: Value { .object(fields) }

    public var from: String { fields["from"]?.string ?? "" }
    public var document: String { fields["document"]?.string ?? "" }
    /// The folders it's in on the tablet, outermost first.
    public var folder: [String] {
        get { if case .array(let a)? = fields["folder"] { a.compactMap(\.string) } else { [] } }
        set { fields["folder"] = newValue.isEmpty ? nil : .array(newValue.map { .string($0) }) }
    }
    public var page: Int { Int(fields["page"]?.int ?? 1) }
    public var pages: Int { Int(fields["pages"]?.int ?? 1) }
    public var written: String? { fields["written"]?.string.flatMap { Schema.isDay($0) ? $0 : nil } }
    public var image: UUID { fields["image"]?.string.flatMap(UUID.init(uuidString:)) ?? UUID() }
    /// Names the picture, so that a server restored from a backup knows its page again. nil from an older server.
    public var version: String? {
        get { fields["version"]?.string }
        set { fields["version"] = newValue.map { .string($0) } }
    }
    /// Who read the handwriting, such as an agent's name. nil while nobody has: then the note's text is only what I wrote there.
    public var reader: String? {
        get { fields["reader"]?.string }
        set { fields["reader"] = newValue.map { .string($0) } }
    }
}
