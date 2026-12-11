import ComicStructure
import CoreGraphics
import EPUBCore
import Foundation
import Persistence
import Testing

/// The generated EPUBs in `Fixtures/epub` (see its README).
func epubFixture(_ name: String) -> URL {
    goldenPage.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "epub/\(name).epub")
}

extension EPUBDocument {
    /// This document with `change` made to its metadata.
    func editing(_ change: (inout BookMetadata) -> Void) throws -> EPUBDocument {
        var document = self
        var metadata = document.metadata
        change(&metadata)
        try document.replaceMetadata(with: metadata)
        return document
    }

    /// Saves the document as a new file in the temporary directory.
    func savedToTemporaryFile() throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).epub")
        try save(to: file)
        return file
    }
}

let epubFixtureNames: [String] = {
    let directory = epubFixture("x").deletingLastPathComponent()
    let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    return files.filter { $0.hasSuffix(".epub") }.map { String($0.dropLast(5)) }.sorted()
}()

/// Importing EPUBs through `LibraryModel.importEPUBs`, the one path every entry point (Files, Open in, drag and drop,
/// the UI-test fixtures) takes.
@MainActor @Suite struct BookImportTests {
    @Test func anEPUBBecomesABookWorkWithItsOwnMetadata() async throws {
        let root = emptyLibraryRoot()
        let model = try libraryModel(root: root)

        await model.importEPUBs([epubFixture("epub3-calibre")], at: Date(timeIntervalSince1970: 2_000_000_000))

        let work = try #require(try await LocalLibraryStore(root: root).works(kind: nil).first)
        #expect(work.kind == .book)
        #expect(work.title == "The Sign of the Four")
        #expect(work.book?.authors == ["Arthur Conan Doyle"])
        #expect(work.book?.series == BookSeries(name: "Sherlock Holmes", number: Decimal(string: "2.5")))
        #expect(work.readingDirection == .leftToRight)
        #expect(work.sourceLanguage == "en")
        #expect(work.createdAt == Date(timeIntervalSince1970: 2_000_000_000))
        #expect(model.works.map(\.id) == [work.id])
        #expect(model.imports.map(\.state) == [.imported(name: "The Sign of the Four")])
    }

    @Test func theWorkKeepsTheEPUBAsItsOneSourceByteForByte() async throws {
        let root = emptyLibraryRoot()
        let store = try LocalLibraryStore(root: root)
        let model = libraryModel(store, root: root)

        await model.importEPUBs([epubFixture("epub3-calibre")])

        let work = try #require(model.works.first)
        let source = try #require(work.sources.first)
        #expect(work.sources.count == 1)
        #expect(source.fileName == "epub3-calibre.epub")
        #expect(source.contentType == "org.idpf.epub-container")
        let original = try Data(contentsOf: epubFixture("epub3-calibre"))
        #expect(source.byteSize == Int64(original.count))
        #expect(try Data(contentsOf: try await store.fileURL(for: source.fileRef)) == original)
    }

    @Test func theLibraryShowsTheCoverFromTheEPUB() async throws {
        let model = try libraryModel()

        await model.importEPUBs([epubFixture("epub3-calibre")])

        let work = try #require(model.works.first)
        #expect(work.book?.cover != nil)
        let picture = try #require(await model.thumbnail(of: work, maxPixelSize: 90))
        // The fixture's cover is green (0.1, 0.5, 0.3) with a darker band across its middle.
        let (red, green, blue) = try #require(colour(of: picture, atFraction: 0.1))
        #expect(abs(red - 0.1) < 0.06 && abs(green - 0.5) < 0.06 && abs(blue - 0.3) < 0.06, "\(red), \(green), \(blue)")
    }

    @Test func aCoverFoundOnlyThroughTheGuideIsShown() async throws {
        let model = try libraryModel()

        await model.importEPUBs([epubFixture("epub2-guide-cover")])

        let work = try #require(model.works.first)
        #expect(await model.thumbnail(of: work, maxPixelSize: 90) != nil)
    }

    @Test func aBookWithoutACoverGetsNone() async throws {
        let model = try libraryModel()

        await model.importEPUBs([epubFixture("epub3-minimal")])

        let work = try #require(model.works.first)
        #expect(work.title == "羅生門")
        #expect(work.book?.cover == nil)
        #expect(await model.thumbnail(of: work, maxPixelSize: 90) == nil)
    }

    @Test func aRightToLeftBookReadsRightToLeft() async throws {
        let model = try libraryModel()

        await model.importEPUBs([epubFixture("epub3-japanese-vertical")])

        #expect(model.works.first?.readingDirection == .rightToLeft)
    }

