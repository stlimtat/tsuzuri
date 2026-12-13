import Foundation

public enum EPUBVersion: Sendable, Hashable {
    case epub2
    case epub3
}

public struct ManifestItem: Sendable, Hashable {
    public let id: String
    /// As written in the package document: a URL relative to it.
    public let href: String
    /// The archive entry `href` names, or nil when it names something outside the EPUB, such as a remote resource.
    public let path: String?
    public let mediaType: String
    /// EPUB 3 properties, such as `cover-image` and `nav`.
    public let properties: [String]
}

public struct Spine: Sendable, Hashable {
    /// In reading order. Itemrefs that name no manifest item are left out.
    public let items: [SpineItem]
    public let pageProgressionDirection: PageProgressionDirection
}

public struct SpineItem: Sendable, Hashable {
    public let item: ManifestItem
    public let isLinear: Bool
    /// EPUB 3 properties, such as `page-spread-left`.
    public let properties: [String]
}

public enum PageProgressionDirection: Sendable, Hashable {
    case `default`
    case leftToRight
    case rightToLeft
}

/// The OPF package document: its exact bytes, the element tree read from them with each element's byte range (so an
/// edit can rewrite `<metadata>` and the cover item and keep every other byte), and what EPUBCore reads from it.
struct PackageDocument: Sendable {
    let path: String
    let bytes: Data
    let isUTF8: Bool
    let root: XML.Element
    let elements: MetadataElements
    let version: EPUBVersion
    let metadata: BookMetadata
    let manifest: [ManifestItem]
    let spine: Spine
    let coverItem: ManifestItem?

    init(path: String, bytes: Data) throws(EPUBError) {
        let document = try XML.parse(bytes, path: path)
        let root = document.root
        guard root.isOPF("package") else { throw .invalidPackage("the root element is <\(root.name)>, not <package>") }
        guard let metadataElement = root.child("metadata") else { throw .invalidPackage("no <metadata>") }
        guard let manifestElement = root.child("manifest") else { throw .invalidPackage("no <manifest>") }
        guard let spineElement = root.child("spine") else { throw .invalidPackage("no <spine>") }

        let version = root.attribute("version")?.trimmingCharacters(in: .whitespaces)
        switch version {
        case let version? where version.hasPrefix("3"): self.version = .epub3
        case let version? where version.hasPrefix("2"): self.version = .epub2
        case nil: self.version = .epub2
        case let version?: throw .unsupportedVersion(version)
        }

        let directory = parentDirectory(path)
        let manifest = manifestElement.children.filter { $0.isOPF("item") }.compactMap { item -> ManifestItem? in
            guard let id = item.attribute("id"), let href = item.attribute("href") else { return nil }
            return ManifestItem(
                id: id, href: href, path: resolve(href, from: directory), mediaType: item.attribute("media-type") ?? "",
                properties: words(item.attribute("properties")))
        }
        var byID: [String: ManifestItem] = [:]
        for item in manifest where byID[item.id] == nil { byID[item.id] = item }

        let spineItems = spineElement.children.filter { $0.isOPF("itemref") }.compactMap { itemref -> SpineItem? in
            guard let item = itemref.attribute("idref").flatMap({ byID[$0] }) else { return nil }
            return SpineItem(item: item, isLinear: itemref.attribute("linear") != "no",
                             properties: words(itemref.attribute("properties")))
        }
        let direction: PageProgressionDirection = switch spineElement.attribute("page-progression-direction") {
        case "rtl": .rightToLeft
        case "ltr": .leftToRight
        default: .default
        }

        let metadata = MetadataElements(metadataElement)
        let coverItem = Self.coverItem(
            manifest: manifest, byID: byID, metadata: metadata, guide: root.child("guide"), directory: directory)

        self.path = path
        self.bytes = bytes
        self.isUTF8 = document.isUTF8
        self.root = root
        self.elements = metadata
        self.metadata = BookMetadata(metadata, cover: coverItem)
        self.manifest = manifest
        self.spine = Spine(items: spineItems, pageProgressionDirection: direction)
        self.coverItem = coverItem
    }

    /// The value of the identifier the package names as its unique one, or nil when it names none it holds.
    var uniqueIdentifier: String? {
        guard let id = root.attribute("unique-identifier") else { return nil }
        return elements.identifiers.first { $0.element.attribute("id") == id }?.value.value
    }

