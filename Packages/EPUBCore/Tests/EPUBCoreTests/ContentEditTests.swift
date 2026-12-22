import Archive
import EPUBCore
import Foundation
import Testing

/// M3's working copy: an entry's bytes replaced, the package read again from new OPF bytes, and the save check that
/// blocks a book reading systems would reject.
@Suite struct ContentEditTests {
    static let file = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>New</title></head><body><p>Edited.</p></body></html>
        """.utf8)

    /// The first reading-order file that is in the archive.
    func firstFile(_ document: EPUBDocument) throws -> String {
        try #require(document.spine.items.compactMap(\.item.path).first { document.entries.contains($0) })
    }

    func save(_ document: EPUBDocument) throws -> URL {
        let url = try temporaryURL()
        try document.save(to: url)
        return url
    }

    func text(_ document: EPUBDocument, _ path: String) throws -> String {
        try String(decoding: document.contents(of: path), as: UTF8.self)
    }

    // MARK: Reading

    @Test(arguments: Fixtures.books)
    func entriesAndContentsAreTheArchives(_ name: String) throws {
        let source = try ArchiveReader(contentsOf: Fixtures.url(name))
        let document = try Fixtures.open(name)
        #expect(document.entries == source.entries.map(\.path))
        for path in document.entries {
            #expect(try document.contents(of: path) == source.data(for: path), "\(path)")
        }
    }

    @Test func contentsOfAnEntryTheBookLacksIsRefused() throws {
        #expect(throws: EPUBError.archive(.entryNotFound("OEBPS/nothing.xhtml"))) {
            try Fixtures.open("epub3-minimal").contents(of: "OEBPS/nothing.xhtml")
        }
    }

    // MARK: Replacing contents

    @Test(arguments: Fixtures.books)
    func replacingAFileChangesOnlyThatEntry(_ name: String) throws {
        var document = try Fixtures.open(name)
        let path = try firstFile(document)
        try document.replaceContents(of: path, with: Self.file)
        #expect(try document.contents(of: path) == Self.file)

        let source = try ArchiveReader(contentsOf: Fixtures.url(name))
        let saved = try ArchiveReader(contentsOf: save(document))
        #expect(saved.entries.map(\.path) == ["mimetype"] + source.entries.map(\.path).filter { $0 != "mimetype" })
        for entry in source.entries where entry.path != "mimetype" {
            let expected = entry.path == path ? Self.file : try source.data(for: entry.path)
            #expect(try saved.data(for: entry.path) == expected, "\(entry.path)")
        }
    }

    @Test func newPackageBytesAreReadAgain() throws {
        var document = try Fixtures.open("epub3-minimal")
        let opf = try text(document, document.packagePath)
            .replacingOccurrences(of: "<itemref idref=\"chapter\"/>", with: "<itemref idref=\"nav\"/>\n    <itemref idref=\"chapter\"/>")
            .replacingOccurrences(of: "<dc:title>羅生門</dc:title>", with: "<dc:title>Rashōmon</dc:title>")
        try document.replaceContents(of: document.packagePath, with: Data(opf.utf8))

        #expect(document.spine.items.map(\.item.id) == ["nav", "chapter"])
        #expect(document.metadata.title == "Rashōmon")
        guard case .parsed = document.package else { Issue.record("\(document.package)"); return }

        let reopened = try EPUBDocument(contentsOf: save(document))
        #expect(reopened.spine.items.map(\.item.id) == ["nav", "chapter"])
        #expect(reopened.metadata.title == "Rashōmon")
    }

    @Test func aMetadataEditAppliesToThePackageAsLastReplaced() throws {
        var document = try Fixtures.open("epub3-minimal")
        let opf = try text(document, document.packagePath)
            .replacingOccurrences(of: "<itemref idref=\"chapter\"/>", with: "<itemref idref=\"nav\"/>\n    <itemref idref=\"chapter\"/>")
        try document.replaceContents(of: document.packagePath, with: Data(opf.utf8))
        var metadata = document.metadata
        metadata.title = "Rashōmon"
        try document.replaceMetadata(with: metadata)
        #expect(try text(document, document.packagePath).contains("<dc:title>Rashōmon</dc:title>"))

        let reopened = try EPUBDocument(contentsOf: save(document))
        #expect(reopened.spine.items.map(\.item.id) == ["nav", "chapter"])
        #expect(reopened.metadata.title == "Rashōmon")
    }

    @Test func aFileEditAfterAMetadataEditKeepsBoth() throws {
        var document = try Fixtures.open("epub3-minimal")
        var metadata = document.metadata
        metadata.title = "Rashōmon"
        try document.replaceMetadata(with: metadata)
        try document.replaceContents(of: "OEBPS/chapter.xhtml", with: Self.file)

        let saved = try save(document)
        #expect(try EPUBDocument(contentsOf: saved).metadata.title == "Rashōmon")
        #expect(try ArchiveReader(contentsOf: saved).data(for: "OEBPS/chapter.xhtml") == Self.file)
    }

    @Test(arguments: ["mimetype", "META-INF/container.xml", "OEBPS/unlisted.xhtml"])
    func entriesOutsideTheManifestAreRefused(_ path: String) throws {
        var document = try Fixtures.open("epub3-minimal")
        #expect(throws: EPUBError.entryNotEditable(path)) {
            try document.replaceContents(of: path, with: Self.file)
        }
    }

    // MARK: A malformed package

    @Test func aMalformedPackageKeepsTheLastGoodOne() throws {
        var document = try Fixtures.open("epub3-minimal")
        let good = document.package
        let manifest = document.manifest
        let broken = try text(document, document.packagePath).replacingOccurrences(of: "</manifest>", with: "</manifes>")
        try document.replaceContents(of: document.packagePath, with: Data(broken.utf8))

        guard case let .malformed(problem, lastGood) = document.package else { Issue.record("\(document.package)"); return }
        #expect(.parsed(lastGood) == good)
        #expect(document.manifest == manifest)
        #expect(problem.kind == .notWellFormed)
        #expect(problem.path == "OEBPS/content.opf")
        #expect(problem.line == 14)
        #expect(try document.contents(of: document.packagePath) == Data(broken.utf8))

        var metadata = document.metadata
        metadata.title = "Rashōmon"
        #expect(throws: EPUBError.packageMalformed(line: problem.line, column: problem.column)) {
            try document.replaceMetadata(with: metadata)
        }

        try document.replaceContents(of: document.packagePath, with: Fixtures.open("epub3-minimal").contents(of: "OEBPS/content.opf"))
        #expect(document.package == good)
        try document.replaceMetadata(with: metadata)
    }

    // MARK: The save check

    func expectBlocked(_ document: EPUBDocument, _ expected: SaveProblem) throws {
        #expect(document.saveProblems() == [expected])
        let url = try temporaryURL()
        #expect(throws: EPUBError.saveBlocked([expected])) { try document.save(to: url) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aFileThatIsNotWellFormedBlocksTheSave() throws {
        var document = try Fixtures.open("epub3-minimal")
        let broken = """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml">
            <body>
            <p>羅生門</q>
            </body>
            </html>
            """
        try document.replaceContents(of: "OEBPS/chapter.xhtml", with: Data(broken.utf8))
        let problem = try #require(document.saveProblems().first)
        #expect(problem.kind == .notWellFormed)
        #expect(problem.path == "OEBPS/chapter.xhtml")
        #expect(problem.line == 4)
        #expect(problem.column == 11)
        #expect(!problem.message.isEmpty)
        try expectBlocked(document, problem)
    }

    @Test func aManifestItemWithNoFileBlocksTheSave() throws {
        var document = try Fixtures.open("epub3-minimal")
        let opf = try text(document, document.packagePath).replacingOccurrences(
            of: "<item id=\"style\" href=\"style.css\" media-type=\"text/css\"/>",
            with: "<item id=\"style\" href=\"style.css\" media-type=\"text/css\"/>\n    <item id=\"gone\" href=\"gone.xhtml\" media-type=\"application/xhtml+xml\"/>")
        try document.replaceContents(of: document.packagePath, with: Data(opf.utf8))
        let problem = try #require(document.saveProblems().first)
        try expectBlocked(document, SaveProblem(
            kind: .missingFile, path: "OEBPS/content.opf", line: 13, column: 5, message: problem.message))
        #expect(problem.message.contains("gone.xhtml"))
    }

    @Test func aReadingOrderEntryWithNoItemBlocksTheSave() throws {
        var document = try Fixtures.open("epub3-minimal")
        let opf = try text(document, document.packagePath).replacingOccurrences(
            of: "<itemref idref=\"chapter\"/>", with: "<itemref idref=\"chapter\"/>\n    <itemref idref=\"ghost\"/>")
        try document.replaceContents(of: document.packagePath, with: Data(opf.utf8))
        let problem = try #require(document.saveProblems().first)
        try expectBlocked(document, SaveProblem(
            kind: .unknownSpineItem, path: "OEBPS/content.opf", line: 17, column: 5, message: problem.message))
        #expect(problem.message.contains("ghost"))
    }

    @Test func aPackageThatIsNoLongerAPackageBlocksTheSave() throws {
        var document = try Fixtures.open("epub3-minimal")
        try document.replaceContents(of: document.packagePath, with: Data("<?xml version=\"1.0\"?>\n<html/>\n".utf8))
        guard case let .malformed(problem, _) = document.package else { Issue.record("\(document.package)"); return }
        #expect(problem.kind == .packageUnreadable)
        #expect(problem.path == "OEBPS/content.opf")
        #expect((problem.line, problem.column) == (2, 1))
        try expectBlocked(document, problem)
    }

    @Test func aMalformedPackageBlocksTheSaveOnce() throws {
        var document = try Fixtures.open("epub3-minimal")
        try document.replaceContents(of: document.packagePath, with: Data("<package>".utf8))
        guard case let .malformed(problem, _) = document.package else { Issue.record("\(document.package)"); return }
        try expectBlocked(document, problem)
    }

    @Test func aMalformedFileNobodyEditedDoesNotBlockTheSave() throws {
        let source = try book(files: [
            "one.xhtml": "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>Broken</body></html>",
            "two.xhtml": "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>Fine</p></body></html>",
        ])
        var document = try EPUBDocument(contentsOf: source)
        try document.replaceContents(of: "two.xhtml", with: Self.file)
        #expect(document.saveProblems() == [])
        let saved = try ArchiveReader(contentsOf: save(document))
        #expect(try saved.data(for: "two.xhtml") == Self.file)
    }

    /// The fixture lists a remote item, an item above the root and an itemref naming no item.
    @Test func problemsTheBookArrivedWithDoNotBlockTheSave() throws {
        var document = try Fixtures.open("epub2-opf-in-subfolder")
        try document.replaceContents(of: try firstFile(document), with: Self.file)
        var metadata = document.metadata
        metadata.title = "Moby-Dick; or, The Whale"
        try document.replaceMetadata(with: metadata)
        #expect(document.saveProblems() == [])
        _ = try save(document)
    }

    @Test func aFileTheBookArrivedWithoutDoesNotBlockTheSave() throws {
        let source = try book(files: ["one.xhtml": "<p>One</p>"], unpacked: ["lost.xhtml"])
        var document = try EPUBDocument(contentsOf: source)
        try document.replaceContents(of: "one.xhtml", with: Self.file)
        var metadata = document.metadata
        metadata.title = "Found"
        try document.replaceMetadata(with: metadata)
        #expect(document.saveProblems() == [])
    }

    @Test func aCoverReplacedAfterANewCoverKeepsTheLaterBytes() throws {
        var document = try Fixtures.open("epub3-reflowable")
        let cover = try #require(document.coverItem?.path)
        var metadata = document.metadata
        metadata.cover = .image(CoverTests.jpeg, mediaType: "image/jpeg")
        try document.replaceMetadata(with: metadata)
        #expect(try document.contents(of: cover) == CoverTests.jpeg)

        let later = Data("later".utf8)
        try document.replaceContents(of: cover, with: later)
        #expect(try document.contents(of: cover) == later)
        #expect(try ArchiveReader(contentsOf: save(document)).data(for: cover) == later)
    }

    @Test func aFileEditedBackToItsBytesIsNotChecked() throws {
        let source = try book(files: ["one.xhtml": "<p>Broken"])
        var document = try EPUBDocument(contentsOf: source)
        try document.replaceContents(of: "one.xhtml", with: Data("<p>Broken".utf8))
        #expect(document.saveProblems() == [])
    }

    @Test func theFirstErrorIsTheOneReported() throws {
        var document = try Fixtures.open("epub3-minimal")
        let broken = """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml">
            <head><title>Two</title></head>
            <body>
            <p>one</p>

