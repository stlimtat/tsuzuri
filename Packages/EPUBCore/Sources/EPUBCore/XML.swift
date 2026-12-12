internal import libxml2
import Foundation

/// The XML files of an EPUB, read with the system libxml2 and indexed by where each element sits in the file's bytes,
/// so that an edit can replace one element and keep every other byte.
enum XML {
    static let opf = "http://www.idpf.org/2007/opf"
    static let dc = "http://purl.org/dc/elements/1.1/"

    struct Document: Sendable {
        let root: Element
        /// The encoding the file declares is UTF-8, or it declares none.
        let isUTF8: Bool
    }

    struct Attribute: Sendable {
        let namespace: String?
        /// The local name. An attribute whose prefix is undeclared has no namespace and keeps its prefix here.
        let name: String
        let value: String
        /// From the first byte of its name to its closing quote, in the file's bytes.
        let range: Range<Int>
        /// Between its quotes.
        let valueRange: Range<Int>
    }

    struct Element: Sendable {
        let namespace: String?
        /// The local name. An element whose prefix is undeclared has no namespace and keeps its prefix here.
        let name: String
        /// The name as written, with its prefix.
        let qualifiedName: String
        let attributes: [Attribute]
        /// The namespaces this element declares, by prefix: "" for the default namespace.
        let declarations: [String: String]
        let children: [Element]
        /// The element's own text and CDATA, without its descendants'.
        let text: String
        /// From the `<` of its start tag to the `>` that closes it, in the file's bytes.
        let range: Range<Int>
        /// Between the start tag's `>` and the end tag's `<`; nil for an empty-element tag such as `<meta/>`.
        let contentRange: Range<Int>?

        func attribute(_ name: String, namespace: String? = nil) -> String? {
            attributes.first { $0.name == name && $0.namespace == namespace }?.value
        }

        /// An OPF element, whose namespace some EPUB 2 packages leave out.
        func isOPF(_ name: String) -> Bool {
            self.name == name && (namespace == XML.opf || namespace == nil)
        }

        /// An OPF attribute such as `opf:file-as`, also accepted with its prefix undeclared or left out.
        func opfAttribute(_ name: String) -> String? {
            opfAttributes(name).first?.value
        }

        /// Every spelling of the OPF attribute present, in the order `opfAttribute` prefers them.
        func opfAttributes(_ name: String) -> [Attribute] {
            [(name, XML.opf), ("opf:\(name)", nil), (name, nil)].compactMap { name, namespace in
                attributes.first { $0.name == name && $0.namespace == namespace }
            }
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

    /// The file at `path` in the EPUB. A file that is not well-formed, is larger than `maxFileSize`, is not in an
    /// ASCII-compatible encoding such as UTF-8, or has an internal DTD subset (where entities are declared) fails with
    /// `malformedXML`. The subset is refused before libxml2 sees the file, so no entity is ever declared, let alone
    /// expanded.
    static func parse(_ data: Data, path: String) throws(EPUBError) -> Document {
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
        let encoding = document.pointee.encoding.map { String(cString: $0).uppercased() }
        return Document(root: element, isUTF8: encoding == nil || encoding == "UTF-8" || encoding == "UTF8")
    }

    /// Where libxml2 first finds `data` not well-formed, or with `namespaces` not namespace-well-formed (a prefix
    /// nothing binds), with its message; nil when it is. UTF-16 is read from its byte-order mark. Parsed with the same options as `parse`, so no DTD or external entity is loaded.
    static func wellFormednessError(_ data: Data, namespaces: Bool) -> (line: Int, column: Int, message: String)? {
        _ = parserInitialized
        guard let context = xmlNewParserCtxt() else { return (1, 1, "libxml2 could not start") }
        defer { xmlFreeParserCtxt(context) }
        // libxml2 goes on after its first error, and its last error is often a consequence far below the cause. Fatal
        // errors break well-formedness and namespace errors namespace well-formedness; an undeclared entity under an
        // external DOCTYPE is a plain error that breaks neither.
        let first = FirstError(namespaces: namespaces)
        context.pointee._private = Unmanaged.passUnretained(first).toOpaque()
        context.pointee.sax.pointee.serror = { userData, error in
            guard let error, let context = userData?.assumingMemoryBound(to: xmlParserCtxt.self),
                  let box = context.pointee._private else { return }
            let first = Unmanaged<FirstError>.fromOpaque(box).takeUnretainedValue()
            // The XML_NS_ERR codes break namespace well-formedness; XML_WAR_NS codes, such as a namespace name that
            // isn't a valid URI, don't, though libxml2 may report them as errors.
            let namespaceErrors = Int32(XML_NS_ERR_XML_NAMESPACE.rawValue)...Int32(XML_NS_ERR_COLON.rawValue)
            let isNamespaceError = namespaceErrors.contains(error.pointee.code)
            guard first.value == nil, error.pointee.level == XML_ERR_FATAL || (first.namespaces && isNamespaceError) else { return }
            let message = error.pointee.message.map { String(cString: $0) }?.trimmingCharacters(in: .whitespacesAndNewlines)
            first.value = (max(1, Int(error.pointee.line)), max(1, Int(error.pointee.int2)), message ?? "not well-formed")
        }
        let document = withExtendedLifetime(first) {
            data.withUnsafeBytes { buffer in
                xmlCtxtReadMemory(context, buffer.bindMemory(to: CChar.self).baseAddress, Int32(buffer.count), nil, nil, options)
            }
        }
        if let document {
            xmlFreeDoc(document)
            if context.pointee.wellFormed != 0 && (!namespaces || context.pointee.nsWellFormed != 0) { return nil }
        }
        return first.value ?? (1, 1, "not well-formed")
    }

    private final class FirstError {
        let namespaces: Bool
        var value: (line: Int, column: Int, message: String)?
        init(namespaces: Bool) { self.namespaces = namespaces }
    }

    /// The 1-based line and column, in characters, of the byte at `offset`.
    static func position(of offset: Int, in data: Data) -> (line: Int, column: Int) {
        let before = [UInt8](data.prefix(offset))
        let line = before.reduce(1) { $1 == 0x0A ? $0 + 1 : $0 }
        let lineStart = before.lastIndex(of: 0x0A).map { $0 + 1 } ?? 0
        return (line, String(decoding: before[lineStart...], as: UTF8.self).unicodeScalars.count + 1)
    }

    /// UTF-16 and UTF-32 files start with a byte-order mark or a zero byte.
    private static func isASCIICompatible(_ bytes: [UInt8]) -> Bool {
        let start = bytes.prefix(4)
        return !start.contains(0) && !start.starts(with: [0xFE, 0xFF]) && !start.starts(with: [0xFF, 0xFE])
    }

    /// Builds the element and its descendants, taking each one's byte range from `spans` in document order and
    /// failing if a span's name or attributes disagree with what libxml2 read.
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

        // libxml2 lists attributes in the order written and namespace declarations apart from them.
        var attributes: [Attribute] = []
        var written = span.attributes.filter { !$0.name.elementsEqual("xmlns".utf8) && !$0.name.starts(with: "xmlns:".utf8) }
            .makeIterator()
        var property = node.pointee.properties
        while let current = property {
            let name = String(cString: current.pointee.name)
            let prefix = current.pointee.ns?.pointee.prefix.map { String(cString: $0) }
            guard let writtenAttribute = written.next(),
                  writtenAttribute.name.elementsEqual((prefix.map { "\($0):\(name)" } ?? name).utf8)
            else { return nil }
            attributes.append(Attribute(
                namespace: current.pointee.ns?.pointee.href.map { String(cString: $0) }, name: name,
                value: textContent(of: current.pointee.children), range: writtenAttribute.range,
                valueRange: writtenAttribute.valueRange))
            property = current.pointee.next
        }
        guard written.next() == nil else { return nil }

        var declarations: [String: String] = [:]
        var declaration = node.pointee.nsDef
        while let current = declaration {
            declarations[current.pointee.prefix.map { String(cString: $0) } ?? ""] =
                current.pointee.href.map { String(cString: $0) } ?? ""
            declaration = current.pointee.next
        }

        return Element(
            namespace: namespace?.pointee.href.map { String(cString: $0) }, name: name, qualifiedName: qualifiedName,
            attributes: attributes, declarations: declarations, children: children, text: text, range: span.range,
            contentRange: span.contentRange)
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
        var contentRange: Range<Int>?
        let attributes: [AttributeSpan]
    }

