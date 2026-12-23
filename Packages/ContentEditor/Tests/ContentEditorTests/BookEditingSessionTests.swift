import ComicStructure
import ContentEditor
import EPUBCore
import Foundation
import Testing

/// specs: the book editing session (#64), one per open book.
@MainActor @Suite struct BookEditingSessionTests {
    @Test func metadataARenameTypingAndAnOPFEditUndoAndRedoInOrder() throws {
        let session = BookEditingSession(try Fixture.open())
        let opened = session.document

        session.edit(typingIn: .title) { $0.metadata.title = "Rashōmon" }
        session.endTyping()
        let chapter = try #require(session.document.spine.items.first)
        try session.change { try $0.renameSpineItem(chapter, to: "one") }
        let renamed = "OEBPS/one.xhtml"
        let typed = try #require(session.text(of: renamed)).replacing("<body>", with: "<body><p>typed</p>")
        session.type(typed, in: renamed)
        session.commitTyping()
        let opf = try #require(session.text(of: Fixture.package))
        session.type(opf.replacing("<dc:language>ja</dc:language>", with: "<dc:language>en</dc:language>"),
                     in: Fixture.package)
        session.commitTyping()

        #expect(session.document.metadata.languages == ["en"])
        #expect(session.metadata.languages == ["en"], "the form shows what the package now says")
        #expect(session.metadata.title == "Rashōmon")

        session.undo()
        #expect(session.document.metadata.languages == ["ja"])
        #expect(try session.bytes(of: renamed) == Data(typed.utf8))
        session.undo()
        #expect(try String(decoding: session.bytes(of: renamed), as: UTF8.self) != typed)
        #expect(session.document.entries.contains(renamed))
        session.undo()
        #expect(session.document.entries.contains(Fixture.chapter))
        #expect(!session.document.entries.contains(renamed))
        #expect(session.metadata.title == "Rashōmon")
        session.undo()
        #expect(session.metadata.title == opened.metadata.title)
        #expect(!session.canUndo)
        #expect(!session.hasUnsavedChanges)

        session.redo()
        #expect(session.metadata.title == "Rashōmon")
        session.redo()
        #expect(session.document.entries.contains(renamed))
        session.redo()
        #expect(try session.bytes(of: renamed) == Data(typed.utf8))
        session.redo()
        #expect(session.metadata.languages == ["en"])
        #expect(!session.canRedo)
    }

    /// Review #68: the text's cursor follows an undo and a redo, not a change made in the book since.
    @Test func onlyAnUndoOrARedoIsFromOne() throws {
        let session = BookEditingSession(try Fixture.open())
        #expect(!session.isFromUndoOrRedo)
        session.type("body {}", in: Fixture.chapter)
        session.undo()
        #expect(session.isFromUndoOrRedo)
        session.redo()
        #expect(session.isFromUndoOrRedo)
        let chapter = try #require(session.document.spine.items.first)
        try session.change { try $0.renameSpineItem(chapter, to: "one") }
        #expect(!session.isFromUndoOrRedo)
        session.undo()
        session.edit { $0.metadata.title = "Rashōmon" }
        #expect(!session.isFromUndoOrRedo)
    }

    /// QA #68: a file open since after a step stays open as that step is undone or redone.
    @Test func undoingAStepFromBeforeAFileWasOpenedLeavesItOpen() throws {
        let session = BookEditingSession(try Fixture.open())
        session.type("body {}", in: Fixture.chapter)
        session.commitTyping()
        let nav = try #require(session.text(of: Fixture.nav))
        session.undo()
        #expect(session.isOpen(Fixture.nav) && session.text(of: Fixture.nav) == nav)
        session.redo()
        #expect(session.isOpen(Fixture.nav) && session.text(of: Fixture.chapter) == "body {}")
    }

