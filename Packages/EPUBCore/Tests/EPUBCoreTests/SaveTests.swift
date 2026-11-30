import Archive
import EPUBCore
import Foundation
import Testing

/// Saving without edits writes a new EPUB whose entries are the source's, byte for byte and in the same relative
/// order and compression, with `mimetype` moved first and stored.
@Suite struct SaveTests {
    func saved(_ name: String) throws -> URL {
        let url = try temporaryURL()
        try Fixtures.open(name).save(to: url)
        return url
    }

    @Test(arguments: Fixtures.books)
    func savingKeepsEveryEntryAndPutsMimetypeFirst(_ name: String) throws {
        let source = try ArchiveReader(contentsOf: Fixtures.url(name))
        let result = try ArchiveReader(contentsOf: saved(name))
        let others = source.entries.filter { $0.path != "mimetype" }
        #expect(result.entries.map(\.path) == ["mimetype"] + others.map(\.path))
        #expect(result.entries.first?.method == .stored)
        #expect(Array(result.entries.dropFirst().map(\.method)) == others.map(\.method))
        for entry in others {
            #expect(try result.data(for: entry.path) == source.data(for: entry.path), "\(entry.path)")
        }
    }

    @Test(arguments: Fixtures.books)
    func theSavedBookReopensTheSame(_ name: String) throws {
        let original = try Fixtures.open(name)
        let reopened = try EPUBDocument(contentsOf: saved(name))
        #expect(reopened.version == original.version)
        #expect(reopened.metadata == original.metadata)
        #expect(reopened.manifest == original.manifest)
        #expect(reopened.spine == original.spine)
        #expect(reopened.coverItem == original.coverItem)
    }

    @Test func aMisplacedMimetypeIsTheOnlyThingThatMoves() throws {
        let paths = try ArchiveReader(contentsOf: saved("epub3-mimetype-out-of-place")).entries.map(\.path)
        #expect(paths == ["mimetype", "META-INF/container.xml", "OEBPS/content.opf", "OEBPS/nav.xhtml",
                          "OEBPS/chapter.xhtml", "OEBPS/style.css"])
    }

    @Test func aMissingMimetypeIsAdded() throws {
        let result = try ArchiveReader(contentsOf: saved("epub3-no-mimetype"))
        #expect(result.entries.first?.path == "mimetype")
        #expect(try result.data(for: "mimetype") == Data("application/epub+zip".utf8))
    }

    /// EPUB's OCF: readers find `mimetype` at a fixed offset, so it is stored with no extra field. The source
    /// fixture has it deflated and with an Info-ZIP extra field.
    @Test func mimetypeSitsWhereOCFRequires() throws {
        let bytes = try Data(contentsOf: saved("epub3-mimetype-deflated-extra-field"))
        #expect(bytes[0..<4] == Data([0x50, 0x4B, 0x03, 0x04]), "local file header")
        #expect(bytes[8..<10] == Data([0, 0]), "stored")
        #expect(bytes[26..<28] == Data([8, 0]), "name length")
        #expect(bytes[28..<30] == Data([0, 0]), "extra field length")
        #expect(bytes[30..<38] == Data("mimetype".utf8))
        #expect(bytes[38..<58] == Data("application/epub+zip".utf8))
    }

    @Test func savingOverTheOpenedFileIsRefusedAndLeavesItAlone() throws {
        let url = try temporaryURL()
        try FileManager.default.copyItem(at: Fixtures.url("epub3-mimetype-out-of-place"), to: url)
        let before = try Data(contentsOf: url)
        let document = try EPUBDocument(contentsOf: url)
        #expect(throws: EPUBError.destinationIsSource) { try document.save(to: url) }
        #expect(throws: EPUBError.destinationIsSource) {
            try document.save(to: url.deletingLastPathComponent().appending(path: "./book.epub"))
        }
        #expect(try Data(contentsOf: url) == before)
    }
}
