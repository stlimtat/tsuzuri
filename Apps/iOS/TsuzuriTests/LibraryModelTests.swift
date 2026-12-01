import ComicStructure
import Foundation
import Persistence
import Testing

/// The golden Page the app bundles for its sample Work (800×1200).
let goldenPage = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Fixtures/golden/pages/p01-vertical-grid.png")

func emptyLibraryRoot() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "LibraryModelTests-\(UUID())")
}

@MainActor func libraryModel(_ store: any LibraryStore, root: URL, defaults: UserDefaults = emptyDefaults(),
                             sync: (@Sendable () async throws -> Void)? = nil) -> LibraryModel {
    LibraryModel(store: store, root: root, defaults: defaults, sync: sync)
}

@MainActor func libraryModel(root: URL = emptyLibraryRoot(), defaults: UserDefaults = emptyDefaults()) throws -> LibraryModel {
    libraryModel(try LocalLibraryStore(root: root), root: root, defaults: defaults)
}

@MainActor @Suite struct LibraryModelTests {
    /// The screen shows the empty state only for a Library it has read, never while reading one.
    @Test func anEmptyLibraryIsKnownEmptyOnlyOnceRead() async throws {
        let model = try libraryModel()
        #expect(!model.isLoaded)

        try await model.reload()

        #expect(model.isLoaded)
        #expect(model.works.isEmpty)
    }

    @Test func sampleWorkIsListedWithItsOnePage() async throws {
        let model = try libraryModel()

        try await model.createSampleWork(fromPage: goldenPage, name: "Sample")

        #expect(model.works.map(\.title) == ["Sample"])
        #expect(model.works.first?.chapters.flatMap(\.pages).count == 1)
    }

    @Test func sampleWorkIsARightToLeftComicWhosePageKeepsTheImageSize() async throws {
        let root = emptyLibraryRoot()
        try await libraryModel(root: root).createSampleWork(fromPage: goldenPage, name: "Sample")

        let work = try #require(try await LocalLibraryStore(root: root).works(kind: nil).first)
        #expect(work.kind == .comic)
        #expect(work.readingDirection == .rightToLeft)
        let page = try #require(work.chapters.first?.pages.first)
        #expect(page.pixelSize == PixelSize(width: 800, height: 1200))
        #expect(page.origin == .sourceEntry("p01-vertical-grid.png"))
    }

    @Test func sampleWorkSurvivesRelaunch() async throws {
        let root = emptyLibraryRoot()
        try await libraryModel(root: root).createSampleWork(fromPage: goldenPage, name: "Sample")

        let relaunched = try libraryModel(root: root)
        try await relaunched.reload()

        #expect(relaunched.works.map(\.title) == ["Sample"])
    }

    @Test func renamingUpdatesTheListAndTheStoredWorkAndSurvivesRelaunch() async throws {
        let root = emptyLibraryRoot()
        let model = try libraryModel(root: root)
        try await model.createSampleWork(fromPage: goldenPage, name: "Old")
        let id = try #require(model.works.first?.id)
        let renamedAt = Date(timeIntervalSince1970: 2_000_000_000)

        try await model.rename(id, to: "New", at: renamedAt)

        #expect(model.works.map(\.title) == ["New"])
        let stored = try #require(try await LocalLibraryStore(root: root).works(kind: nil).first)
        #expect(stored.title == "New")
        #expect(stored.updatedAt == renamedAt)
    }

    @Test func renamingTrimsSpacesAroundTheName() async throws {
        let root = emptyLibraryRoot()
        let model = try libraryModel(root: root)
        try await model.createSampleWork(fromPage: goldenPage, name: "Old")
        let id = try #require(model.works.first?.id)

        try await model.rename(id, to: "  綴り \"Vol.1\" 📚 \n", at: Date(timeIntervalSince1970: 2_000_000_000))

        #expect(try await LocalLibraryStore(root: root).works(kind: nil).first?.title == "綴り \"Vol.1\" 📚")
    }

    @Test func renamingToABlankNameLeavesTheWorkUnchanged() async throws {
        let root = emptyLibraryRoot()
        let model = try libraryModel(root: root)
        try await model.createSampleWork(fromPage: goldenPage, name: "Old")
        let before = try #require(try await LocalLibraryStore(root: root).works(kind: nil).first)

        try await model.rename(before.id, to: "  \n", at: Date(timeIntervalSince1970: 2_000_000_000))

        #expect(model.works.map(\.title) == ["Old"])
        #expect(try await LocalLibraryStore(root: root).works(kind: nil) == [before])
    }

