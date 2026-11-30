internal import libxml2
import Foundation

/// The XML files of an EPUB, read with the system libxml2 and indexed by where each element sits in the file's bytes,
/// so that an edit can replace one element and keep every other byte.
enum XML {
    static let opf = "http://www.idpf.org/2007/opf"
    static let dc = "http://purl.org/dc/elements/1.1/"

    struct Attribute: Sendable {
        let namespace: String?
        let name: String
        let value: String
    }

    struct Element: Sendable {
        let namespace: String?
        /// The local name. An element whose prefix is undeclared has no namespace and keeps its prefix here.
        let name: String
        let attributes: [Attribute]
        let children: [Element]
        /// The element's own text and CDATA, without its descendants'.
        let text: String
        /// From the `<` of its start tag to the `>` that closes it, in the file's bytes.
        let range: Range<Int>

        func attribute(_ name: String, namespace: String? = nil) -> String? {
            attributes.first { $0.name == name && $0.namespace == namespace }?.value
        }

        /// An OPF element, whose namespace some EPUB 2 packages leave out.
        func isOPF(_ name: String) -> Bool {
            self.name == name && (namespace == XML.opf || namespace == nil)
        }

        /// An OPF attribute such as `opf:file-as`, also accepted with its prefix undeclared or left out.
        func opfAttribute(_ name: String) -> String? {
            attribute(name, namespace: XML.opf) ?? attribute("opf:\(name)") ?? attribute(name)
        }

        func child(_ name: String) -> Element? { children.first { $0.isOPF(name) } }

        var descendants: [Element] { children.flatMap { [$0] + $0.descendants } }

        var trimmedText: String? { trimmed(text) }
    }

    /// Larger than any real package document, small enough that parsing one cannot exhaust memory.
    static let maxFileSize = 16 << 20

    /// libxml2 without entity substitution, DTD loading, defaulting or validation, so no external entity or DTD is
    /// ever read, without network access, and with its default limits on depth and text size left in place.
    private static let options = Int32(XML_PARSE_NONET.rawValue | XML_PARSE_NOERROR.rawValue | XML_PARSE_NOWARNING.rawValue)

    private static let parserInitialized: Void = xmlInitParser()

    /// The root element of `data`, the file at `path` in the EPUB. A file that is not well-formed, is larger than
    /// `maxFileSize`, is not in an ASCII-compatible encoding such as UTF-8, or has an internal DTD subset (where
    /// entities are declared) fails with `malformedXML`. The subset is refused before libxml2 sees the file, so no
    /// entity is ever declared, let alone expanded.
    static func parse(_ data: Data, path: String) throws(EPUBError) -> Element {
        let bytes = [UInt8](data)
        guard bytes.count <= maxFileSize, isASCIICompatible(bytes), let spans = elementSpans(bytes) else {
            throw .malformedXML(path: path)
        }
        _ = parserInitialized
        let parsed = bytes.withUnsafeBufferPointer { buffer in
            buffer.withMemoryRebound(to: CChar.self) { xmlReadMemory($0.baseAddress, Int32($0.count), nil, nil, options) }
        }
        guard let document = parsed else { throw .malformedXML(path: path) }
        defer { xmlFreeDoc(document) }
        var remaining = spans.makeIterator()
        guard document.pointee.intSubset?.pointee.children == nil,
              let root = xmlDocGetRootElement(document),
              let element = element(root, spans: &remaining),
              remaining.next() == nil
        else { throw .malformedXML(path: path) }
        return element
    }

    /// UTF-16 and UTF-32 files start with a byte-order mark or a zero byte.
    private static func isASCIICompatible(_ bytes: [UInt8]) -> Bool {
        let start = bytes.prefix(4)
        return !start.contains(0) && !start.starts(with: [0xFE, 0xFF]) && !start.starts(with: [0xFF, 0xFE])
    }

