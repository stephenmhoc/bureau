import BureauCore
import BureauKit
import Foundation
#if canImport(ImageIO)
import ImageIO
import UniformTypeIdentifiers
#endif

extension AgentTools {
    static let maxPictures = 3

    func viewImages(_ a: Arguments) async throws -> ToolAnswer {
        let ids: [UUID], from = try a.number("from", 1)
        if let n = try? note(a) { ids = n.attachments } else {
            guard let t = try? todo(a) else { throw ToolFailure("No note or to-do has that id. Use an id from list or find.") }
            ids = AttachmentLink.ids(in: t.notes)
        }
        let images = ids.compactMap { id in (try? link.store.record(RecordRef(.attachment, id))).flatMap(Attachment.init) }.filter(\.isImage)
        guard !images.isEmpty else { throw ToolFailure(ids.isEmpty ? "There are no images in it." : "What's in it can't be shown: it holds files that aren't images, or images you may not see.") }
        guard from <= images.count else { throw ToolFailure("It has \(images.count) image\(images.count == 1 ? "" : "s").") }

        var shown: [Value] = [], pictures: [ToolAnswer.Picture] = [], failure: ToolFailure?
        for i in (from - 1)..<min(images.count, from - 1 + Self.maxPictures) {
            do {
                pictures.append(try await picture(images[i]))
                shown.append(.object(["image": .int(Int64(i + 1))]))
            } catch let e as ToolFailure {
                failure = e
                shown.append(.object(["image": .int(Int64(i + 1)), "not_shown": .string(e.message)]))
            }
        }
        if pictures.isEmpty, let failure { throw failure }
        var out: Fields = ["images": .int(Int64(images.count)), "shown": .array(shown)]
        if from - 1 + Self.maxPictures < images.count { out["next_from"] = .int(Int64(from + Self.maxPictures)) }
        return ToolAnswer(.object(out), pictures: pictures)
    }

    private func picture(_ image: Attachment) async throws -> ToolAnswer.Picture {
        guard case .string(let blob)? = try link.store.record(RecordRef(.attachment, image.id))?.fields["blob"],
              case .string(let key)? = try link.store.record(RecordRef(.attachment, image.id))?.fields["key"] else { throw ToolFailure("That image is gone.") }
        // Before fetching what couldn't be shown.
        guard ImageForModel.canShrink || ImageForModel.isSmallEnough(bytes: image.size, mime: image.mime, width: image.width, height: image.height) else { throw ImageForModel.tooLarge }
        let sealed: Data
        do { sealed = try await link.reaching { try await self.link.transport.download(attachment: image.id) } } catch let e as ToolFailure where e.message == "Not found." {
            throw ToolFailure("The device this image was added on hasn't sent it yet. Try again later.")
        }
        guard let data = try? Blob.open(sealed, id: blob, key: key) else { throw ToolFailure("That image is damaged.") }
        let mime = image.mime, width = image.width, height = image.height
        guard let out = await Task.detached(operation: { ImageForModel.make(data, mime: mime, width: width, height: height) }).value else { throw ImageForModel.tooLarge }
        return out
    }
}

/// An image as a model can take it: a type it reads, no larger than it looks at, and not too many bytes for one answer.
enum ImageForModel {
    static let tooLarge = ToolFailure("That image is too large to show here, or of a kind that can't be. Ask the owner what's in it if it matters.")
    /// A page of handwriting is legible at this, and models make anything larger smaller themselves.
    static let maxSide = 2000, maxBytes = 1_500_000
    /// Where it can't be made smaller. In base64 that's just under the 5 MB many models take.
    static let maxBytesAsItIs = 3_500_000, maxSideAsItIs = 8000
    private static let types: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]

    #if canImport(ImageIO)
    static let canShrink = true
    #else
    static let canShrink = false
    #endif

    static func isSmallEnough(bytes: Int, mime: String, width: Int?, height: Int?) -> Bool {
        types.contains(mime) && bytes <= (canShrink ? maxBytes : maxBytesAsItIs) && max(width ?? 0, height ?? 0) <= (canShrink ? maxSide : maxSideAsItIs)
    }

    static func make(_ data: Data, mime: String, width: Int?, height: Int?) -> ToolAnswer.Picture? {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary?,
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        let isSeeThrough = p[kCGImagePropertyHasAlpha] as? Bool ?? false
        if !isSeeThrough, isSmallEnough(bytes: data.count, mime: mime, width: w, height: h) { return .init(data: data, mime: mime) }
        // A file of a few MB can hold a picture there isn't the memory to draw.
        guard !w.multipliedReportingOverflow(by: h).overflow, w * h <= 100_000_000 else { return nil }
        for side in [maxSide, maxSide / 2] {
            guard let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: min(side, max(w, h)),
            ] as CFDictionary) else { return nil }
            // On white, as it's shown: ink on nothing would be black on black.
            guard let paper = CGContext(data: nil, width: small.width, height: small.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            let all = CGRect(x: 0, y: 0, width: small.width, height: small.height)
            paper.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            paper.fill(all)
            paper.draw(small, in: all)
            let out = NSMutableData()
            guard let flat = paper.makeImage(), let to = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(to, flat, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
            if CGImageDestinationFinalize(to), out.count <= maxBytes { return .init(data: out as Data, mime: "image/jpeg") }
        }
        return nil
        #else
        return isSmallEnough(bytes: data.count, mime: mime, width: width, height: height) ? .init(data: data, mime: mime) : nil
        #endif
    }
}