    /// EPUBs state languages as BCP 47, but files in the wild also use ISO 639-2 codes, underscores and plain words.
    @Test(arguments: [
        (["ja"], "ja"), (["en-US"], "en-US"), (["en_US"], "en-US"), (["eng"], "en"), (["fre"], "fr"),
        (["zh-Hant-TW"], "zh-Hant-TW"), (["English"], "en"), (["xx", "fr", "en"], "fr"),
        ([], "und"), ([""], "und"), (["xx"], "und"), (["unknown"], "und"),
    ])
    func theSourceLanguageIsTheFirstRealOneTheEPUBStates(_ stated: [String], _ expected: String) {
        #expect(BookImporter.sourceLanguage(from: stated) == expected)
    }

    /// Story 18: font obfuscation is not DRM.
    @Test(arguments: ["epub3-font-obfuscation", "epub2-adobe-font-obfuscation"])
    func aBookWithObfuscatedFontsImports(_ name: String) async throws {
        let model = try libraryModel()

        await model.importEPUBs([epubFixture(name)])

        #expect(model.works.count == 1)
        #expect(model.imports.first.map { if case .imported = $0.state { true } else { false } } == true)
    }

    @Test(arguments: epubFixtureNames.filter { !$0.hasPrefix("bad-") && !$0.hasPrefix("drm-") })
    func everyFixtureBookImports(_ name: String) async throws {
        let model = try libraryModel()

        await model.importEPUBs([epubFixture(name)])

        let work = try #require(model.works.first, "\(model.imports)")
        #expect(work.kind == .book)
        #expect(!work.title.isEmpty)
    }

    /// Story 19: nothing is matched or overwritten.
    @Test func importingTheSameFileTwiceMakesTwoWorks() async throws {
        let root = emptyLibraryRoot()
        let model = try libraryModel(root: root)

        await model.importEPUBs([epubFixture("epub3-calibre")])
        await model.importEPUBs([epubFixture("epub3-calibre")])

        let works = try await LocalLibraryStore(root: root).works(kind: nil)
        #expect(works.count == 2)
        #expect(Set(works.map(\.id)).count == 2)
        #expect(Set(works.compactMap(\.sources.first?.fileRef)).count == 2)
        #expect(Set(works.compactMap(\.book?.cover)).count == 2)
        #expect(works.map(\.title) == ["The Sign of the Four", "The Sign of the Four"])
    }

    @Test(arguments: epubFixtureNames.filter { $0.hasPrefix("drm-") })
    func aDRMProtectedEPUBIsRefusedAndAddsNothing(_ name: String) async throws {
        let model = try libraryModel()

        await model.importEPUBs([epubFixture(name)])

        #expect(model.imports.map(\.state) == [.refused(.drmProtected)])
        try await model.reload()
        #expect(model.works.isEmpty)
        #expect(model.storageUsed == 0)
    }

    @Test(arguments: epubFixtureNames.filter { $0.hasPrefix("bad-") && $0 != "bad-unsupported-version" })
    func aDamagedOrHostileFileIsRefusedAndAddsNothing(_ name: String) async throws {
        let model = try libraryModel()

        await model.importEPUBs([epubFixture(name)])

        #expect(model.imports.map(\.state) == [.refused(.damaged)])
        try await model.reload()
        #expect(model.works.isEmpty)
        #expect(model.storageUsed == 0)
    }

    @Test func anEPUBOfAnotherVersionIsRefusedAsUnsupported() async throws {
        let model = try libraryModel()

        await model.importEPUBs([epubFixture("bad-unsupported-version")])

        #expect(model.imports.map(\.state) == [.refused(.unsupportedVersion)])
        #expect(model.works.isEmpty)
    }

    @Test func aFileThatCannotBeReadIsRefusedAsUnreadable() async throws {
        let model = try libraryModel()

        await model.importEPUBs([FileManager.default.temporaryDirectory.appending(path: "\(UUID()).epub")])

        #expect(model.imports.map(\.state) == [.refused(.unreadable)])
    }

    @Test func aFailedSaveIsRefusedAndLeavesNoFilesBehind() async throws {
        let root = emptyLibraryRoot()
        let model = libraryModel(FailingSaveStore(local: try LocalLibraryStore(root: root)), root: root)

        await model.importEPUBs([epubFixture("epub3-calibre")])

        #expect(model.imports.map(\.state) == [.refused(.notSaved)])
        try await model.reload()
        #expect(model.storageUsed == 0)
    }

