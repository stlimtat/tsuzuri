import Archive
import EPUBCore
import Foundation
import Testing

/// Replacing a document's metadata: the previous value comes back for undo, values are stored as the saved book will
/// read them, and saving rewrites only the bytes of what changed.
@Suite struct EditTests {
    typealias Author = BookMetadata.Author
    typealias Contributor = BookMetadata.Contributor

    @Test func replacingMetadataReturnsThePreviousValueForUndo() throws {
        var document = try Fixtures.open("epub3-reflowable")
        let original = document.metadata
        var edited = original
        edited.title = "A Scandal in Bohemia"

        #expect(try document.replaceMetadata(with: edited) == original)
        #expect(document.metadata == edited)
        #expect(try document.replaceMetadata(with: original) == edited)
        #expect(document.metadata == original)

        let url = try temporaryURL()
        try document.save(to: url)
        let saved = try ArchiveReader(contentsOf: url).data(for: document.packagePath)
        #expect(try saved == ArchiveReader(contentsOf: Fixtures.url("epub3-reflowable")).data(for: document.packagePath))
    }

    @Test func valuesAreStoredAsTheSavedBookReadsThem() throws {
        let edit = try Edit("epub3-minimal") {
            $0.title = "  Rashōmon\r\n"
            $0.sortTitle = " "
            $0.authors = [Author(name: " Ryūnosuke Akutagawa ", fileAs: ""), Author(name: "  ")]
            $0.description = "Line one\r\nLine two\rLine\u{1} three"
            $0.subjects = ["Short stories", "", "\tFiction "]
            $0.series = BookMetadata.Series(name: " ", number: 1)
            $0.contributors = [Contributor(name: "Glenn Shaw", role: MARCRelator(rawValue: " TRL "))]
        }
        #expect(edit.document.metadata == BookMetadata(
            title: "Rashōmon",
            authors: [Author(name: "Ryūnosuke Akutagawa")],
            identifiers: edit.original.metadata.identifiers,
            languages: ["ja"],
            description: "Line one\nLine two\nLine three",
            subjects: ["Short stories", "Fiction"],
            contributors: [Contributor(name: "Glenn Shaw", role: MARCRelator(rawValue: "trl"))]))
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }

    @Test func markupQuotesAndLineBreaksInValuesAreWrittenAsText() throws {
        let title = #"Holmes & Watson <"Two"> 'Cases'"#
        let sortTitle = "Holmes & Watson, \"Two\"\t'Cases'\nand <more>"
        let description = "<p>It's &amp; \"quoted\"</p>\n<p>Second</p>"
        for name in ["epub3-reflowable", "epub2-reflowable"] {
            let edit = try Edit(name) {
                $0.title = title
                $0.sortTitle = sortTitle
                $0.description = description
            }
            let metadata = try edit.reopened().metadata
            #expect(metadata.title == title, "\(name)")
            #expect(metadata.sortTitle == sortTitle, "\(name)")
            #expect(metadata.description == description, "\(name)")
        }
    }

    @Test func aLatin1PackageTakesTextItCannotHoldAsCharacterReferences() throws {
        let edit = try Edit("epub2-latin1") {
            $0.title = "Germinal — édition illustrée ★"
            $0.subjects = ["Mineurs -- Romans", "Grève"]
        }
        #expect(try edit.reopened().metadata == edit.document.metadata)
        #expect(try edit.package.starts(with: Data(#"<?xml version="1.0" encoding="ISO-8859-1"?>"#.utf8)))
    }

    struct ByteEdit: Sendable, CustomTestStringConvertible {
        let name: String
        let change: @Sendable (inout BookMetadata) -> Void
        let replacements: [(String, String)]
        let testDescription: String

        init(_ testDescription: String, _ name: String, _ change: @escaping @Sendable (inout BookMetadata) -> Void,
             _ replacements: [(String, String)]) {
            self.testDescription = testDescription; self.name = name; self.change = change
            self.replacements = replacements
        }
    }

    /// The saved package is the original with only the edited value's bytes changed: its other attributes, the
    /// elements around it and the file's formatting stay byte for byte.
    @Test(arguments: [
        ByteEdit("title, keeping unknown attributes and single quotes", "epub3-unknown-metadata", {
            $0.title = "Kidnapped: Being Memoirs of the Adventures of David Balfour"
        }, [(">Kidnapped</dc:title>", ">Kidnapped: Being Memoirs of the Adventures of David Balfour</dc:title>")]),
        ByteEdit("publisher", "epub3-reflowable", { $0.publisher = "George Newnes Ltd" },
                 [(">George Newnes</dc:publisher>", ">George Newnes Ltd</dc:publisher>")]),
        ByteEdit("publication date beside a modification date", "epub2-reflowable", { $0.date = "1888" },
                 [(">1887-11</dc:date>", ">1888</dc:date>")]),
        ByteEdit("description with markup", "epub2-reflowable", { $0.description = "<p>Holmes & Watson</p>" },
                 [("&lt;p&gt;The first appearance of Sherlock Holmes.&lt;/p&gt;", "&lt;p&gt;Holmes &amp; Watson&lt;/p&gt;")]),
        ByteEdit("EPUB 3 sort title in its refinement and calibre's meta", "epub3-calibre", {
            $0.sortTitle = "Sign of Four, The"
        }, [(#"property="file-as">Sign of the Four, The<"#, #"property="file-as">Sign of Four, The<"#),
            (#"content="Sign of the Four, The""#, #"content="Sign of Four, The""#)]),
        ByteEdit("EPUB 2 sort title in calibre's meta", "epub2-reflowable", { $0.sortTitle = "Scarlet, A Study in" },
                 [(#"content="Study in Scarlet, A""#, #"content="Scarlet, A Study in""#)]),
        ByteEdit("title and sort title cleared with their refinements", "epub3-reflowable", {
            $0.title = nil
            $0.sortTitle = nil
        }, [("""

            <dc:title id="subtitle">Twelve Stories</dc:title>
            <meta refines="#subtitle" property="title-type">subtitle</meta>
            <dc:title id="title">The Adventures of Sherlock Holmes</dc:title>
            <meta refines="#title" property="title-type">main</meta>
            <meta refines="#title" property="file-as">Adventures of Sherlock Holmes, The</meta>
        """, "")]),
        ByteEdit("a subject removed", "epub3-reflowable", { $0.subjects.removeFirst() },
                 [("\n    <dc:subject>Detective and mystery stories</dc:subject>", "")]),
        ByteEdit("a language added after the last", "epub3-reflowable", { $0.languages.append("ja") },
                 [("<dc:language>en</dc:language>", "<dc:language>en</dc:language>\n    <dc:language>ja</dc:language>")]),
        ByteEdit("a language added with the file's tabs and CRLF", "epub3-unknown-metadata", { $0.languages.append("gd") },
                 [("<dc:language>en</dc:language>", "<dc:language>en</dc:language>\r\n\t\t<dc:language>gd</dc:language>")]),
        ByteEdit("a language added before the first", "epub3-minimal", { $0.languages.insert("en", at: 0) },
                 [("<dc:language>ja</dc:language>", "<dc:language>en</dc:language>\n    <dc:language>ja</dc:language>")]),
        ByteEdit("an author renamed, keeping its id and alternate script", "epub3-unknown-metadata", {
            $0.authors[0].name = "R. L. Stevenson"
        }, [(">Robert Louis Stevenson</dc:creator>", ">R. L. Stevenson</dc:creator>")]),
        ByteEdit("EPUB 3 author file-as", "epub3-reflowable", { $0.authors[0].fileAs = "Conan Doyle, Arthur" },
                 [(#"property="file-as">Doyle, Arthur Conan<"#, #"property="file-as">Conan Doyle, Arthur<"#)]),
        ByteEdit("EPUB 2 author file-as, keeping its role", "epub2-reflowable", {
            $0.authors[0].fileAs = "Conan Doyle, Arthur"
        }, [(#"opf:file-as="Doyle, Arthur Conan""#, #"opf:file-as="Conan Doyle, Arthur""#)]),
        ByteEdit("EPUB 3 contributor role", "epub3-reflowable", { $0.contributors[0].role = MARCRelator(rawValue: "art") },
                 [(#"scheme="marc:relators">ill<"#, #"scheme="marc:relators">art<"#)]),
        ByteEdit("EPUB 2 contributor role", "epub2-reflowable", { $0.contributors[0].role = .editor },
                 [(#"opf:role="ill""#, #"opf:role="edt""#)]),
    ])
    func anEditRewritesOnlyItsOwnBytes(_ edit: ByteEdit) throws {
        let saved = try Edit(edit.name, edit.change)
        #expect(try saved.packageText == #require(saved.originalPackageText.replacing(edit.replacements)))
        #expect(try saved.reopened().metadata == saved.document.metadata)
    }

    @Test func whatBookMetadataDoesNotModelSurvivesAnEditOfEveryField() throws {
        let edit = try Edit("epub3-unknown-metadata") {
            $0.title = "Kidnapped: Being Memoirs"
            $0.sortTitle = "Kidnapped"
            $0.authors = [Author(name: "R. L. Stevenson", fileAs: "Stevenson, R. L."), Author(name: "N. C. Wyeth")]
            $0.publisher = "Cassell"
            $0.date = "1886"
            $0.languages = ["en", "gd"]
            $0.description = "Memoirs of the adventures of David Balfour in the year 1751."
            $0.subjects = ["Scotland -- Fiction"]
        }
        let package = try edit.packageText
        for unknown in [
            "<dc:title id='title' xml:lang='en' dir='ltr'>",
            "<meta refines='#title' property='alternate-script' xml:lang='ja'>誘拐されて</meta>",
            #"<dc:creator id="author" xml:lang="en">"#,
            ##"<meta refines="#author" property="alternate-script" xml:lang="ja">ロバート・ルイス・スティーヴンソン</meta>"##,
            "<dc:rights>Public domain in the United States.</dc:rights>",
            "<dc:source>Cassell and Company, 1886</dc:source>",
            #"<meta property="schema:accessMode">textual</meta>"#,
            #"<meta property="schema:accessibilityFeature">structuralNavigation</meta>"#,
            #"<meta property="dcterms:modified">2026-11-27T00:00:00Z</meta>"#,
        ] {
            #expect(package.contains(unknown), "\(unknown)")
        }
        #expect(!package.replacingOccurrences(of: "\r\n", with: "").contains("\n"), "every line ends in CRLF")
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }

    /// Two elements sharing an id make one element's refinements look like the other's, so clearing the title would
    /// also remove the author's file-as that the edit rewrites.
    @Test func aPackageWhoseEditsWouldCollideIsRefusedNotCrashedOn() throws {
        let url = try temporaryURL()
        let package = RefusalTests.minimalPackage.replacingOccurrences(
            of: "<dc:title>Minimal</dc:title>",
            with: ##"<dc:title id="x">Minimal</dc:title><dc:creator id="x">Ann</dc:creator><meta refines="#x" property="file-as">A</meta>"##)
        try ArchiveWriter.write(RefusalTests.minimalBook.dropLast()
                                + [ArchiveItem(path: "content.opf", contents: Data(package.utf8), method: .deflated)], to: url)
        var document = try EPUBDocument(contentsOf: url)
        let original = document.metadata
        var metadata = original
        metadata.title = nil
        metadata.authors = [BookMetadata.Author(name: "Ann", fileAs: "B")]
        #expect { try document.replaceMetadata(with: metadata) } throws: { error in
            guard case .invalidPackage = error as? EPUBError else { return false }
            return true
        }
        #expect(document.metadata == original)
    }

    @Test func clearingTheTitleKeepsTheSortTitle() throws {
        let edit = try Edit("epub3-reflowable") { $0.title = nil }
        #expect(try edit.reopened().metadata == edit.document.metadata)
        #expect(edit.document.metadata.sortTitle == "Adventures of Sherlock Holmes, The")
    }
}
