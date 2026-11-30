import Archive
import Foundation

/// An EPUB 2 or 3 file, opened read-only from untrusted input.
public struct EPUBDocument: Sendable {
    public let version: EPUBVersion
    public let metadata: BookMetadata
    /// In package order.
    public let manifest: [ManifestItem]
    public let spine: Spine
    public let coverItem: ManifestItem?
    /// The package document's path in the archive.
    public var packagePath: String { package.path }

    private let source: URL
    private let archive: ArchiveReader
    private let package: PackageDocument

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

        if paths.contains(DRM.encryptionPath) {
            try DRM.check(encryption: archive.read(DRM.encryptionPath), manifest: package.manifest)
        }

        self.version = package.version
        self.metadata = package.metadata
        self.manifest = package.manifest
        self.spine = package.spine
        self.coverItem = package.coverItem
        self.source = url
        self.archive = archive
        self.package = package
    }

    public func data(for item: ManifestItem) throws(EPUBError) -> Data {
        guard let path = item.path else { throw .archive(.entryNotFound(item.href)) }
        return try archive.read(path)
    }

    /// Writes the EPUB to a new file at `url`: `mimetype` first and stored (added if the source had none), then every
    /// other entry with its bytes, relative order and compression method, the package document byte for byte.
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
                if item.path == package.path { item.contents = package.bytes }
                items.append(item)
            }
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
