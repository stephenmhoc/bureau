#if canImport(Darwin)
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An image as a web page can show it.
public struct WebImage: Sendable, Equatable {
    public var data: Data
    public var mime: String

    public init(data: Data, mime: String) { (self.data, self.mime) = (data, mime) }

    public var fileExtension: String { UTType(mimeType: mime)?.preferredFilenameExtension ?? "png" }

    /// The types every browser and blog takes. An iPhone's HEIC isn't one.
    private static let types: [UTType] = [.jpeg, .png, .gif, .webP]

    /// The picture as it is if a page can show it and it doesn't say where it was taken, or else drawn again.
    static func make(_ data: Data) throws -> WebImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let type = (CGImageSourceGetType(source) as String?).flatMap({ UTType($0) }),
              let size = ImagePreparation.dimensions(source) else { throw ImagePreparation.Failure.notAnImage }
        if types.contains(type), !ImagePreparation.hasLocation(source) { return WebImage(data: data, mime: type.preferredMIMEType ?? "image/png") }
        let hasAlpha = CGImageSourceCopyPropertiesAtIndex(source, 0, nil).flatMap { ($0 as NSDictionary)[kCGImagePropertyHasAlpha] as? Bool } ?? false
        let format: UTType = hasAlpha || type == .png ? .png : .jpeg
        guard let image = ImagePreparation.draw(source, side: max(size.width, size.height)), let out = ImagePreparation.encode(image, as: format)
        else { throw ImagePreparation.Failure.notAnImage }
        return WebImage(data: out, mime: format.preferredMIMEType ?? "image/png")
    }
}

public extension AttachmentStore {
    /// The image for a web page, from this device or else from the server.
    func webImage(for id: UUID) async throws -> WebImage {
        guard let a = attachment(id) else { throw Failure.missing }
        guard a.isImage else { throw Failure.notAnImage }
        let data = try await data(for: id)
        do { return try await Task.detached(priority: .userInitiated) { try WebImage.make(data) }.value } catch { throw Failure.damaged }
    }
}
#endif
