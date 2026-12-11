import ComicStructure
import EPUBCore
import Foundation
import Persistence
import Testing

/// Sharing a book Work: a temporary copy of its saved EPUB, named from its title.
@MainActor @Suite struct BookShareTests {
    @Test func theCopyIsTheSavedEPUBNamedFromItsTitle() async throws {
        let (store, model, work) = try await BookSaveTests().library()

        let copy = try await model.shareCopy(of: work.id)

        #expect(copy.lastPathComponent == "The Sign of the Four.epub")
        let saved = try await store.fileURL(for: try #require(work.sources.first).fileRef)
        #expect(try Data(contentsOf: copy) == Data(contentsOf: saved))
        #expect(copy.path(percentEncoded: false).hasPrefix(URL.temporaryDirectory.path(percentEncoded: false)), "Not a temporary copy")
    }

    @Test func aCopyAfterASaveIsTheSavedVersion() async throws {
        let (_, model, work) = try await BookSaveTests().library()
        let book = try BookSaveTests().edited(try await model.openBook(work.id)) { $0.title = "The Sign of Four" }
        _ = try await model.save(book)

        let copy = try await model.shareCopy(of: work.id)

        #expect(copy.lastPathComponent == "The Sign of Four.epub")
        #expect(try EPUBDocument(contentsOf: copy).metadata.title == "The Sign of Four")
    }

    @Test func eachCopyIsItsOwn() async throws {
        let (_, model, work) = try await BookSaveTests().library()

        let first = try await model.shareCopy(of: work.id)
        let second = try await model.shareCopy(of: work.id)

        #expect(first != second, "A second share would overwrite a copy another app may still be reading")
        #expect(FileManager.default.fileExists(atPath: first.path(percentEncoded: false)))
    }

    @Test func aDeletedWorkCannotBeShared() async throws {
        let (_, model, work) = try await BookSaveTests().library()
        try await model.delete(work.id)

        await #expect(throws: BookProblem.deleted) { try await model.shareCopy(of: work.id) }
    }

    // MARK: From the editor

    @Test func theEditorSharesTheSavedEPUB() async throws {
        let editor = try await BookEditorTests.open().editor

        let copy = try #require(await editor.shareCopy())

        #expect(try EPUBDocument(contentsOf: copy).metadata.title == "The Sign of the Four")
        #expect(editor.notice == nil)
    }

    @Test func unsavedEditsAreNotSharedUntilSaved() async throws {
        let editor = try await BookEditorTests.open().editor
        editor.edit { $0.title = "The Sign of Four" }

        #expect(await editor.shareCopy() == nil, "A share now would send the file without the edits")

        let copy = try #require(await editor.saveAndShareCopy())
        #expect(!editor.hasUnsavedChanges)
        #expect(copy.lastPathComponent == "The Sign of Four.epub")
        #expect(try EPUBDocument(contentsOf: copy).metadata.title == "The Sign of Four")
    }

    @Test func editsThatCannotBeSavedAreNotShared() async throws {
        let editor = try await BookEditorTests.open().editor
        editor.edit { $0.title = "  " }

        #expect(await editor.saveAndShareCopy() == nil)
        #expect(editor.hasUnsavedChanges)
    }

    @Test func aWorkDeletedElsewhereSaysSoInsteadOfSharing() async throws {
        let opened = try await BookEditorTests.open()
        try await opened.model.delete(try await opened.work.id)

        #expect(await opened.editor.shareCopy() == nil)
        #expect(opened.editor.notice == .deleted)
    }

    @Test(arguments: [
        ("The Sign of the Four", "The Sign of the Four.epub"),
        ("AC/DC: Live", "AC-DC- Live.epub"),
        ("  Spaced  \n out ", "Spaced out.epub"),
        (".hidden", "hidden.epub"),
        ("", "Untitled.epub"),
        ("///", "Untitled.epub"),
        ("こころ", "こころ.epub"),
    ])
    func theFileNameIsTheTitleAsAFileCanHaveIt(_ title: String, _ name: String) {
        #expect(BookShare.fileName(forTitle: title) == name)
    }

    @Test func aLongTitleIsCutToAFileNameTheSystemTakes() {
        let name = BookShare.fileName(forTitle: String(repeating: "あ", count: 300))
        #expect(name.hasSuffix(".epub"))
        #expect(name.utf8.count <= 255)
    }
}