    @Test func severalFilesImportInOrderEachWithItsOwnStatus() async throws {
        let model = try libraryModel()

        await model.importEPUBs([epubFixture("epub3-calibre"), epubFixture("drm-rights"),
                                 epubFixture("bad-not-a-zip"), epubFixture("epub2-reflowable")])

        #expect(model.imports.map(\.fileName)
                == ["epub3-calibre.epub", "drm-rights.epub", "bad-not-a-zip.epub", "epub2-reflowable.epub"])
        #expect(model.imports.map(\.state) == [.imported(name: "The Sign of the Four"), .refused(.drmProtected),
                                               .refused(.damaged), .imported(name: "A Study in Scarlet")])
        #expect(Set(model.works.map(\.title)) == ["The Sign of the Four", "A Study in Scarlet"])
        #expect(model.importSummary == ImportSummary(total: 4, imported: 2, refused: 2))
    }

    /// The overall count while files remain, and each file's status as it goes.
    @Test(.timeLimit(.minutes(1))) func whileFilesRemainTheStatusShowsWhichIsImporting() async throws {
        let root = emptyLibraryRoot()
        let store = GatedSaveStore(local: try LocalLibraryStore(root: root))
        let model = libraryModel(store, root: root)

        let importing = Task { await model.importEPUBs([epubFixture("epub3-calibre"), epubFixture("epub2-reflowable")]) }
        await store.waitForSave()

        #expect(model.imports.map(\.state) == [.importing, .waiting])
        #expect(model.importSummary.headline == "Importing 1 of 2")
        await store.letSaveFinish()
        await store.waitForSave()
        #expect(model.imports.map(\.state) == [.imported(name: "The Sign of the Four"), .importing])
        #expect(model.works.count == 1)
        #expect(model.importSummary.headline == "Importing 2 of 2")
        await store.letSaveFinish()
        await importing.value

        #expect(model.importSummary.isFinished)
        #expect(model.importSummary.headline == "Import Finished")
        #expect(model.importSummary.counts == ["2 imported"])
    }

    @Test func clearingFinishedImportsEmptiesTheStatus() async throws {
        let model = try libraryModel()
        await model.importEPUBs([epubFixture("epub3-calibre"), epubFixture("drm-rights")])

        model.clearFinishedImports()

        #expect(model.imports.isEmpty)
        #expect(model.works.count == 1)
    }

    @Test func aNewImportAfterTheLastFinishedStartsAFreshStatus() async throws {
        let model = try libraryModel()
        await model.importEPUBs([epubFixture("drm-rights")])

        await model.importEPUBs([epubFixture("epub3-calibre")])

        #expect(model.imports.map(\.fileName) == ["epub3-calibre.epub"])
    }

    @Test func importedBooksSurviveRelaunch() async throws {
        let root = emptyLibraryRoot()
        await (try libraryModel(root: root)).importEPUBs([epubFixture("epub3-calibre")])

        let relaunched = try libraryModel(root: root)
        try await relaunched.reload()

        #expect(relaunched.works.map(\.title) == ["The Sign of the Four"])
        #expect(await relaunched.thumbnail(of: try #require(relaunched.works.first), maxPixelSize: 90) != nil)
    }
}

/// What the import status says for each outcome.
@Suite struct ImportSummaryTests {
    @Test func theCountsNameWhatWasRefusedOnlyWhenSomethingWas() {
        #expect(ImportSummary(total: 3, imported: 3, refused: 0).counts == ["3 imported"])
        #expect(ImportSummary(total: 3, imported: 2, refused: 1).counts == ["2 imported", "1 couldn’t be imported"])
        #expect(ImportSummary(total: 1, imported: 0, refused: 1).counts == ["0 imported", "1 couldn’t be imported"])
    }

    @Test func everyRefusalExplainsItself() {
        let refusals: [ImportRefusal] = [.drmProtected, .damaged, .unsupportedVersion, .unreadable, .notSaved]
        #expect(Set(refusals.map(\.explanation)).count == refusals.count)
        #expect(ImportRefusal.drmProtected.explanation.contains("DRM"))
    }
}

/// The colour components (0–1) of the pixel at `fraction` of the way down the image's centre line.
func colour(of image: CGImage, atFraction fraction: Double) -> (Double, Double, Double)? {
    let (width, height) = (image.width, image.height)
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    // The buffer's first row is the top of the image.
    let offset = (Int(Double(height) * fraction) * width + width / 2) * 4
    return (Double(pixels[offset]) / 255, Double(pixels[offset + 1]) / 255, Double(pixels[offset + 2]) / 255)
}

