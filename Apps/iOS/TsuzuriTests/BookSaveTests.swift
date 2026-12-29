import ComicStructure
import EPUBCore
import Foundation
import Persistence
import Testing

/// Opening a book Work's EPUB and saving its edited metadata, through `LibraryModel`.
@MainActor @Suite struct BookSaveTests {
    /// A Library holding one imported fixture, with its model and that Work.
    func library(_ fixture: String = "epub3-calibre") async throws -> (store: LocalLibraryStore, model: LibraryModel, work: Work) {
        let root = emptyLibraryRoot()
        let store = try LocalLibraryStore(root: root)
        let model = libraryModel(store, root: root)
        await model.importEPUBs([epubFixture(fixture)], at: Date(timeIntervalSince1970: 1_900_000_000))
        return (store, model, try #require(model.works.first))
    }

    func edited(_ book: OpenBook, _ change: (inout BookMetadata) -> Void) throws -> OpenBook {
        var book = book
        book.document = try book.document.editing(change)
        return book
    }

    @Test func savingWritesNewFilesThenRemovesTheReplacedOnes() async throws {
        let (store, model, work) = try await library()
        let savedAt = Date(timeIntervalSince1970: 2_000_000_000)
        let book = try edited(try await model.openBook(work.id)) {
            $0.title = "The Sign of Four"
            $0.authors = [.init(name: "A. C. Doyle", fileAs: "Doyle, A. C."), .init(name: "John Watson")]
            $0.series = .init(name: "Holmes", number: Decimal(string: "3.5"))
            $0.cover = .image(try! Data(contentsOf: goldenPage), mediaType: "image/png")
        }

        _ = try await model.save(book, at: savedAt)

        let saved = try #require(try await store.works(kind: nil).first)
        #expect(saved.id == work.id && saved.createdAt == work.createdAt)
        #expect(saved.title == "The Sign of Four")
        #expect(saved.updatedAt == savedAt)
        #expect(saved.book?.authors == ["A. C. Doyle", "John Watson"])
        #expect(saved.book?.series == BookSeries(name: "Holmes", number: Decimal(string: "3.5")))
        #expect(model.works == [saved])

        let (old, new) = (try #require(work.sources.first), try #require(saved.sources.first))
        #expect(saved.sources.count == 1)
        #expect(new.id == old.id && new.fileName == old.fileName)
        #expect(new.fileRef != old.fileRef)
        #expect(saved.book?.cover != work.book?.cover)
        let file = try await store.fileURL(for: new.fileRef)
        #expect(new.byteSize == Int64(try Data(contentsOf: file).count))
        let document = try EPUBDocument(contentsOf: file)
        #expect(document.metadata.title == "The Sign of Four")
        #expect(document.metadata.authors.map(\.fileAs) == ["Doyle, A. C.", nil])

        #expect(try await store.isDownloaded(old.fileRef) == false)
        #expect(try await store.isDownloaded(try #require(work.book?.cover)) == false)
        let picture = try #require(await model.thumbnail(of: saved, maxPixelSize: 90))
        let (red, green, blue) = try #require(colour(of: picture, atFraction: 0.5))
        #expect(!(green > red + 0.2 && green > blue + 0.1), "The old green cover is still shown")
    }

    /// ADR 0010: sync compares what two saves were built from to tell a concurrent save from a later one.
    @Test func everySaveRecordsTheEPUBItWasBuiltFrom() async throws {
        let (store, model, work) = try await library()
        #expect(work.sources[0].derivedFrom == nil, "An import was built from no file in the Library")

        let first = try await model.save(try edited(try await model.openBook(work.id)) { $0.publisher = "Lippincott" })
        #expect(first.work.sources[0].derivedFrom == work.sources[0].fileRef)

        try await model.rename(work.id, to: "The Sign of Four")
        let renamed = try #require(try await store.works(kind: nil).first)
        #expect(renamed.sources[0].derivedFrom == first.work.sources[0].fileRef)
    }

    /// ADR 0010: a conflict copy names the files of the version it keeps, and they stay when the Work moves on from them.
    @Test func aSaveKeepsTheFilesAConflictCopyHolds() async throws {
        let (store, model, work) = try await library()
        var copy = work
        copy.id = UUID()
        try await store.save(copy)

        _ = try await model.save(try edited(try await model.openBook(work.id)) { $0.title = "The Sign of Four" })

        #expect(try await store.isDownloaded(work.sources[0].fileRef))
        #expect(try await store.isDownloaded(try #require(work.book?.cover)))
        #expect(try await model.openBook(copy.id).document.metadata.title == "The Sign of the Four")
    }

    /// The Library lists without a damaged record (#16), so its Work can't say which files it shares: none is removed.
    @Test func aSaveBesideADamagedWorkLandsAndRemovesNoFile() async throws {
        let root = emptyLibraryRoot()
        let store = try LocalLibraryStore(root: root)
        let model = libraryModel(store, root: root)
        await model.importEPUBs([epubFixture("epub3-calibre")])
        let work = try #require(model.works.first)
        var copy = work
        copy.id = UUID()
        try await store.save(copy)
        try Data("{".utf8).write(to: root.appending(path: "works/\(copy.id.uuidString).json"))

        _ = try await model.save(try edited(try await model.openBook(work.id)) { $0.title = "The Sign of Four" })

        #expect(model.works.map(\.title) == ["The Sign of Four"])
        #expect(try await store.isDownloaded(work.sources[0].fileRef))
        #expect(try await store.isDownloaded(try #require(work.book?.cover)))
    }

    /// A conflict copy that shares a file is stamped 1 ms before the version it keeps, so a save of it on a device whose
    /// clock is behind must still land after that version, or the same copy made elsewhere would win over the edit.
    @Test func aSaveWithASlowClockIsMoreThanAMillisecondLater() async throws {
        let (store, model, work) = try await library()

        _ = try await model.save(try edited(try await model.openBook(work.id)) { $0.title = "Later" },
                                 at: work.updatedAt.addingTimeInterval(-3600))

        let saved = try #require(try await store.works(kind: nil).first)
        #expect(saved.updatedAt.timeIntervalSince(work.updatedAt) > 0.0015)
    }

    /// #53: "(conflict copy)" lasts until the copy is next saved, also when the EPUB has no title to take its place.
    @Test func savingACopyOfAnUntitledBookDropsTheSuffix() async throws {
        let (store, model, work) = try await library()
        _ = try await model.save(try edited(try await model.openBook(work.id)) { $0.title = nil })
        var copy = try #require(try await store.works(kind: nil).first)
        copy.title = "Untitled (conflict copy)"
        try await store.save(copy)

        _ = try await model.save(try edited(try await model.openBook(copy.id)) { $0.publisher = "Lippincott" })

        #expect(try await store.works(kind: nil).first?.title == "epub3-calibre")
    }

    /// Saves of one book run one at a time, so the later one opens what the earlier one wrote: neither is lost to the
    /// other, and no file is left that the Work doesn't name.
    @Test func renamesStartedTogetherBothLandAndLeaveNoFileBehind() async throws {
        let root = emptyLibraryRoot()
        let store = try LocalLibraryStore(root: root)
        let model = libraryModel(store, root: root)
        await model.importEPUBs([epubFixture("epub3-calibre")])
        let id = try #require(model.works.first).id

        async let first: Void = model.rename(id, to: "One")
        async let second: Void = model.rename(id, to: "Two")
        try await first
        try await second

        let saved = try #require(try await store.works(kind: nil).first)
        #expect(["One", "Two"].contains(saved.title))
        let epub = try EPUBDocument(contentsOf: try await store.fileURL(for: try #require(saved.sources.first).fileRef))
        #expect(epub.metadata.title == saved.title)
        let files = FileManager.default.enumerator(at: root.appending(path: "files"), includingPropertiesForKeys: [.isRegularFileKey])?
            .compactMap { $0 as? URL }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true } ?? []
        #expect(files.count == 2, "\(files.map(\.lastPathComponent))")
    }

    /// Two books imported into one Library, and a model on it whose saves of the book at `index` wait for the test.
    func twoBooks(holdingThe index: Int) async throws -> (model: LibraryModel, gate: GatedSaveStore, ids: [Work.ID]) {
        let root = emptyLibraryRoot()
        let local = try LocalLibraryStore(root: root)
        let importing = libraryModel(local, root: root)
        await importing.importEPUBs([epubFixture("epub3-calibre"), epubFixture("epub2-reflowable")])
        let ids = try await local.works(kind: nil).sorted { $0.title < $1.title }.map(\.id)
        let gate = GatedSaveStore(local: local, holding: ids[index])
        let model = libraryModel(gate, root: root)
        try await model.reload()
        return (model, gate, ids)
    }

    /// Saves wait only for changes to the same Work: a rename stuck downloading one book never holds up another.
    @Test(.timeLimit(.minutes(1))) func aSaveDoesNotWaitForAChangeToAnotherBook() async throws {
        let (model, gate, ids) = try await twoBooks(holdingThe: 1)
        let renaming = Task { try await model.rename(ids[1], to: "Held") }
        await gate.waitForSave()

        _ = try await model.save(try edited(try await model.openBook(ids[0])) { $0.title = "Not Held" })
        #expect(model.works.contains { $0.id == ids[0] && $0.title == "Not Held" })

        await gate.letSaveFinish()
        try await renaming.value
    }

    /// The editor opens a book once the changes already started on it are written, so it never edits the version
    /// they replace.
    @Test func theEditorOpensWhatAChangeUnderWayWrites() async throws {
        let (model, gate, ids) = try await twoBooks(holdingThe: 0)
        let renaming = Task { try await model.rename(ids[0], to: "Renamed Here") }
        await gate.waitForSave()
        let editor = BookEditor(ids[0], in: model)
        let opening = Task { await editor.open() }
        for _ in 0..<50 where editor.state == .opening { try await Task.sleep(for: .milliseconds(10)) }

        await gate.letSaveFinish()
        try await renaming.value
        await opening.value
        #expect(editor.metadata.title == "Renamed Here")
    }

    /// The file's own name doesn't decide how the Library stores it.
    @Test func anEPUBNamedWithoutItsExtensionIsStoredAsOne() async throws {
        let root = emptyLibraryRoot()
        let store = try LocalLibraryStore(root: root)
        let model = libraryModel(store, root: root)
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID())/The Sign of the Four")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: epubFixture("epub3-calibre"), to: file)
        await model.importEPUBs([file])
        let source = try #require(try await store.works(kind: nil).first?.sources.first)
        #expect(source.fileRef.id.hasSuffix(".epub"), "\(source.fileRef.id)")
    }

    /// The returned book reads the new file, so it can be edited and saved again.
    @Test func aSavedBookCanBeSavedAgain() async throws {
        let (store, model, work) = try await library()
        let first = try await model.save(try edited(try await model.openBook(work.id)) {
            $0.publisher = "Lippincott"
            $0.series?.number = Decimal(string: "1.1")
        })

        _ = try await model.save(try edited(first) { $0.date = "1890-02" })

        let saved = try #require(try await store.works(kind: nil).first)
        let document = try EPUBDocument(contentsOf: try await store.fileURL(for: saved.sources[0].fileRef))
        #expect(document.metadata.publisher == "Lippincott")
        #expect(document.metadata.date == "1890-02")
        #expect(try await store.isDownloaded(first.work.sources[0].fileRef) == false)
    }

    @Test func aLanguageEditUpdatesTheWorksSourceLanguage() async throws {
        let (store, model, work) = try await library()
        #expect(work.sourceLanguage == "en")

        _ = try await model.save(try edited(try await model.openBook(work.id)) { $0.languages = ["fre", "en"] })

        #expect(try await store.works(kind: nil).first?.sourceLanguage == "fr")
    }

    /// Last-writer-wins keeps the later save, and this save removes the files the earlier one named. So it must be the
    /// later one even when another device's clock ran ahead.
    @Test func aSaveIsLaterThanTheVersionItReplacesEvenWithASlowClock() async throws {
        let (store, model, work) = try await library()

        _ = try await model.save(try edited(try await model.openBook(work.id)) { $0.title = "Later" },
                                 at: work.updatedAt.addingTimeInterval(-3600))

        #expect(try #require(try await store.works(kind: nil).first).updatedAt > work.updatedAt)
    }

    @Test func aFailedSaveKeepsTheBookAndLeavesNoNewFiles() async throws {
        let (store, model, work) = try await library()
        try await model.reload()
        let used = model.storageUsed
        let failing = libraryModel(FailingSaveStore(local: store), root: emptyLibraryRoot())
        let book = try edited(try await failing.openBook(work.id)) { $0.title = "Lost" }

        await #expect(throws: BookProblem.notSaved) { try await failing.save(book) }

        try await model.reload()
        #expect(model.works == [work])
        #expect(model.storageUsed == used)
        #expect(try await model.openBook(work.id).document.metadata.title == "The Sign of the Four")
    }

    @Test func aWorkDeletedMeanwhileIsNotSaved() async throws {
        let (store, model, work) = try await library()
        let book = try edited(try await model.openBook(work.id)) { $0.title = "Too Late" }
        try await store.delete(work.id)

        await #expect(throws: BookProblem.deleted) { try await model.save(book) }

        #expect(try await store.works(kind: nil).isEmpty)
        try await model.reload()
        #expect(model.storageUsed == 0)
    }

    /// The synced store drops a save of a Work another device deleted, without an error.
    @Test func aSaveTheStoreDropsIsNotReportedAsSaved() async throws {
        let (store, _, work) = try await library()
        let dropping = DroppingSaveStore(local: store)
        let model = libraryModel(dropping, root: emptyLibraryRoot())
        let book = try edited(try await model.openBook(work.id)) { $0.title = "Dropped" }

        await #expect(throws: BookProblem.deleted) { try await model.save(book) }

        #expect(await dropping.removed.allSatisfy { !work.sources.map(\.fileRef).contains($0) && $0 != work.book?.cover })
        #expect(await dropping.removed.count == 2, "The new EPUB and cover were left behind")
    }

    @Test func aWorkAnotherDeviceChangedIsNotOverwritten() async throws {
        let (store, model, work) = try await library()
        let book = try edited(try await model.openBook(work.id)) { $0.title = "Mine" }
        var theirs = work
        theirs.title = "Theirs"
        theirs.updatedAt = work.updatedAt.addingTimeInterval(60)
        try await store.save(theirs)

        await #expect(throws: BookProblem.changedElsewhere) { try await model.save(book) }

        #expect(try await store.works(kind: nil) == [theirs])
        #expect(try await store.isDownloaded(work.sources[0].fileRef))
    }

    /// Another device's save of the Work, with an EPUB and cover of its own.
    func theirs(of work: Work, in store: LocalLibraryStore, title: String, after seconds: TimeInterval = 60) async throws -> Work {
        var theirs = work
        theirs.title = title
        theirs.updatedAt = work.updatedAt.addingTimeInterval(seconds)
        theirs.sources[0].derivedFrom = work.sources[0].fileRef
        theirs.sources[0].fileRef = try await store.store(file: epubFixture("epub2-reflowable"), kind: .source)
        theirs.book?.cover = try await store.store(file: goldenPage, kind: .cover)
        try await store.save(theirs)
        // As the Library holds it, which keeps dates to the millisecond.
        return try #require(try await store.works(kind: nil).first { $0.id == work.id })
    }

    /// ADR 0010: saving over the version the user was told of keeps it as a conflict copy with files of its own.
    @Test func savingOverANewerVersionKeepsItAsAConflictCopy() async throws {
        let (store, model, work) = try await library()
        let book = try edited(try await model.openBook(work.id)) { $0.title = "Mine" }
        let theirs = try await theirs(of: work, in: store, title: "Theirs")
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let saved = try await model.save(book, replacing: theirs, at: now)

        #expect(saved.work.updatedAt == theirs.updatedAt.addingTimeInterval(0.002), "later than the version it replaces")
        #expect(saved.work.sources[0].derivedFrom == work.sources[0].fileRef)
        let works = try await store.works(kind: nil)
        let copy = try #require(works.first { $0.id == theirs.conflictCopyID })
        #expect(works.count == 2)
        #expect(copy.title == BookFile.conflictCopyName("Theirs"))
        #expect(copy.createdAt == now && copy.updatedAt == theirs.updatedAt)
        #expect(copy.sources[0].fileRef != theirs.sources[0].fileRef && copy.book?.cover != theirs.book?.cover)
        #expect(try Data(contentsOf: try await store.fileURL(for: copy.sources[0].fileRef))
            == Data(contentsOf: epubFixture("epub2-reflowable")))
        #expect(try Data(contentsOf: try await store.fileURL(for: try #require(copy.book?.cover))) == Data(contentsOf: goldenPage))
        for ref in [theirs.sources[0].fileRef, theirs.book!.cover!, work.sources[0].fileRef] {
            #expect(try await store.isDownloaded(ref) == false, "\(ref.id) is left behind")
        }
    }

    /// A sync that noticed the same conflict made the copy already: it isn't made twice.
    @Test func aConflictCopyTheLibraryHasIsNotMadeAgain() async throws {
        let (store, model, work) = try await library()
        let book = try edited(try await model.openBook(work.id)) { $0.title = "Mine" }
        let theirs = try await theirs(of: work, in: store, title: "Theirs")
        let kept = theirs.conflictCopy(id: try #require(theirs.conflictCopyID), title: "Kept", at: Date(), files: [:])
        try await store.save(kept)

        _ = try await model.save(book, replacing: theirs)

        let works = try await store.works(kind: nil)
        #expect(works.count == 2)
        #expect(works.contains(kept))
        #expect(try await store.isDownloaded(theirs.sources[0].fileRef), "the copy the sync kept names this file")
    }

    /// ADR 0010: when the version to keep can't be read, as offline before its EPUB reached iCloud, the copy shares its
    /// files, as a sync's does, so Save still writes the edits.
    @Test func aVersionToKeepThatCantBeReadIsKeptSharingItsFiles() async throws {
        let (store, model, work) = try await library()
        let book = try edited(try await model.openBook(work.id)) { $0.title = "Mine" }
        var theirs = try await theirs(of: work, in: store, title: "Theirs")
        let missing = FileRef("source/\(UUID().uuidString).epub")
        theirs.sources[0].fileRef = missing
        try await store.save(theirs)
        let stored = try #require(try await store.works(kind: nil).first)

        let cover = try #require(stored.book?.cover)
        let covers = try await coverFiles(beside: cover, in: store)
        let saved = try await model.save(book, replacing: stored)
        let works = try await store.works(kind: nil)
        #expect(works.count == 2)
        let copy = try #require(works.first { $0.id != saved.work.id })
        #expect(copy.title == BookFile.conflictCopyName("Theirs"))
        #expect(copy.sources[0].fileRef == missing)
        #expect(copy.book?.cover == stored.book?.cover, "it shares all the version's files, the cover too")
        #expect(copy.updatedAt < saved.work.updatedAt)
        #expect(try await coverFiles(beside: cover, in: store) == covers, "the copy of the cover made before the EPUB was missed is removed")
    }

    /// How many cover files the Library holds beside `cover`.
    func coverFiles(beside cover: FileRef, in store: LocalLibraryStore) async throws -> Int {
        let directory = try await store.fileURL(for: cover).deletingLastPathComponent()
        return try FileManager.default.contentsOfDirectory(atPath: directory.path).count
    }

    /// ADR 0010: when the version to keep can't be downloaded for another reason, Save waits and says why, as sync does.
    @Test func aVersionToKeepThatCantBeDownloadedIsUnavailable() async throws {
        let root = emptyLibraryRoot()
        let local = try LocalLibraryStore(root: root)
        let failing = FailingReadStore(local: local)
        let model = libraryModel(failing, root: root)
        await model.importEPUBs([epubFixture("epub3-calibre")])
        let work = try #require(model.works.first)
        let book = try edited(try await model.openBook(work.id)) { $0.title = "Mine" }
        let stored = try await theirs(of: work, in: local, title: "Theirs")
        await failing.fail(stored.sources[0].fileRef)
        let cover = try #require(stored.book?.cover)
        let covers = try await coverFiles(beside: cover, in: local)

        await #expect(throws: BookProblem.otherVersionUnavailable) { try await model.save(book, replacing: stored) }
        #expect(try await local.works(kind: nil) == [stored])
        #expect(try await coverFiles(beside: cover, in: local) == covers, "the copy of the cover made first is removed")
    }

    /// A version that arrived after the one the user was told of isn't saved over.
    @Test func aVersionAfterTheOneToKeepIsNotSavedOver() async throws {
        let (store, model, work) = try await library()
        let book = try edited(try await model.openBook(work.id)) { $0.title = "Mine" }
        let first = try await theirs(of: work, in: store, title: "First")
        let second = try await theirs(of: first, in: store, title: "Second")

        await #expect(throws: BookProblem.changedElsewhere) { try await model.save(book, replacing: first) }
        #expect(try await store.works(kind: nil) == [second])
    }

    /// #37, Persistence: another device replaced the EPUB and removed the old one, and this device's record still names
    /// the old one until it syncs.
    @Test func aStaleRecordsMissingEPUBIsOpenedAfterASync() async throws {
        let (store, _, work) = try await library()
        let replacement = try await store.store(file: epubFixture("epub2-reflowable"), kind: .source)
        try await store.removeFile(work.sources[0].fileRef)
        let model = libraryModel(store, root: emptyLibraryRoot(), sync: {
            var theirs = work
            theirs.sources[0].fileRef = replacement
            theirs.updatedAt = work.updatedAt.addingTimeInterval(60)
            try await store.save(theirs)
        })

        let book = try await model.openBook(work.id)

        #expect(book.document.metadata.title == "A Study in Scarlet")
        #expect(book.work.sources[0].fileRef == replacement)
    }

    @Test func anEPUBNoDeviceHasIsUnavailable() async throws {
        let (store, model, work) = try await library()
        try await store.removeFile(work.sources[0].fileRef)

        await #expect(throws: BookProblem.fileUnavailable) { try await model.openBook(work.id) }
    }

    @Test func openingAWorkThatIsGoneFails() async throws {
        await #expect(throws: BookProblem.deleted) { try await (try libraryModel()).openBook(UUID()) }
    }

    @Test func everyProblemExplainsItself() {
        let problems: [BookProblem] = [
            .fileUnavailable, .damaged, .deleted, .changedElsewhere, .uniqueIdentifierRemoved, .obfuscatedFontsNeedUUID,
            .invalidCover, .notEditable, .notSaved, .notShared, .otherVersionUnavailable,
        ]
        #expect(Set(problems.map(\.localizedDescription)).count == problems.count)
        for problem in problems { #expect(problem.localizedDescription == problem.explanation) }
    }
}

/// Renaming a book in the Library: the EPUB is the source of truth for its name, so a rename writes it too.
@MainActor @Suite struct BookRenameTests {
    @Test func renamingABookWritesTheEPUBsNameToo() async throws {
        let root = emptyLibraryRoot()
        let store = try LocalLibraryStore(root: root)
        let model = libraryModel(store, root: root)
        await model.importEPUBs([epubFixture("epub3-calibre")])
        let work = try #require(model.works.first)
        let renamedAt = Date(timeIntervalSince1970: 2_000_000_000)

        try await model.rename(work.id, to: "  Sign of Four \n", at: renamedAt)

        let renamed = try #require(try await store.works(kind: nil).first)
        #expect(renamed.title == "Sign of Four")
        #expect(renamed.updatedAt == renamedAt)
        #expect(model.works == [renamed])
        let metadata = try EPUBDocument(contentsOf: try await store.fileURL(for: renamed.sources[0].fileRef)).metadata
        #expect(metadata.title == "Sign of Four")
        #expect(metadata.authors.map(\.name) == ["Arthur Conan Doyle"])
        #expect(renamed.book?.cover != nil)
        #expect(try await store.isDownloaded(work.sources[0].fileRef) == false)
    }

    @Test func renamingABookWithABlankNameChangesNothing() async throws {
        let root = emptyLibraryRoot()
        let model = try libraryModel(root: root)
        await model.importEPUBs([epubFixture("epub3-calibre")])
        let work = try #require(model.works.first)

        try await model.rename(work.id, to: " \n")

        #expect(try await LocalLibraryStore(root: root).works(kind: nil) == [work])
    }

    @Test func aBookWithoutAnEPUBIsStillRenamed() async throws {
        let root = emptyLibraryRoot()
        let store = try LocalLibraryStore(root: root)
        let model = libraryModel(store, root: root)
        let book = Work(kind: .book, title: "Kokoro", readingDirection: .leftToRight, book: BookSummary(authors: ["S"]))
        try await store.save(book)

        try await model.rename(book.id, to: "Heart")

        #expect(try await store.works(kind: nil).first?.title == "Heart")
    }
}

/// A Library that drops every save without an error, as the synced store does for a Work deleted elsewhere: the Work is
/// gone from the next read on.
actor DroppingSaveStore: LibraryStore {
    let local: LocalLibraryStore
    private(set) var removed: [FileRef] = []
    private var dropped = false
    init(local: LocalLibraryStore) { self.local = local }

    func works(kind: WorkKind?) async throws -> [Work] { dropped ? [] : try await local.works(kind: kind) }
    func save(_ work: Work) async throws { dropped = true }
    func delete(_ workID: Work.ID) async throws { try await local.delete(workID) }
    func fileURL(for ref: FileRef) async throws -> URL { try await local.fileURL(for: ref) }
    func isDownloaded(_ ref: FileRef) async throws -> Bool { try await local.isDownloaded(ref) }
    func store(file: URL, kind: FileKind) async throws -> FileRef { try await local.store(file: file, kind: kind) }
    func evictLocalCopy(_ ref: FileRef) async throws { try await local.evictLocalCopy(ref) }
    func removeFile(_ ref: FileRef) async throws {
        removed.append(ref)
        try await local.removeFile(ref)
    }
    nonisolated var syncStatus: AsyncStream<SyncStatus> { local.syncStatus }
}

/// A Library whose reads of some files fail as a download does when iCloud can't be reached.
actor FailingReadStore: LibraryStore {
    let local: LocalLibraryStore
    private var failing: Set<FileRef> = []
    init(local: LocalLibraryStore) { self.local = local }

    func fail(_ ref: FileRef) { failing.insert(ref) }

    func fileURL(for ref: FileRef) async throws -> URL {
        if failing.contains(ref) { throw URLError(.notConnectedToInternet) }
        return try await local.fileURL(for: ref)
    }

    func save(_ work: Work) async throws { try await local.save(work) }
    func works(kind: WorkKind?) async throws -> [Work] { try await local.works(kind: kind) }
    func delete(_ workID: Work.ID) async throws { try await local.delete(workID) }
    func isDownloaded(_ ref: FileRef) async throws -> Bool { try await local.isDownloaded(ref) }
    func store(file: URL, kind: FileKind) async throws -> FileRef { try await local.store(file: file, kind: kind) }
    func evictLocalCopy(_ ref: FileRef) async throws { try await local.evictLocalCopy(ref) }
    func removeFile(_ ref: FileRef) async throws { try await local.removeFile(ref) }
    nonisolated var syncStatus: AsyncStream<SyncStatus> { local.syncStatus }
}
