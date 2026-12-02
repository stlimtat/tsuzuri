import ComicStructure
import EPUBCore
import Foundation
import ImageIO
import Persistence
import UniformTypeIdentifiers

/// Why an EPUB was not imported, as the import status explains it.
enum ImportRefusal: Error, Equatable, Sendable {
    case drmProtected
    /// Not an EPUB Tsuzuri can open safely: damaged, hostile (a zip bomb, an unsafe path), or missing a required part.
    case damaged
    /// An EPUB declaring a version other than 2 or 3.
    case unsupportedVersion
    /// The chosen file could not be read.
    case unreadable
    /// The EPUB opened but could not be added to the Library, as when the device is out of space.
    case notSaved

    init(_ error: EPUBError) {
        switch error {
        case .drmProtected: self = .drmProtected
        case .unsupportedVersion: self = .unsupportedVersion
        case .archive, .missingContainer, .missingPackage, .malformedXML, .invalidPackage, .destinationIsSource:
            self = .damaged
        // Only metadata edits raise these, and an import makes none.
        case .uniqueIdentifierRemoved, .obfuscatedFontsNeedUUID, .invalidCover:
            self = .damaged
        }
    }

    /// Why, and what the user can do instead.
    var explanation: String {
        switch self {
        case .drmProtected:
            String(localized: "This EPUB is copy-protected (DRM), so Tsuzuri can’t open it. Import a DRM-free copy instead, such as one from the publisher or a store that sells EPUBs without DRM.")
        case .damaged:
            String(localized: "This file is damaged or isn’t an EPUB, so Tsuzuri can’t open it. Try downloading it again.")
        case .unsupportedVersion:
            String(localized: "This EPUB uses a version Tsuzuri can’t open. Tsuzuri opens EPUB 2 and EPUB 3 books.")
        case .unreadable:
            String(localized: "Tsuzuri couldn’t read this file. Try importing it again.")
        case .notSaved:
            String(localized: "Tsuzuri couldn’t add this EPUB to your Library. Make sure this device has enough free storage, then try again.")
        }
    }
}

/// One file the user chose to import, and how far it has got.
struct FileImport: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        case waiting
        case importing
        /// Added to the Library as a Work with this name.
        case imported(name: String)
        case refused(ImportRefusal)
    }

    let id = UUID()
    /// The name the user knows the file by.
    let fileName: String
    var state = State.waiting

    var isFinished: Bool {
        switch state {
        case .waiting, .importing: false
        case .imported, .refused: true
        }
    }

    var status: String {
        switch state {
        case .waiting: String(localized: "Waiting", comment: "Import status: the file is waiting its turn.")
        case .importing: String(localized: "Importing…", comment: "Import status: the file is being imported now.")
        case .imported(let name):
            String(localized: "Added to your Library as “\(name)”", comment: "Import status: the file became the Work named here.")
        case .refused(let refusal): refusal.explanation
        }
    }
}

/// What the import status says about all its files together.
struct ImportSummary: Equatable, Sendable {
    let total: Int
    let imported: Int
    let refused: Int

    var isFinished: Bool { imported + refused == total }

    /// "Importing 2 of 5" while files remain, then "Import Finished".
    var headline: String {
        isFinished ? String(localized: "Import Finished")
                   : String(localized: "Importing \(min(imported + refused + 1, total)) of \(total)",
                            comment: "Import progress: the file being imported now, of all the files chosen.")
    }

    /// One line each: "2 imported", then "1 couldn’t be imported" when any file was refused.
    var counts: [String] {
        [String(localized: "\(imported) imported", comment: "How many of the chosen files were imported.")]
            + (refused == 0 ? [] : [String(localized: "\(refused) couldn’t be imported",
                                           comment: "How many of the chosen files were refused.")])
    }
}

/// Turns one EPUB into a new book Work: every import makes a new Work with new files, even for a file imported before.
enum BookImporter {
    /// The longest side of the cover thumbnail the Library shows, in pixels.
    static let coverPixelSize = 1024
    /// Covers with more pixels than this are left out rather than decoded, against decompression bombs.
    static let maxCoverPixels = 50_000_000

