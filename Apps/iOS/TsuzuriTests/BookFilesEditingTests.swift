import ComicStructure
import ContentEditor
import EPUBCore
import Foundation
import Persistence
import Testing

/// M3.5: the file browser's operations through `BookEditor`, each one undo step, with what refuses them said.
@MainActor @Suite struct BookFilesEditingTests {
    func readingOrder(_ editor: BookEditor) -> [String] {
        editor.files.files(in: .readingOrder).map(\.name)
    }

    func file(_ name: String, in editor: BookEditor) throws -> BookFiles.File {
        try #require(editor.files.groups.lazy.flatMap(\.files).first { $0.name == name })
    }

    @Test func theFilesAreTheOpenBooks() async throws {
        let editor = try await BookEditorTests.open().editor
        #expect(readingOrder(editor) == ["chapter.xhtml"])
        #expect(editor.files.groups.map(\.files.count) == [1, 1, 1, 0, 2])
    }

    @Test func addingAFileIsOneUndoStepAndItIsUnsaved() async throws {
        let editor = try await BookEditorTests.open().editor
        let added = try #require(editor.addFile(after: try file("chapter.xhtml", in: editor)))
        #expect(added.name == "untitled.xhtml")
        #expect(readingOrder(editor) == ["chapter.xhtml", "untitled.xhtml"])
        #expect(editor.fileHasUnsavedChanges(added.path) && editor.canSave)
        editor.undo()
        #expect(readingOrder(editor) == ["chapter.xhtml"])
        #expect(!editor.hasUnsavedChanges)
        editor.redo()
        #expect(readingOrder(editor) == ["chapter.xhtml", "untitled.xhtml"])
    }

    @Test func renamingIsOneUndoStep() async throws {
        let editor = try await BookEditorTests.open().editor
        let renamed = try #require(editor.renameFile(try file("chapter.xhtml", in: editor), to: "opening"))
        #expect(renamed.name == "opening.xhtml")
        #expect(readingOrder(editor) == ["opening.xhtml"])
        editor.undo()
        #expect(readingOrder(editor) == ["chapter.xhtml"])
    }

    @Test(arguments: [("", FileRefusal.nameEmpty), ("a.", .nameEndsWithDot), ("a/b", .nameHasCharacter("/")),
                      ("UNTITLED", .nameTaken), (String(repeating: "x", count: 256), .nameTooLong)])
    func aNameTheBookCantHaveIsRefusedWithWhy(_ name: String, _ refusal: FileRefusal) async throws {
        let editor = try await BookEditorTests.open().editor
        // untitled.xhtml is in the same folder, and names are compared without the case of their letters.
        _ = editor.addFile(after: try file("chapter.xhtml", in: editor))
        #expect(editor.renameFile(try file("chapter.xhtml", in: editor), to: name) == nil)
        #expect(editor.notice == .fileNotChanged(refusal))
        #expect(readingOrder(editor) == ["chapter.xhtml", "untitled.xhtml"])
        editor.undo()
        #expect(readingOrder(editor) == ["chapter.xhtml"], "the refused rename made no step")
    }

    /// Code review #65: each refusal says why in its own words.
    @Test func eachRefusalIsExplainedInItsOwnWords() {
        let refusals: [FileRefusal] = [.nameEmpty, .nameTooLong, .nameEndsWithDot, .nameHasCharacter("/"),
                                       .nameHasCharacter(":"), .nameTaken, .packageBroken(line: 3), .packageBroken(line: 4),
                                       .lastFile, .tableOfContents, .other]
        let explanations = refusals.map { BookProblem.fileNotChanged($0).explanation }
        #expect(Set(explanations).count == refusals.count, "\(explanations)")
        #expect(explanations[3].contains("/") && explanations[6].contains("3"))
    }

    @Test(arguments: [(EPUBError.lastSpineItem, FileRefusal.lastFile), (.navigationDocument, .tableOfContents),
                      (.packageMalformed(line: 7, column: 2), .packageBroken(line: 7)), (.invalidFileName(.taken), .nameTaken),
                      (.saveBlocked([]), .other)])
    func eachRefusalOfTheBookIsToldAsTheFilesRefusal(_ error: EPUBError, _ refusal: FileRefusal) {
        #expect(FileRefusal(error) == refusal)
    }

