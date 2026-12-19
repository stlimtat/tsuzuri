import ContentEditor
import Foundation
import Testing

/// A file's text as the editor shows it, and the bytes it is written back as.
@Suite struct TextBufferTests {
    static let crlf = Data("<p>one</p>\r\n<p>two</p>\r\n".utf8)
    static let utf8BOM = Data([0xEF, 0xBB, 0xBF]) + Data("<p>café</p>\n".utf8)
    static let utf16LE = Data([0xFF, 0xFE]) + "<?xml version=\"1.0\" encoding=\"UTF-16\"?><p>猫</p>\n".data(using: .utf16LittleEndian)!
    static let utf16BE = Data([0xFE, 0xFF]) + "<?xml version=\"1.0\" encoding=\"UTF-16\"?><p>猫</p>\n".data(using: .utf16BigEndian)!
    static let utf16LENoBOM = "<?xml version=\"1.0\" encoding=\"UTF-16\"?><p>猫</p>".data(using: .utf16LittleEndian)!

    @Test(arguments: [crlf, utf8BOM, utf16LE, utf16BE, utf16LENoBOM])
    func openingAFileAndTypingBackToItKeepsItsBytes(_ bytes: Data) throws {
        var buffer = TextBuffer(path: "a.xhtml", bytes: bytes)
        #expect(!buffer.isReadOnly)
        #expect(buffer.bytes == bytes)
        let original = buffer.text
        buffer.text = original + "x"
        #expect(buffer.bytes != bytes)
        buffer.text = original
        #expect(buffer.bytes == bytes)
    }

    @Test func lineBreaksAreShownAsOneCharacterAndWrittenAsTheFileHadThem() {
        var buffer = TextBuffer(path: "a.xhtml", bytes: Self.crlf)
        #expect(buffer.text == "<p>one</p>\n<p>two</p>\n")
        buffer.text = "<p>one</p>\n<p>2</p>\n"
        #expect(buffer.bytes == Data("<p>one</p>\r\n<p>2</p>\r\n".utf8))
    }

    @Test(arguments: [(utf8BOM, "café"), (utf16LE, "猫"), (utf16BE, "猫"), (utf16LENoBOM, "猫")])
    func anEditIsWrittenInTheFilesEncodingWithItsByteOrderMark(_ bytes: Data, _ word: String) throws {
        var buffer = TextBuffer(path: "a.xhtml", bytes: bytes)
        #expect(buffer.text.contains(word))
        buffer.text = buffer.text.replacing(word, with: word + "!")
        let reopened = TextBuffer(path: "a.xhtml", bytes: buffer.bytes)
        #expect(reopened.text.contains(word + "!"))
        #expect(buffer.bytes.prefix(2) == bytes.prefix(2), "the byte order mark, or its absence, stays")
        #expect(buffer.bytes.count > bytes.count)
    }

    /// Bytes that aren't the encoding they claim, or an encoding the editor doesn't write, open read-only.
    @Test(arguments: [
        Data([0x3C, 0x70, 0x3E, 0xFF, 0xFE, 0xFD, 0x3C, 0x2F, 0x70, 0x3E]),
        Data("<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><p>caf\u{E9}</p>".data(using: .isoLatin1)!),
        Data("<?xml version='1.0' encoding='Shift_JIS'?><p/>".utf8),
    ])
    func aFileThatDoesNotDecodeOpensReadOnly(_ bytes: Data) {
        let buffer = TextBuffer(path: "a.xhtml", bytes: bytes)
        #expect(buffer.isReadOnly)
        #expect(buffer.bytes == bytes)
    }

    @Test func aDeclarationNamingUTF8IsDecoded() {
        let bytes = Data("<?xml version=\"1.0\" encoding=\"utf-8\"?><p>é</p>".utf8)
        #expect(!TextBuffer(path: "a.xhtml", bytes: bytes).isReadOnly)
    }

    /// QA #64: a file whose lines end in both ways keeps the line breaks of lines not typed in.
    @Test func mixedLineBreaksStayAsTheyWere() {
        let bytes = Data("one\r\ntwo\nthree\r\n".utf8)
        var buffer = TextBuffer(path: "a.css", bytes: bytes)
        buffer.text = buffer.text.replacing("two", with: "2")
        #expect(buffer.bytes == Data("one\r\n2\nthree\r\n".utf8))
    }

    /// Review #64: a CR before a CR LF is a character of the line, kept when another line is edited.
    @Test func aCarriageReturnBeforeALineBreakIsKept() {
        var buffer = TextBuffer(path: "a.xhtml", bytes: Data("<p>one</p>\r\r\n<p>two</p>\r\n".utf8))
        buffer.text = buffer.text.replacing("two", with: "2")
        #expect(buffer.bytes == Data("<p>one</p>\r\r\n<p>2</p>\r\n".utf8))
    }

    /// #53: a file that opens read-only says why.
    @Test func aReadOnlyFileSaysWhy() {
        #expect(TextBuffer(path: "a.css", bytes: Data([0xFF, 0xFE, 0x00])).readOnlyReason == .notText)
        #expect(TextBuffer(path: "mimetype", bytes: Data("x".utf8), editable: false).readOnlyReason == .notEditable)
        #expect(TextBuffer(path: "a.css", bytes: Data("x".utf8)).readOnlyReason == nil)
    }

    /// QA #64: UTF-16 with neither a byte order mark nor a declaration doesn't open as UTF-8 full of NULs.
    @Test(arguments: [
        "<p>猫</p>".data(using: .utf16LittleEndian)!, "body { }".data(using: .utf16BigEndian)!,
    ])
    func utf16WithoutAMarkOrDeclarationOpensReadOnly(_ bytes: Data) {
        #expect(TextBuffer(path: "a.css", bytes: bytes).isReadOnly)
    }

    /// Text equal to the original by Unicode's rules but not in its code points is a change, written as typed.
    @Test func aDifferentlyComposedLetterIsAChange() {
        var buffer = TextBuffer(path: "a.xhtml", bytes: Data("é".utf8))
        buffer.text = "e\u{301}"
        #expect(buffer.bytes == Data("e\u{301}".utf8))
    }
}
