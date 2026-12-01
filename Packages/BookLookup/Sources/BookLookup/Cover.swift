import CoreGraphics
import Foundation
import ImageIO

enum Cover {
    /// The longest side a cover is decoded at: more than any cover needs, and a bound on the memory a small file that
    /// declares a huge image can claim.
    static let maxPixelSize = 4096

    /// `data` decoded and re-encoded as JPEG, keeping the pixels and nothing else the file carried (metadata, further
    /// frames, trailing bytes), or nil when ImageIO can't decode it.
    static func jpeg(from data: Data) -> Data? {
        let decoding: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let output = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, decoding as CFDictionary),
              let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)
        else { return nil }
        let quality: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        CGImageDestinationAddImage(destination, image, quality as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