    /// Opens the EPUB at `source` (refusing DRM-protected and damaged files), stores it and its cover thumbnail in
    /// `store`, and saves a new book Work named and described by the EPUB's own metadata. On a refusal nothing is
    /// left in the Library.
    static func importEPUB(from source: URL, into store: any LibraryStore, at now: Date) async throws(ImportRefusal) -> Work {
        let file = try copy(source)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let document: EPUBDocument
        do { document = try EPUBDocument(contentsOf: file) } catch { throw ImportRefusal(error) }

        var stored: [FileRef] = []
        do {
            let epub = try await store.store(file: file, kind: .source)
            stored.append(epub)
            let cover = try await storeCover(of: document, in: store)
            stored += [cover].compactMap { $0 }
            let work = work(from: document, named: source.lastPathComponent, epub: epub, byteSize: try size(of: file),
                            cover: cover, at: now)
            try await store.save(work)
            return work
        } catch {
            for ref in stored { try? await store.removeFile(ref) }
            throw .notSaved
        }
    }

    /// A copy of `source` in a new directory of the app's own, read under the file's security scope (a file from the
    /// Files picker) with file coordination (so a file only in iCloud Drive downloads first). Importing from the copy
    /// means the file opened is the file stored, whatever happens to the original meanwhile.
    private static func copy(_ source: URL) throws(ImportRefusal) -> URL {
        let directory = URL.temporaryDirectory.appending(path: "Import-\(UUID().uuidString)", directoryHint: .isDirectory)
        let copy = directory.appending(path: "copy.epub")
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var copied = false
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { url in
            copied = (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil
                && (try? FileManager.default.copyItem(at: url, to: copy)) != nil
        }
        guard copied, coordinationError == nil else {
            try? FileManager.default.removeItem(at: directory)
            throw .unreadable
        }
        return copy
    }

    /// Stores the Library's thumbnail of the EPUB's cover, or nothing when it has no cover the system decodes.
    static func storeCover(of document: EPUBDocument, in store: any LibraryStore) async throws -> FileRef? {
        guard let cover = document.coverItem.flatMap({ try? document.data(for: $0) })
            .flatMap({ jpeg($0, maxPixelSize: coverPixelSize) }) else { return nil }
        let file = URL.temporaryDirectory.appending(path: "Cover-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        try cover.write(to: file)
        return try await store.store(file: file, kind: .cover)
    }

    static func size(of file: URL) throws -> Int64 {
        Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    }

    /// The first of an EPUB's stated languages that is a real one, as a BCP 47 code ("eng" and "en_US" become "en" and
    /// "en-US"), or "und", BCP 47's undetermined, when it states none. A guess would pass for the EPUB's own word.
    static func sourceLanguage(from stated: [String]) -> String {
        stated.lazy.map { Locale.identifier(.bcp47, from: $0) }
            .first { Locale.Language(identifier: $0).languageCode?.isISOLanguage == true } ?? "und"
    }

    /// The Work for a just-opened EPUB. `Work.title` mirrors the EPUB's title, or the file's name when it has none.
    private static func work(from document: EPUBDocument, named fileName: String, epub: FileRef, byteSize: Int64,
                             cover: FileRef?, at now: Date) -> Work {
        let metadata = document.metadata
        let stem = (fileName as NSString).deletingPathExtension
        return Work(
            createdAt: now, kind: .book, title: metadata.title ?? (stem.isEmpty ? fileName : stem),
            readingDirection: document.spine.pageProgressionDirection == .rightToLeft ? .rightToLeft : .leftToRight,
            sourceLanguage: sourceLanguage(from: metadata.languages),
            sources: [Source(createdAt: now, fileName: fileName, contentType: UTType.epub.identifier, byteSize: byteSize,
                             fileRef: epub)],
            book: BookSummary(metadata, cover: cover))
    }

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

    /// The picture scaled to fit `maxPixelSize`, or nil when the system can't decode it or it has more than
    /// `maxCoverPixels`.
    static func picture(_ data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, Double(width) * Double(height) <= Double(maxCoverPixels)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
