import BureauCore
import BureauKit
import Foundation

/// Gives a note's images to be put on a site. `AttachmentStore` is the real one.
@MainActor
public protocol PublishImages: AnyObject {
    func kind(of attachment: UUID) -> PublishAttachment
    /// - Throws: `AttachmentStore.Failure` when it can't be had now.
    func webImage(for attachment: UUID) async throws -> WebImage
}

public enum PublishAttachment: Sendable { case image, file, missing }

extension AttachmentStore: PublishImages {
    public func kind(of id: UUID) -> PublishAttachment { attachment(id).map { $0.isImage ? .image : .file } ?? .missing }
}