            <p>two <b>bold</p>
            <p>three</p>
            </body>
            </html>
            """
        try document.replaceContents(of: "OEBPS/chapter.xhtml", with: Data(broken.utf8))
        let problem = try #require(document.saveProblems().first)
        #expect(problem.line == 7)
        #expect(problem.message.contains("mismatch"))
    }

    /// An undeclared entity under an external DOCTYPE is an error libxml2 reports without the file failing to be
    /// well-formed, so it never stands in for the error that does.
    @Test func anErrorThatKeepsTheFileWellFormedIsNotReported() throws {
        var document = try Fixtures.open("epub2-minimal")
        let broken = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
            <html xmlns="http://www.w3.org/1999/xhtml">
            <head><title>Two</title></head>
            <body>
            <p>&nbsp;</p>
            <p>two <b>bold</p>
            </body>
            </html>
            """
        try document.replaceContents(of: "OEBPS/chapter.xhtml", with: Data(broken.utf8))
        #expect(document.saveProblems().map(\.line) == [7])
        try document.replaceContents(of: "OEBPS/chapter.xhtml", with: Data(broken.replacingOccurrences(of: "<b>bold", with: "bold").utf8))
        #expect(document.saveProblems() == [])
    }

    /// Reading systems read XHTML with namespaces, so a prefix nothing binds blocks the save.
    @Test func anUnboundPrefixBlocksTheSave() throws {
        var document = try Fixtures.open("epub3-minimal")
        let unbound = """
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>T</title></head>
            <body><p><epub:switch>x</epub:switch></p></body></html>
            """
        try document.replaceContents(of: "OEBPS/chapter.xhtml", with: Data(unbound.utf8))
        let problem = try #require(document.saveProblems().first)
        #expect(problem.line == 2)
        #expect(problem.message.contains("epub"))
    }

    /// A namespace warning, such as a namespace name that isn't a valid URI, never stands in for the error.
    @Test func aNamespaceWarningIsNotReported() throws {
        var document = try Fixtures.open("epub3-minimal")
        let broken = "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:a=\"%% bad uri\">\n<body>\n<p>x<b>y</p>\n</body></html>"
        try document.replaceContents(of: "OEBPS/chapter.xhtml", with: Data(broken.utf8))
        #expect(document.saveProblems().map(\.line) == [3])
    }

    /// EPUB 2 packages often write `opf:` attributes without declaring the prefix, and EPUBCore reads them as OPF
    /// attributes, so a package edit never blocks a save on that.
    @Test func anUnboundPrefixInThePackageDoesNotBlockTheSave() throws {
        let source = try book(files: ["one.xhtml": "<p>One</p>"], metadata: #"<dc:creator opf:role="aut">Ann</dc:creator>"#)
        var document = try EPUBDocument(contentsOf: source)
        var metadata = document.metadata
        metadata.title = "Retitled"
        try document.replaceMetadata(with: metadata)
        #expect(document.saveProblems() == [])
    }

    @Test func anEditedNCXIsChecked() throws {
        var document = try Fixtures.open("epub2-minimal")
        let broken = Data("<ncx>\n<navMap>\n</ncx>".utf8)
        #expect(document.markupProblem(in: broken, at: "OEBPS/toc.ncx")?.line == 3, "found before the book holds it")
        #expect(document.saveProblems().isEmpty)
        try document.replaceContents(of: "OEBPS/toc.ncx", with: broken)
        #expect(document.saveProblems().map(\.path) == ["OEBPS/toc.ncx"])
    }

    @Test func aMalformedPackageDoesNotHideOtherProblems() throws {
        var document = try Fixtures.open("epub3-minimal")
        try document.replaceContents(of: "OEBPS/chapter.xhtml", with: Data("<p>".utf8))
        try document.replaceContents(of: document.packagePath, with: Data("<package>".utf8))
        #expect(document.saveProblems().map(\.path) == ["OEBPS/chapter.xhtml", "OEBPS/content.opf"])
    }

    @Test func aFileTheManifestListsIsAddedWhenTheBookLacksIt() throws {
        let source = try book(files: ["one.xhtml": "<p>One</p>"], unpacked: ["lost.xhtml"])
        var document = try EPUBDocument(contentsOf: source)
        try document.replaceContents(of: "lost.xhtml", with: Self.file)
        #expect(document.entries.last == "lost.xhtml")
        let saved = try ArchiveReader(contentsOf: save(document))
        #expect(saved.entries.last?.path == "lost.xhtml")
        #expect(saved.entries.last?.method == .deflated)
        #expect(try saved.data(for: "lost.xhtml") == Self.file)
    }

    // MARK: Obfuscated fonts

    typealias Fonts = FontObfuscationTests

    @Test(arguments: [(Fonts.Scheme.idpf, Fonts.isbn), (.adobe, Fonts.otherUUID)])
    func aFileEditAfterAnIdentifierChangeKeepsTheFontsRekeyed(_ scheme: Fonts.Scheme, _ identifier: String) throws {
        let url = try Fonts.book([Fonts.uuid, Fonts.otherUUID], fonts: [("serif.otf", scheme)], key: Fonts.uuid)
        var document = try EPUBDocument(contentsOf: url)
        var metadata = document.metadata
        metadata.identifiers[0].value = scheme == .idpf ? identifier : Fonts.isbn
        try document.replaceMetadata(with: metadata)
        try document.replaceContents(of: "p.xhtml", with: Self.file)
        let font = try ArchiveReader(contentsOf: save(document)).data(for: "serif.otf")
        #expect(try scheme.apply(identifier, to: font) == Fonts.font)
    }

    @Test(arguments: [(Fonts.Scheme.idpf, Fonts.isbn), (.adobe, Fonts.otherUUID)])
    func anIdentifierChangedInThePackageRekeysTheFonts(_ scheme: Fonts.Scheme, _ identifier: String) throws {
        let url = try Fonts.book([Fonts.uuid, Fonts.otherUUID], fonts: [("serif.otf", scheme)], key: Fonts.uuid)
        var document = try EPUBDocument(contentsOf: url)
        let opf = try text(document, document.packagePath).replacingOccurrences(of: Fonts.uuid, with: Fonts.isbn)
        try document.replaceContents(of: document.packagePath, with: Data(opf.utf8))
        #expect(document.saveProblems() == [])
        let font = try ArchiveReader(contentsOf: save(document)).data(for: "serif.otf")
        #expect(try scheme.apply(identifier, to: font) == Fonts.font)
    }

    func replacingPackage(_ document: inout EPUBDocument, _ change: (String) -> String) throws {
        let opf = change(try text(document, document.packagePath))
        try document.replaceContents(of: document.packagePath, with: Data(opf.utf8))
    }

    @Test func anAdobeObfuscatedBookCannotLoseItsOnlyUUIDInThePackage() throws {
        let url = try Fonts.book([Fonts.uuid, "urn:isbn:9781861972712"], fonts: [("serif.otf", .adobe)], key: Fonts.uuid)
        var document = try EPUBDocument(contentsOf: url)
        try replacingPackage(&document) { $0.replacingOccurrences(of: Fonts.uuid, with: Fonts.isbn) }
        let problem = try #require(document.saveProblems().first)
        #expect(problem.kind == .obfuscatedFontsLostKey)
        #expect(problem.path == "content.opf")
        #expect(problem.message.contains("UUID"))
        try expectBlocked(document, problem)

        // The form may still edit, since the key went with the package bytes, and Save stays blocked.
        var metadata = document.metadata
        metadata.title = "Retitled"
        try document.replaceMetadata(with: metadata)
        #expect(document.saveProblems().map(\.kind) == [.obfuscatedFontsLostKey])

        try replacingPackage(&document) { $0.replacingOccurrences(of: Fonts.isbn, with: Fonts.otherUUID) }
        #expect(document.saveProblems() == [])
        let saved = try ArchiveReader(contentsOf: save(document))
        #expect(try Fonts.Scheme.adobe.apply(Fonts.otherUUID, to: saved.data(for: "serif.otf")) == Fonts.font)
        #expect(try EPUBDocument(contentsOf: save(document)).metadata.title == "Retitled")
    }

    @Test func aFormEditCanGiveTheKeyBack() throws {
        let url = try Fonts.book([Fonts.uuid, "urn:isbn:9781861972712"], fonts: [("serif.otf", .adobe)], key: Fonts.uuid)
        var document = try EPUBDocument(contentsOf: url)
        try replacingPackage(&document) { $0.replacingOccurrences(of: Fonts.uuid, with: Fonts.isbn) }
        var metadata = document.metadata
        metadata.identifiers[0].value = Fonts.otherUUID
        try document.replaceMetadata(with: metadata)
        #expect(document.saveProblems() == [])
        let saved = try ArchiveReader(contentsOf: save(document))
        #expect(try Fonts.Scheme.adobe.apply(Fonts.otherUUID, to: saved.data(for: "serif.otf")) == Fonts.font)
    }

    @Test func anIDPFBookThatNoLongerNamesItsUniqueIdentifierIsBlocked() throws {
        let url = try Fonts.book([Fonts.uuid], fonts: [("serif.otf", .idpf)], key: Fonts.uuid)
        var document = try EPUBDocument(contentsOf: url)
        try replacingPackage(&document) { $0.replacingOccurrences(of: " unique-identifier=\"id0\"", with: "") }
        let problem = try #require(document.saveProblems().first)
        #expect(problem.kind == .obfuscatedFontsLostKey)
        #expect(problem.message.contains("unique identifier"))
        #expect(!problem.message.contains("UUID"))
    }

    /// The message names what the fonts that lost their key need: here the IDPF font's unique identifier, though the
    /// book's Adobe font still has its UUID.
    @Test func theLostKeyMessageNamesWhatTheFontsThatLostItNeed() throws {
        let url = try Fonts.book([Fonts.uuid], fonts: [("a.otf", .idpf), ("b.otf", .adobe)], key: Fonts.uuid)
        var document = try EPUBDocument(contentsOf: url)
        try replacingPackage(&document) { $0.replacingOccurrences(of: " unique-identifier=\"id0\"", with: "") }
        let problem = try #require(document.saveProblems().first)
        #expect(problem.message.contains("unique identifier"))
        #expect(!problem.message.contains("UUID"))
    }

    /// The source is read for fonts the working copy hasn't replaced, so a source that went away fails the edit,
    /// which must leave every font as it was for a retry. Fonts are rekeyed in no set order, so the book has several
    /// replaced fonts beside the one read from the source, under several sets of names.
    @Test(arguments: ["a", "b", "c", "d", "e", "f"])
    func aPackageEditThatFailsPartwayRekeysNoFont(_ prefix: String) throws {
        let fonts = (0..<6).map { ("\(prefix)\($0).otf", Fonts.Scheme.idpf) }
        let url = try Fonts.book([Fonts.uuid], fonts: fonts, key: Fonts.uuid)
        var document = try EPUBDocument(contentsOf: url)
        for (path, _) in fonts.dropLast() { try document.replaceContents(of: path, with: try document.contents(of: path)) }
        let opf = try text(document, document.packagePath).replacingOccurrences(of: Fonts.uuid, with: Fonts.isbn)
        let away = url.deletingLastPathComponent().appending(path: "away.epub")
        try FileManager.default.moveItem(at: url, to: away)
        #expect(throws: EPUBError.self) { try document.replaceContents(of: document.packagePath, with: Data(opf.utf8)) }
        try FileManager.default.moveItem(at: away, to: url)

        try document.replaceContents(of: document.packagePath, with: Data(opf.utf8))
        let saved = try ArchiveReader(contentsOf: save(document))
        for (path, _) in fonts {
            #expect(try Fonts.Scheme.idpf.apply(Fonts.isbn, to: saved.data(for: path)) == Fonts.font, "\(path)")
        }
    }

    /// A font the book gave no key was never obfuscated with one a reader could undo, so no key ever touches it.
    @Test func aFontWithoutAKeyIsLeftAloneThroughPackageEdits() throws {
        let url = try Fonts.book([Fonts.isbn], fonts: [("serif.otf", .adobe)], key: Fonts.uuid)
        var document = try EPUBDocument(contentsOf: url)
        let opened = try text(document, document.packagePath)
        try replacingPackage(&document) { _ in opened.replacingOccurrences(of: Fonts.isbn, with: Fonts.uuid) }
        try replacingPackage(&document) { _ in opened.replacingOccurrences(of: Fonts.isbn, with: Fonts.otherUUID) }
        #expect(document.saveProblems() == [])
        let source = try ArchiveReader(contentsOf: url).data(for: "serif.otf")
        #expect(try ArchiveReader(contentsOf: save(document)).data(for: "serif.otf") == source)

        try replacingPackage(&document) { _ in opened }
        #expect(document.saveProblems() == [])
        #expect(try ArchiveReader(contentsOf: save(document)).data(for: "serif.otf") == source)
    }

    /// Each font takes the key its own scheme gives: losing the only UUID leaves the Adobe font as it was while the
    /// IDPF font follows the new unique identifier, and putting a UUID back keys both again.
    @Test func eachFontFollowsItsOwnSchemeThroughPackageEdits() throws {
        let url = try Fonts.book([Fonts.uuid], fonts: [("a.otf", .idpf), ("b.otf", .adobe)], key: Fonts.uuid)
        var document = try EPUBDocument(contentsOf: url)
        try replacingPackage(&document) { $0.replacingOccurrences(of: Fonts.uuid, with: Fonts.isbn) }
        #expect(document.saveProblems().map(\.kind) == [.obfuscatedFontsLostKey])
        try replacingPackage(&document) { $0.replacingOccurrences(of: Fonts.isbn, with: Fonts.uuid) }
        #expect(document.saveProblems() == [])
        let saved = try ArchiveReader(contentsOf: save(document))
        #expect(try Fonts.Scheme.idpf.apply(Fonts.uuid, to: saved.data(for: "a.otf")) == Fonts.font)
        #expect(try Fonts.Scheme.adobe.apply(Fonts.uuid, to: saved.data(for: "b.otf")) == Fonts.font)
    }

    // MARK: Value semantics

    @Test func savingAnEarlierValueGivesTheEarlierBytes() throws {
        let opened = try Fixtures.open("epub3-reflowable")
        var edited = opened
        try edited.replaceContents(of: try firstFile(edited), with: Self.file)
        let opf = try text(edited, edited.packagePath).replacingOccurrences(of: "<spine", with: "<spine ")
        try edited.replaceContents(of: edited.packagePath, with: Data(opf.utf8))

        let source = try ArchiveReader(contentsOf: Fixtures.url("epub3-reflowable"))
        let saved = try ArchiveReader(contentsOf: save(opened))
        for entry in source.entries where entry.path != "mimetype" {
            #expect(try saved.data(for: entry.path) == source.data(for: entry.path), "\(entry.path)")
        }
    }

    // MARK: Comparing values

    @Test(arguments: Fixtures.books)
    func anEntryMatchesAnEarlierValueUntilItsBytesChange(_ name: String) throws {
        let opened = try Fixtures.open(name)
        let path = try firstFile(opened)
        var edited = opened
        for entry in opened.entries { #expect(edited.contentsMatch(of: entry, in: opened), "\(entry)") }

        try edited.replaceContents(of: path, with: Self.file)
        #expect(!edited.contentsMatch(of: path, in: opened) && !opened.contentsMatch(of: path, in: edited))
        for entry in opened.entries where entry != path { #expect(edited.contentsMatch(of: entry, in: opened), "\(entry)") }

        try edited.replaceContents(of: path, with: opened.contents(of: path))
        #expect(edited.contentsMatch(of: path, in: opened), "The same bytes again")
    }

    @Test func aMetadataEditChangesThePackageDocument() throws {
        let opened = try Fixtures.open("epub3-reflowable")
        var edited = opened
        var metadata = edited.metadata
        metadata.title = "Another Name"
        try edited.replaceMetadata(with: metadata)
        #expect(!edited.contentsMatch(of: edited.packagePath, in: opened))
    }

    @Test func anEntryOnlyOneValueHasDoesNotMatch() throws {
        let opened = try Fixtures.open("epub3-reflowable")
        var edited = opened
        let added = try edited.addSpineItem(after: try #require(edited.spine.items.first))
        let path = try #require(added.item.path)
        #expect(!edited.contentsMatch(of: path, in: opened) && !opened.contentsMatch(of: path, in: edited))
        #expect(opened.contentsMatch(of: "nothing.xhtml", in: edited), "Neither has it")

        var renamed = opened
        let first = try #require(renamed.spine.items.first)
        let old = try #require(first.item.path)
        let new = try #require(try renamed.renameSpineItem(first, to: "renamed").item.path)
        #expect(!renamed.contentsMatch(of: new, in: opened) && !renamed.contentsMatch(of: old, in: opened))
    }

    @Test func valuesFromDifferentFilesMatchByBytes() throws {
        let opened = try Fixtures.open("epub3-reflowable")
        let copy = try EPUBDocument(contentsOf: save(opened))
        let path = try firstFile(opened)
        #expect(copy.contentsMatch(of: path, in: opened))
        var edited = copy
        try edited.replaceContents(of: path, with: Self.file)
        #expect(!edited.contentsMatch(of: path, in: opened))
    }

    // MARK: Helpers

    /// A minimal EPUB 3 whose reading order is `files`, in name order, each with the given markup. The manifest also
    /// lists `unpacked`, which the archive lacks, and the metadata ends with `metadata`.
    func book(files: [String: String], unpacked: [String] = [], metadata: String = "") throws -> URL {
        let names = files.keys.sorted()
        let items = (names + unpacked).enumerated()
            .map { "<item id=\"c\($0)\" href=\"\($1)\" media-type=\"application/xhtml+xml\"/>" }
        let itemrefs = names.indices.map { "<itemref idref=\"c\($0)\"/>" }
        let opf = """
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-0000000000ff</dc:identifier>
                <dc:title>Test</dc:title>
                <dc:language>en</dc:language>\(metadata)
              </metadata>
              <manifest>\(items.joined())</manifest>
              <spine>\(itemrefs.joined())</spine>
            </package>
            """
        let container = """
            <?xml version="1.0"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """
        let url = try temporaryURL("source.epub")
        try ArchiveWriter.write([
            ArchiveItem(path: "mimetype", contents: Data("application/epub+zip".utf8), method: .stored),
            ArchiveItem(path: "META-INF/container.xml", contents: Data(container.utf8), method: .deflated),
            ArchiveItem(path: "content.opf", contents: Data(opf.utf8), method: .deflated),
        ] + names.map { ArchiveItem(path: $0, contents: Data(files[$0]!.utf8), method: .deflated) }, to: url)
        return url
    }
}
