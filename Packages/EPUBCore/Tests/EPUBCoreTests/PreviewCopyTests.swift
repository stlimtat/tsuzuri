import EPUBCore
import Foundation
import Testing

/// M3.6's preview: the copy of a content document it shows, whose elements carry the line each starts on, and the
/// pages a stylesheet is shown on (#66).
@Suite struct PreviewCopyTests {
    static let page = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head><title>T</title></head>
        <!-- <p>not an element</p> -->
        <body>
        <p
          class="first">One<br/></p>
        <p data-tsuzuri-line="99">Two</p>
        </body>
        </html>
        """

    func numbered(_ data: Data) throws -> Data {
        guard case let .numbered(copy) = PreviewCopy.lineNumbered(data, at: "page.xhtml") else {
            throw CancellationError()
        }
        return copy
    }

    func numbered(_ text: String) throws -> String {
        String(decoding: try numbered(Data(text.utf8)), as: UTF8.self)
    }

    @Test func eachElementCarriesTheLineItsStartTagBeginsOn() throws {
        let copy = try numbered(Self.page)
        #expect(copy.contains(#"<html xmlns="http://www.w3.org/1999/xhtml" data-tsuzuri-line="3">"#), "\(copy)")
        #expect(copy.contains(#"<head data-tsuzuri-line="4"><title data-tsuzuri-line="4">"#), "\(copy)")
        #expect(copy.contains("""
            <p
              class="first" data-tsuzuri-line="7">One<br data-tsuzuri-line="8"/></p>
            """), "\(copy)")
        #expect(copy.contains("<!-- <p>not an element</p> -->"), "A comment changed: \(copy)")
    }

    @Test func aLineTheFileAlreadyGivesIsReplacedNotRepeated() throws {
        let copy = try numbered(Self.page)
        #expect(copy.contains(#"<p data-tsuzuri-line="9">Two</p>"#), "\(copy)")
        #expect(!copy.contains(#""99""#), "\(copy)")
        // The copy is still well-formed, so it numbers again alike.
        #expect(try numbered(copy) == copy)
    }

    @Test func aFileThatIsntWellFormedGivesTheLineOfItsFirstProblem() throws {
        let broken = Self.page.replacingOccurrences(of: "<p data-tsuzuri-line=\"99\">Two</p>", with: "<p>Two</b>")
        let result = PreviewCopy.lineNumbered(Data(broken.utf8), at: "page.xhtml")
        guard case let .notWellFormed(problem) = result else { Issue.record("Numbered a file that isn't well-formed"); return }
        #expect(problem.line == 9)
        #expect(problem.path == "page.xhtml")
    }

    @Test func aUTF16FileStaysUTF16() throws {
        let text = "<?xml version=\"1.0\" encoding=\"UTF-16\"?>\n<html xmlns=\"http://www.w3.org/1999/xhtml\"><body/></html>"
        var bytes = Data([0xFF, 0xFE])
        bytes.append(text.data(using: .utf16LittleEndian)!)
        let copy = try numbered(bytes)
        #expect(copy.starts(with: [0xFF, 0xFE]))
        let decoded = try #require(String(data: copy.dropFirst(2), encoding: .utf16LittleEndian))
        #expect(decoded.contains(#"<body data-tsuzuri-line="2"/>"#), "\(decoded)")
    }

    // MARK: Pages a stylesheet shows on

    @Test func theReadingOrderFilesThatLinkAStylesheetAreItsPages() throws {
        let document = try Fixtures.open("epub3-calibre")
        #expect(document.readingOrderFiles(linkingTo: "OEBPS/style.css") == ["OEBPS/chapter.xhtml"])
        #expect(document.readingOrderFiles(linkingTo: "OEBPS/cover.png") == [])
        #expect(document.file("OEBPS/nav.xhtml", linksTo: "OEBPS/chapter.xhtml"))
        #expect(!document.file("OEBPS/chapter.xhtml", linksTo: "OEBPS/nav.xhtml"))
    }

    @Test func aStylesheetLinkedFromAnEditIsFound() throws {
        var document = try Fixtures.open("epub3-calibre")
        let edited = try String(decoding: document.contents(of: "OEBPS/chapter.xhtml"), as: UTF8.self)
            .replacingOccurrences(of: #"href="style.css""#, with: #"href="./other.css""#)
        try document.replaceContents(of: "OEBPS/chapter.xhtml", with: Data(edited.utf8))
        #expect(document.readingOrderFiles(linkingTo: "OEBPS/style.css") == [])
        #expect(document.readingOrderFiles(linkingTo: "OEBPS/other.css") == ["OEBPS/chapter.xhtml"])
    }
}