    @Test func typingInOneFieldIsOneStepUntilTypingEnds() {
        let session = BookEditingSession(try! Fixture.open())
        for title in ["R", "Ra", "Ras"] { session.edit(typingIn: .title) { $0.metadata.title = title } }
        session.endTyping()
        session.edit(typingIn: .title) { $0.metadata.title = "Rash" }
        session.undo()
        #expect(session.metadata.title == "Ras")
        session.undo()
        #expect(session.metadata.title == "羅生門")
    }

    /// QA #64: typing in a field after a file operation is a step of its own, not part of the one before it.
    @Test func fieldTypingAfterAFileOperationIsItsOwnStep() throws {
        let session = BookEditingSession(try Fixture.open())
        session.edit(typingIn: .title) { $0.metadata.title = "abc" }
        let item = try #require(session.document.spine.items.first)
        try session.change { _ = try $0.addSpineItem(after: item) }
        #expect(!session.isTypingInAField)
        session.edit(typingIn: .title) { $0.metadata.title = "abcd" }
        session.undo()
        #expect(session.metadata.title == "abc")
        #expect(session.document.spine.items.count == 2, "the added file stays")
    }

    @Test func typingUndoIsPerFileAndSurvivesSwitchingFiles() throws {
        let session = BookEditingSession(try Fixture.open())
        let chapter = try #require(session.text(of: Fixture.chapter))
        let style = try #require(session.text(of: Fixture.style))
        session.type(chapter + "<!-- a -->", in: Fixture.chapter)
        session.commitTyping()
        session.type(style + "/* b */", in: Fixture.style)
        session.commitTyping()
        session.type(chapter + "<!-- a --><!-- c -->", in: Fixture.chapter)
        session.commitTyping()

        // Back in the style sheet, its own typing undoes; the chapter's typing since doesn't.
        #expect(session.canUndoTyping(in: Fixture.style))
        _ = session.undoTyping(in: Fixture.style)
        #expect(session.text(of: Fixture.style) == style)
        #expect(session.text(of: Fixture.chapter) == chapter + "<!-- a --><!-- c -->")
        #expect(!session.canUndoTyping(in: Fixture.style))

        _ = session.undoTyping(in: Fixture.chapter)
        #expect(session.text(of: Fixture.chapter) == chapter + "<!-- a -->")
        _ = session.redoTyping(in: Fixture.chapter)
        #expect(session.text(of: Fixture.chapter) == chapter + "<!-- a --><!-- c -->")

        // A typing undo is a step of the book too.
        session.undo()
        #expect(session.text(of: Fixture.chapter) == chapter + "<!-- a -->")
        session.undo()
        #expect(session.text(of: Fixture.style) == style)
        session.undo()
        #expect(session.text(of: Fixture.style) == style + "/* b */")
    }

    @Test func typingNotYetCommittedUndoesWithoutAStep() throws {
        let session = BookEditingSession(try Fixture.open())
        let chapter = try #require(session.text(of: Fixture.chapter))
        session.type(chapter + "x", in: Fixture.chapter)
        #expect(session.canUndoTyping(in: Fixture.chapter))
        #expect(session.hasUnsavedChanges)
        _ = session.undoTyping(in: Fixture.chapter)
        #expect(session.text(of: Fixture.chapter) == chapter)
        #expect(!session.canUndo)
        #expect(!session.hasUnsavedChanges)
    }

    @Test func typingCommitsWhenItHasPausedFor300Milliseconds() async throws {
        let pause = ManualPause()
        let session = BookEditingSession(try Fixture.open(), pause: pause)
        let chapter = try #require(session.text(of: Fixture.chapter))
        session.type(chapter + "a", in: Fixture.chapter)
        session.type(chapter + "ab", in: Fixture.chapter)
        #expect(try session.bytes(of: Fixture.chapter) == Data(chapter.utf8), "nothing is committed while typing goes on")
        #expect(session.hasUncommittedText)
        pause.end()
        #expect(!pause.durations.isEmpty)
        #expect(pause.durations.allSatisfy { $0 == .milliseconds(300) })
        #expect(try session.bytes(of: Fixture.chapter) == Data((chapter + "ab").utf8))
        #expect(!session.hasUncommittedText)
        session.undo()
        #expect(session.text(of: Fixture.chapter) == chapter, "two keystrokes in one pause are one step")
    }

