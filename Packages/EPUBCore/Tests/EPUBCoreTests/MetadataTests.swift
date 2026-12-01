import EPUBCore
import Foundation
import Testing

/// Every `BookMetadata` field read from its EPUB 3 form (`dc:*`, `refines` meta, collections) and its EPUB 2 form
/// (`opf:` attributes, calibre meta), with the values the fixture's package document states.
@Suite struct MetadataTests {
    typealias Author = BookMetadata.Author
    typealias Contributor = BookMetadata.Contributor
    typealias Identifier = BookMetadata.Identifier

    @Test func everyFieldReadsFromItsEPUB3Form() throws {
        let metadata = try Fixtures.open("epub3-reflowable").metadata
        #expect(metadata == BookMetadata(
            title: "The Adventures of Sherlock Holmes",
            sortTitle: "Adventures of Sherlock Holmes, The",
            authors: [Author(name: "Arthur Conan Doyle", fileAs: "Doyle, Arthur Conan")],
            series: BookMetadata.Series(name: "Sherlock Holmes", number: 3),
            cover: .manifestItem(id: "cover"),
            identifiers: [Identifier(value: "urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000001"),
                          Identifier(value: "urn:isbn:9780306406157")],
            publisher: "George Newnes",
            date: "1892-10-14",
            languages: ["en"],
            description: "Twelve stories of the consulting detective.",
            subjects: ["Detective and mystery stories", "England -- Fiction"],
            contributors: [Contributor(name: "Sidney Paget", fileAs: "Paget, Sidney", role: .illustrator)]))
        #expect(metadata.identifiers.map(\.isISBN) == [false, true])
    }

    @Test func everyFieldReadsFromItsEPUB2Form() throws {
        let metadata = try Fixtures.open("epub2-reflowable").metadata
        #expect(metadata == BookMetadata(
            title: "A Study in Scarlet",
            sortTitle: "Study in Scarlet, A",
            authors: [Author(name: "Arthur Conan Doyle", fileAs: "Doyle, Arthur Conan")],
            series: BookMetadata.Series(name: "Sherlock Holmes", number: 1),
            cover: .manifestItem(id: "cover-image"),
            identifiers: [Identifier(value: "5c0e4a0e-1d1a-4f57-8f1c-000000000002", scheme: "UUID"),
                          Identifier(value: "9781861972712", scheme: "ISBN")],
            publisher: "Ward Lock & Co",
            date: "1887-11",
            languages: ["en"],
            description: "<p>The first appearance of Sherlock Holmes.</p>",
            subjects: ["Detective and mystery stories"],
            contributors: [Contributor(name: "Charles Doyle", fileAs: "Doyle, Charles", role: .illustrator)]))
        #expect(metadata.identifiers.map(\.isISBN) == [false, true])
    }

    @Test func calibresEPUB3FormsReadAsOne() throws {
        let metadata = try Fixtures.open("epub3-calibre").metadata
        #expect(metadata == BookMetadata(
            title: "The Sign of the Four",
            sortTitle: "Sign of the Four, The",
            authors: [Author(name: "Arthur Conan Doyle", fileAs: "Doyle, Arthur Conan")],
            series: BookMetadata.Series(name: "Sherlock Holmes", number: Decimal(string: "2.5")),
            cover: .manifestItem(id: "cover"),
            identifiers: [Identifier(value: "urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000003"),
                          Identifier(value: "5c0e4a0e-calibre-3", scheme: "calibre")],
            publisher: "Spencer Blackett",
            date: "1890-02-01T00:00:00+00:00",
            languages: ["en"]))
    }

    @Test func japaneseMetadataKeepsItsKanaFileAs() throws {
        let metadata = try Fixtures.open("epub3-japanese-vertical").metadata
        #expect(metadata == BookMetadata(
            title: "吾輩は猫である",
            sortTitle: "ワガハイハネコデアル",
            authors: [Author(name: "夏目 漱石", fileAs: "ナツメ, ソウセキ")],
            identifiers: [Identifier(value: "urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000005"),
                          Identifier(value: "urn:isbn:9784003101018")],
            publisher: "大倉書店",
            date: "1905-10-06",
            languages: ["ja"],
            contributors: [Contributor(name: "中村 不折", role: .illustrator)]))
    }

    @Test func refinementChainsDisplayOrderAndCollectionsResolve() throws {
        let metadata = try Fixtures.open("epub3-refines-chains").metadata
        #expect(metadata.authors == [Author(name: "Robert Louis Stevenson", fileAs: "Stevenson, Robert Louis"),
                                     Author(name: "Lloyd Osbourne", fileAs: "Osbourne, Lloyd")])
        #expect(metadata.contributors == [Contributor(name: "Sidney Colvin", role: .editor)])
        #expect(metadata.series == BookMetadata.Series(name: "Tusitala Edition", number: 12))
    }

    @Test func prefixesAreReadByNamespaceNotSpelling() throws {
        let metadata = try Fixtures.open("epub3-odd-prefixes").metadata
        #expect(metadata == BookMetadata(
            title: "Alice's Adventures in Wonderland",
            authors: [Author(name: "Lewis Carroll", fileAs: "Carroll, Lewis")],
            identifiers: [Identifier(value: "urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000007")],
            publisher: "Macmillan",
            languages: ["en"],
            contributors: [Contributor(name: "John Tenniel", fileAs: "Tenniel, John", role: .illustrator)]))
    }

    @Test func identifiersKeepTheirSchemesAndMarkISBNs() throws {
        let identifiers = try Fixtures.open("epub3-multiple-identifiers").metadata.identifiers
        #expect(identifiers == [
            Identifier(value: "urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000008"),
            Identifier(value: "9784101010014", scheme: "ISBN"),
            Identifier(value: "0-306-40615-2", scheme: "ISBN"),
            Identifier(value: "10.1000/182", scheme: "06"),
            Identifier(value: "frankenstein-8", scheme: "calibre"),
        ])
        #expect(identifiers.map(\.isISBN) == [false, true, true, false, false])
    }

    @Test(arguments: [
        ("epub3-minimal", BookMetadata(title: "羅生門", identifiers: [Identifier(value: "urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000010")], languages: ["ja"])),
        ("epub2-minimal", BookMetadata(title: "Pride and Prejudice", identifiers: [Identifier(value: "urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000011")], languages: ["en"])),
    ])
    func missingOptionalFieldsReadAsAbsent(_ name: String, _ expected: BookMetadata) throws {
        #expect(try Fixtures.open(name).metadata == expected)
    }

    @Test func legacyMetadataGroupsAndADocumentTypeDeclarationRead() throws {
        #expect(try Fixtures.open("epub2-oeb-legacy").metadata == BookMetadata(
            title: "Treasure Island",
            authors: [Author(name: "Robert Louis Stevenson")],
            cover: .manifestItem(id: "cover"),
            identifiers: [Identifier(value: "urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000018")],
            languages: ["en"]))
    }

    @Test func aLatin1PackageReadsAsUnicode() throws {
        #expect(try Fixtures.open("epub2-latin1").metadata == BookMetadata(
            title: "Germinal",
            authors: [Author(name: "Émile Zola", fileAs: "Zola, Émile")],
            identifiers: [Identifier(value: "urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000019")],
            publisher: "G. Charpentier",
            languages: ["fr"],
            subjects: ["Mineurs -- Romans"]))
    }

    @Test func metadataSurvivesJSON() throws {
        let metadata = try Fixtures.open("epub3-calibre").metadata
        let decoded = try JSONDecoder().decode(BookMetadata.self, from: JSONEncoder().encode(metadata))
        #expect(decoded == metadata)
        let newCover = BookMetadata(cover: .image(Data([0xFF, 0xD8, 0xFF]), mediaType: "image/jpeg"))
        #expect(try JSONDecoder().decode(BookMetadata.self, from: JSONEncoder().encode(newCover)) == newCover)
    }
}
