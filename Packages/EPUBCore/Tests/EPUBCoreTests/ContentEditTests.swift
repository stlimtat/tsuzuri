import Archive
import EPUBCore
import Foundation
import Testing

/// M3's working copy: an entry's bytes replaced, the package read again from new OPF bytes, and the save check that
/// blocks a book other readers would reject.
@Suite struct ContentEditTests {
    static let chapter = Data("""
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
        #expect(document.package == .parsed(Package(
            version: document.version, manifest: document.manifest, spine: document.spine,
            coverItem: document.coverItem)))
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
        try document.replaceContents(of: path, with: Self.chapter)
        #expect(try document.contents(of: path) == Self.chapter)

        let source = try ArchiveReader(contentsOf: Fixtures.url(name))
        let saved = try ArchiveReader(contentsOf: save(document))
        #expect(saved.entries.map(\.path) == ["mimetype"] + source.entries.map(\.path).filter { $0 != "mimetype" })
        for entry in source.entries where entry.path != "mimetype" {
            let expected = entry.path == path ? Self.chapter : try source.data(for: entry.path)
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
        try document.replaceContents(of: "OEBPS/chapter.xhtml", with: Self.chapter)

        let saved = try save(document)
        #expect(try EPUBDocument(contentsOf: saved).metadata.title == "Rashōmon")
        #expect(try ArchiveReader(contentsOf: saved).data(for: "OEBPS/chapter.xhtml") == Self.chapter)
    }

    @Test(arguments: ["mimetype", "META-INF/container.xml", "OEBPS/unlisted.xhtml"])
    func entriesOutsideTheManifestAreRefused(_ path: String) throws {
        var document = try Fixtures.open("epub3-minimal")
        #expect(throws: EPUBError.entryNotEditable(path)) {
            try document.replaceContents(of: path, with: Self.chapter)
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
        let source = try book(chapters: [
            "one.xhtml": "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>Broken</body></html>",
            "two.xhtml": "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>Fine</p></body></html>",
        ])
        var document = try EPUBDocument(contentsOf: source)
        try document.replaceContents(of: "two.xhtml", with: Self.chapter)
        #expect(document.saveProblems() == [])
        let saved = try ArchiveReader(contentsOf: save(document))
        #expect(try saved.data(for: "two.xhtml") == Self.chapter)
    }

    /// The fixture lists a remote item, an item above the root and an itemref naming no item.
    @Test func problemsTheBookArrivedWithDoNotBlockTheSave() throws {
        var document = try Fixtures.open("epub2-opf-in-subfolder")
        try document.replaceContents(of: try firstFile(document), with: Self.chapter)
        var metadata = document.metadata
        metadata.title = "Moby-Dick; or, The Whale"
        try document.replaceMetadata(with: metadata)
        #expect(document.saveProblems() == [])
        _ = try save(document)
    }

    @Test func aFileTheBookArrivedWithoutDoesNotBlockTheSave() throws {
        let source = try book(chapters: ["one.xhtml": "<p>One</p>"], unpacked: ["lost.xhtml"])
        var document = try EPUBDocument(contentsOf: source)
        try document.replaceContents(of: "one.xhtml", with: Self.chapter)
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
        let source = try book(chapters: ["one.xhtml": "<p>Broken"])
        var document = try EPUBDocument(contentsOf: source)
        try document.replaceContents(of: "one.xhtml", with: Data("<p>Broken".utf8))
        #expect(document.saveProblems() == [])
    }

    // MARK: Value semantics

    @Test func savingAnEarlierValueGivesTheEarlierBytes() throws {
        let original = try Fixtures.open("epub3-reflowable")
        var edited = original
        try edited.replaceContents(of: try firstFile(edited), with: Self.chapter)
        let opf = try text(edited, edited.packagePath).replacingOccurrences(of: "<spine", with: "<spine ")
        try edited.replaceContents(of: edited.packagePath, with: Data(opf.utf8))

        let source = try ArchiveReader(contentsOf: Fixtures.url("epub3-reflowable"))
        let saved = try ArchiveReader(contentsOf: save(original))
        for entry in source.entries where entry.path != "mimetype" {
            #expect(try saved.data(for: entry.path) == source.data(for: entry.path), "\(entry.path)")
        }
    }

    // MARK: Helpers

    /// A minimal EPUB 3 whose reading order is `chapters`, in name order, each with the given markup. The manifest also
    /// lists `unpacked`, which the archive lacks.
    func book(chapters: [String: String], unpacked: [String] = []) throws -> URL {
        let names = chapters.keys.sorted()
        let items = (names + unpacked).enumerated()
            .map { "<item id=\"c\($0)\" href=\"\($1)\" media-type=\"application/xhtml+xml\"/>" }
        let itemrefs = names.indices.map { "<itemref idref=\"c\($0)\"/>" }
        let opf = """
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-0000000000ff</dc:identifier>
                <dc:title>Test</dc:title>
                <dc:language>en</dc:language>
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
        ] + names.map { ArchiveItem(path: $0, contents: Data(chapters[$0]!.utf8), method: .deflated) }, to: url)
        return url
    }
}