    /// QA #64: on the real clock too, including a pause that ends after a commit cancelled it. Measured, not slept for a
    /// fixed time, so a slow machine doesn't fail it.
    @Test func typingCommitsOnTheRealClock() async throws {
        let session = BookEditingSession(document: try Fixture.open(), base: FileRef("base"))
        let chapter = try #require(session.text(of: Fixture.chapter))
        session.type(chapter + "a", in: Fixture.chapter)
        session.commitTyping()
        let clock = ContinuousClock()
        let typed = clock.now
        session.type(chapter + "ab", in: Fixture.chapter)
        #expect(session.hasUncommittedText)
        while session.hasUncommittedText, clock.now - typed < .seconds(30) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(clock.now - typed >= BookEditingSession.typingPause)
        #expect(try session.bytes(of: Fixture.chapter) == Data((chapter + "ab").utf8))
    }

    /// Review #64: the session removes the directory it owns when it ends, also with a commit still waiting.
    @Test func theSessionRemovesItsDirectoryWhenItEnds() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ContentEditorTests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var session: BookEditingSession? = BookEditingSession(document: try Fixture.open(), base: FileRef("b"), owning: directory)
        session?.type("x", in: Fixture.style)
        #expect(FileManager.default.fileExists(atPath: directory.path))
        session = nil
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    /// Review #64: typing the book won't take stays shown and uncommitted, says why, and blocks a save.
    @Test func typingTheBookRefusesStaysAndBlocksSaving() throws {
        let session = BookEditingSession(try Fixture.open())
        let chapter = try #require(session.text(of: Fixture.chapter))
        // The package stops listing the chapter, so its bytes can no longer be replaced.
        let opf = try #require(session.text(of: Fixture.package))
        session.type(opf.replacing(#"<item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>"#, with: ""),
                     in: Fixture.package)
        session.commitTyping()
        session.type(chapter + "typed", in: Fixture.chapter)
        session.commitTyping()

        #expect(session.text(of: Fixture.chapter) == chapter + "typed")
        #expect(session.buffer(Fixture.chapter)?.refusal == .entryNotEditable(Fixture.chapter))
        #expect(session.refusal == .entryNotEditable(Fixture.chapter))
        #expect(session.hasUnsavedChanges)
        #expect(session.versionToSave() == nil)

        _ = session.undoTyping(in: Fixture.chapter)
        #expect(session.text(of: Fixture.chapter) == chapter)
        #expect(session.refusal == nil)
    }

    /// A session whose package stops listing the chapter, and typing in the chapter the book refused.
    private func refusedChapterTyping() throws -> (session: BookEditingSession, chapter: String, opf: String) {
        let session = BookEditingSession(try Fixture.open())
        let chapter = try #require(session.text(of: Fixture.chapter))
        let opf = try #require(session.text(of: Fixture.package))
        session.type(opf.replacing(#"<item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>"#, with: ""),
                     in: Fixture.package)
        session.commitTyping()
        session.type(chapter + "typed", in: Fixture.chapter)
        session.commitTyping()
        #expect(session.refusal == .entryNotEditable(Fixture.chapter))
        return (session, chapter, opf)
    }

    /// Review #64: once what the book refused for is put right, the refusal goes, and the typing commits.
    @Test func refusedTypingCommitsOnceTheBookTakesIt() throws {
        let (session, chapter, opf) = try refusedChapterTyping()
        session.type(opf, in: Fixture.package)
        session.commitTyping()

        #expect(session.refusal == nil)
        #expect(!session.hasUncommittedText)
        #expect(try session.bytes(of: Fixture.chapter) == Data((chapter + "typed").utf8))
        #expect(session.versionToSave() != nil)
    }

    /// Review #64: and when it is put right by undoing the package's typing.
    @Test func refusedTypingCommitsAfterTheCauseIsUndone() throws {
        let (session, chapter, _) = try refusedChapterTyping()
        _ = session.undoTyping(in: Fixture.package)
        #expect(session.refusal == nil)
        #expect(session.versionToSave() != nil)
        #expect(try session.bytes(of: Fixture.chapter) == Data((chapter + "typed").utf8))
    }

    /// QA #64: a book undo keeps refused typing shown, so a later edit doesn't lose it.
    @Test func aBookUndoKeepsRefusedTyping() throws {
        let (session, chapter, _) = try refusedChapterTyping()
        session.undo()
        #expect(session.text(of: Fixture.chapter) == chapter + "typed")
        session.edit { $0.metadata.title = "New" }
        session.commitTyping()
        #expect(try session.bytes(of: Fixture.chapter) == Data((chapter + "typed").utf8))
        #expect(session.refusal == nil)
    }

    /// Review #64: with more than one file refused, the one typed in first is the reason given, read after read.
    @Test func theFirstRefusedFileIsTheReasonGiven() throws {
        let session = BookEditingSession(try Fixture.open())
        // Opened while the package still lists them.
        _ = try #require(session.text(of: Fixture.style))
        _ = try #require(session.text(of: Fixture.chapter))
        let opf = try #require(session.text(of: Fixture.package))
        session.type(opf.replacing(#"<item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>"#, with: "")
            .replacing(#"<item id="style" href="style.css" media-type="text/css"/>"#, with: ""), in: Fixture.package)
        session.commitTyping()
        try #require(session.refusal == nil, "the package itself is taken")
        session.type("x", in: Fixture.style)
        session.type("y", in: Fixture.chapter)
        session.commitTyping()
        #expect(session.refusal == .entryNotEditable(Fixture.style))
    }

    /// Review #64: redo keeps refused typing shown too.
    @Test func aBookRedoKeepsRefusedTyping() throws {
        let (session, chapter, _) = try refusedChapterTyping()
        session.edit { $0.metadata.title = "New" }
        session.undo()
        try #require(session.text(of: Fixture.chapter) == chapter + "typed")
        // The refused typing is uncommitted, which keeps redo back, as any typing does: undo it to redo.
        _ = session.undoTyping(in: Fixture.chapter)
        session.redo()
        #expect(session.metadata.title == "New")
    }

    /// Review #64: a file operation that makes the book take refused typing lets it commit.
    @Test func aFileOperationThatPutsRightARefusalLetsTheTypingCommit() throws {
        let (session, chapter, _) = try refusedChapterTyping()
        try session.change { document throws(EPUBError) in
            let opf = try document.contents(of: Fixture.package)
            let listed = String(decoding: opf, as: UTF8.self).replacing(
                "</manifest>", with: #"<item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/></manifest>"#)
            try document.replaceContents(of: Fixture.package, with: Data(listed.utf8))
        }
        #expect(session.refusal == nil)
        _ = try #require(session.versionToSave())
        #expect(try session.bytes(of: Fixture.chapter) == Data((chapter + "typed").utf8))
    }

    /// Review #64: a typing redo in the package that makes the book take refused typing commits it.
    @Test func aTypingRedoThatPutsRightARefusalCommitsIt() throws {
        let session = BookEditingSession(try Fixture.open())
        let chapter = try #require(session.text(of: Fixture.chapter))
        let opf = try #require(session.text(of: Fixture.package))
        let unlisted = opf.replacing(#"<item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>"#, with: "")
        // The package drops the chapter, typing restores it, and typing undo drops it again.
        session.type(unlisted, in: Fixture.package)
        session.commitTyping()
        session.type(opf, in: Fixture.package)
        session.commitTyping()
        _ = session.undoTyping(in: Fixture.package)
        session.type(chapter + "typed", in: Fixture.chapter)
        session.commitTyping()
        try #require(session.refusal == .entryNotEditable(Fixture.chapter))

        _ = session.redoTyping(in: Fixture.package)
        #expect(session.refusal == nil)
        #expect(!session.hasUncommittedText)
        #expect(try session.bytes(of: Fixture.chapter) == Data((chapter + "typed").utf8))
    }

    /// Review #64: a typing undo the book refuses says why, and leaves nothing to block a save.
    @Test func aRefusedTypingUndoSaysWhy() throws {
        let session = BookEditingSession(try Fixture.open())
        let chapter = try #require(session.text(of: Fixture.chapter))
        session.type(chapter + "typed", in: Fixture.chapter)
        session.commitTyping()
        let opf = try #require(session.text(of: Fixture.package))
        session.type(opf.replacing(#"<item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>"#, with: ""),
                     in: Fixture.package)
        session.commitTyping()

        #expect(session.undoTyping(in: Fixture.chapter) == .entryNotEditable(Fixture.chapter))
        #expect(session.text(of: Fixture.chapter) == chapter + "typed")
        #expect(session.refusal == nil && session.buffer(Fixture.chapter)?.refusal == nil)
        #expect(session.versionToSave() != nil)
    }

    @Test func typingCommitsBeforeAFileOperationAnUndoOrASave() async throws {
        let session = BookEditingSession(try Fixture.open())
        let chapter = try #require(session.text(of: Fixture.chapter))

        session.type(chapter + "a", in: Fixture.chapter)
        let item = try #require(session.document.spine.items.first)
        try session.change { _ = try $0.addSpineItem(after: item) }
        session.undo()
        #expect(session.text(of: Fixture.chapter) == chapter + "a", "the typing was a step before the file operation")

        session.type(chapter + "ab", in: Fixture.chapter)
        session.undo()
        #expect(session.text(of: Fixture.chapter) == chapter + "a")

        session.type(chapter + "abc", in: Fixture.chapter)
        let version = try #require(session.versionToSave())
        #expect(try version.document.contents(of: Fixture.chapter) == Data((chapter + "abc").utf8))

        session.type(chapter + "abcd", in: Fixture.chapter)
        session.edit { $0.metadata.subjects.append("Fiction") }
        session.undo()
        #expect(session.text(of: Fixture.chapter) == chapter + "abcd")
    }

    @Test func aFileOperationThatRewritesAnOpenFileReloadsItAndClearsItsTypingUndo() throws {
        let session = BookEditingSession(try Fixture.open())
        let nav = try #require(session.text(of: Fixture.nav))
        session.type(nav + "<!-- typed -->", in: Fixture.nav)
        session.commitTyping()
        #expect(session.canUndoTyping(in: Fixture.nav))

        let chapter = try #require(session.document.spine.items.first)
        try session.change { try $0.renameSpineItem(chapter, to: "one") }
        #expect(session.text(of: Fixture.nav)?.contains("one.xhtml") == true)
        #expect(!session.canUndoTyping(in: Fixture.nav))
        #expect(session.text(of: Fixture.chapter) == nil, "the renamed file's old path is gone")

        session.undo()
        #expect(session.text(of: Fixture.nav) == nav + "<!-- typed -->")
        #expect(session.canUndoTyping(in: Fixture.nav), "undo brings back the typing undo the file had")
    }

    @Test func aMetadataEditRewritesAnOpenPackageDocument() throws {
        let session = BookEditingSession(try Fixture.open())
        let opf = try #require(session.text(of: Fixture.package))
        session.type(opf + "\n", in: Fixture.package)
        session.commitTyping()
        session.edit { $0.metadata.title = "Rashōmon" }
        #expect(session.text(of: Fixture.package)?.contains("Rashōmon") == true)
        #expect(!session.canUndoTyping(in: Fixture.package))
    }

    @Test func aRefusedEditStaysInTheFormAndBlocksSaving() throws {
        let session = BookEditingSession(try Fixture.open())
        session.edit { $0.metadata.identifiers.removeAll() }
        #expect(session.refusal == .uniqueIdentifierRemoved)
        #expect(session.versionToSave() == nil)
        #expect(session.hasUnsavedChanges)
        #expect(!session.document.metadata.identifiers.isEmpty, "the book keeps the metadata it can hold")
        session.undo()
        #expect(session.refusal == nil)
        #expect(!session.hasUnsavedChanges)
    }

    @Test func aSaveKeepsUndoAndEditsSinceStayUnsaved() throws {
        let session = BookEditingSession(try Fixture.open())
        session.edit { $0.metadata.title = "One" }
        let version = try #require(session.versionToSave())
        session.edit { $0.metadata.title = "Two" }
        session.saved(version, as: FileRef("saved"))
        #expect(session.base == FileRef("saved"))
        #expect(session.hasUnsavedChanges)
        session.undo()
        #expect(!session.hasUnsavedChanges)
        session.undo()
        #expect(session.metadata.title == "羅生門")
        #expect(session.hasUnsavedChanges, "the saved EPUB has the first edit")
    }

    /// QA #64: two files typed in one pause undo in the order they were typed in, not by path.
    @Test func filesTypedInOnePauseUndoInTypingOrder() throws {
        let session = BookEditingSession(try Fixture.open())
        let style = try #require(session.text(of: Fixture.style))
        let chapter = try #require(session.text(of: Fixture.chapter))
        session.type(style + "/* a */", in: Fixture.style)
        session.type(chapter + "<!-- b -->", in: Fixture.chapter)
        session.commitTyping()
        session.undo()
        #expect(session.text(of: Fixture.chapter) == chapter, "the chapter, typed last, undoes first")
        #expect(session.text(of: Fixture.style) == style + "/* a */")
    }

    /// A file typed back to the text it was saved with holds nothing unsaved, as a metadata field typed back doesn't.
    @Test func aFileTypedBackToItsSavedTextLeavesNothingUnsaved() throws {
        let session = BookEditingSession(try Fixture.open())
        let chapter = try #require(session.text(of: Fixture.chapter))
        session.type(chapter + "x", in: Fixture.chapter)
        session.commitTyping()
        session.type(chapter, in: Fixture.chapter)
        session.commitTyping()
        #expect(!session.hasUnsavedChanges)

        session.type(chapter + "saved", in: Fixture.chapter)
        let version = try #require(session.versionToSave())
        session.saved(version, as: FileRef("saved"))
        session.type(chapter, in: Fixture.chapter)
        session.commitTyping()
        #expect(session.hasUnsavedChanges)
        session.type(chapter + "saved", in: Fixture.chapter)
        session.commitTyping()
        #expect(!session.hasUnsavedChanges)
    }

    @Test func aFileOperationIsUnsavedUntilUndone() throws {
        let session = BookEditingSession(try Fixture.open())
        let item = try #require(session.document.spine.items.first)
        try session.change { _ = try $0.addSpineItem(after: item) }
        #expect(session.hasUnsavedChanges)
        session.undo()
        #expect(!session.hasUnsavedChanges)
    }

    @Test func typingBackToTheSavedTextLeavesNothingUnsaved() throws {
        let session = BookEditingSession(try Fixture.open())
        session.edit(typingIn: .title) { $0.metadata.title = "羅生門!" }
        session.edit(typingIn: .title) { $0.metadata.title = "羅生門" }
        #expect(!session.hasUnsavedChanges)
        #expect(session.canUndo)
    }
}

/// Opening a file, or typing and undoing back, keeps its original bytes.
@MainActor @Suite struct SessionEncodingTests {
    nonisolated static let fixtures: [(String, Data)] = [
        ("UTF-8 with a BOM", Data([0xEF, 0xBB, 0xBF]) + Data(page.utf8)),
        ("UTF-16", Data([0xFF, 0xFE]) + page.replacing("UTF-8", with: "UTF-16").data(using: .utf16LittleEndian)!),
        ("UTF-16 big-endian", Data([0xFE, 0xFF]) + page.replacing("UTF-8", with: "UTF-16").data(using: .utf16BigEndian)!),
        ("CRLF", Data(page.replacing("\n", with: "\r\n").utf8)),
    ]
    nonisolated static let page = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="ja" lang="ja">
        <head><title>羅生門</title></head>
        <body><p>ある日の暮方の事である。</p></body>
        </html>

        """

    @Test(arguments: fixtures.map(\.0))
    func openingTypingAndUndoingKeepTheFilesBytes(_ name: String) throws {
        let bytes = try #require(Self.fixtures.first { $0.0 == name }?.1)
        let session = BookEditingSession(try Fixture.withChapter(bytes))
        let text = try #require(session.text(of: Fixture.chapter))
        #expect(session.buffer(Fixture.chapter)?.isReadOnly == false)
        #expect(try session.versionToSave()?.document.contents(of: Fixture.chapter) == bytes)

        session.type(text.replacing("ある日", with: "或日"), in: Fixture.chapter)
        session.commitTyping()
        let edited = try session.bytes(of: Fixture.chapter)
        #expect(edited != bytes)
        #expect(edited.prefix(2) == bytes.prefix(2))
        #expect(TextBuffer(path: "x", bytes: edited).text.contains("或日"))

        _ = session.undoTyping(in: Fixture.chapter)
        #expect(try session.bytes(of: Fixture.chapter) == bytes)
        session.type(text + "x", in: Fixture.chapter)
        session.commitTyping()
        session.type(text, in: Fixture.chapter)
        session.commitTyping()
        #expect(try session.bytes(of: Fixture.chapter) == bytes, "typing back to the text writes the original bytes")
    }

    // MARK: The file browser

    /// A file is marked while its typing is uncommitted, and while its bytes differ from the saved book's.
    @Test func eachFileSaysWhetherItHasUnsavedChanges() throws {
        let session = BookEditingSession(try Fixture.open())
        let chapter = try #require(session.text(of: Fixture.chapter))
        #expect(session.document.entries.allSatisfy { !session.fileHasUnsavedChanges($0) })

        session.type(chapter + "x", in: Fixture.chapter)
        #expect(session.fileHasUnsavedChanges(Fixture.chapter), "uncommitted")
        session.commitTyping()
        #expect(session.fileHasUnsavedChanges(Fixture.chapter), "committed")
        #expect(!session.fileHasUnsavedChanges(Fixture.style))

        let version = try #require(session.versionToSave())
        session.saved(version, as: FileRef("saved"))
        #expect(!session.fileHasUnsavedChanges(Fixture.chapter), "saved")

        session.edit { $0.metadata.title = "Another" }
        #expect(session.fileHasUnsavedChanges(Fixture.package), "a metadata edit changes the package document")
        session.undo()
        session.undo()
        #expect(session.fileHasUnsavedChanges(Fixture.chapter), "undone past the save")
    }

    @Test func aFileAFileOperationAddedOrRenamedIsUnsaved() throws {
        let session = BookEditingSession(try Fixture.open())
        let item = try #require(session.document.spine.items.first)
        let added = try session.change { try $0.addSpineItem(after: item) }
        #expect(session.fileHasUnsavedChanges(try #require(added.item.path)))
        let renamed = try session.change { try $0.renameSpineItem(item, to: "one") }
        #expect(session.fileHasUnsavedChanges(try #require(renamed.item.path)))
    }

    @Test func linksADeleteWouldBreakAreCountedWithoutDeleting() throws {
        let session = BookEditingSession(try Fixture.open())
        let first = try #require(session.document.spine.items.first)
        let added = try session.change { try $0.addSpineItem(after: first) }
        let text = try #require(session.text(of: Fixture.chapter))
        // Typing not yet committed counts: the link is there as the user sees the file.
        session.type(text.replacingOccurrences(of: "</body>", with: #"<p><a href="untitled.xhtml">Next</a></p></body>"#),
                     in: Fixture.chapter)
        let links = try session.linksBrokenByDeleting(added)
        #expect(links.map(\.path) == [Fixture.chapter])
        #expect(session.document.spine.items.count == 2, "nothing was deleted")
        #expect(throws: EPUBError.lastSpineItem) {
            try session.change { try $0.deleteSpineItem(added) }
            return try session.linksBrokenByDeleting(first)
        }
    }

    @Test func aFileTheBookDoesNotLetBeEditedOpensReadOnly() throws {
        let session = BookEditingSession(try Fixture.open())
        #expect(session.buffer("META-INF/container.xml")?.isReadOnly == true)
        #expect(session.buffer("mimetype")?.isReadOnly == true)
        session.type("x", in: "mimetype")
        #expect(!session.hasUncommittedText)
    }
}

/// #67: where the editor marks an open file's markup.
@MainActor @Suite struct SessionMarkupProblemTests {
    /// The editor marks what Save would refuse, while it is still being typed.
    @Test(arguments: [Fixture.chapter, Fixture.nav, Fixture.package])
    func theFirstMarkupProblemIsFoundInTypingNotYetCommitted(_ path: String) throws {
        let session = BookEditingSession(try Fixture.open())
        let text = try #require(session.text(of: path))
        #expect(session.markupProblem(in: path) == nil)

        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let last = try #require(lines.lastIndex { $0.contains("</") })
        let broken = lines[..<last] + ["<a></b>"] + lines[last...]
        session.type(broken.joined(separator: "\n"), in: path)
        let problem = try #require(session.markupProblem(in: path))
        #expect(problem.kind == .notWellFormed)
        #expect(problem.path == path)
        #expect(problem.line == last + 1)

        session.commitTyping()
        #expect(session.markupProblem(in: path) == session.document.saveProblems().first { $0.path == path })
        #expect(session.markupProblem(in: path)?.line == last + 1)

        session.type(text, in: path)
        #expect(session.markupProblem(in: path) == nil)
    }

    /// The package may use a prefix it doesn't declare, as Save lets it; a chapter may not.
    @Test func anUndeclaredPrefixIsAProblemInAChapterButNotInThePackage() throws {
        let session = BookEditingSession(try Fixture.open())
        for path in [Fixture.chapter, Fixture.package] {
            let text = try #require(session.text(of: path))
            let end = try #require(text.range(of: "</", options: .backwards))
            session.type(text.replacingCharacters(in: end, with: "<x:y/></"), in: path)
        }
        #expect(session.markupProblem(in: Fixture.chapter) != nil)
        #expect(session.markupProblem(in: Fixture.package) == nil)
    }

    /// A stylesheet isn't markup, and a file that isn't open or can't be edited has nothing typed in it to mark.
    @Test func filesThatAreNotMarkupHaveNoProblem() throws {
        let session = BookEditingSession(try Fixture.open())
        #expect(session.text(of: Fixture.style) != nil)
        session.type("<a></b>", in: Fixture.style)
        #expect(session.markupProblem(in: Fixture.style) == nil)
        #expect(session.markupProblem(in: "OEBPS/none.xhtml") == nil)
        #expect(!session.isOpen(Fixture.chapter))
        #expect(session.markupProblem(in: Fixture.chapter) == nil)
        #expect(!session.isOpen(Fixture.chapter), "asking doesn't open a file")
    }
}
