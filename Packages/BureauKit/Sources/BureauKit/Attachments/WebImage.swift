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

    /// The picture and nothing else: no place, camera, owner, time, comment or thumbnail. It keeps its colours, and isn't
    /// compressed again unless a page can't show its type (an iPhone's HEIC) or the file is an odd one.
    static func make(_ data: Data) throws -> WebImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let size = ImagePreparation.dimensions(source) else { throw ImagePreparation.Failure.notAnImage }
        if let clean = cleaned(data, source) { return clean }
        let type = CGImageSourceGetType(source) as String?
        let hasAlpha = CGImageSourceCopyPropertiesAtIndex(source, 0, nil).flatMap { ($0 as NSDictionary)[kCGImagePropertyHasAlpha] as? Bool } ?? false
        let format: UTType = hasAlpha || type == UTType.png.identifier ? .png : .jpeg
        // What's drawn again says a little about itself too.
        guard let image = ImagePreparation.draw(source, side: max(size.width, size.height)), let out = ImagePreparation.encode(image, as: format),
              let drawn = CGImageSourceCreateWithData(out as CFData, nil), let clean = cleaned(out, drawn) else { throw ImagePreparation.Failure.notAnImage }
        return clean
    }

    /// Nil when it isn't one of the types every browser and blog takes, or can't be cleaned as it is.
    private static func cleaned(_ data: Data, _ source: CGImageSource) -> WebImage? {
        guard let type = (CGImageSourceGetType(source) as String?).flatMap({ UTType($0) }) else { return nil }
        let turned = orientation(source), count = CGImageSourceGetCount(source)
        let clean: Data? = switch type {
        case .jpeg: ImageCleaning.jpeg(data, orientation: turned)
        // Not every browser turns a PNG, and drawing one the right way up loses nothing, unless it moves.
        case .png: turned == 1 || count > 1 ? ImageCleaning.png(data, orientation: turned) : nil
        case .gif: ImageCleaning.gif(data)
        case .webP: ImageCleaning.webP(data, orientation: turned)
        default: nil
        }
        guard let clean, let after = CGImageSourceCreateWithData(clean as CFData, nil), CGImageSourceGetType(after) == CGImageSourceGetType(source),
              CGImageSourceGetStatus(after) == .statusComplete, type == .jpeg || CGImageSourceGetCount(after) == count, orientation(after) == turned,
              let a = ImagePreparation.dimensions(source), let b = ImagePreparation.dimensions(after), a == b else { return nil }
        return WebImage(data: clean, mime: type.preferredMIMEType ?? "image/png")
    }

    private static func orientation(_ source: CGImageSource) -> Int {
        let said = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary?)?[kCGImagePropertyOrientation] as? Int ?? 1
        return (1...8).contains(said) ? said : 1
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

    /// The same, no larger than `maxPixels` on its longest side, for a page to print or share.
    func webImage(for id: UUID, maxPixels: Int) async throws -> WebImage {
        guard let image = try await thumbnail(for: id, maxPixels: maxPixels) else { throw Failure.notAnImage }
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        guard let data = await Task.detached(priority: .userInitiated, operation: { ImagePreparation.encode(image, as: opaque ? .jpeg : .png) }).value else { throw Failure.damaged }
        return WebImage(data: data, mime: opaque ? "image/jpeg" : "image/png")
    }
}
#endif