/// A Library whose saves fail, as when the device is out of space.
actor FailingSaveStore: LibraryStore {
    let local: LocalLibraryStore
    init(local: LocalLibraryStore) { self.local = local }

    func works(kind: WorkKind?) async throws -> [Work] { try await local.works(kind: kind) }
    func save(_ work: Work) async throws { throw CocoaError(.fileWriteOutOfSpace) }
    func delete(_ workID: Work.ID) async throws { try await local.delete(workID) }
    func fileURL(for ref: FileRef) async throws -> URL { try await local.fileURL(for: ref) }
    func isDownloaded(_ ref: FileRef) async throws -> Bool { try await local.isDownloaded(ref) }
    func store(file: URL, kind: FileKind) async throws -> FileRef { try await local.store(file: file, kind: kind) }
    func evictLocalCopy(_ ref: FileRef) async throws { try await local.evictLocalCopy(ref) }
    func removeFile(_ ref: FileRef) async throws { try await local.removeFile(ref) }
    nonisolated var syncStatus: AsyncStream<SyncStatus> { local.syncStatus }
}

/// Holds one caller until the test lets it go, so a test can look at what that caller is in the middle of.
actor Gate {
    private var waiting: CheckedContinuation<Void, Never>?
    private var held: CheckedContinuation<Void, Never>?

    /// Waits until the test calls `release`.
    func hold() async {
        await withCheckedContinuation { continuation in
            held = continuation
            waiting?.resume()
            waiting = nil
        }
    }

    /// Returns once a caller is being held.
    func waitForHeld() async {
        if held != nil { return }
        await withCheckedContinuation { waiting = $0 }
    }

    func release() {
        held?.resume()
        held = nil
    }
}

/// A Library that holds each save, or only those of the Work `holding` names, until the test lets it finish, so a test
/// can look at a change in progress.
actor GatedSaveStore: LibraryStore {
    let local: LocalLibraryStore
    let holding: Work.ID?
    private let gate = Gate()
    init(local: LocalLibraryStore, holding: Work.ID? = nil) {
        self.local = local
        self.holding = holding
    }

    /// Returns once a save is being held.
    func waitForSave() async { await gate.waitForHeld() }

    func letSaveFinish() async { await gate.release() }

    func save(_ work: Work) async throws {
        if holding == nil || holding == work.id { await gate.hold() }
        try await local.save(work)
    }

    func works(kind: WorkKind?) async throws -> [Work] { try await local.works(kind: kind) }
    func delete(_ workID: Work.ID) async throws { try await local.delete(workID) }
    func fileURL(for ref: FileRef) async throws -> URL { try await local.fileURL(for: ref) }
    func isDownloaded(_ ref: FileRef) async throws -> Bool { try await local.isDownloaded(ref) }
    func store(file: URL, kind: FileKind) async throws -> FileRef { try await local.store(file: file, kind: kind) }
    func evictLocalCopy(_ ref: FileRef) async throws { try await local.evictLocalCopy(ref) }
    func removeFile(_ ref: FileRef) async throws { try await local.removeFile(ref) }
    nonisolated var syncStatus: AsyncStream<SyncStatus> { local.syncStatus }
}

/// A Library that, once asked to, holds the next file read until the test lets it finish, so a test can change the
/// Library while something is reading it. It counts the file reads.
actor GatedReadStore: LibraryStore {
    let local: LocalLibraryStore
    private let gate = Gate()
    private var holding = false
    private(set) var reads = 0
    init(local: LocalLibraryStore) { self.local = local }

    func holdNextRead() { holding = true }

    /// Returns once a read is being held.
    func waitForHeldRead() async { await gate.waitForHeld() }

    func letReadFinish() async { await gate.release() }

    func fileURL(for ref: FileRef) async throws -> URL {
        reads += 1
        if holding {
            holding = false
            await gate.hold()
        }
        return try await local.fileURL(for: ref)
    }

    func works(kind: WorkKind?) async throws -> [Work] { try await local.works(kind: kind) }
    func save(_ work: Work) async throws { try await local.save(work) }
    func delete(_ workID: Work.ID) async throws { try await local.delete(workID) }
    func isDownloaded(_ ref: FileRef) async throws -> Bool { try await local.isDownloaded(ref) }
    func store(file: URL, kind: FileKind) async throws -> FileRef { try await local.store(file: file, kind: kind) }
    func evictLocalCopy(_ ref: FileRef) async throws { try await local.evictLocalCopy(ref) }
    func removeFile(_ ref: FileRef) async throws { try await local.removeFile(ref) }
    nonisolated var syncStatus: AsyncStream<SyncStatus> { local.syncStatus }
}