    /// Builds the element and its descendants, taking each one's byte range from `spans` in document order and
    /// failing if a span's name disagrees with what libxml2 read.
    private static func element(_ node: xmlNodePtr, spans: inout IndexingIterator<[Span]>) -> Element? {
        let name = String(cString: node.pointee.name)
        let namespace = node.pointee.ns
        let qualifiedName = namespace?.pointee.prefix.map { "\(String(cString: $0)):\(name)" } ?? name
        guard let span = spans.next(), span.name.elementsEqual(qualifiedName.utf8) else { return nil }

        var children: [Element] = []
        var text = ""
        var child = node.pointee.children
        while let current = child {
            switch current.pointee.type {
            case XML_ELEMENT_NODE:
                guard let element = element(current, spans: &spans) else { return nil }
                children.append(element)
            case XML_TEXT_NODE, XML_CDATA_SECTION_NODE:
                text += current.pointee.content.map { String(cString: $0) } ?? ""
            default:
                break
            }
            child = current.pointee.next
        }

        var attributes: [Attribute] = []
        var property = node.pointee.properties
        while let current = property {
            attributes.append(Attribute(
                namespace: current.pointee.ns?.pointee.href.map { String(cString: $0) },
                name: String(cString: current.pointee.name),
                value: textContent(of: current.pointee.children)))
            property = current.pointee.next
        }

        return Element(
            namespace: namespace?.pointee.href.map { String(cString: $0) }, name: name, attributes: attributes,
            children: children, text: text, range: span.range)
    }

    private static func textContent(of first: xmlNodePtr?) -> String {
        var text = ""
        var node = first
        while let current = node {
            if current.pointee.type == XML_TEXT_NODE, let content = current.pointee.content {
                text += String(cString: content)
            }
            node = current.pointee.next
        }
        return text
    }

    private struct Span {
        let name: ArraySlice<UInt8>
        var range: Range<Int>
    }

    /// Every element's name and byte range, in document order, from a scan of the markup that runs before libxml2.
    /// Nil if the markup is cut off or holds an internal DTD subset. libxml2 then rejects whatever else is malformed.
    private static func elementSpans(_ bytes: [UInt8]) -> [Span]? {
        var spans: [Span] = []
        var open: [Int] = []
        var index = 0

        func skip(past terminator: String, from start: Int) -> Int? {
            let pattern = Array(terminator.utf8)
            var at = start
            while at + pattern.count <= bytes.count {
                if bytes[at..<(at + pattern.count)].elementsEqual(pattern) { return at + pattern.count }
                at += 1
            }
            return nil
        }

        /// The index just past the `>` that closes the markup at `start`, skipping `>` inside quoted values.
        func tagEnd(from start: Int, refusingSubset: Bool) -> Int? {
            var quote: UInt8?
            var at = start
            while at < bytes.count {
                let byte = bytes[at]
                if let open = quote {
                    if byte == open { quote = nil }
                } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                    quote = byte
                } else if byte == UInt8(ascii: "[") && refusingSubset {
                    return nil
                } else if byte == UInt8(ascii: ">") {
                    return at + 1
                }
                at += 1
            }
            return nil
        }

        func starts(_ prefix: String) -> Bool { bytes[index...].starts(with: prefix.utf8) }

        while index < bytes.count {
            guard bytes[index] == UInt8(ascii: "<") else {
                index += 1
                continue
            }
            let next: Int?
            if starts("<!--") {
                next = skip(past: "-->", from: index + 4)
            } else if starts("<![CDATA[") {
                next = skip(past: "]]>", from: index + 9)
            } else if starts("<?") {
                next = skip(past: "?>", from: index + 2)
            } else if starts("<!") {
                next = tagEnd(from: index + 2, refusingSubset: true)
            } else if starts("</") {
                guard let element = open.popLast(), let end = tagEnd(from: index + 2, refusingSubset: false) else { return nil }
                spans[element].range = spans[element].range.lowerBound..<end
                next = end
            } else {
                var nameEnd = index + 1
                while nameEnd < bytes.count, !" \t\r\n/>".utf8.contains(bytes[nameEnd]) { nameEnd += 1 }
                guard let end = tagEnd(from: nameEnd, refusingSubset: false) else { return nil }
                spans.append(Span(name: bytes[(index + 1)..<nameEnd], range: index..<end))
                if bytes[end - 2] != UInt8(ascii: "/") { open.append(spans.count - 1) }
                next = end
            }
            guard let next else { return nil }
            index = next
        }
        return open.isEmpty ? spans : nil
    }
}

/// `value` without surrounding whitespace, or nil when nothing else is left.
func trimmed(_ value: String) -> String? {
    let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? nil : value
}
