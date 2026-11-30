import Foundation

/// A saved package document read with Foundation's XML parser rather than EPUBCore's. That parser refuses a prefix
/// that no declaration binds, so reading a package at all shows its namespaces are well formed.
struct SavedPackage {
    static let dc = "http://purl.org/dc/elements/1.1/"
    static let opf = "http://www.idpf.org/2007/opf"

    let root: XMLElement

    init(_ data: Data) throws {
        root = try XMLDocument(data: data).rootElement()!
    }

    /// The children of `<metadata>`, with those of the EPUB 2 groups in place of the groups.
    var metadata: [XMLElement] {
        let metadata = root.elements(named: "metadata")
        return metadata.flatMap(\.childElements).flatMap {
            ["dc-metadata", "x-metadata"].contains($0.localName) ? $0.childElements : [$0]
        }
    }

    func dc(_ name: String) -> [XMLElement] { metadata.filter { $0.uri == Self.dc && $0.localName == name } }

    func metas(_ attribute: String, _ value: String) -> [XMLElement] {
        metadata.filter { $0.localName == "meta" && $0.plainAttribute(attribute) == value }
    }

    func refinements(of element: XMLElement, _ property: String) -> [XMLElement] {
        guard let id = element.plainAttribute("id") else { return [] }
        return metas("refines", "#\(id)").filter { $0.plainAttribute("property") == property }
    }

    var items: [XMLElement] { root.elements(named: "manifest").flatMap { $0.elements(named: "item") } }
    var guideReferences: [XMLElement] { root.elements(named: "guide").flatMap { $0.elements(named: "reference") } }

    /// Metadata elements named for a Dublin Core term but outside its namespace, and OPF elements outside the
    /// package's namespace.
    var misplacedElements: [String] {
        let terms: Set = ["title", "creator", "contributor", "identifier", "publisher", "date", "language", "description",
                          "subject"]
        let dcProblems = metadata.filter { terms.contains($0.localName ?? "") && $0.uri != Self.dc }
        let opfProblems = (metadata.filter { $0.localName == "meta" } + items + guideReferences).filter { $0.uri != root.uri }
        return (dcProblems + opfProblems).map { $0.xmlString }
    }
}

extension XMLElement {
    var childElements: [XMLElement] { children?.compactMap { $0 as? XMLElement } ?? [] }

    func elements(named localName: String) -> [XMLElement] { childElements.filter { $0.localName == localName } }

    /// An attribute with no namespace.
    func plainAttribute(_ name: String) -> String? {
        attributes?.first { $0.localName == name && $0.uri == nil }?.stringValue
    }

    func opfAttribute(_ name: String) -> String? {
        attributes?.first { $0.localName == name && $0.uri == SavedPackage.opf }?.stringValue
    }

    var text: String { stringValue ?? "" }
}
