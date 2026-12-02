import Archive
import Foundation

/// An EPUB 2 or 3 file, opened read-only from untrusted input. Its metadata can be replaced and saved to a new file.
public struct EPUBDocument: Sendable {
    public let version: EPUBVersion
    /// As opened, or as last replaced by `replaceMetadata(with:)`.
    public private(set) var metadata: BookMetadata
    /// In package order, as opened: a metadata edit shows in the saved file.
    public let manifest: [ManifestItem]
    public let spine: Spine
    /// As opened, like `manifest`.
    public let coverItem: ManifestItem?
    /// The package document's path in the archive.
    public var packagePath: String { package.path }

    private let source: URL
    private let archive: ArchiveReader
    private let package: PackageDocument
    private let obfuscatedFonts: [String: FontObfuscation]
    private var revision: PackageRevision

    /// Opens the EPUB at `url`, refusing DRM-protected books. Every archive entry is read once under `limits` first,
    /// so a hostile archive fails here rather than on a later read.
    public init(contentsOf url: URL, limits: ArchiveLimits = ArchiveLimits()) throws(EPUBError) {
        let archive: ArchiveReader
        do { archive = try ArchiveReader(contentsOf: url, limits: limits) } catch { throw .archive(error) }
        let paths = Set(archive.entries.map(\.path))
        if paths.contains(DRM.rightsPath) { throw .drmProtected }

        guard paths.contains(Self.containerPath) else { throw .missingContainer }
        let container = try XML.parse(archive.read(Self.containerPath), path: Self.containerPath).root
        let rootfile = container.descendants.first {
            $0.name == "rootfile" && ($0.attribute("media-type") ?? Self.packageMediaType) == Self.packageMediaType
        }
        guard let packagePath = rootfile?.attribute("full-path").flatMap({ resolve($0, from: "") }),
              paths.contains(packagePath) else { throw .missingPackage }
        let package = try PackageDocument(path: packagePath, bytes: archive.read(packagePath))

        var obfuscatedFonts: [String: FontObfuscation] = [:]
        if paths.contains(DRM.encryptionPath) {
            obfuscatedFonts = try DRM.obfuscatedFonts(encryption: archive.read(DRM.encryptionPath), manifest: package.manifest)
        }

        self.version = package.version
        self.metadata = package.metadata
        self.manifest = package.manifest
        self.spine = package.spine
        self.coverItem = package.coverItem
        self.source = url
        self.archive = archive
        self.package = package
        self.obfuscatedFonts = obfuscatedFonts
        self.revision = PackageRevision(package: package.bytes)
    }

    /// Replaces the metadata that saving writes, returning the previous value for undo. The value is kept as the saved
    /// book will read it back: text trimmed, with LF line breaks and without characters XML cannot hold, and empty
    /// values dropped.
    @discardableResult
    public mutating func replaceMetadata(with metadata: BookMetadata) throws(EPUBError) -> BookMetadata {
        let metadata = metadata.normalized()
        revision = try package.revision(
            for: metadata, paths: Set(archive.entries.map(\.path)), obfuscatedFonts: obfuscatedFonts)
        defer { self.metadata = metadata }
        return self.metadata
    }

    public func data(for item: ManifestItem) throws(EPUBError) -> Data {
        guard let path = item.path else { throw .archive(.entryNotFound(item.href)) }
        return try archive.read(path)
    }

    /// Writes the EPUB to a new file at `url`: `mimetype` first and stored (added if the source had none), then every
    /// other entry with its bytes, relative order and compression method. The package document is byte for byte the
    /// opened one but for the metadata that changed, and a new cover image replaces the cover item's bytes or follows
    /// every other entry. When the identifier that keys obfuscated fonts changed, they are obfuscated with the new key.
    /// Directory entries are dropped. Fails with `destinationIsSource` rather than replace the opened file.
    public func save(to url: URL) throws(EPUBError) {
        if let destination = Self.fileIdentifier(url), destination.isEqual(Self.fileIdentifier(source)) {
            throw .destinationIsSource
        }
        do {
            let entries = try archive.items()
            let mimetype = entries.first { $0.path == "mimetype" }?.contents ?? Data("application/epub+zip".utf8)
            var items = [ArchiveItem(path: "mimetype", contents: mimetype, method: .stored)]
            for var item in entries where item.path != "mimetype" {
                if item.path == package.path { item.contents = revision.package }
                if let cover = revision.cover, item.path == cover.path { item.contents = cover.contents }
                if let rekey = revision.fonts[item.path] { item.contents = rekey(item.contents) }
                items.append(item)
            }
            if let cover = revision.cover, !entries.contains(where: { $0.path == cover.path }) { items.append(cover) }
            try ArchiveWriter.write(items, to: url)
        } catch {
            throw .archive(error)
        }
    }

    private static let containerPath = "META-INF/container.xml"
    private static let packageMediaType = "application/oebps-package+xml"

    private static func fileIdentifier(_ url: URL) -> (any NSObjectProtocol)? {
        (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier
    }
}

extension ArchiveReader {
    func read(_ path: String) throws(EPUBError) -> Data {
        do { return try data(for: path) } catch { throw .archive(error) }
    }
}
