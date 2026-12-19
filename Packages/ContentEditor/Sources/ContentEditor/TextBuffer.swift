import EPUBCore
import Foundation

/// How a text file's bytes encode its text: the encoding, whether they start with a byte order mark, and the line break
/// they use.
public struct TextFormat: Hashable, Sendable {
    public enum Encoding: Hashable, Sendable { case utf8, utf16LittleEndian, utf16BigEndian }

    public let encoding: Encoding
    public let hasByteOrderMark: Bool
    /// "\r\n" when every line of the file ends that way, and the text shows them as "\n"; otherwise "\n", and the text
    /// shows line breaks as they are.
    public let lineBreak: String
}

/// One file's text, open for editing. The text shows each line break as "\n"; writing it back restores the file's
/// encoding, byte order mark and line breaks. Text that equals the file's as opened writes the bytes it opened with, so
/// opening a file, or typing and then undoing back to the start, changes nothing in it.
public struct TextBuffer: Equatable, Sendable {
    public let path: String
    /// Why a file opens read-only.
    public enum ReadOnlyReason: Equatable, Sendable {
        /// It doesn't decode as UTF-8 or UTF-16, or declares another encoding.
        case notText
        /// The book doesn't let it be edited, such as `mimetype` or a file under `META-INF/`.
        case notEditable
    }

    /// Nil when the file is read-only.
    public let format: TextFormat?
    public let readOnlyReason: ReadOnlyReason?
    public var isReadOnly: Bool { readOnlyReason != nil }
    /// Why the book refused the text when it was last committed: it stays shown, not committed, until typing changes.
    public internal(set) var refusal: EPUBError?
    /// What the editor shows, including typing not yet committed to the book.
    public var text: String
    /// The text as the book holds it.
    public internal(set) var committed: String
    /// The bytes the file had when it was opened, or rewritten by a file operation, and their text.
    let openedBytes: Data
    let openedText: String
    /// This file's typing undo: the committed texts before each commit, and those undone.
    var past: [String] = []
    var future: [String] = []

    /// Opens `bytes` as the text of the file at `path`; read-only when they don't decode or `editable` is false.
    public init(path: String, bytes: Data, editable: Bool = true) {
        self.path = path
        openedBytes = bytes
        let decoded = editable ? Self.decode(bytes) : nil
        format = decoded?.1
        readOnlyReason = decoded != nil ? nil : editable ? .notText : .notEditable
        openedText = decoded?.0 ?? ""
        text = openedText
        committed = openedText
    }

    public var hasUncommittedText: Bool { !Self.same(text, committed) }
    public var canUndoTyping: Bool { !past.isEmpty || hasUncommittedText }
    public var canRedoTyping: Bool { !future.isEmpty }

    /// The file's bytes with `text`.
    public var bytes: Data { bytes(for: text) }

    func bytes(for text: String) -> Data {
        guard let format, !Self.same(text, openedText) else { return openedBytes }
        let lines = format.lineBreak == "\n" ? text : text.replacing("\n", with: format.lineBreak)
        switch format.encoding {
        case .utf8: return (format.hasByteOrderMark ? Data([0xEF, 0xBB, 0xBF]) : Data()) + Data(lines.utf8)
        case .utf16LittleEndian:
            return (format.hasByteOrderMark ? Data([0xFF, 0xFE]) : Data()) + Data(lines.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        case .utf16BigEndian:
            return (format.hasByteOrderMark ? Data([0xFE, 0xFF]) : Data()) + Data(lines.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
        }
    }

    /// The same code points: Swift's `==` treats differently composed letters as equal, and those write other bytes.
    static func same(_ a: String, _ b: String) -> Bool { a.unicodeScalars.elementsEqual(b.unicodeScalars) }

    /// The text and format of `bytes`, from the byte order mark, else from how `<?xml` is encoded and what the
    /// declaration names, else UTF-8.
    static func decode(_ bytes: Data) -> (String, TextFormat)? {
        let start = Array(bytes.prefix(4))
        let encoding: TextFormat.Encoding, bom: Int
        switch start {
        case let s where s.starts(with: [0xEF, 0xBB, 0xBF]): (encoding, bom) = (.utf8, 3)
        case let s where s.starts(with: [0xFF, 0xFE]): (encoding, bom) = (.utf16LittleEndian, 2)
        case let s where s.starts(with: [0xFE, 0xFF]): (encoding, bom) = (.utf16BigEndian, 2)
        case [0x3C, 0x00, 0x3F, 0x00]: (encoding, bom) = (.utf16LittleEndian, 0)
        case [0x00, 0x3C, 0x00, 0x3F]: (encoding, bom) = (.utf16BigEndian, 0)
        default: (encoding, bom) = (.utf8, 0)
        }
        let payload = bytes.dropFirst(bom)
        let decoded: String? = switch encoding {
        case .utf8: String(data: payload, encoding: .utf8)
        case .utf16LittleEndian: payload.count.isMultiple(of: 2) ? String(data: payload, encoding: .utf16LittleEndian) : nil
        case .utf16BigEndian: payload.count.isMultiple(of: 2) ? String(data: payload, encoding: .utf16BigEndian) : nil
        }
        // NULs are UTF-16 read as UTF-8, or not text at all.
        guard let decoded, !decoded.unicodeScalars.contains("\0"), declaredEncodingAgrees(in: decoded, with: encoding)
        else { return nil }
        let lineBreak = endsEveryLineWithCRLF(decoded) ? "\r\n" : "\n"
        let text = lineBreak == "\n" ? decoded : decoded.replacing("\r\n", with: "\n")
        return (text, TextFormat(encoding: encoding, hasByteOrderMark: bom > 0, lineBreak: lineBreak))
    }

    /// Whether the text has line breaks and each is CR LF. One that mixes them is shown as it is, so the lines not typed
    /// in keep theirs.
    private static func endsEveryLineWithCRLF(_ text: String) -> Bool {
        var previous: Unicode.Scalar?, beforePrevious: Unicode.Scalar?, crlf = 0
        for scalar in text.unicodeScalars {
            if scalar == "\n" {
                // A CR before the CR LF is a character of the line, which the swap would join to the break.
                guard previous == "\r", beforePrevious != "\r" else { return false }
                crlf += 1
            }
            beforePrevious = previous
            previous = scalar
        }
        return crlf > 0
    }

    /// An XML declaration's encoding, if it names one, is the one the bytes are in.
    private static func declaredEncodingAgrees(in text: String, with encoding: TextFormat.Encoding) -> Bool {
        guard text.hasPrefix("<?xml"), let end = text.firstRange(of: "?>") else { return true }
        let declaration = text[..<end.lowerBound]
        guard let match = declaration.firstMatch(of: /encoding\s*=\s*["']([^"']*)["']/) else { return true }
        let name = match.output.1.lowercased()
        return switch encoding {
        case .utf8: name == "utf-8" || name == "utf8"
        case .utf16LittleEndian, .utf16BigEndian: name.hasPrefix("utf-16") || name.hasPrefix("utf16")
        }
    }
}