    @Test func renamingAWorkThatIsGoneFails() async throws {
        let model = try libraryModel()
        let missing = UUID()

        await #expect(throws: PersistenceError.notFound(missing.uuidString)) {
            try await model.rename(missing, to: "New")
        }
    }

    @Test func deletingRemovesTheWorkAndItsPageFiles() async throws {
        let root = emptyLibraryRoot()
        let store = try LocalLibraryStore(root: root)
        let model = libraryModel(store, root: root)
        try await model.createSampleWork(fromPage: goldenPage, name: "Doomed")
        try await model.createSampleWork(fromPage: goldenPage, name: "Kept")
        let doomed = try #require(try await store.works(kind: nil).first { $0.title == "Doomed" })
        let pageFile = doomed.chapters[0].pages[0].imageRef

        try await model.delete(doomed.id)

        #expect(model.works.map(\.title) == ["Kept"])
        let relaunched = try LocalLibraryStore(root: root)
        #expect(try await relaunched.works(kind: nil).map(\.title) == ["Kept"])
        #expect(try await relaunched.isDownloaded(pageFile) == false)
    }

    @Test func openingAWorkIsRememberedOnThisDeviceAcrossRelaunches() async throws {
        let (root, defaults) = (emptyLibraryRoot(), emptyDefaults())
        let model = try libraryModel(root: root, defaults: defaults)
        try await model.createSampleWork(fromPage: goldenPage, name: "Sample")
        let id = try #require(model.works.first?.id)
        let openedAt = Date(timeIntervalSince1970: 2_000_000_000)

        model.markOpened(id, at: openedAt)

        #expect(model.lastOpened == [id: openedAt])
        #expect(try libraryModel(root: root, defaults: defaults).lastOpened == [id: openedAt])
    }

    /// Recently opened lives outside the Work record, so opening never makes the Work newer for last-writer-wins.
    @Test func openingAWorkLeavesItsRecordUnchanged() async throws {
        let root = emptyLibraryRoot()
        let model = try libraryModel(root: root)
        try await model.createSampleWork(fromPage: goldenPage, name: "Sample")
        let before = try #require(try await LocalLibraryStore(root: root).works(kind: nil).first)

        model.markOpened(before.id, at: Date(timeIntervalSince1970: 2_000_000_000))

        #expect(try await LocalLibraryStore(root: root).works(kind: nil) == [before])
    }

    @Test func deletingAWorkForgetsWhenItWasOpened() async throws {
        let (root, defaults) = (emptyLibraryRoot(), emptyDefaults())
        let model = try libraryModel(root: root, defaults: defaults)
        try await model.createSampleWork(fromPage: goldenPage, name: "Sample")
        let id = try #require(model.works.first?.id)
        model.markOpened(id, at: Date(timeIntervalSince1970: 2_000_000_000))

        try await model.delete(id)

        #expect(model.lastOpened.isEmpty)
        #expect(try libraryModel(root: root, defaults: defaults).lastOpened.isEmpty)
    }

    /// Opening a Work whose Page is only in iCloud downloads it.
    @Test func openingAComicsFirstPageDownloadsIt() async throws {
        let root = emptyLibraryRoot()
        let store = PartlyDownloadedStore(local: try LocalLibraryStore(root: root))
        let model = libraryModel(store, root: root)
        try await model.createSampleWork(fromPage: goldenPage, name: "Sample")
        let work = try #require(model.works.first)
        await store.markOnlyInICloud(work.chapters[0].pages[0].imageRef)

        let page = try await model.firstPageFile(of: work.id)

        #expect(try Data(contentsOf: page) == Data(contentsOf: goldenPage))
        #expect(try await store.isDownloaded(work.chapters[0].pages[0].imageRef))
    }

    @Test func aSamplePageThatIsNotAnImageAddsNoWork() async throws {
        let root = emptyLibraryRoot()
        let model = try libraryModel(root: root)
        let notAnImage = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).png")
        try Data("not a png".utf8).write(to: notAnImage)

        await #expect(throws: SampleError.unreadablePage(notAnImage)) {
            try await model.createSampleWork(fromPage: notAnImage, name: "Broken")
        }
        #expect(try await LocalLibraryStore(root: root).works(kind: nil).isEmpty)
    }

    @Test func storageUsedCountsTheLibrarysFilesOnThisDevice() async throws {
        let model = try libraryModel()
        try await model.reload()
        #expect(model.storageUsed == 0)

        try await model.createSampleWork(fromPage: goldenPage, name: "Sample")
        let pageSize = try #require(try goldenPage.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(try #require(model.storageUsed) >= Int64(pageSize))

        try await model.delete(try #require(model.works.first?.id))
        #expect(model.storageUsed == 0)
    }
}

