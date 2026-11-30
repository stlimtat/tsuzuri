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
        let container = try XML.parse(archive.read(Self.containerPath), path: Self.containerPath)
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
        self.archive = archive
        self.package = package
    }

    public func data(for item: ManifestItem) throws(EPUBError) -> Data {
        guard let path = item.path else { throw .archive(.entryNotFound(item.href)) }
        return try archive.read(path)
    }

    private static let containerPath = "META-INF/container.xml"
    private static let packageMediaType = "application/oebps-package+xml"
}

extension ArchiveReader {
    func read(_ path: String) throws(EPUBError) -> Data {
        do { return try data(for: path) } catch { throw .archive(error) }
    }
}
