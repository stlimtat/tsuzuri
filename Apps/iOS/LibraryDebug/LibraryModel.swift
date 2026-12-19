import ComicStructure
import EPUBCore
import Foundation
import ImageIO
import Observation
import Persistence

/// The Library screen's state and actions, using only the public `LibraryStore` seam.
@MainActor @Observable
final class LibraryModel {
    /// Every Work in the Library, in the store's order. `LibraryQuery` decides what the screen shows.
    private(set) var works: [Work] = []
    /// Whether `works` has been read from the store, so an empty Library can be told from one not read yet.
    private(set) var isLoaded = false
    /// When this device last opened each Work.
    private(set) var lastOpened: [Work.ID: Date]
    /// The store's latest sync status, once `followSyncStatus` has heard one.
    private(set) var syncStatus: SyncStatus?
    /// Bytes the Library takes up on this device, once measured.
    private(set) var storageUsed: Int64?
    var syncIndicator: SyncIndicator { SyncIndicator(status: syncStatus, storageUsed: storageUsed) }
    /// The files of the imports since the user last cleared the import status, in the order chosen.
    private(set) var imports: [FileImport] = []
    var importSummary: ImportSummary {
        let imported = imports.count { if case .imported = $0.state { true } else { false } }
        let refused = imports.count { if case .refused = $0.state { true } else { false } }
        return ImportSummary(total: imports.count, imported: imported, refused: refused)
    }

    private let store: any LibraryStore
    private let root: URL
    private let lastOpenedStore: LastOpenedStore
    private let sync: (@Sendable () async throws -> Void)?

    /// `root` is the store's directory, measured for `storageUsed`. `defaults` is this device's app storage, which
    /// keeps `lastOpened`. `sync` brings the store up to date with iCloud (`CloudLibraryStore.sync`); nil for a
    /// local-only store.
    init(store: any LibraryStore, root: URL, defaults: UserDefaults, sync: (@Sendable () async throws -> Void)? = nil) {
        self.store = store
        self.root = root
        lastOpenedStore = LastOpenedStore(defaults: defaults)
        lastOpened = lastOpenedStore.dates()
        self.sync = sync
    }

    /// Syncs, then reloads. A failed sync doesn't fail the refresh: the sync status already reports it.
    func refresh() async throws {
        try? await sync?()
        try await reload()
    }

    /// Keeps `syncStatus` up to date until the calling task is cancelled, measuring storage again with each status
    /// since a sync downloads and removes files.
    func followSyncStatus() async {
        for await status in store.syncStatus {
            syncStatus = status
            await measureStorage()
        }
    }

    func reload() async throws {
        works = try await store.works(kind: nil)
        isLoaded = true
        await measureStorage()
    }

    /// The Work with this ID as the Library lists it now.
    func work(_ id: Work.ID) -> Work? { works.first { $0.id == id } }

