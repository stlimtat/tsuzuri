#if DEBUG
import ComicStructure
import CoreGraphics
import Foundation
import ImageIO
import Persistence
import UniformTypeIdentifiers

enum SampleError: Error, Equatable {
    /// The file given for a sample Page is not a readable image.
    case unreadablePage(URL)
}

/// Sample Works for debug builds: the sample comic behind Add Sample Work, and the Library a seeded UI-test launch
/// (`LibraryLaunch.uiTesting(seeded: true)`) starts with until EPUB import exists.
enum LibrarySeed {
    /// What `seedIfEmpty` adds, oldest first: three books (two with a cover, one without) around the sample comic, so
    /// sorting by title and by recently added give different orders.
    static let titles = ["Rashōmon", "Sample Work", "Kokoro", "Night on the Galactic Railroad"]

    /// Adds the seed Works to an empty Library and does nothing to any other, so a relaunch adds nothing twice.
    static func seedIfEmpty(_ store: any LibraryStore, samplePage: URL) async throws {
        guard try await store.works(kind: nil).isEmpty else { return }
        let first = Date(timeIntervalSince1970: 1_767_225_600)
        func added(_ day: Double) -> Date { first.addingTimeInterval(day * 86_400) }

        try await store.save(book(titles[0], by: "Ryūnosuke Akutagawa", cover: nil, createdAt: added(0)))
        try await store.save(sampleComic(fromPage: samplePage, name: titles[1], createdAt: added(1), in: store))
        let kokoro = try await storeCover(background: CGColor(red: 0.62, green: 0.13, blue: 0.16, alpha: 1),
                                          band: CGColor(red: 0.96, green: 0.91, blue: 0.80, alpha: 1), in: store)
        try await store.save(book(titles[2], by: "Natsume Sōseki", cover: kokoro, createdAt: added(2)))
        let railroad = try await storeCover(background: CGColor(red: 0.07, green: 0.10, blue: 0.27, alpha: 1),
                                            band: CGColor(red: 0.98, green: 0.80, blue: 0.25, alpha: 1), in: store)
        try await store.save(book(titles[3], by: "Kenji Miyazawa", cover: railroad, createdAt: added(3)))
    }

    /// A right-to-left comic Work with one Chapter holding `pageFile`, stored in `store`, as its only Page.
    static func sampleComic(fromPage pageFile: URL, name: String, createdAt: Date, in store: any LibraryStore) async throws -> Work {
        let size = try pixelSize(of: pageFile)
        let ref = try await store.store(file: pageFile, kind: .pageImage)
        let page = Page(imageRef: ref, pixelSize: size, index: 0, origin: .sourceEntry(pageFile.lastPathComponent))
        return Work(createdAt: createdAt, kind: .comic, title: name, readingDirection: .rightToLeft,
                    chapters: [Chapter(title: "1", index: 0, pages: [page])])
    }

    private static func book(_ name: String, by author: String, cover: FileRef?, createdAt: Date) -> Work {
        Work(createdAt: createdAt, kind: .book, title: name, readingDirection: .leftToRight,
             book: BookSummary(authors: [author], cover: cover))
    }

    private static func storeCover(background: CGColor, band: CGColor, in store: any LibraryStore) async throws -> FileRef {
        let (width, height) = (400, 600)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        context.setFillColor(background)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(band)
        context.fill(CGRect(x: 0, y: 360, width: width, height: 48))
        context.fillEllipse(in: CGRect(x: 140, y: 120, width: 120, height: 120))

        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return try await store.store(file: file, kind: .cover)
    }

    private static func pixelSize(of file: URL) throws -> PixelSize {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw SampleError.unreadablePage(file) }
        return PixelSize(width: width, height: height)
    }
}
#endif
