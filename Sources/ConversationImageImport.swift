import CoreGraphics
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// An image ready to be retained and uploaded as a chat attachment.
struct PreparedConversationImage: Equatable {
    let data: Data
    /// A file name whose extension matches `data`, so the upload's explicit
    /// Content-Type is derived from it (image/jpeg or image/png).
    let fileName: String
}

/// Raw image bytes from the Photos picker, camera or pasteboard, with the name to give the file (no extension).
struct ConversationImageInput: Sendable {
    let data: Data
    let baseName: String
}

enum ConversationImageError: LocalizedError, Equatable {
    case unreadable
    /// The image could not be shrunk to the server's per-file limit.
    case tooLarge(cap: UInt64)

    var errorDescription: String? {
        switch self {
        case .unreadable: "the photo could not be read"
        case .tooLarge: "the image is too large"
        }
    }
}

/// Turns picked, captured and pasted images into upload-ready files.
/// JPEG and PNG within the server's limit are kept byte for byte. Anything else
/// (HEIC, TIFF, GIF, ...) becomes a JPEG, and an image over the limit is
/// re-encoded and scaled down until it fits.
enum ConversationImageImport {
    /// Below this the picture is too small to be useful; refuse instead.
    static let minimumPixelEdge = 256
    private static let qualities: [CGFloat] = [0.85, 0.7, 0.5]

    static func prepare(_ data: Data, baseName: String, cap: UInt64?) throws -> PreparedConversationImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let typeIdentifier = CGImageSourceGetType(source) as String?,
              let type = UTType(typeIdentifier) else { throw ConversationImageError.unreadable }
        let fits = cap.map { UInt64(data.count) <= $0 } ?? true
        if fits {
            if type.conforms(to: .jpeg) { return PreparedConversationImage(data: data, fileName: baseName + ".jpg") }
            if type.conforms(to: .png) { return PreparedConversationImage(data: data, fileName: baseName + ".png") }
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let height = (properties?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        var edge = max(width, height)
        guard edge > 0 else { throw ConversationImageError.unreadable }
        var attempt = 0
        while true {
            for quality in qualities {
                guard let encoded = jpeg(from: source, maxPixelEdge: edge, quality: quality) else {
                    throw ConversationImageError.unreadable
                }
                if cap == nil || UInt64(encoded.count) <= cap! {
                    return PreparedConversationImage(data: encoded, fileName: baseName + ".jpg")
                }
            }
            attempt += 1
            let next = Int(Double(edge) * 0.75)
            guard next >= minimumPixelEdge, attempt < 40 else {
                throw ConversationImageError.tooLarge(cap: cap ?? 0)
            }
            edge = next
        }
    }

    private static func jpeg(from source: CGImageSource, maxPixelEdge: Int, quality: CGFloat) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelEdge,
        ]
        guard let raw = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = flattened(raw)
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: quality
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    /// JPEG has no alpha; draw transparent pixels over white rather than black.
    private static func flattened(_ image: CGImage) -> CGImage {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return image
        default: break
        }
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(UIColor.white.cgColor)
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }

    /// The text shown when an image cannot be attached.
    static func message(for error: Error, name: String) -> String {
        if case let ConversationImageError.tooLarge(cap) = error {
            let limit = ByteCountFormatter.string(fromByteCount: Int64(clamping: cap), countStyle: .file)
            return "\(name) is too large to send, even after shrinking it. This server accepts up to \(limit) per file. Your text and other attachments remain saved."
        }
        return "\(name) could not be read as an image. Your text and other attachments remain saved."
    }
}

/// Decides whether a paste carries images for the attachment strip or text for the composer.
enum ConversationPasteRouting {
    enum Route: Equatable {
        case text
        /// Indices of the pasted items that are images.
        case images([Int])
    }

    /// `items` lists each pasted item's type identifiers. A paste that includes any
    /// plain text pastes as text (copied rich text may carry images next to its
    /// words); otherwise its image items become attachments.
    static func route(items: [[String]]) -> Route {
        let types = items.map { $0.compactMap(UTType.init) }
        if types.contains(where: { $0.contains(where: { $0.conforms(to: .plainText) }) }) { return .text }
        let images = types.indices.filter { index in types[index].contains(where: { $0.conforms(to: .image) }) }
        return images.isEmpty ? .text : .images(images)
    }

    static func route(providers: [NSItemProvider]) -> Route {
        route(items: providers.map(\.registeredTypeIdentifiers))
    }

    /// Reads one image item's bytes, preferring a format the server keeps as is.
    @MainActor
    static func loadImageData(from provider: NSItemProvider) async -> Data? {
        let identifiers = provider.registeredTypeIdentifiers
        let preferred = [UTType.png, .jpeg].map(\.identifier)
        let ordered = preferred.filter(identifiers.contains) +
            identifiers.filter { id in !preferred.contains(id) && UTType(id)?.conforms(to: .image) == true }
        for identifier in ordered {
            let data: Data? = await withCheckedContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, _ in
                    continuation.resume(returning: data)
                }
            }
            if let data, !data.isEmpty { return data }
        }
        return nil
    }
}
