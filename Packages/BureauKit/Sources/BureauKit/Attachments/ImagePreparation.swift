#if canImport(Darwin)
import BureauCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Gets an image ready to keep: no larger than a screen can use, and without where it was taken.
enum ImagePreparation {
    struct Prepared: Sendable {
        var data: Data
        var mime: String
        var width: Int
        var height: Int
    }

    enum Failure: Error { case notAnImage, tooLarge }

    /// The longest side kept. Larger than any Mac's screen is wide in points, and legible for a page of text.
    static let maxPixels = 4096
    /// Above this, a picture is made smaller even if its dimensions are fine.
    static let maxBytes = 12 << 20
    /// The types kept as they are. Anything else (TIFF from the pasteboard, camera raw) becomes PNG or JPEG.
    private static let kept: [UTType] = [.jpeg, .png, .heic, .gif, .webP]

    /// - Parameter sparingly: for an extension, which iOS stops at about 120 MB: a 48-megapixel JPEG takes 425 MB to draw at
    ///   `maxPixels`. ImageIO needs far less for a JPEG at a half or a quarter of its size, which it never decodes in full.
    static func prepare(_ data: Data, sparingly: Bool = false) throws -> Prepared {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let type = (CGImageSourceGetType(source) as String?).flatMap({ UTType($0) }),
              let size = dimensions(source) else { throw Failure.notAnImage }
        let largest = max(size.width, size.height)
        if kept.contains(type), largest <= maxPixels, data.count <= maxBytes || type == .gif,
           let clean = withoutLocation(data, source, type), clean.count <= Blob.maxPlainBytes {
            return Prepared(data: clean, mime: type.preferredMIMEType ?? "image/png", width: size.width, height: size.height)
        }
        // Drawn again, which leaves every kind of metadata behind.
        let hasAlpha = CGImageSourceCopyPropertiesAtIndex(source, 0, nil).flatMap { ($0 as NSDictionary)[kCGImagePropertyHasAlpha] as? Bool } ?? false
        let first: UTType = type == .jpeg || type == .heic ? type : hasAlpha || type == .png || type == .gif ? .png : .jpeg
        var most = maxPixels
        if sparingly {
            most = largest
            while most > 3000 { most /= 2 }
        }
        for (format, side) in [(first, most), (hasAlpha ? .png : .jpeg, most), (hasAlpha ? .png : .jpeg, most / 2)] {
            guard let image = draw(source, side: min(side, largest)), let out = encode(image, as: format) else { continue }
            if out.count <= maxBytes { return Prepared(data: out, mime: format.preferredMIMEType ?? "image/png", width: image.width, height: image.height) }
        }
        throw Failure.tooLarge
    }

    /// In pixels, the way up it's shown.
    static func dimensions(_ source: CGImageSource) -> (width: Int, height: Int)? {
        guard let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary?,
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        return (p[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 ? (h, w) : (w, h)
    }

    static func draw(_ source: CGImageSource, side: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary)
    }

    static func encode(_ image: CGImage, as type: UTType) -> Data? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }

    /// The same picture, not compressed again, without its location. nil if that can't be done for this one.
    private static func withoutLocation(_ data: Data, _ source: CGImageSource, _ type: UTType) -> Data? {
        guard hasLocation(source) else { return data }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        // Which way up it is would go with the rest, so say it again.
        let turned = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary?)?[kCGImagePropertyOrientation] as? Int ?? 1
        let options = [kCGImageMetadataShouldExcludeGPS: true, kCGImageMetadataShouldExcludeXMP: true, kCGImageDestinationOrientation: turned] as CFDictionary
        guard CGImageDestinationCopyImageSource(destination, source, options, nil), let clean = CGImageSourceCreateWithData(out, nil),
              let before = dimensions(source), let after = dimensions(clean), before == after, !hasLocation(clean) else { return nil }
        return out as Data
    }

    static func hasLocation(_ source: CGImageSource) -> Bool {
        for i in 0..<CGImageSourceGetCount(source) {
            if let p = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as NSDictionary?,
               let gps = p[kCGImagePropertyGPSDictionary] as? NSDictionary, gps.count > 0 { return true }
            if let p = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as NSDictionary?, let words = p[kCGImagePropertyIPTCDictionary] as? NSDictionary,
               [kCGImagePropertyIPTCCity, kCGImagePropertyIPTCSubLocation, kCGImagePropertyIPTCProvinceState, kCGImagePropertyIPTCCountryPrimaryLocationName,
                kCGImagePropertyIPTCCountryPrimaryLocationCode, kCGImagePropertyIPTCContentLocationName].contains(where: { words[$0] != nil }) { return true }
            guard let metadata = CGImageSourceCopyMetadataAtIndex(source, i, nil) else { continue }
            var found = false
            CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, [kCGImageMetadataEnumerateRecursively: true] as CFDictionary) { path, _ in
                let name = (path as String).lowercased()
                found = ["gps", "location", "city", "country", "state", "sublocation"].contains { name.contains($0) }
                return !found
            }
            if found { return true }
        }
        return false
    }
}
#endif