@MainActor @Suite struct LibraryThumbnailTests {
    @Test func aBookShowsItsCoverScaledDown() async throws {
        let root = emptyLibraryRoot()
        let store = try LocalLibraryStore(root: root)
        let cover = try await store.store(file: goldenPage, kind: .cover)
        let book = Work(kind: .book, title: "Kokoro", readingDirection: .leftToRight, book: BookSummary(cover: cover))

        let picture = try #require(await libraryModel(store, root: root).thumbnail(of: book, maxPixelSize: 120))

        #expect(max(picture.width, picture.height) == 120)
        #expect(picture.width < picture.height)
    }

    @Test func aBookWithoutACoverHasNoPicture() async throws {
        let book = Work(kind: .book, title: "Rashōmon", readingDirection: .leftToRight, book: BookSummary(authors: ["A"]))

        #expect(await (try libraryModel()).thumbnail(of: book, maxPixelSize: 120) == nil)
    }

    @Test func aBookWhoseCoverIsOnlyInICloudDownloadsIt() async throws {
        let root = emptyLibraryRoot()
        let store = PartlyDownloadedStore(local: try LocalLibraryStore(root: root))
        let cover = try await store.store(file: goldenPage, kind: .cover)
        await store.markOnlyInICloud(cover)
        let book = Work(kind: .book, title: "Kokoro", readingDirection: .leftToRight, book: BookSummary(cover: cover))

        #expect(await libraryModel(store, root: root).thumbnail(of: book, maxPixelSize: 120) != nil)
        #expect(try await store.isDownloaded(cover))
    }

    @Test func aComicShowsItsFirstPage() async throws {
        let model = try libraryModel()
        try await model.createSampleWork(fromPage: goldenPage, name: "Sample")

        #expect(await model.thumbnail(of: try #require(model.works.first), maxPixelSize: 120) != nil)
    }

    /// The Library doesn't download a comic's Page just to show it; it shows the placeholder instead.
    @Test func aComicWhoseFirstPageIsOnlyInICloudHasNoPictureAndStaysThere() async throws {
        let root = emptyLibraryRoot()
        let store = PartlyDownloadedStore(local: try LocalLibraryStore(root: root))
        let model = libraryModel(store, root: root)
        try await model.createSampleWork(fromPage: goldenPage, name: "Sample")
        let work = try #require(model.works.first)
        await store.markOnlyInICloud(work.chapters[0].pages[0].imageRef)

        #expect(await model.thumbnail(of: work, maxPixelSize: 120) == nil)
        #expect(try await store.isDownloaded(work.chapters[0].pages[0].imageRef) == false)
    }
}

@Suite struct LibrarySeedTests {
    @Test func anEmptyLibraryGetsThreeBooksAndTheSampleComic() async throws {
        let store = try LocalLibraryStore(root: emptyLibraryRoot())

        try await LibrarySeed.seedIfEmpty(store, samplePage: goldenPage)

        let works = try await store.works(kind: nil)
        #expect(works.map(\.title) == LibrarySeed.titles)
        #expect(works.map(\.kind) == [.book, .comic, .book, .book])
        #expect(works.filter { $0.kind == .book }.map { $0.book?.authors.isEmpty == false } == [true, true, true])
        #expect(works.filter { $0.kind == .book }.map { $0.book?.cover != nil } == [false, true, true])
    }

    @Test func theSeedCoversArePicturesTheLibraryShows() async throws {
        let root = emptyLibraryRoot()
        let store = try LocalLibraryStore(root: root)
        try await LibrarySeed.seedIfEmpty(store, samplePage: goldenPage)
        let model = await libraryModel(store, root: root)

        for book in try await store.works(kind: .book) where book.book?.cover != nil {
            #expect(await model.thumbnail(of: book, maxPixelSize: 90) != nil, "\(book.title)")
        }
    }

    @Test func seedingAgainOrSeedingALibraryWithWorksAddsNothing() async throws {
        let store = try LocalLibraryStore(root: emptyLibraryRoot())
        try await LibrarySeed.seedIfEmpty(store, samplePage: goldenPage)
        let seeded = try await store.works(kind: nil)

        try await LibrarySeed.seedIfEmpty(store, samplePage: goldenPage)

        #expect(try await store.works(kind: nil) == seeded)
    }
}

