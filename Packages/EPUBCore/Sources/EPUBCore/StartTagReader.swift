import Foundation

/// The start tags of a markup file, read from its original bytes to rewrite links without re-serialising it: quoting, entities and whitespace stay as written, and markup that isn't well-formed is read as far as it goes.
/// Comments, CDATA sections, processing instructions, declarations and end tags are skipped.
///
/// The file is held as code units: one per byte for UTF-8 and other ASCII-compatible encodings, one per UTF-16 code
/// unit for UTF-16, which is detected from the BOM or the XML declaration's first bytes. Writing back uses the same
/// encoding, so only the units that were replaced change.
struct StartTagReader {
    enum Encoding: Equatable {
        /// UTF-8, or an ASCII-compatible encoding Foundation names, for decoding attribute values.
        case ascii(String.Encoding)
        case utf16(bigEndian: Bool)
    }

    /// The link attributes of the file at `holder`, read by this reader, that resolve to `target`.
    func links(to target: String, from holder: String) -> [Attribute] {
        let base = parentDirectory(holder)
        return tags.flatMap(\.attributes).filter {
            EPUBDocument.linkAttributes.contains($0.name) && resolve($0.value, from: base) == target
        }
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
        /// From the first unit of its name to the end of its value, closing quote included, in units.
        let range: Range<Int>
        /// The value with the references XML predefines and character references decoded.
        let value: String
        /// Where the last path segment of the value, read as a URL reference, is written, in units: the file name of a
        /// link to a file. The directories before it and the query and fragment after it are left out. Nil when the
        /// value has no path.
        let fileNameRange: Range<Int>?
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
        tags = readTags()
    }

    /// The units as bytes in the file's encoding.
    private func data(_ units: [UInt16]) -> Data {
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

    func string(_ range: Range<Int>) -> String {
        let slice = units[range]
        switch encoding {
        case .ascii(.utf8): return String(decoding: slice.map { UInt8(truncatingIfNeeded: $0) }, as: UTF8.self)
        case let .ascii(encoding):
            return String(data: Data(slice.map { UInt8(truncatingIfNeeded: $0) }), encoding: encoding) ?? ""
        case .utf16: return String(decoding: slice, as: UTF16.self)
        }
    }

    /// The file with each range of units replaced by ASCII text, which is the same units in every encoding read here.
    /// The ranges must not overlap.
    func replacing(_ replacements: [(range: Range<Int>, ascii: String)]) -> Data {
        var result: [UInt16] = []
        result.reserveCapacity(units.count)
        var cursor = 0
        for (range, ascii) in replacements.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            result.append(contentsOf: units[cursor..<range.lowerBound])
            result.append(contentsOf: ascii.utf8.map(UInt16.init))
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

    // MARK: Reading

    private static func declaredEncoding(_ bytes: [UInt8]) -> String.Encoding {
        guard bytes.starts(with: Array("<?xml".utf8)), let end = bytes.firstIndex(of: UInt8(ascii: ">")) else { return .utf8 }
        let declaration = String(decoding: bytes[..<end], as: UTF8.self)
        guard let match = declaration.firstMatch(of: /encoding\s*=\s*["']([^"']+)["']/) else { return .utf8 }
        let name = match.output.1.lowercased()
        let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard encoding != kCFStringEncodingInvalidId else { return .utf8 }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
    }

    private func readTags() -> [Tag] {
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
            let end: Int
            if units[cursor] == 0x22 || units[cursor] == 0x27 {
                let quote = units[cursor]
                var close = cursor + 1
                while close < count, units[close] != quote { close += 1 }
                valueRange = (cursor + 1)..<close
                end = min(count, close + 1)
            } else {
                var close = cursor
                while close < count, !Self.isSpace(units[close]), units[close] != 0x3E { close += 1 }
                valueRange = cursor..<close
                end = close
            }
            offset = end
            attributes.append(Attribute(
                name: attributeName, start: attributeStart, range: attributeStart..<end,
                value: Self.decodeReferences(string(valueRange)),
                fileNameRange: fileNameRange(in: valueRange)))
        }
        return (Tag(name: name, range: start..<offset, attributes: attributes), offset)
    }

    /// A reference counts as the character it stands for, so `&#x23;` starts a fragment and the `#` inside it doesn't.
    private func fileNameRange(in value: Range<Int>) -> Range<Int>? {
        var last: Range<Int>?
        var segment = value.lowerBound..<value.lowerBound
        func endSegment() {
            if !segment.isEmpty, Self.decodeReferences(string(segment)) != "." { last = segment }
        }
        var offset = value.lowerBound
        while offset < value.upperBound {
            var end = offset + 1
            var character = units[offset]
            if character == 0x26,
               let semicolon = units[(offset + 1)..<value.upperBound].firstIndex(where: { $0 != 0x23 && !Self.isNameUnit($0) }),
               units[semicolon] == 0x3B {
                // The first UTF-16 unit of what it stands for tells a delimiter apart.
                if let unit = Self.decodeReference(string((offset + 1)..<semicolon))?.utf16.first { (character, end) = (unit, semicolon + 1) }
            }
            if character == 0x23 || character == 0x3F { break }
            if character == 0x2F {
                endSegment()
                segment = end..<end
            } else {
                segment = segment.lowerBound..<end
            }
            offset = end
        }
        endSegment()
        return last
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
        return text.replacing(/&(#[xX][0-9A-Fa-f]+|#[0-9]+|[A-Za-z]+);/) { match in
            decodeReference(String(match.output.1)) ?? String(match.output.0)
        }
    }

    /// What a reference, written without its `&` and `;`, stands for: one character, or nil when XML doesn't predefine
    /// the name or the number is no character.
    private static func decodeReference(_ reference: String) -> String? {
        switch reference {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        default: break
        }
        guard reference.hasPrefix("#") else { return nil }
        let isHex = reference.hasPrefix("#x") || reference.hasPrefix("#X")
        return UInt32(reference.dropFirst(isHex ? 2 : 1), radix: isHex ? 16 : 10).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
    }
}
