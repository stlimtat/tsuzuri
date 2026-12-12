import Foundation

/// A start-tag scanner over a markup file's original bytes, for rewriting attribute values without re-serialising the
/// file: quoting, entities and whitespace stay as written, and markup that isn't well-formed is read as far as it goes.
/// Comments, CDATA sections, processing instructions, declarations and end tags are skipped.
///
/// The file is held as code units: one per byte for UTF-8 and other ASCII-compatible encodings, one per UTF-16 code
/// unit for UTF-16, which is detected from the BOM or the XML declaration's first bytes. Writing back uses the same
/// encoding, so only the units that were replaced change.
struct MarkupScanner {
    enum Encoding: Equatable {
        /// UTF-8, or an ASCII-compatible encoding Foundation names, for decoding attribute values.
        case ascii(String.Encoding)
        case utf16(bigEndian: Bool)
    }

    struct Tag {
        let name: String
        /// From `<` to the `>` that closes it, or to the end of the file, in units.
        let range: Range<Int>
        let attributes: [Attribute]
    }

    struct Attribute {
        let name: String
        /// Where the attribute's name starts, in units.
        let start: Int
        /// The value between its quotes, in units.
        let valueRange: Range<Int>
        /// The value with entity and character references decoded.
        let value: String
        let raw: String
    }

    let encoding: Encoding
    /// Bytes before the first unit: a UTF-16 BOM.
    private let prefix: Data
    let units: [UInt16]
    private(set) var tags: [Tag] = []

    init(_ data: Data) {
        let bytes = [UInt8](data)
        switch bytes.prefix(4).map({ $0 }) {
        case let b where b.starts(with: [0xFF, 0xFE]):
            (encoding, prefix) = (.utf16(bigEndian: false), Data(bytes.prefix(2)))
        case let b where b.starts(with: [0xFE, 0xFF]):
            (encoding, prefix) = (.utf16(bigEndian: true), Data(bytes.prefix(2)))
        case [0x3C, 0x00, 0x3F, 0x00]: (encoding, prefix) = (.utf16(bigEndian: false), Data())
        case [0x00, 0x3C, 0x00, 0x3F]: (encoding, prefix) = (.utf16(bigEndian: true), Data())
        default: (encoding, prefix) = (.ascii(Self.declaredEncoding(bytes)), Data())
        }
        switch encoding {
        case .ascii: units = bytes.map(UInt16.init)
        case let .utf16(bigEndian):
            let body = bytes.dropFirst(prefix.count)
            units = stride(from: body.startIndex, to: body.endIndex - 1, by: 2).map { index in
                let (first, second) = (UInt16(body[index]), UInt16(body[index + 1]))
                return bigEndian ? first << 8 | second : second << 8 | first
            }
        }
        tags = scan()
    }

    /// The units as bytes in the file's encoding.
    func data(_ units: [UInt16]) -> Data {
        switch encoding {
        case .ascii: return Data(units.map { UInt8(truncatingIfNeeded: $0) })
        case let .utf16(bigEndian):
            var data = prefix
            for unit in units {
                let (high, low) = (UInt8(unit >> 8), UInt8(unit & 0xFF))
                data.append(contentsOf: bigEndian ? [high, low] : [low, high])
            }
            return data
        }
    }

    /// `text` as units: ASCII text is the same in every encoding the scanner reads.
    func units(_ text: String) -> [UInt16] {
        switch encoding {
        case .ascii(.utf8): text.utf8.map(UInt16.init)
        case .ascii: text.unicodeScalars.flatMap { scalar in
            scalar.isASCII ? [UInt16(scalar.value)] : "&#x\(String(scalar.value, radix: 16, uppercase: true));".utf8.map(UInt16.init)
        }
        case .utf16: Array(text.utf16)
        }
    }

    func string(_ range: Range<Int>) -> String {
        let slice = units[range]
        switch encoding {
        case .ascii(.utf8): return String(decoding: slice.map { UInt8(truncatingIfNeeded: $0) }, as: UTF8.self)
        case let .ascii(encoding):
            return String(data: Data(slice.map { UInt8(truncatingIfNeeded: $0) }), encoding: encoding) ?? ""
        case .utf16: return String(decoding: slice, as: UTF16.self)
        }
    }

