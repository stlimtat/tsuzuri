import CoreGraphics
import EPUBCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Decoding and re-encoding the pictures used as covers, from an EPUB or chosen by the user.
enum Picture {
    /// Pictures with more pixels than this are left out rather than decoded, against decompression bombs.
    static let maxPixels = 50_000_000

    /// The picture re-encoded as a JPEG at most `maxPixelSize` on its longest side, or nil when it is not one the system
    /// decodes. Re-encoding means only pixels, never the file's own bytes or a photo's location, are kept.
    static func jpeg(_ data: Data, maxPixelSize: Int) -> Data? {
        let jpeg = NSMutableData()
        guard let picture = picture(data, maxPixelSize: maxPixelSize),
              let destination = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, picture, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? jpeg as Data : nil
    }

    /// The cover's picture scaled to fit `maxPixelSize`, decoded off the main actor; nil for one that isn't a picture
    /// the system decodes.
    static func decoded(_ cover: BookMetadata.CoverImage?, maxPixelSize: Int) async -> CGImage? {
        guard case .image(let data, _)? = cover else { return nil }
        return await Task.detached { picture(data, maxPixelSize: maxPixelSize) }.value
    }

    /// The picture scaled to fit `maxPixelSize`, or nil when the system can't decode it or it has more than
    /// `maxPixels`.
    static func picture(_ data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, Double(width) * Double(height) <= Double(maxPixels)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