    /// Sets the Work's title (trimmed) and `updatedAt`, then saves it; a blank name changes nothing. A book's EPUB is the
    /// source of truth for its name, so it is written too.
    func rename(_ id: Work.ID, to name: String, at now: Date = Date()) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard var work = try await store.works(kind: nil).first(where: { $0.id == id }) else {
            throw PersistenceError.notFound(id.uuidString)
        }
        if work.kind == .book && !work.sources.isEmpty {
            // Opened in turn too, so a rename started during another save renames what that save wrote.
            _ = try await oneChangeAtATime(to: id) { () throws(BookProblem) in
                var book = try await self.openNow(id)
                var metadata = book.document.metadata
                metadata.title = name
                do throws(EPUBError) { try book.document.replaceMetadata(with: metadata) } catch { throw BookProblem(refusal: error) }
                return try await self.saveNow(book, at: now)
            }
            return
        }
        work.title = name
        work.updatedAt = now
        try await store.save(work)
        try await reload()
    }

    /// The book Work with its EPUB open, once the changes already started on it are written. When the EPUB is gone
    /// because another device replaced it, which this device hasn't heard of yet, syncs and opens the one the Work names
    /// then.
    func openBook(_ id: Work.ID) async throws(BookProblem) -> OpenBook {
        await bookChanges[id]?.value
        return try await openNow(id)
    }

    /// The book Work with this ID and a copy of its EPUB for an editing session, which removes the copy's directory when
    /// it ends; once the changes already started on it are written.
    func editingCopy(of id: Work.ID) async throws(BookProblem) -> (Work, URL) {
        await bookChanges[id]?.value
        return try await syncingIfReplaced { try await BookFile.editingCopy(id, in: self.store) }
    }

    private func openNow(_ id: Work.ID) async throws(BookProblem) -> OpenBook {
        try await syncingIfReplaced { try await BookFile.open(id, in: self.store) }
    }

    /// What `read` returns, read again after a sync when the file it needs is gone because another device replaced it,
    /// which this device hasn't heard of yet.
    private func syncingIfReplaced<T>(_ read: () async throws -> T) async throws(BookProblem) -> T {
        do {
            do { return try await read() } catch is PersistenceError {
                try? await sync?()
                try? await reload()
                return try await read()
            }
        } catch {
            throw error as? BookProblem ?? .fileUnavailable
        }
    }

    /// A temporary copy of the book Work's saved EPUB to share, once the changes already started on it are written.
    /// When the EPUB is gone because another device replaced it, syncs and copies the one the Work names then.
    func shareCopy(of id: Work.ID) async throws(BookProblem) -> URL {
        await bookChanges[id]?.value
        return try await syncingIfReplaced { try await BookShare.copy(id, in: self.store) }
    }

    /// Saves the book's edited EPUB and the Work record derived from it, and returns the book as saved. When the Work
    /// is now `newer`, a version the user was told replaced the one they edit, that version is kept as a conflict copy.
    func save(_ book: OpenBook, replacing newer: Work? = nil, at now: Date = Date()) async throws(BookProblem) -> OpenBook {
        try await oneChangeAtATime(to: book.work.id) { () throws(BookProblem) in
            try await self.saveNow(book, replacing: newer, at: now)
        }
    }

    private func saveNow(_ book: OpenBook, replacing newer: Work? = nil, at now: Date) async throws(BookProblem) -> OpenBook {
        let saved = try await BookFile.save(book, replacing: newer, in: store, at: now)
        try? await reload()
        return saved
    }

    /// Each book's last change started. A change waits for the one before it on the same Work, so two never check and
    /// write it at once: the later would overwrite the earlier and leave its new files unnamed. Other Works don't wait.
    private var bookChanges: [Work.ID: Task<Void, Never>] = [:]

    private func oneChangeAtATime<T: Sendable>(
        to id: Work.ID, _ change: @escaping @MainActor () async throws(BookProblem) -> T
    ) async throws(BookProblem) -> T {
        let previous = bookChanges[id]
        let task = Task { @MainActor () -> Result<T, BookProblem> in
            await previous?.value
            do throws(BookProblem) { return .success(try await change()) } catch { return .failure(error) }
        }
        let last = Task { _ = await task.value }
        bookChanges[id] = last
        defer { if bookChanges[id] == last { bookChanges[id] = nil } }
        return try await task.value.get()
    }

    /// Deletes the Work and every file it references, here, on the user's other devices and in iCloud.
    func delete(_ id: Work.ID) async throws {
        try await store.delete(id)
        lastOpenedStore.forget(id)
        lastOpened[id] = nil
        try await reload()
    }

    /// Imports each EPUB in turn as a new book Work, listed as soon as it is saved, with each file's progress in
    /// `imports`. A refused file adds nothing and the rest carry on. Starting while an import runs adds to its status;
    /// starting after it finished clears the old status first. `hold` runs once the files are listed as waiting, before
    /// the first is imported, so a UI test can act on an import that can't have finished.
    func importEPUBs(_ files: [URL], at now: @autoclosure () -> Date = Date(),
                     hold: @MainActor () async -> Void = {}) async {
        if importSummary.isFinished { imports.removeAll() }
        let added = files.map { FileImport(fileName: $0.lastPathComponent) }
        imports += added
        await hold()
        for (file, item) in zip(files, added) {
            setState(of: item.id, to: .importing)
            do {
                let work = try await BookImporter.importEPUB(from: file, into: store, at: now())
                setState(of: item.id, to: .imported(name: work.title))
                try? await reload()
            } catch {
                setState(of: item.id, to: .refused(error))
            }
        }
    }

    /// Empties the import status once the user has seen it. Files still importing stay.
    func clearFinishedImports() {
        imports.removeAll(where: \.isFinished)
    }

    private func setState(of id: FileImport.ID, to state: FileImport.State) {
        guard let index = imports.firstIndex(where: { $0.id == id }) else { return }
        imports[index].state = state
    }

    /// Records that this device opened the Work now, for `LibrarySort.recentlyOpened`.
    func markOpened(_ id: Work.ID, at now: Date = Date()) {
        lastOpenedStore.record(id, openedAt: now)
        lastOpened[id] = now
    }

    /// The comic Work's first Page image, downloaded from iCloud if this device lacks it.
    func firstPageFile(of id: Work.ID) async throws -> URL {
        guard let page = work(id)?.chapters.first?.pages.first else {
            throw PersistenceError.notFound(id.uuidString)
        }
        return try await store.fileURL(for: page.imageRef)
    }

    /// The Work's picture for the Library, scaled to fit `maxPixelSize`: a book's cover, downloaded if needed, or a
    /// comic's first Page if it is already on this device. Nil when there is none, so the screen shows a placeholder.
    func thumbnail(of work: Work, maxPixelSize: Int) async -> CGImage? {
        guard let file = await thumbnailFile(of: work) else { return nil }
        return await Task.detached { Self.downsample(file, maxPixelSize: maxPixelSize) }.value
    }

    private func thumbnailFile(of work: Work) async -> URL? {
        switch work.kind {
        case .book:
            guard let cover = work.book?.cover else { return nil }
            return try? await store.fileURL(for: cover)
        case .comic:
            guard let page = work.chapters.first?.pages.first,
                  (try? await store.isDownloaded(page.imageRef)) == true else { return nil }
            return try? await store.fileURL(for: page.imageRef)
        }
    }

    private nonisolated static func downsample(_ file: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private func measureStorage() async {
        let root = root
        storageUsed = await Task.detached { Self.allocatedBytes(under: root) }.value
    }

    private nonisolated static func allocatedBytes(under directory: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey]
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    #if DEBUG
    /// Adds a right-to-left comic Work with one Chapter holding `pageFile` as its only Page.
    func createSampleWork(fromPage pageFile: URL, name: String) async throws {
        try await store.save(LibrarySeed.sampleComic(fromPage: pageFile, name: name, createdAt: Date(), in: store))
        try await reload()
    }
    #endif
}
