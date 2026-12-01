import EPUBCore
import Foundation
import Testing

/// Authors and contributors: written in each version's form, read back in the order given however the package
/// orders them, and removed with their refinements.
@Suite struct PeopleTests {
    typealias Author = BookMetadata.Author
    typealias Contributor = BookMetadata.Contributor
    static let translator = MARCRelator(rawValue: "trl")

    func addPeople(_ metadata: inout BookMetadata) {
        metadata.authors = [Author(name: "Ryūnosuke Akutagawa", fileAs: "Akutagawa, Ryūnosuke"), Author(name: "Kan Kikuchi")]
        metadata.contributors = [Contributor(name: "Glenn Shaw", fileAs: "Shaw, Glenn", role: Self.translator),
                                 Contributor(name: "Takashi Kojima")]
    }

    @Test func epub3PeopleAreDublinCoreWithRoleAndFileAsRefinements() throws {
        let edit = try Edit("epub3-minimal", addPeople)
        let package = try SavedPackage(edit.package)
        let creators = package.dc("creator")
        #expect(creators.map(\.text) == ["Ryūnosuke Akutagawa", "Kan Kikuchi"])
        for creator in creators {
            let roles = package.refinements(of: creator, "role")
            #expect(roles.map(\.text) == ["aut"])
            #expect(roles.map { $0.plainAttribute("scheme") } == ["marc:relators"])
        }
        #expect(creators.map { package.refinements(of: $0, "file-as").map(\.text) } == [["Akutagawa, Ryūnosuke"], []])
        let contributors = package.dc("contributor")
        #expect(contributors.map(\.text) == ["Glenn Shaw", "Takashi Kojima"])
        #expect(contributors.map { package.refinements(of: $0, "role").map(\.text) } == [["trl"], []])
        #expect(contributors.map { package.refinements(of: $0, "file-as").map(\.text) } == [["Shaw, Glenn"], []])
        #expect(package.misplacedElements == [])
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }

    @Test func epub2PeopleAreDublinCoreWithOPFAttributes() throws {
        let edit = try Edit("epub2-minimal", addPeople)
        let package = try SavedPackage(edit.package)
        let creators = package.dc("creator")
        #expect(creators.map(\.text) == ["Ryūnosuke Akutagawa", "Kan Kikuchi"])
        #expect(creators.map { $0.opfAttribute("role") } == ["aut", "aut"])
        #expect(creators.map { $0.opfAttribute("file-as") } == ["Akutagawa, Ryūnosuke", nil])
        let contributors = package.dc("contributor")
        #expect(contributors.map(\.text) == ["Glenn Shaw", "Takashi Kojima"])
        #expect(contributors.map { $0.opfAttribute("role") } == ["trl", nil])
        #expect(contributors.map { $0.opfAttribute("file-as") } == ["Shaw, Glenn", nil])
        #expect(package.metas("property", "role").isEmpty && package.metas("property", "file-as").isEmpty)
        #expect(package.misplacedElements == [])
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }

    @Test(arguments: ["epub3-odd-prefixes", "epub2-oeb-legacy"])
    func newPeopleUseThePrefixesInScope(_ name: String) throws {
        let edit = try Edit(name, addPeople)
        #expect(try SavedPackage(edit.package).misplacedElements == [])
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }

    @Test func anAuthorAddedToADisplaySequenceComesLast() throws {
        let edit = try Edit("epub3-refines-chains") { $0.authors.append(Author(name: "Fanny Van de Grift Stevenson")) }
        #expect(try edit.reopened().metadata.authors.map(\.name)
                == ["Robert Louis Stevenson", "Lloyd Osbourne", "Fanny Van de Grift Stevenson"])
        let package = try edit.packageText
        for unchanged in [##"<meta refines="#osb" property="display-seq">2</meta>"##,
                          ##"<meta refines="#rls" property="display-seq">1</meta>"##] {
            #expect(package.contains(unchanged), "\(unchanged)")
        }
    }

    @Test func anAuthorAddedFirstToADisplaySequenceComesFirst() throws {
        let edit = try Edit("epub3-refines-chains") { $0.authors.insert(Author(name: "Fanny Van de Grift Stevenson"), at: 0) }
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }

    @Test(arguments: ["epub3-refines-chains", "epub3-minimal", "epub2-minimal"])
    func reorderedAuthorsReadInTheNewOrder(_ name: String) throws {
        let twoAuthors = try Edit(name) {
            if $0.authors.count < 2 { $0.authors = [Author(name: "Alpha", fileAs: "A"), Author(name: "Beta")] }
        }
        var document = try twoAuthors.reopened()
        var metadata = document.metadata
        metadata.authors.reverse()
        try document.replaceMetadata(with: metadata)
        let url = try temporaryURL()
        try document.save(to: url)
        #expect(try EPUBDocument(contentsOf: url).metadata == metadata)
    }

    @Test func aRemovedAuthorTakesItsRefinementsWithIt() throws {
        let edit = try Edit("epub3-refines-chains") { $0.authors.removeAll { $0.name == "Robert Louis Stevenson" } }
        let package = try edit.packageText
        #expect(!package.contains("rls"))
        let original = try edit.originalPackageText
        let osbourne = try #require(original.firstMatch(of: #/<dc:creator id="osb">[\s\S]*?display-seq">2</meta>/#))
        #expect(package.contains(osbourne.output))
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }

    @Test func aCreditedCreatorWithoutARoleBecomesAContributor() throws {
        let edit = try Edit("epub3-refines-chains") { $0.contributors = [Contributor(name: "Sidney Colvin")] }
        let reopened = try edit.reopened().metadata
        #expect(reopened.contributors == [Contributor(name: "Sidney Colvin")])
        #expect(reopened.authors == edit.original.metadata.authors)
    }

    @Test func aContributorAddedBeforeACreditedCreatorReadsFirst() throws {
        let edit = try Edit("epub3-refines-chains") { $0.contributors.insert(Contributor(name: "Lloyd Osbourne Jr"), at: 0) }
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }

    @Test func aContributorAddedAfterACreditedCreatorLeavesItAlone() throws {
        let edit = try Edit("epub3-refines-chains") {
            $0.contributors.append(Contributor(name: "Lloyd Osbourne Jr", role: Self.translator))
        }
        #expect(try edit.packageText.contains("""
            <dc:creator id="colvin">Sidney Colvin</dc:creator>
                <meta refines="#colvin" property="role" scheme="marc:relators">edt</meta>
            """))
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }
}
