import EPUBCore
import Foundation
import Testing

/// Identifiers and series, each written in its EPUB 3 and EPUB 2 forms.
@Suite struct IdentifierSeriesTests {
    typealias Identifier = BookMetadata.Identifier
    typealias Series = BookMetadata.Series

    @Test func epub3ISBNsAreTypedWithONIXCodes() throws {
        let edit = try Edit("epub3-minimal") {
            $0.identifiers += [Identifier(value: "9780306406157", scheme: "ISBN"), Identifier(value: "0-306-40615-2", scheme: "ISBN"),
                               Identifier(value: "10.1000/182", scheme: "DOI")]
        }
        let package = try SavedPackage(edit.package)
        let identifiers = package.dc("identifier").dropFirst()
        #expect(identifiers.map(\.text) == ["9780306406157", "0-306-40615-2", "10.1000/182"])
        let types = identifiers.map { package.refinements(of: $0, "identifier-type") }
        #expect(types.map { $0.map(\.text) } == [["15"], ["02"], ["DOI"]])
        #expect(types.map { $0.map { $0.plainAttribute("scheme") } } == [["onix:codelist5"], ["onix:codelist5"], [nil]])
        #expect(package.misplacedElements == [])
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }

    @Test func epub2IdentifiersHaveAnOPFScheme() throws {
        let edit = try Edit("epub2-minimal") { $0.identifiers.append(Identifier(value: "9780306406157", scheme: "ISBN")) }
        let package = try SavedPackage(edit.package)
        #expect(package.dc("identifier").map { $0.opfAttribute("scheme") } == [nil, "ISBN"])
        #expect(package.metas("property", "identifier-type").isEmpty)
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }

    @Test func aChangedSchemeReplacesTheOldOne() throws {
        let edit = try Edit("epub3-multiple-identifiers") {
            $0.identifiers[3].scheme = "DOI"
            $0.identifiers[4].scheme = nil
        }
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }

    @Test(arguments: ["epub3-reflowable", "epub2-reflowable"])
    func theUniqueIdentifierCannotBeRemoved(_ name: String) throws {
        var document = try Fixtures.open(name)
        let original = document.metadata
        var metadata = original
        metadata.identifiers.removeFirst()
        #expect(throws: EPUBError.uniqueIdentifierRemoved) { try document.replaceMetadata(with: metadata) }
        #expect(document.metadata == original)
    }

    @Test func theUniqueIdentifierCanChange() throws {
        let edit = try Edit("epub3-reflowable") { $0.identifiers[0].value = "urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-0000000000ff" }
        #expect(try edit.packageText == #require(edit.originalPackageText.replacing([
            ("8f1c-000000000001</dc:identifier>", "8f1c-0000000000ff</dc:identifier>")])))
    }

    @Test func aRemovedIdentifierTakesItsTypeWithIt() throws {
        let edit = try Edit("epub3-multiple-identifiers") { $0.identifiers.remove(at: 1) }
        #expect(try edit.packageText == #require(edit.originalPackageText.replacing([("""

                <dc:identifier id="isbn13">9784101010014</dc:identifier>
                <meta refines="#isbn13" property="identifier-type" scheme="onix:codelist5">15</meta>
            """, "")])))
    }

    @Test func epub3SeriesIsACollectionAndCalibreMeta() throws {
        let edit = try Edit("epub3-minimal") { $0.series = Series(name: "芥川龍之介短編集", number: Decimal(string: "2.5")) }
        let package = try SavedPackage(edit.package)
        let collections = package.metas("property", "belongs-to-collection")
        #expect(collections.map(\.text) == ["芥川龍之介短編集"])
        #expect(collections.map { package.refinements(of: $0, "collection-type").map(\.text) } == [["series"]])
        #expect(collections.map { package.refinements(of: $0, "group-position").map(\.text) } == [["2.5"]])
        #expect(package.metas("name", "calibre:series").map { $0.plainAttribute("content") } == ["芥川龍之介短編集"])
        #expect(package.metas("name", "calibre:series_index").map { $0.plainAttribute("content") } == ["2.5"])
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }

    @Test func epub2SeriesIsCalibreMeta() throws {
        let edit = try Edit("epub2-minimal") { $0.series = Series(name: "Austen", number: 2) }
        let package = try SavedPackage(edit.package)
        #expect(package.metas("property", "belongs-to-collection").isEmpty)
        #expect(package.metas("name", "calibre:series").map { $0.plainAttribute("content") } == ["Austen"])
        #expect(package.metas("name", "calibre:series_index").map { $0.plainAttribute("content") } == ["2"])
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }

    @Test func aSeriesNumberChangesInEveryFormPresent() throws {
        let calibre = try Edit("epub3-calibre") { $0.series?.number = 3 }
        #expect(try calibre.packageText == #require(calibre.originalPackageText.replacing([
            (#"property="group-position">2.5<"#, #"property="group-position">3<"#),
            (#"name="calibre:series_index" content="2.5""#, #"name="calibre:series_index" content="3""#)])))

        let epub2 = try Edit("epub2-reflowable") { $0.series?.number = 2 }
        #expect(try epub2.packageText == #require(epub2.originalPackageText.replacing([
            (#"name="calibre:series_index" content="1.0""#, #"name="calibre:series_index" content="2""#)])))
    }

    @Test func anEPUB3SeriesEditAddsTheCalibreMetaItLacked() throws {
        let edit = try Edit("epub3-reflowable") { $0.series = Series(name: "The Adventures of Sherlock Holmes", number: 1) }
        let package = try SavedPackage(edit.package)
        #expect(package.metas("property", "belongs-to-collection").map(\.text) == ["The Adventures of Sherlock Holmes"])
        #expect(package.metas("name", "calibre:series").map { $0.plainAttribute("content") } == ["The Adventures of Sherlock Holmes"])
        #expect(package.metas("name", "calibre:series_index").map { $0.plainAttribute("content") } == ["1"])
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }

    @Test func aSeriesWithoutANumberDropsEveryNumber() throws {
        let edit = try Edit("epub3-calibre") { $0.series?.number = nil }
        let package = try edit.packageText
        #expect(!package.contains("group-position") && !package.contains("series_index"))
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }

    @Test func clearingTheSeriesRemovesItsCollectionsAndLeavesASet() throws {
        let edit = try Edit("epub3-refines-chains") { $0.series = nil }
        let package = try edit.packageText
        #expect(!package.contains("tusitala") && !package.contains("Volume Twelve"))
        #expect(package.contains(##"<meta refines="#set" property="collection-type">set</meta>"##))
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }
}