    private struct AttributeSpan {
        let name: ArraySlice<UInt8>
        let range: Range<Int>
        let valueRange: Range<Int>
    }

    /// The attributes written in `range`, the part of a start tag after its name; nil if they don't scan as
    /// `name="value"` or `name='value'` pairs.
    private static func attributeSpans(_ bytes: [UInt8], in range: Range<Int>) -> [AttributeSpan]? {
        let space: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]
        var spans: [AttributeSpan] = []
        var at = range.lowerBound
        func skipSpace() { while at < range.upperBound, space.contains(bytes[at]) { at += 1 } }
        while true {
            skipSpace()
            guard at < range.upperBound else { return spans }
            let nameStart = at
            while at < range.upperBound, !space.contains(bytes[at]), bytes[at] != UInt8(ascii: "=") { at += 1 }
            let name = bytes[nameStart..<at]
            skipSpace()
            guard !name.isEmpty, at < range.upperBound, bytes[at] == UInt8(ascii: "=") else { return nil }
            at += 1
            skipSpace()
            guard at < range.upperBound, bytes[at] == UInt8(ascii: "\"") || bytes[at] == UInt8(ascii: "'"),
                  let close = bytes[(at + 1)..<range.upperBound].firstIndex(of: bytes[at])
            else { return nil }
            spans.append(AttributeSpan(name: name, range: nameStart..<(close + 1), valueRange: (at + 1)..<close))
            at = close + 1
        }
    }

    /// Every element's name, attributes and byte ranges, in document order, from a scan of the markup that runs
    /// before libxml2. Nil if the markup is cut off or holds an internal DTD subset. libxml2 then rejects whatever
    /// else is malformed.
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
                spans[element].contentRange = spans[element].range.upperBound..<index
                spans[element].range = spans[element].range.lowerBound..<end
                next = end
            } else {
                var nameEnd = index + 1
                while nameEnd < bytes.count, !" \t\r\n/>".utf8.contains(bytes[nameEnd]) { nameEnd += 1 }
                guard let end = tagEnd(from: nameEnd, refusingSubset: false) else { return nil }
                let isEmpty = bytes[end - 2] == UInt8(ascii: "/")
                guard let attributes = attributeSpans(bytes, in: nameEnd..<(end - (isEmpty ? 2 : 1))) else { return nil }
                spans.append(Span(name: bytes[(index + 1)..<nameEnd], range: index..<end, attributes: attributes))
                if !isEmpty { open.append(spans.count - 1) }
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