/// A Library whose chosen files are only in iCloud: a `LocalLibraryStore` that reports them as not downloaded.
actor PartlyDownloadedStore: LibraryStore {
    let local: LocalLibraryStore
    private var onlyInICloud: Set<FileRef> = []
    init(local: LocalLibraryStore) { self.local = local }

    func markOnlyInICloud(_ ref: FileRef) { onlyInICloud.insert(ref) }

    func works(kind: WorkKind?) async throws -> [Work] { try await local.works(kind: kind) }
    func save(_ work: Work) async throws { try await local.save(work) }
    func delete(_ workID: Work.ID) async throws { try await local.delete(workID) }
    /// Downloads the file: from now on it counts as on this device.
    func fileURL(for ref: FileRef) async throws -> URL {
        onlyInICloud.remove(ref)
        return try await local.fileURL(for: ref)
    }
    func isDownloaded(_ ref: FileRef) async throws -> Bool {
        if onlyInICloud.contains(ref) { return false }
        return try await local.isDownloaded(ref)
    }
    func store(file: URL, kind: FileKind) async throws -> FileRef { try await local.store(file: file, kind: kind) }
    func evictLocalCopy(_ ref: FileRef) async throws { try await local.evictLocalCopy(ref) }
    func removeFile(_ ref: FileRef) async throws { try await local.removeFile(ref) }
    nonisolated var syncStatus: AsyncStream<SyncStatus> { local.syncStatus }
}

@MainActor @Suite struct LibrarySyncTests {
    @Test(.timeLimit(.minutes(1))) func theIndicatorFollowsTheStoresSyncStatus() async throws {
        let root = emptyLibraryRoot()
        let store = StatusStore(local: try LocalLibraryStore(root: root))
        let model = libraryModel(store, root: root)
        let following = Task { await model.followSyncStatus() }
        defer { following.cancel() }

        store.publish(.offline)
        while model.syncStatus != .offline { await Task.yield() }
        #expect(model.syncIndicator.label == "Offline")

        store.publish(.synced)
        while model.syncStatus != .synced { await Task.yield() }
        #expect(model.syncIndicator.label == "Synced")
    }

    /// Refreshing syncs first, so a Work another device made is listed.
    @Test func refreshingSyncsThenListsWhatTheSyncBroughtIn() async throws {
        let root = emptyLibraryRoot()
        let store = try LocalLibraryStore(root: root)
        let model = libraryModel(store, root: root, sync: {
            try await store.save(Work(kind: .comic, title: "Made on iPad", readingDirection: .rightToLeft))
        })

        try await model.refresh()

        #expect(model.works.map(\.title) == ["Made on iPad"])
    }

    /// Offline is shown by the sync indicator, not as a failure: refreshing still lists the local Library.
    @Test func refreshingWhileICloudIsUnavailableStillListsTheLibrary() async throws {
        let root = emptyLibraryRoot()
        let store = try LocalLibraryStore(root: root)
        try await store.save(Work(kind: .comic, title: "Local", readingDirection: .rightToLeft))
        let model = libraryModel(store, root: root, sync: { throw ICloudError.accountUnavailable })

        try await model.refresh()

        #expect(model.works.map(\.title) == ["Local"])
    }
}

/// A Library whose sync status the test sets: a `LocalLibraryStore` with a status stream the test feeds.
final class StatusStore: LibraryStore {
    let local: LocalLibraryStore
    private let statuses: AsyncStream<SyncStatus>
    private let feed: AsyncStream<SyncStatus>.Continuation
    init(local: LocalLibraryStore) {
        self.local = local
        (statuses, feed) = AsyncStream.makeStream()
    }

    func publish(_ status: SyncStatus) { feed.yield(status) }

    func works(kind: WorkKind?) async throws -> [Work] { try await local.works(kind: kind) }
    func save(_ work: Work) async throws { try await local.save(work) }
    func delete(_ workID: Work.ID) async throws { try await local.delete(workID) }
    func fileURL(for ref: FileRef) async throws -> URL { try await local.fileURL(for: ref) }
    func isDownloaded(_ ref: FileRef) async throws -> Bool { try await local.isDownloaded(ref) }
    func store(file: URL, kind: FileKind) async throws -> FileRef { try await local.store(file: file, kind: kind) }
    func evictLocalCopy(_ ref: FileRef) async throws { try await local.evictLocalCopy(ref) }
    func removeFile(_ ref: FileRef) async throws { try await local.removeFile(ref) }
    var syncStatus: AsyncStream<SyncStatus> { statuses }
}
