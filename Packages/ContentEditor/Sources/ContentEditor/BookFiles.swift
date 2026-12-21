import EPUBCore

/// A book's files as the file browser lists them: the reading order first, in reading order, then styles, images, fonts
/// and every other file the package lists, the package document itself included. Remote resources aren't files of the
/// book and aren't listed.
public struct BookFiles: Equatable, Sendable {
    public enum Section: CaseIterable, Hashable, Sendable {
        case readingOrder, styles, images, fonts, other
    }

    /// What opening a file shows.
    public enum Opening: Hashable, Sendable {
        /// Its text, in the editor.
        case text
        /// The picture, which can't be changed.
        case picture
        /// Nothing: the file doesn't open.
        case none
    }

    public struct File: Identifiable, Hashable, Sendable {
        /// The entry in the archive.
        public let path: String
        public let mediaType: String
        /// Its place in the reading order, for a reading-order file.
        public let spineItem: SpineItem?
        public let opening: Opening

        public var id: String { path }
        /// The last part of its path.
        public var name: String { path.split(separator: "/").last.map(String.init) ?? path }
        /// A picture drawn from shapes, SVG, which a browser draws and UIKit can't.
        public var isVector: Bool { mediaType == "image/svg+xml" }
        /// The preview shows it: an XHTML file as itself, a stylesheet on a page that uses it. The package document and
        /// the NCX have none.
        public var hasPreview: Bool { previewKind != nil }
        /// How the preview shows it, if it does.
        public var previewKind: BookPreview.Kind? { BookPreview.Kind(mediaType: mediaType) }
    }

    public struct Group: Hashable, Sendable {
        public let section: Section
        public let files: [File]
    }

    /// Every section, in the order shown, an empty one included.
    public let groups: [Group]
    /// Where the package document stops reading as a package, while it doesn't: the files listed are those it named
    /// when it last did, and nothing that rewrites it can run.
    public let packageProblem: SaveProblem?

    /// Every section, with no files in it.
    public static let empty = BookFiles(groups: Section.allCases.map { Group(section: $0, files: []) }, packageProblem: nil)

    private init(groups: [Group], packageProblem: SaveProblem?) {
        self.groups = groups
        self.packageProblem = packageProblem
    }

    public init(_ document: EPUBDocument) {
        var sections = Dictionary(uniqueKeysWithValues: Section.allCases.map { ($0, [File]()) })
        var listed: Set<String> = []
        func list(_ path: String, _ mediaType: String, in section: Section, spineItem: SpineItem? = nil) {
            guard listed.insert(path).inserted else { return }
            sections[section]?.append(File(path: path, mediaType: mediaType, spineItem: spineItem,
                                            opening: Self.opening(ofMediaType: mediaType, isPackage: path == document.packagePath)))
        }
        for spineItem in document.spine.items {
            guard let path = spineItem.item.path else { continue }
            list(path, spineItem.item.mediaType, in: .readingOrder, spineItem: spineItem)
        }
        list(document.packagePath, Self.packageMediaType, in: .other)
        for item in document.manifest {
            guard let path = item.path else { continue }
            list(path, item.mediaType, in: Self.section(ofMediaType: item.mediaType))
        }
        groups = Section.allCases.map { Group(section: $0, files: sections[$0] ?? []) }
        if case let .malformed(problem, _) = document.package { packageProblem = problem } else { packageProblem = nil }
    }

    /// Whether a file is at `path`.
    public func contains(_ path: String) -> Bool { file(path) != nil }

    /// The file at `path`.
    public func file(_ path: String) -> File? { groups.lazy.flatMap(\.files).first { $0.path == path } }

    /// The files of `section`, in the order shown.
    public func files(in section: Section) -> [File] { groups.first { $0.section == section }?.files ?? [] }

    /// The reading-order file of `spineItem`'s manifest item.
    public func file(for spineItem: SpineItem) -> File? {
        files(in: .readingOrder).first { $0.spineItem?.item.id == spineItem.item.id }
    }

    /// The section a file outside the reading order is listed in.
    public static func section(ofMediaType type: String) -> Section {
        if type == "text/css" { return .styles }
        if type.hasPrefix("image/") { return .images }
        if type.hasPrefix("font/") || olderFontTypes.contains(type) { return .fonts }
        return .other
    }

    static func opening(ofMediaType type: String, isPackage: Bool) -> Opening {
        if isPackage || textTypes.contains(type) { return .text }
        return section(ofMediaType: type) == .images ? .picture : .none
    }

    private static let packageMediaType = "application/oebps-package+xml"
    private static let textTypes: Set = ["application/xhtml+xml", "text/css", "application/x-dtbncx+xml", packageMediaType]
    /// Font media types from before `font/` was registered, which books still use.
    private static let olderFontTypes: Set = [
        "application/font-woff", "application/font-woff2", "application/font-sfnt", "application/vnd.ms-opentype",
        "application/x-font-ttf", "application/x-font-otf", "application/x-font-truetype", "application/x-font-opentype",
        "application/x-font-woff",
    ]
}
