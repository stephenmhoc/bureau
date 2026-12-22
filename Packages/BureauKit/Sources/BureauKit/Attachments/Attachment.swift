import BureauCore
import Foundation

/// An image or file that belongs to a note. The note's text shows it by its `url`; the bytes come from
/// `AttachmentStore`.
public struct Attachment: Hashable, Sendable, Identifiable {
    public let id: UUID
    public let owner: RecordRef
    public let mime: String
    /// Bytes, before encryption.
    public let size: Int
    /// In pixels, the way up it's shown. nil for what isn't an image.
    public let width: Int?
    public let height: Int?
    let blob: String
    let key: String

    public init?(_ s: RecordState) {
        guard s.ref.type == .attachment, !s.purged, let owner = s.fields["owner"]?.string.flatMap(Schema.parseRef),
              let blob = s.fields["blob"]?.string, Blob.isValidID(blob), let key = s.fields["key"]?.string,
              let mime = s.fields["mime"]?.string else { return nil }
        id = s.ref.id
        (self.owner, self.blob, self.key, self.mime) = (owner, blob, key, mime)
        size = Int(s.fields["size"]?.int ?? 0)
        width = s.fields["width"]?.int.map(Int.init)
        height = s.fields["height"]?.int.map(Int.init)
    }

    public var isImage: Bool { mime.hasPrefix("image/") }
    public var url: String { AttachmentLink.url(id) }
}