    /// Code review #65: a book whose reading order holds its table of contents can't have that file deleted.
    @Test func theTableOfContentsCantBeDeleted() async throws {
        var document = try EPUBDocument(contentsOf: epubFixture("epub3-calibre"))
        let opf = String(decoding: try document.contents(of: document.packagePath), as: UTF8.self)
        try document.replaceContents(of: document.packagePath, with: Data(opf.replacingOccurrences(
            of: "<itemref idref=\"chapter\"/>", with: "<itemref idref=\"chapter\"/><itemref idref=\"nav\"/>").utf8))
        let editor = try await BookEditorTests.open(try document.savedToTemporaryFile()).editor
        #expect(readingOrder(editor) == ["chapter.xhtml", "nav.xhtml"])
        #expect(editor.linksBrokenByDeleting(try file("nav.xhtml", in: editor)) == nil)
        #expect(editor.notice == .fileNotChanged(.tableOfContents))
        #expect(!editor.canUndo)
    }

    /// QA #65: spaces around a typed name aren't part of it.
    @Test func spacesAroundANameAreDropped() async throws {
        let editor = try await BookEditorTests.open().editor
        let renamed = try #require(editor.renameFile(try file("chapter.xhtml", in: editor), to: "  notes \n"))
        #expect(renamed.name == "notes.xhtml")
    }

    @Test func movingIsOneUndoStep() async throws {
        let editor = try await BookEditorTests.open().editor
        _ = editor.addFile(after: try file("chapter.xhtml", in: editor))
        editor.moveFile(try file("untitled.xhtml", in: editor), to: 0)
        #expect(readingOrder(editor) == ["untitled.xhtml", "chapter.xhtml"])
        editor.undo()
        #expect(readingOrder(editor) == ["chapter.xhtml", "untitled.xhtml"])
    }

