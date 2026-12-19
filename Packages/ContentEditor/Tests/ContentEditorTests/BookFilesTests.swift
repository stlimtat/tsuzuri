import ContentEditor
import EPUBCore
import Foundation
import Testing

/// The file browser's list: the book's files in the sections the user finds them in, and what opening each does.
@Suite struct BookFilesTests {
    func paths(_ files: BookFiles) -> [BookFiles.Section: [String]] {
        Dictionary(uniqueKeysWithValues: files.groups.map { ($0.section, $0.files.map(\.path)) })
    }

    @Test func sectionsComeInTheirOrderWithTheReadingOrderFirst() throws {
        let files = BookFiles(try Fixture.open("epub3-fixed-layout"))
        #expect(files.groups.map(\.section) == [.readingOrder, .styles, .images, .fonts, .other])
        #expect(paths(files)[.readingOrder] == ["page1.xhtml", "page2.xhtml"].map { "OEBPS/\($0)" })
        #expect(paths(files)[.images] == ["image1.png", "image2.png"].map { "OEBPS/\($0)" })
    }

    @Test func eachFileIsInTheSectionOfItsKind() throws {
        let calibre = paths(BookFiles(try Fixture.open("epub3-calibre")))
        #expect(calibre[.readingOrder] == ["OEBPS/chapter.xhtml"])
        #expect(calibre[.styles] == ["OEBPS/style.css"])
        #expect(calibre[.images] == ["OEBPS/cover.png"])
        #expect(calibre[.fonts] == [])
        // The package document and the table of contents are files of the book too.
        #expect(calibre[.other] == ["OEBPS/content.opf", "OEBPS/nav.xhtml"])

        #expect(paths(BookFiles(try Fixture.open("epub3-font-obfuscation")))[.fonts] == ["OEBPS/fonts/serif.otf"])
        let epub2 = paths(BookFiles(try Fixture.open("epub2-reflowable")))
        // An XHTML file outside the reading order is among the other files.
        #expect(epub2[.other] == ["OEBPS/content.opf", "OEBPS/toc.ncx", "OEBPS/cover.xhtml"])
    }

    @Test func fontsAreKnownByTheirOlderMediaTypesToo() {
        for type in ["font/otf", "font/woff2", "application/font-woff", "application/vnd.ms-opentype", "application/x-font-ttf"] {
            #expect(BookFiles.section(ofMediaType: type) == .fonts, "\(type)")
        }
        #expect(BookFiles.section(ofMediaType: "image/svg+xml") == .images)
        #expect(BookFiles.section(ofMediaType: "application/smil+xml") == .other)
    }

    @Test func markupAndStylesOpenAsTextImagesAsPicturesAndTheRestNot() throws {
        let files = BookFiles(try Fixture.open("epub2-reflowable")).groups.flatMap(\.files)
        let opening = Dictionary(uniqueKeysWithValues: files.map { ($0.name, $0.opening) })
        #expect(opening == ["chapter.xhtml": .text, "style.css": .text, "cover.png": .picture, "content.opf": .text,
                            "toc.ncx": .text, "cover.xhtml": .text])
        let font = try #require(BookFiles(try Fixture.open("epub3-font-obfuscation")).groups.flatMap(\.files).first { $0.name == "serif.otf" })
        #expect(font.opening == .none)
    }

    @Test func onlyReadingOrderFilesCarryTheirPlaceInIt() throws {
        let files = BookFiles(try Fixture.open("epub3-fixed-layout"))
        #expect(files.groups[0].files.map { $0.spineItem?.item.id } == ["page1", "page2"])
        #expect(files.groups.dropFirst().flatMap(\.files).allSatisfy { $0.spineItem == nil })
    }

    @Test func aMalformedPackageListsItsLastGoodFilesAndSaysWhere() throws {
        var document = try Fixture.open("epub3-calibre")
        #expect(BookFiles(document).packageProblem == nil)
        try document.replaceContents(of: Fixture.package, with: Data("<package>\n<oops".utf8))
        let files = BookFiles(document)
        #expect(paths(files)[.readingOrder] == ["OEBPS/chapter.xhtml"])
        #expect(files.packageProblem?.line == 2)
    }
}
