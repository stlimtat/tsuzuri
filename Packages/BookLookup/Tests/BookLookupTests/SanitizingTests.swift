import BookLookup
import EPUBCore
import Foundation
import Testing

/// ADR 0009: catalog responses are untrusted. Every field is stripped of markup and length-capped before it reaches
/// the UI or an OPF, descriptions become plain text, and a cover is only ever fetched from the catalog's cover host.
@Suite struct SanitizingTests {
    typealias Author = BookMetadata.Author
    typealias Contributor = BookMetadata.Contributor

    /// `openbd-markup` is `openbd-hit` with hostile values put in: markup and entities in the title, a link around a
    /// name, a bidi override and a bell in another, an over-long publisher, a junk language code, a description with
    /// paragraphs, a script and an entity-encoded script, and a cover on a tracker's host.
    @Test func markupIsStrippedAndFieldsAreCapped() async throws {
        let candidates = try await BookLookup([FakeTransport.openBD: .fixture("openbd-markup")])
            .lookup(isbn: ISBN("9784334751364")!).candidates
        try #require(candidates.count == 1)
        let metadata = candidates[0].metadata
        #expect(metadata.title == "変身 掟の前で & 他2編")
        #expect(metadata.authors == [Author(name: "Franz Kafka", fileAs: "Kafka, Franz")])
        #expect(metadata.contributors == [Contributor(name: "丘沢 静也", role: MARCRelator(rawValue: "trl"))])
        #expect(metadata.publisher == String(repeating: "光", count: 200))
        #expect(metadata.languages == ["ja"])
        #expect(metadata.description == "家族の物語を\n虫の視点で描いた「変身」。\n\nカフカの傑作4編。")
        #expect(candidates[0].coverURL == nil)
    }

    @Test func longListsAreCapped() async throws {
        // The work has 95 subjects.
        let candidates = try await BookLookup([FakeTransport.openLibrary: .fixture("openlibrary-isbn-hit")])
            .lookup(isbn: ISBN("9780141439518")!).candidates
        #expect(candidates.first?.metadata.subjects.count == 20)
    }

    @Test func aCandidateWithoutATitleIsDropped() async throws {
        let response = Data(#"""
            {"numFound": 2, "docs": [
              {"key": "/works/OL1W", "title": "<i> </i>",
               "editions": {"docs": [{"title": "  ", "isbn": ["9780141439518"]}]}},
              {"key": "/works/OL2W", "title": "Emma", "editions": {"docs": [{"isbn": ["9780141439587"]}]}}
            ]}
            """#.utf8)
        let candidates = try await BookLookup([FakeTransport.openLibrary: .body(response)])
            .search(title: "Emma", author: "")
        #expect(candidates.map(\.metadata.title) == ["Emma"])
    }
}