    @Test func deletingSaysHowManyLinksBreakThenIsOneUndoStep() async throws {
        let editor = try await BookEditorTests.open().editor
        let added = try #require(editor.addFile(after: try file("chapter.xhtml", in: editor)))
        #expect(editor.linksBrokenByDeleting(added) == 0)
        #expect(editor.linksBrokenByDeleting(try file("chapter.xhtml", in: editor)) == 0)

        let session = try #require(editor.session)
        let chapter = try #require(session.buffer("OEBPS/chapter.xhtml")?.text)
        session.type(chapter.replacingOccurrences(of: "</body>", with: #"<a href="untitled.xhtml">1</a><a href="untitled.xhtml#a">2</a></body>"#),
                     in: "OEBPS/chapter.xhtml")
        #expect(editor.linksBrokenByDeleting(added) == 2)

        editor.deleteFile(added)
        #expect(readingOrder(editor) == ["chapter.xhtml"])
        editor.undo()
        #expect(readingOrder(editor) == ["chapter.xhtml", "untitled.xhtml"])
    }

    @Test func theLastFileInTheReadingOrderCantBeDeleted() async throws {
        let editor = try await BookEditorTests.open().editor
        #expect(editor.linksBrokenByDeleting(try file("chapter.xhtml", in: editor)) == nil)
        #expect(editor.notice == .fileNotChanged(.lastFile))
    }

    @Test func whileThePackageDocumentIsBrokenFilesCantChange() async throws {
        let editor = try await BookEditorTests.open().editor
        let session = try #require(editor.session)
        session.type("<package>\n<oops", in: "OEBPS/content.opf")
        session.commitTyping()
        #expect(editor.files.packageProblem?.line == 2)
        #expect(editor.addFile(after: try file("chapter.xhtml", in: editor)) == nil)
        #expect(editor.notice == .fileNotChanged(.packageBroken(line: 2)))
    }

    /// Typing can leave a file that isn't well-formed: Save then says which file and line, not that storage ran out.
    @Test func aSaveTheBookBlocksSaysWhereTheMistakeIs() async throws {
        let opened = try await BookEditorTests.open()
        let editor = opened.editor
        editor.openText("OEBPS/chapter.xhtml")
        editor.type("<html>\n<body>\n<p>open", in: "OEBPS/chapter.xhtml")
        await editor.save()
        guard case .saveBlocked(let problem) = editor.notice else {
            Issue.record("\(String(describing: editor.notice))")
            return
        }
        #expect(problem.path == "OEBPS/chapter.xhtml" && problem.line == 3)
        let explanation = BookProblem.saveBlocked(problem).explanation
        #expect(explanation.contains("chapter.xhtml") && explanation.contains("3"), "\(explanation)")
        // QA #65: the parser's message is a sentence of its own.
        #expect(explanation.contains(". Fix it, then save."), "\(explanation)")
        #expect(editor.hasUnsavedChanges)
        #expect(try await opened.work.title == "The Sign of the Four")
    }

    @Test(.timeLimit(.minutes(1))) func filesDontChangeWhileASaveWrites() async throws {
        let root = emptyLibraryRoot()
        let local = try LocalLibraryStore(root: root)
        await libraryModel(local, root: root).importEPUBs([epubFixture("epub3-calibre")])
        let store = GatedSaveStore(local: local)
        let model = libraryModel(store, root: root)
        try await model.reload()
        let editor = BookEditor(try #require(model.works.first).id, in: model)
        await editor.open()
        editor.edit { $0.title = "One" }

        let saving = Task { await editor.save() }
        await store.waitForSave()
        let chapter = try file("chapter.xhtml", in: editor)
        #expect(editor.addFile(after: chapter) == nil && editor.renameFile(chapter, to: "x") == nil)
        editor.moveFile(chapter, to: 0)
        editor.deleteFile(chapter)
        #expect(readingOrder(editor) == ["chapter.xhtml"] && editor.notice == nil)
        await store.letSaveFinish()
        await saving.value
        #expect(!editor.hasUnsavedChanges)
    }

    // MARK: Editors of pushed pages

    /// Code review #65: the Library keeps the editor of each Work a pushed page shows, and drops it with its last page.
    @Test func anEditorStaysWhilePagesOfItsWorkArePushed() async throws {
        let model = try libraryModel()
        let (first, second) = (BookEditor(Work.ID(), in: model), BookEditor(Work.ID(), in: model))
        let editors = BookEditors()
        editors.open(first, pages: 1)
        editors.open(second, pages: 2)
        #expect(editors[first.id] === first && editors[second.id] === second)
        editors.pagesRemain(2)
        #expect(editors[second.id] === second, "one of its pages is left")
        editors.pagesRemain(1)
        #expect(editors[second.id] == nil && editors[first.id] === first)
        editors.open(second, pages: 1)
        #expect(editors[second.id] === second)
        editors.pagesRemain(0)
        #expect(editors[first.id] == nil && editors[second.id] == nil)
    }

    // MARK: Undo in the text

    /// Code review #65: the text's own undo, a shake or a three-finger swipe, is the session's, so a file's text and
    /// the session never disagree about what undo does.
    @Test func theTextsUndoIsTheSessions() async throws {
        let editor = try await BookEditorTests.open().editor
        let undo = editor.textUndoManager
        #expect(!undo.canUndo)
        _ = editor.addFile(after: try file("chapter.xhtml", in: editor))
        #expect(undo.canUndo && !undo.canRedo)
        undo.undo()
        #expect(readingOrder(editor) == ["chapter.xhtml"] && undo.canRedo)
        undo.redo()
        #expect(readingOrder(editor) == ["chapter.xhtml", "untitled.xhtml"])
        #expect(!undo.isUndoRegistrationEnabled, "the text registers no steps of its own")
    }

    // MARK: Vector pictures

    /// Code review #65: an SVG is shown as an image on a page allowed nothing else, so it runs no script and loads nothing.
    @Test func anSVGIsShownOnAPageAllowedNothingElse() throws {
        let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>"#.utf8)
        let html = VectorPicturePage.html(svg, mediaType: "image/svg+xml")
        #expect(html.contains(#"content="default-src 'none'; img-src data:; style-src 'unsafe-inline'""#))
        #expect(html.contains("src=\"data:image/svg+xml;base64,\(svg.base64EncodedString())\""))
        #expect(!html.contains("<script"), "the SVG's markup isn't on the page itself")
    }
}