    /// The units with each range replaced by its text; the ranges must not overlap.
    func replacing(_ replacements: [(range: Range<Int>, text: String)]) -> Data {
        var result: [UInt16] = []
        result.reserveCapacity(units.count)
        var cursor = 0
        for (range, text) in replacements.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            result.append(contentsOf: units[cursor..<range.lowerBound])
            result.append(contentsOf: units(text))
            cursor = range.upperBound
        }
        result.append(contentsOf: units[cursor...])
        return data(result)
    }

    /// The 1-based line and column of `offset`, the column counted in Unicode scalars.
    func position(of offset: Int) -> (line: Int, column: Int) {
        var line = 1, column = 1
        for unit in units[..<offset] {
            if unit == 0x0A { line += 1; column = 1; continue }
            switch encoding {
            case .ascii(.utf8): if unit & 0xC0 != 0x80 { column += 1 }
            case .ascii: column += 1
            case .utf16: if !(0xDC00...0xDFFF).contains(unit) { column += 1 }
            }
        }
        return (line, column)
    }

    // MARK: Scanning

    private static func declaredEncoding(_ bytes: [UInt8]) -> String.Encoding {
        guard bytes.starts(with: Array("<?xml".utf8)), let end = bytes.firstIndex(of: UInt8(ascii: ">")) else { return .utf8 }
        let declaration = String(decoding: bytes[..<end], as: UTF8.self)
        guard let match = declaration.firstMatch(of: /encoding\s*=\s*["']([^"']+)["']/) else { return .utf8 }
        let name = match.output.1.lowercased()
        let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard encoding != kCFStringEncodingInvalidId else { return .utf8 }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
    }

    private func scan() -> [Tag] {
        var tags: [Tag] = []
        var index = 0
        let count = units.count
        func at(_ offset: Int, _ text: String) -> Bool {
            let ascii = Array(text.utf8)
            guard offset + ascii.count <= count else { return false }
            return ascii.indices.allSatisfy { units[offset + $0] == UInt16(ascii[$0]) }
        }
        func skip(past end: String, from start: Int) -> Int {
            var offset = start
            while offset < count, !at(offset, end) { offset += 1 }
            return min(count, offset + end.utf8.count)
        }
        while index < count {
            guard units[index] == 0x3C else { index += 1; continue }
            if at(index, "<!--") { index = skip(past: "-->", from: index + 4); continue }
            if at(index, "<![CDATA[") { index = skip(past: "]]>", from: index + 9); continue }
            if at(index, "<?") { index = skip(past: "?>", from: index + 2); continue }
            if at(index, "<!") { index = skipDeclaration(from: index + 2); continue }
            if at(index, "</") { index = skip(past: ">", from: index + 2); continue }
            guard index + 1 < count, Self.isNameStart(units[index + 1]) else { index += 1; continue }
            let (tag, end) = startTag(at: index)
            tags.append(tag)
            index = end
        }
        return tags
    }

    private func skipDeclaration(from start: Int) -> Int {
        var offset = start, depth = 0
        while offset < units.count {
            switch units[offset] {
            case 0x5B: depth += 1
            case 0x5D: depth -= 1
            case 0x3E where depth <= 0: return offset + 1
            default: break
            }
            offset += 1
        }
        return offset
    }

    private func startTag(at start: Int) -> (Tag, end: Int) {
        let count = units.count
        var offset = start + 1
        let nameStart = offset
        while offset < count, Self.isNameUnit(units[offset]) { offset += 1 }
        let name = string(nameStart..<offset)
        var attributes: [Attribute] = []
        while offset < count {
            while offset < count, Self.isSpace(units[offset]) { offset += 1 }
            guard offset < count else { break }
            if units[offset] == 0x3E { offset += 1; break }
            if units[offset] == 0x2F { offset += 1; continue }
            // A `<` here starts the next tag of a file whose tag was never closed.
            if units[offset] == 0x3C { break }
            let attributeStart = offset
            while offset < count, Self.isNameUnit(units[offset]) { offset += 1 }
            guard offset > attributeStart else { offset += 1; continue }
            let attributeName = string(attributeStart..<offset)
            var cursor = offset
            while cursor < count, Self.isSpace(units[cursor]) { cursor += 1 }
            guard cursor < count, units[cursor] == 0x3D else { continue }
            cursor += 1
            while cursor < count, Self.isSpace(units[cursor]) { cursor += 1 }
            guard cursor < count else { offset = cursor; break }
            let valueRange: Range<Int>
            if units[cursor] == 0x22 || units[cursor] == 0x27 {
                let quote = units[cursor]
                var end = cursor + 1
                while end < count, units[end] != quote { end += 1 }
                valueRange = (cursor + 1)..<end
                offset = min(count, end + 1)
            } else {
                var end = cursor
                while end < count, !Self.isSpace(units[end]), units[end] != 0x3E { end += 1 }
                valueRange = cursor..<end
                offset = end
            }
            let raw = string(valueRange)
            attributes.append(Attribute(
                name: attributeName, start: attributeStart, valueRange: valueRange, value: Self.decodeReferences(raw), raw: raw))
        }
        return (Tag(name: name, range: start..<offset, attributes: attributes), offset)
    }

    private static func isSpace(_ unit: UInt16) -> Bool { [0x20, 0x09, 0x0A, 0x0D].contains(unit) }

    private static func isNameStart(_ unit: UInt16) -> Bool {
        (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit) || unit == 0x5F || unit == 0x3A || unit >= 0x80
    }

    private static func isNameUnit(_ unit: UInt16) -> Bool {
        isNameStart(unit) || (0x30...0x39).contains(unit) || unit == 0x2D || unit == 0x2E
    }

    /// The text with `&amp;`-style and numeric character references decoded; anything else is kept as written.
    static func decodeReferences(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'"]
        return text.replacing(/&(#[xX][0-9A-Fa-f]+|#[0-9]+|[A-Za-z]+);/) { match in
            let reference = String(match.output.1)
            if let value = named[reference] { return value }
            let number = reference.hasPrefix("#x") || reference.hasPrefix("#X")
                ? UInt32(reference.dropFirst(2), radix: 16) : UInt32(reference.dropFirst(), radix: 10)
            return number.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? String(match.output.0)
        }
    }
}
