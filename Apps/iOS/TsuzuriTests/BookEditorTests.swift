import ComicStructure
import EPUBCore
import Foundation
import ImageIO
import Persistence
import Testing

/// The metadata editor's behavior, through `BookEditor` on a Library holding an imported book.
@MainActor @Suite struct BookEditorTests {
    struct Opened {
        let store: LocalLibraryStore
        let model: LibraryModel
        let editor: BookEditor

        var work: Work {
            get async throws { try #require(try await store.works(kind: nil).first) }
        }

        /// The EPUB the Library holds now.
        var document: EPUBDocument {
            get async throws { try EPUBDocument(contentsOf: try await store.fileURL(for: try await work.sources[0].fileRef)) }
        }
    }

    /// An editor open on the book at `file`.
    static func open(_ file: URL) async throws -> Opened {
        let root = emptyLibraryRoot()
        let store = try LocalLibraryStore(root: root)
        let model = libraryModel(store, root: root)
        await model.importEPUBs([file])
        let editor = BookEditor(try #require(model.works.first).id, in: model)
        await editor.open()
        #expect(editor.state == .editing)
        return Opened(store: store, model: model, editor: editor)
    }

    static func open(_ fixture: String = "epub3-calibre") async throws -> Opened { try await open(epubFixture(fixture)) }

    /// The fixture book saved with `change` made to its metadata, as a new file.
    static func variant(of fixture: String, _ change: (inout BookMetadata) -> Void) throws -> URL {
        try EPUBDocument(contentsOf: epubFixture(fixture)).editing(change).savedToTemporaryFile()
    }

    // MARK: Opening

    @Test func openingShowsTheBooksMetadataAndRemembersItWasOpened() async throws {
        let opened = try await Self.open()

        #expect(opened.editor.metadata.title == "The Sign of the Four")
        #expect(opened.editor.metadata.authors.map(\.name) == ["Arthur Conan Doyle"])
        #expect(!opened.editor.hasUnsavedChanges && !opened.editor.canSave)
        #expect(!opened.editor.canUndo && !opened.editor.canRedo)
        #expect(opened.model.lastOpened[try await opened.work.id] != nil)
    }

    @Test func aBookThatCannotBeOpenedSaysWhy() async throws {
        let editor = BookEditor(UUID(), in: try libraryModel())
        await editor.open()
        #expect(editor.state == .unavailable(.deleted))
    }

    // MARK: Undo and redo

    @Test func undoAndRedoStepThroughEdits() async throws {
        let editor = try await Self.open().editor
        editor.edit { $0.authors.append(.init(name: "John Watson")) }
        editor.edit { $0.authors.swapAt(0, 1) }
        #expect(editor.metadata.authors.map(\.name) == ["John Watson", "Arthur Conan Doyle"])

        editor.undo()
        #expect(editor.metadata.authors.map(\.name) == ["Arthur Conan Doyle", "John Watson"])
        editor.undo()
        #expect(editor.metadata.authors.map(\.name) == ["Arthur Conan Doyle"])
        #expect(!editor.canUndo && !editor.hasUnsavedChanges)

        editor.redo()
        editor.redo()
        #expect(editor.metadata.authors.map(\.name) == ["John Watson", "Arthur Conan Doyle"])
        #expect(!editor.canRedo && editor.hasUnsavedChanges)
    }

    @Test func whatIsTypedInOneFieldIsOneStepUntilTheFieldIsLeft() async throws {
        let editor = try await Self.open().editor
        for title in ["T", "Th", "The"] { editor.edit(typingIn: .title) { $0.title = title } }
        editor.endTyping()
        for title in ["Thei", "Their"] { editor.edit(typingIn: .title) { $0.title = title } }
        editor.edit(typingIn: .publisher) { $0.publisher = "Spencer" }

        editor.undo()
        #expect(editor.metadata.publisher != "Spencer" && editor.metadata.title == "Their")
        editor.undo()
        #expect(editor.metadata.title == "The")
        editor.undo()
        #expect(editor.metadata.title == "The Sign of the Four")
        #expect(!editor.canUndo)
    }

    @Test func anEditAfterAnUndoDropsTheRedo() async throws {
        let editor = try await Self.open().editor
        editor.edit { $0.publisher = "One" }
        editor.undo()
        editor.edit { $0.publisher = "Two" }
        #expect(!editor.canRedo)
        #expect(editor.metadata.publisher == "Two")
    }

    /// Blank entries and spaces that saving drops are not changes, so they never ask to be discarded.
    @Test func whatSavingWouldDropIsNotAnUnsavedChange() async throws {
        let editor = try await Self.open().editor
        editor.edit { $0.authors.append(.init(name: "")) }
        editor.edit(typingIn: .title) { $0.title = "The Sign of the Four " }
        #expect(!editor.hasUnsavedChanges && !editor.canSave)
    }

    @Test(arguments: epubFixtureNames.filter { !$0.hasPrefix("bad-") && !$0.hasPrefix("drm-") })
    func undoingEverythingLeavesNothingToSave(_ fixture: String) async throws {
        let editor = try await Self.open(fixture).editor
        #expect(!editor.hasUnsavedChanges)
        editor.edit { $0.title = "Edited" }
        #expect(editor.hasUnsavedChanges && editor.canSave)
        editor.undo()
        #expect(!editor.hasUnsavedChanges)
    }

    // MARK: Save

    @Test func savingWritesTheEditsAndKeepsUndo() async throws {
        let opened = try await Self.open()
        let editor = opened.editor
        editor.edit { $0.title = "The Sign of Four" }
        await editor.save()

        #expect(editor.notice == nil)
        #expect(!editor.hasUnsavedChanges && !editor.canSave)
        #expect(try await opened.work.title == "The Sign of Four")
        #expect(try await opened.document.metadata.title == "The Sign of Four")

        editor.undo()
        #expect(editor.metadata.title == "The Sign of the Four")
        #expect(editor.hasUnsavedChanges)
        await editor.save()
        #expect(try await opened.document.metadata.title == "The Sign of the Four")
    }

    /// A save puts a new cover's bytes under the old cover's manifest item, so the history must keep the old bytes.
    @Test func aCoverChangeIsUndoneAndRedoneAcrossASave() async throws {
        let opened = try await Self.open()
        let editor = opened.editor
        func savedCover() async throws -> Data {
            let document = try await opened.document
            return try document.data(for: try #require(document.coverItem))
        }
        let oldCover = try await savedCover()
        await editor.setCover(try Data(contentsOf: goldenPage))
        await editor.save()
        let newCover = try await savedCover()
        #expect(newCover != oldCover)

        editor.undo()
        #expect(editor.hasUnsavedChanges)
        #expect(await editor.coverPicture(maxPixelSize: 90).flatMap { colour(of: $0, atFraction: 0.1) }.map { $0.1 > $0.0 + 0.2 } == true,
                "The form does not show the old green cover")
        await editor.save()
        #expect(try await savedCover() == oldCover)

        editor.redo()
        await editor.save()
        #expect(try await savedCover() == newCover)
        #expect(!editor.hasUnsavedChanges)
    }

    /// A photo says where it was taken. The EPUB, which the user shares, must not.
    @Test func aPhotosLocationStaysOutOfTheEPUB() async throws {
        let photo = NSMutableData()
        let picture = try #require(Picture.picture(try Data(contentsOf: goldenPage), maxPixelSize: 200))
        let destination = try #require(CGImageDestinationCreateWithData(photo, "public.jpeg" as CFString, 1, nil))
        let gps = [kCGImagePropertyGPSLatitude: 1.3, kCGImagePropertyGPSLatitudeRef: "N"] as CFDictionary
        CGImageDestinationAddImage(destination, picture, [kCGImagePropertyGPSDictionary: gps] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        func location(_ data: Data) -> Any? {
            let source = CGImageSourceCreateWithData(data as CFData, nil)
            let properties = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any]
            return properties?[kCGImagePropertyGPSDictionary]
        }
        #expect(location(photo as Data) != nil)

        let opened = try await Self.open()
        await opened.editor.setCover(photo as Data)
        await opened.editor.save()

        let document = try await opened.document
        let cover = try document.data(for: try #require(document.coverItem))
        #expect(cover.starts(with: [0xFF, 0xD8]))
        #expect(location(cover) == nil)
    }

    @Test func aCoverChosenInFilesIsReadFromACopy() async throws {
        let editor = try await Self.open().editor
        await editor.setCover(fromFile: goldenPage)
        guard case .image(_, let mediaType)? = editor.metadata.cover else { Issue.record("No new cover"); return }
        #expect(mediaType == "image/jpeg" && editor.notice == nil)

        editor.undo()
        await editor.setCover(fromFile: URL.temporaryDirectory.appending(path: "\(UUID()).png"))
        #expect(editor.notice == .invalidCover && !editor.canUndo)
    }

    /// The form takes no new values while a save writes the old ones, so a cover that is ready then comes after it.
    @Test func aCoverReadyDuringASaveIsKeptAsAnUnsavedChange() async throws {
        let opened = try await Self.open()
        let editor = opened.editor
        editor.edit { $0.publisher = "Spencer" }
        let picture = try Data(contentsOf: goldenPage)
        async let saving: Void = editor.save()
        async let choosing: Void = editor.setCover(picture)
        _ = await (saving, choosing)

        #expect(try await opened.document.metadata.publisher == "Spencer")
        let saved = try await opened.document
        let savedCover = try saved.coverItem.map { try saved.data(for: $0) }
        let original = try EPUBDocument(contentsOf: epubFixture("epub3-calibre"))
        let originalCover = try original.coverItem.map { try original.data(for: $0) }
        let pending: Bool = if case .image? = editor.metadata.cover { true } else { false }
        #expect(pending && editor.hasUnsavedChanges || savedCover != originalCover, "The cover was lost")
    }

    @Test func aPictureThatIsNotOneIsRefusedAndTheCoverStays() async throws {
        let editor = try await Self.open().editor
        let cover = editor.metadata.cover
        await editor.setCover(Data("not a picture".utf8))
        #expect(editor.notice == .invalidCover)
        #expect(editor.metadata.cover == cover && !editor.canUndo)
    }

    @Test func aFailedSaveKeepsTheEditsAndSaysSo() async throws {
        let opened = try await Self.open()
        let work = try await opened.work
        let model = libraryModel(FailingSaveStore(local: opened.store), root: emptyLibraryRoot())
        let editor = BookEditor(work.id, in: model)
        await editor.open()
        editor.edit { $0.title = "Unsaved" }
        await editor.save()

        #expect(editor.notice == .notSaved)
        #expect(editor.metadata.title == "Unsaved")
        #expect(editor.hasUnsavedChanges && editor.canSave && editor.canUndo)
        #expect(try await opened.work == work)
    }

    // MARK: What can't be saved

    @Test func aTitleIsRequired() async throws {
        let editor = try await Self.open().editor
        editor.edit(typingIn: .title) { $0.title = "  " }
        #expect(editor.isTitleBlank && !editor.canSave)
        editor.edit(typingIn: .title) { $0.title = "A" }
        #expect(!editor.isTitleBlank && editor.canSave)
    }

    /// An EPUB has to state a language. One that never did is left for the user to fix or not.
    @Test func theLastLanguageCanBeReplacedButNotRemoved() async throws {
        let editor = try await Self.open("epub2-reflowable").editor
        editor.edit { $0.languages = [] }
        #expect(editor.isMissingLanguage && !editor.canSave)
        editor.edit { $0.languages = ["fr"] }
        #expect(!editor.isMissingLanguage && editor.canSave)

        let without = try await Self.open(try Self.variant(of: "epub2-reflowable") { $0.languages = [] }).editor
        without.edit { $0.publisher = "Ward Lock" }
        #expect(!without.isMissingLanguage && without.canSave)
    }

    /// epub3-reflowable's ISBN is "urn:isbn:9780306406157", beside a UUID.
    @Test func anISBNIsCheckedAsItIsTypedAndKeepsItsForm() async throws {
        let opened = try await Self.open("epub3-reflowable")
        let editor = opened.editor
        let entry = try #require(editor.isbnEntries.first)
        #expect(editor.isbnEntries.count == 1)
        #expect(entry.text == "9780306406157" && entry.check == .valid)

        editor.setISBN("978030640615", at: entry.index)
        #expect(editor.isbnEntries.map(\.check) == [.invalid] && !editor.canSave)
        editor.setISBN("978-0-306-40615-8", at: entry.index)
        #expect(editor.isbnEntries.map(\.check) == [.invalid] && !editor.canSave)
        editor.setISBN(" 0-306-40615-2", at: entry.index)
        #expect(editor.isbnEntries.map(\.check) == [.valid] && editor.canSave)

        await editor.save()
        #expect(try await opened.document.metadata.identifiers.map(\.value)
                == ["urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000001", "urn:isbn:0-306-40615-2"])
    }

    @Test func aBookWithoutAnISBNGainsOne() async throws {
        let opened = try await Self.open("epub3-minimal")
        let editor = opened.editor
        let entry = try #require(editor.isbnEntries.first)
        #expect(entry.text.isEmpty && entry.check == .blank)
        for text in ["9", "97", "9784101010014"] { editor.setISBN(text, at: entry.index) }
        #expect(editor.isbnEntries.map(\.index) == [entry.index], "The field must stay the same one while typing")
        #expect(editor.canSave)

        await editor.save()
        let added = try #require(try await opened.document.metadata.identifiers.last)
        #expect(added.isISBN && added.value == "9784101010014")
    }

    @Test func clearingAnISBNRemovesIt() async throws {
        let opened = try await Self.open("epub3-reflowable")
        let index = try #require(opened.editor.isbnEntries.first).index
        opened.editor.setISBN("", at: index)
        #expect(opened.editor.isbnEntries.map(\.check) == [.blank])
        #expect(opened.editor.canSave)

        await opened.editor.save()
        #expect(try await opened.document.metadata.identifiers.allSatisfy { !$0.isISBN })
    }

    /// An ISBN that was wrong in the EPUB already is pointed out, but doesn't stop the user saving something else.
    @Test func anISBNThatWasAlreadyWrongDoesNotBlockOtherEdits() async throws {
        let file = try Self.variant(of: "epub3-minimal") { $0.identifiers.append(.init(value: "9780306406158", scheme: "ISBN")) }
        let editor = try await Self.open(file).editor
        #expect(editor.isbnEntries.map(\.check) == [.invalid])
        editor.edit { $0.publisher = "Iwanami" }
        #expect(editor.canSave)
    }

    @Test func theUniqueIdentifierCanChangeButNotGo() async throws {
        let file = try Self.variant(of: "epub3-font-obfuscation") {
            $0.identifiers[0] = .init(value: "9780306406157", scheme: "ISBN")
        }
        let opened = try await Self.open(file)
        let editor = opened.editor
        let index = try #require(editor.isbnEntries.first).index

        editor.setISBN("", at: index)
        #expect(editor.refusal == .uniqueIdentifierRemoved && !editor.canSave)
        editor.setISBN("9781861972712", at: index)
        #expect(editor.refusal == nil && editor.canSave)

        // The book's fonts are keyed by that ISBN, so saving it re-keys them.
        func font() async throws -> Data {
            let document = try await opened.document
            return try document.data(for: try #require(document.manifest.first { $0.mediaType.contains("font") }))
        }
        let before = try await font()
        await editor.save()
        let after = try await font()
        #expect(before != after && before.dropFirst(1040) == after.dropFirst(1040))
        #expect(try await opened.document.metadata.identifiers.map(\.value) == ["9781861972712"])
    }

    /// Whatever the editor lets a user do to an Adobe-obfuscated book's ISBNs, the UUID its fonts need stays.
    @Test func noISBNEditCostsAnAdobeObfuscatedBookItsOnlyUUID() async throws {
        let file = try Self.variant(of: "epub2-adobe-font-obfuscation") {
            $0.identifiers += [.init(value: "9780306406157", scheme: "ISBN"), .init(value: "0-306-40615-2", scheme: "ISBN")]
        }
        for texts in [["", ""], ["9781861972712", "9784101010014"], ["", "9781861972712"], ["9781861972712", ""]] {
            let opened = try await Self.open(file)
            let entries = opened.editor.isbnEntries
            #expect(entries.count == 2)
            for (entry, text) in zip(entries, texts) { opened.editor.setISBN(text, at: entry.index) }
            #expect(opened.editor.refusal == nil && opened.editor.canSave, "\(texts)")
            await opened.editor.save()
            #expect(opened.editor.notice == nil)
            #expect(try await opened.document.metadata.identifiers.first?.value == "urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000016")
        }
    }

    /// The one way in: an EPUB that mislabels that UUID as its ISBN, so the form shows it. The refusal is explained.
    @Test func replacingAUUIDMislabelledAsTheISBNIsRefusedWithAnExplanation() async throws {
        let file = try Self.variant(of: "epub2-adobe-font-obfuscation") { $0.identifiers[0].scheme = "ISBN" }
        let editor = try await Self.open(file).editor
        let entry = try #require(editor.isbnEntries.first)
        editor.setISBN("9780306406157", at: entry.index)
        #expect(editor.refusal == .obfuscatedFontsNeedUUID && !editor.canSave)
        editor.undo()
        #expect(editor.refusal == nil)
    }

    @Test func aSeriesNumberTakesDecimals() {
        #expect(["2", "2.5", "2,5", "-1", ".", "", "２．５"].allSatisfy(SeriesNumber.isTypable))
        #expect(["2.5.1", "two", "1 2", "2-"].allSatisfy { !SeriesNumber.isTypable($0) })
        #expect(SeriesNumber.value("2.5") == Decimal(string: "2.5"))
        #expect(SeriesNumber.value("2,5") == Decimal(string: "2.5"))
        #expect(SeriesNumber.value("２．５") == Decimal(string: "2.5"))
        #expect(SeriesNumber.value("2.") == 2 && SeriesNumber.value(".") == nil && SeriesNumber.value("") == nil)
        #expect(SeriesNumber.text(Decimal(string: "1234.125"), locale: Locale(identifier: "en_US")) == "1234.125")
        #expect(SeriesNumber.text(Decimal(string: "2.5"), locale: Locale(identifier: "fr_FR")) == "2,5")
        #expect(SeriesNumber.text(1) == "1" && SeriesNumber.text(nil) == "")
    }

    /// epub3-calibre's number is 2.5. What isn't a number stays in the field, pointed out, and is never saved.
    @Test func aSeriesNumberIsCheckedAsItIsTyped() async throws {
        let opened = try await Self.open()
        let editor = opened.editor
        #expect(editor.seriesNumberText == SeriesNumber.text(Decimal(string: "2.5")) && !editor.isSeriesNumberInvalid)

        editor.setSeriesNumber("4.")
        #expect(editor.seriesNumberText == "4." && editor.metadata.series?.number == 4 && editor.canSave)
        editor.setSeriesNumber("4.5.1")
        #expect(editor.seriesNumberText == "4.5.1" && editor.isSeriesNumberInvalid && !editor.canSave)
        #expect(editor.hasUnsavedChanges)
        editor.undo()
        #expect(editor.seriesNumberText == SeriesNumber.text(Decimal(string: "2.5")) && !editor.isSeriesNumberInvalid)

        editor.setSeriesNumber("abc")
        editor.edit { $0.publisher = "Spencer" }
        #expect(editor.seriesNumberText == "abc" && !editor.canSave)
        editor.setSeriesNumber("4")
        await editor.save()
        #expect(editor.seriesNumberText == "4" && editor.notice == nil)
        #expect(try await opened.document.metadata.series?.number == 4)
    }

    @Test(arguments: ["-", ".", ",", "-.", "abc", "4abc"])
    func textWithoutANumberIsNeverSavedAsNone(_ text: String) async throws {
        let editor = try await Self.open().editor
        editor.setSeriesNumber(text)
        #expect(editor.isSeriesNumberInvalid && !editor.canSave && editor.hasUnsavedChanges)
        editor.setSeriesNumber("")
        #expect(!editor.isSeriesNumberInvalid && editor.canSave)
    }

    /// In a series without a number the text alone is the edit.
    @Test func textThatIsNotANumberIsAnEditToUndoAndToKeep() async throws {
        let file = try Self.variant(of: "epub3-minimal") { $0.series = .init(name: "Tales") }
        let editor = try await Self.open(file).editor
        editor.setSeriesNumber("abc")
        #expect(editor.hasUnsavedChanges && editor.canUndo)
        editor.edit(typingIn: .publisher) { $0.publisher = "Pub" }
        editor.undo()
        #expect(editor.seriesNumberText == "abc" && editor.canUndo)
        editor.undo()
        #expect(editor.seriesNumberText.isEmpty && !editor.hasUnsavedChanges && !editor.canUndo)
        editor.redo()
        #expect(editor.seriesNumberText == "abc" && editor.isSeriesNumberInvalid && !editor.canSave)
    }

    @Test func aSeriesNumberThatIsNotOneGoesWithTheSeries() async throws {
        let editor = try await Self.open().editor
        editor.setSeriesNumber("abc")
        editor.edit(typingIn: .seriesName) { $0.series = nil }
        #expect(!editor.isSeriesNumberInvalid && editor.seriesNumberText.isEmpty && editor.canSave)
    }

    // MARK: Sync replacing the open book

    /// Another device's save of the Work: a new EPUB in place of the old one, and a later record naming it.
    func replace(_ opened: Opened, _ change: (inout BookMetadata) -> Void) async throws {
        let work = try await opened.work
        let document = try await opened.document.editing(change)
        let file = try document.savedToTemporaryFile()
        var theirs = work
        theirs.sources[0].fileRef = try await opened.store.store(file: file, kind: .source)
        theirs.title = document.metadata.title ?? ""
        theirs.updatedAt = work.updatedAt.addingTimeInterval(60)
        try await opened.store.save(theirs)
        try await opened.store.removeFile(work.sources[0].fileRef)
    }

    @Test func withoutUnsavedEditsTheNewVersionIsShownAndUndoIsCleared() async throws {
        let opened = try await Self.open()
        let editor = opened.editor
        editor.edit { $0.publisher = "Here" }
        await editor.save()
        #expect(editor.canUndo)
        try await replace(opened) { $0.title = "Theirs" }

        try await opened.model.reload()
        await editor.libraryChanged()

        #expect(editor.metadata.title == "Theirs")
        #expect(!editor.canUndo && !editor.canRedo && !editor.hasUnsavedChanges)
        #expect(editor.notice == nil)
    }

    /// The new cover's bytes take the old one's place in the EPUB, so its manifest item alone doesn't tell them apart.
    @Test func aCoverChangedElsewhereIsShown() async throws {
        let opened = try await Self.open()
        let editor = opened.editor
        let before = editor.coverSource
        let cover = try #require(Picture.jpeg(try Data(contentsOf: goldenPage), maxPixelSize: 200))
        try await replace(opened) { $0.cover = .image(cover, mediaType: "image/jpeg") }

        try await opened.model.reload()
        await editor.libraryChanged()

        #expect(editor.metadata.cover == before.cover)
        #expect(editor.coverSource != before)
        let picture = try #require(await editor.coverPicture(maxPixelSize: 90))
        let (red, green, blue) = try #require(colour(of: picture, atFraction: 0.1))
        #expect(!(green > red + 0.2 && green > blue + 0.1), "The old green cover is still shown")
    }

    /// The other device's version wins: the form shows it, and the unsaved edits go with a notice saying so.
    @Test func aNewVersionReplacesUnsavedEditsAndSaysSo() async throws {
        let opened = try await Self.open()
        let editor = opened.editor
        editor.edit { $0.title = "Mine" }
        editor.setSeriesNumber("abc")
        try await replace(opened) {
            $0.title = "Theirs"
            $0.publisher = "Their Publisher"
        }

        try await opened.model.reload()
        await editor.libraryChanged()

        #expect(editor.notice == .changedElsewhere)
        #expect(editor.metadata.title == "Theirs" && editor.metadata.publisher == "Their Publisher")
        #expect(editor.seriesNumberText == SeriesNumber.text(Decimal(string: "2.5")))
        #expect(!editor.hasUnsavedChanges && !editor.canSave && !editor.canUndo && !editor.canRedo)
    }

    /// A book open in the editor on a Library whose file reads the test can hold, and a way to save another device's
    /// version of it.
    struct GatedBook {
        let editor: BookEditor
        let gate: GatedReadStore
        let local: LocalLibraryStore
        let model: LibraryModel

        /// Another device's version with this title, leaving the files of earlier ones in place. With `missingFile`
        /// it points at an EPUB that isn't in the Library.
        func theirs(_ title: String, missingFile: Bool = false) async throws {
            var work = try #require(try await local.works(kind: nil).first)
            if missingFile {
                work.sources[0].fileRef = FileRef("missing")
            } else {
                let file = try EPUBDocument(contentsOf: try await local.fileURL(for: work.sources[0].fileRef))
                    .editing { $0.title = title }.savedToTemporaryFile()
                work.sources[0].fileRef = try await local.store(file: file, kind: .source)
            }
            work.title = title
            work.updatedAt = work.updatedAt.addingTimeInterval(60)
            try await local.save(work)
            try await model.reload()
        }

        /// Starts bringing in the Library's version, and returns once its file read is being held.
        func reloadHeld() async -> Task<Void, Never> {
            await gate.holdNextRead()
            let reload = Task { await editor.libraryChanged() }
            await gate.waitForHeldRead()
            return reload
        }
    }

    func gatedBook() async throws -> GatedBook {
        let root = emptyLibraryRoot()
        let local = try LocalLibraryStore(root: root)
        await libraryModel(local, root: root).importEPUBs([epubFixture("epub3-calibre")])
        let gate = GatedReadStore(local: local)
        let model = libraryModel(gate, root: root)
        try await model.reload()
        let editor = BookEditor(try #require(model.works.first).id, in: model)
        await editor.open()
        return GatedBook(editor: editor, gate: gate, local: local, model: model)
    }

    /// A version that lands while the editor is still reading the one before isn't missed.
    @Test(.timeLimit(.minutes(1))) func aVersionThatLandsDuringAReloadIsShownToo() async throws {
        let book = try await gatedBook()
        try await book.theirs("First")
        let reload = await book.reloadHeld()
        try await book.theirs("Second")
        await book.editor.libraryChanged()
        await book.gate.letReadFinish()
        await reload.value
        #expect(book.editor.metadata.title == "Second")
    }

    /// A change to the Library during a reload that leaves this book as it is doesn't make the editor read it again.
    @Test(.timeLimit(.minutes(1))) func aChangeDuringAReloadThatLeavesTheBookAsItIsReadsItOnce() async throws {
        let book = try await gatedBook()
        try await book.theirs("First")
        let reload = await book.reloadHeld()
        let reads = await book.gate.reads
        await book.editor.libraryChanged()
        await book.gate.letReadFinish()
        await reload.value
        #expect(await book.gate.reads == reads)
        #expect(book.editor.metadata.title == "First")
    }

    /// Edits the first version a reload brings in discarded are reported, also when a second version follows it.
    @Test(.timeLimit(.minutes(1))) func discardedEditsAreReportedWhenASecondVersionFollows() async throws {
        let book = try await gatedBook()
        book.editor.edit { $0.title = "Mine" }
        try await book.theirs("First")
        let reload = await book.reloadHeld()
        try await book.theirs("Second")
        await book.editor.libraryChanged()
        await book.gate.letReadFinish()
        await reload.value
        #expect(book.editor.metadata.title == "Second")
        #expect(book.editor.notice == .changedElsewhere)
    }

    /// Edits are reported discarded as soon as they are, not once the versions after them are in.
    @Test(.timeLimit(.minutes(1))) func discardedEditsAreReportedBeforeTheNextVersionIsRead() async throws {
        let book = try await gatedBook()
        book.editor.edit { $0.title = "Mine" }
        try await book.theirs("First")
        let reload = await book.reloadHeld()
        try await book.theirs("Second")
        await book.editor.libraryChanged()
        await book.gate.holdNextRead()
        await book.gate.letReadFinish()
        await book.gate.waitForHeldRead()
        #expect(book.editor.metadata.title == "First")
        #expect(book.editor.notice == .changedElsewhere)
        await book.gate.letReadFinish()
        await reload.value
    }

    /// Starts a reload that discards the edits, brings in a version, and then holds reading a version whose EPUB isn't
    /// in the Library.
    func reloadHeldBeforeAnUnreadableVersion(of book: GatedBook) async throws -> Task<Void, Never> {
        book.editor.edit { $0.title = "Mine" }
        try await book.theirs("First")
        let reload = await book.reloadHeld()
        try await book.theirs("Broken", missingFile: true)
        await book.editor.libraryChanged()
        await book.gate.holdNextRead()
        await book.gate.letReadFinish()
        await book.gate.waitForHeldRead()
        return reload
    }

    /// Edits made after the user saw that a reload discarded others aren't reported as discarded when the next version
    /// can't be read: they are still on screen, so the user is told why that version isn't.
    @Test(.timeLimit(.minutes(1))) func editsMadeDuringAReloadAreNotReportedDiscarded() async throws {
        let book = try await gatedBook()
        let reload = try await reloadHeldBeforeAnUnreadableVersion(of: book)
        book.editor.notice = nil
        book.editor.edit { $0.title = "Again" }
        await book.gate.letReadFinish()
        await reload.value
        #expect(book.editor.metadata.title == "Again")
        #expect(book.editor.notice == .fileUnavailable)
    }

    /// A discard notice the user hasn't seen yet stays, even when an edit that finished late, such as a cover, lands
    /// under it before the next version fails to read.
    @Test(.timeLimit(.minutes(1))) func anUnseenDiscardNoticeIsNotReplaced() async throws {
        let book = try await gatedBook()
        let reload = try await reloadHeldBeforeAnUnreadableVersion(of: book)
        book.editor.edit { $0.title = "Again" }
        await book.gate.letReadFinish()
        await reload.value
        #expect(book.editor.notice == .changedElsewhere)
    }

    /// A discard notice the user hasn't seen yet stays when a later reload can't read the version after it.
    @Test(.timeLimit(.minutes(1))) func anUnseenDiscardNoticeOutlastsTheNextReload() async throws {
        let book = try await gatedBook()
        book.editor.edit { $0.title = "Mine" }
        try await book.theirs("First")
        await book.editor.libraryChanged()
        #expect(book.editor.notice == .changedElsewhere)
        try await book.theirs("Broken", missingFile: true)
        await book.editor.libraryChanged()
        #expect(book.editor.notice == .changedElsewhere)
    }

    /// A discard notice the user hasn't seen yet stays when the book is then deleted; the next Save says it was.
    @Test(.timeLimit(.minutes(1))) func anUnseenDiscardNoticeOutlastsADeletion() async throws {
        let book = try await gatedBook()
        book.editor.edit { $0.title = "Mine" }
        try await book.theirs("First")
        await book.editor.libraryChanged()
        try await book.local.delete(try #require(book.model.works.first).id)
        try await book.model.reload()
        await book.editor.libraryChanged()
        #expect(book.editor.notice == .changedElsewhere)
    }

    /// Edits a reload discarded are still reported when bringing in a version after it fails.
    @Test(.timeLimit(.minutes(1))) func discardedEditsAreReportedWhenTheNextVersionCantBeRead() async throws {
        let book = try await gatedBook()
        book.editor.edit { $0.title = "Mine" }
        try await book.theirs("First")
        let reload = await book.reloadHeld()
        try await book.theirs("Broken", missingFile: true)
        await book.editor.libraryChanged()
        await book.gate.letReadFinish()
        await reload.value
        #expect(book.editor.metadata.title == "First")
        #expect(book.editor.notice == .changedElsewhere)
    }

    /// The other device's version arrives before the Library screen has heard of it.
    @Test func savingOverAVersionNotYetSeenShowsItAndSavesNothing() async throws {
        let opened = try await Self.open()
        let editor = opened.editor
        editor.edit { $0.title = "Mine" }
        try await replace(opened) { $0.publisher = "Their Publisher" }

        await editor.save()
        #expect(editor.notice == .changedElsewhere)
        #expect(try await opened.work.title == "The Sign of the Four", "Nothing is saved over a version the user hasn't seen")
        #expect(editor.metadata.title == "The Sign of the Four" && editor.metadata.publisher == "Their Publisher")
        #expect(!editor.hasUnsavedChanges)
    }

    @Test func aWorkDeletedElsewhereKeepsTheEditsAndNeverClaimsToSave() async throws {
        let opened = try await Self.open()
        let editor = opened.editor
        editor.edit { $0.title = "Mine" }
        try await opened.store.delete(try await opened.work.id)

        try await opened.model.reload()
        await editor.libraryChanged()
        #expect(editor.notice == .deleted)
        #expect(editor.metadata.title == "Mine" && editor.hasUnsavedChanges)

        editor.notice = nil
        await editor.save()
        #expect(editor.notice == .deleted)
        #expect(editor.metadata.title == "Mine" && editor.hasUnsavedChanges)
        #expect(try await opened.store.works(kind: nil).isEmpty)
    }
}
