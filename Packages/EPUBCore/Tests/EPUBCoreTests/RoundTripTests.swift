import Archive
import EPUBCore
import Foundation
import Testing

/// Every book fixture with every field edited, or every field cleared: it reopens to the metadata it was given, its
/// package's namespaces stay well formed, and every entry but the package document and the cover is copied unchanged
/// after a stored `mimetype`.
@Suite struct RoundTripTests {
    typealias Author = BookMetadata.Author
    typealias Contributor = BookMetadata.Contributor

    @Test(arguments: Fixtures.books)
    func everyFieldEditedReopensTheSame(_ name: String) throws {
        let edit = try Edit(name) {
            $0.title = "The Edited Title"
            $0.sortTitle = "Edited Title, The"
            $0.authors = [Author(name: "First Author", fileAs: "Author, First"), Author(name: "Second Author")]
            $0.series = BookMetadata.Series(name: "Edited Series", number: Decimal(string: "2.5"))
            $0.cover = .image(CoverTests.jpeg, mediaType: "image/jpeg")
            $0.identifiers.append(BookMetadata.Identifier(value: "9780306406157", scheme: "ISBN"))
            $0.publisher = "Edited & Sons"
            $0.date = "2026-11-30"
            $0.languages = ["en", "ja"]
            $0.description = "<p>Edited <em>and</em> described.</p>"
            $0.subjects = ["Fiction", "Edited"]
            $0.contributors = [Contributor(name: "Ed Itor", fileAs: "Itor, Ed", role: .editor),
                               Contributor(name: "Trans Lator", role: MARCRelator(rawValue: "trl"))]
        }
        let reopened = try edit.reopened()
        let cover = try #require(reopened.coverItem)
        var expected = edit.document.metadata
        expected.cover = .manifestItem(id: cover.id)
        #expect(reopened.metadata == expected)
        #expect(try reopened.data(for: cover) == CoverTests.jpeg)
        #expect(try SavedPackage(edit.package).misplacedElements == [])
        try expectUnchanged(edit, except: [edit.original.packagePath, cover.path])
    }

    @Test(arguments: Fixtures.books)
    func everyFieldClearedReopensEmpty(_ name: String) throws {
        let edit = try Edit(name) { $0 = BookMetadata(identifiers: $0.identifiers) }
        #expect(try edit.reopened().metadata == BookMetadata(identifiers: edit.original.metadata.identifiers))
        #expect(try SavedPackage(edit.package).misplacedElements == [])
        try expectUnchanged(edit, except: [edit.original.packagePath])
    }

    /// The saved book's entries are the source's, in order and compression, with `mimetype` first and stored, and
    /// with the same bytes but for `except`. An entry the source lacks may follow them.
    func expectUnchanged(_ edit: Edit, except: [String?]) throws {
        let source = try ArchiveReader(contentsOf: Fixtures.url(edit.name))
        let saved = try ArchiveReader(contentsOf: edit.saved)
        let others = source.entries.filter { $0.path != "mimetype" }
        #expect(saved.entries.first?.path == "mimetype" && saved.entries.first?.method == .stored)
        #expect(Array(saved.entries.dropFirst().prefix(others.count).map(\.path)) == others.map(\.path))
        #expect(Array(saved.entries.dropFirst().prefix(others.count).map(\.method)) == others.map(\.method))
        for entry in others where !except.contains(entry.path) {
            #expect(try saved.data(for: entry.path) == source.data(for: entry.path), "\(entry.path)")
        }
    }
}