    /// The manifest's `<item>` elements whose href names an entry the archive, as `entries` lists it, lacks.
    func itemsWithoutEntries(_ entries: Set<String>) -> [(element: XML.Element, path: String)] {
        let directory = parentDirectory(path)
        return (root.child("manifest")?.children ?? []).compactMap { item in
            guard item.isOPF("item"), item.attribute("id") != nil,
                  let path = item.attribute("href").flatMap({ resolve($0, from: directory) }),
                  !entries.contains(path) else { return nil }
            return (item, path)
        }
    }

    /// The spine's `<itemref>` elements whose idref names no manifest item.
    var unknownItemrefs: [(element: XML.Element, idref: String)] {
        let ids = Set(manifest.map(\.id))
        return (root.child("spine")?.children ?? []).compactMap { itemref in
            guard itemref.isOPF("itemref") else { return nil }
            let idref = itemref.attribute("idref") ?? ""
            return ids.contains(idref) ? nil : (itemref, idref)
        }
    }

    var summary: Package {
        Package(version: version, manifest: manifest, spine: spine, coverItem: coverItem, navigation: navigation)
    }

    var navigation: Navigation {
        let toc = root.child("spine")?.attribute("toc")
        let ncx = manifest.first { $0.id == toc && $0.mediaType == Self.ncxType } ?? manifest.first { $0.mediaType == Self.ncxType }
        return Navigation(document: manifest.first { $0.properties.contains("nav") }, ncx: ncx)
    }

    static let ncxType = "application/x-dtbncx+xml"

    /// The guide reference types that may point to the cover image.
    static let coverTypes: Set = ["cover", "other.ms-coverimage-standard", "other.ms-coverimage"]

    /// The EPUB 3 `cover-image` item, else the item EPUB 2's `<meta name="cover">` names, else an image that the
    /// guide's cover reference points to. Only an image counts as a cover.
    private static func coverItem(manifest: [ManifestItem], byID: [String: ManifestItem], metadata: MetadataElements,
                                  guide: XML.Element?, directory: String) -> ManifestItem? {
        let isImage = { (item: ManifestItem) in item.mediaType.hasPrefix("image/") }
        if let item = manifest.first(where: { $0.properties.contains("cover-image") && isImage($0) }) { return item }
        if let named = metadata.legacy("cover"),
           let item = byID[named] ?? manifest.first(where: { $0.href == named }), isImage(item) {
            return item
        }
        let references = guide?.children.filter { $0.isOPF("reference") && coverTypes.contains($0.attribute("type") ?? "") }
        for reference in references ?? [] {
            guard let path = reference.attribute("href").flatMap({ resolve($0, from: directory) }) else { continue }
            if let item = manifest.first(where: { $0.path == path && isImage($0) }) { return item }
        }
        return nil
    }
}

func words(_ value: String?) -> [String] {
    value?.split(whereSeparator: \.isWhitespace).map(String.init) ?? []
}

/// The path of the directory holding the entry at `path`, "" for the root.
func parentDirectory(_ path: String) -> String {
    path.split(separator: "/").dropLast().joined(separator: "/")
}

/// The archive path that `href`, a URL relative to the directory `base` ("" for the root), names; nil when it names
/// something outside the archive: a URL with a scheme, a network path, or a path that climbs above the root.
func resolve(_ href: String, from base: String) -> String? {
    let reference = href.prefix { $0 != "#" && $0 != "?" }
    guard reference.prefixMatch(of: /[A-Za-z][A-Za-z0-9+.\-]*:/) == nil, !reference.hasPrefix("//") else { return nil }
    var components = reference.hasPrefix("/") ? [] : base.split(separator: "/").map(String.init)
    for part in reference.split(separator: "/", omittingEmptySubsequences: false) {
        let decoded = part.removingPercentEncoding ?? String(part)
        switch decoded {
        case "", ".": continue
        case "..":
            guard !components.isEmpty else { return nil }
            components.removeLast()
        default: components.append(decoded)
        }
    }
    return components.isEmpty ? nil : components.joined(separator: "/").precomposedStringWithCanonicalMapping
}
