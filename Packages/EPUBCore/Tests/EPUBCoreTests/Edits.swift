import Archive
import EPUBCore
import Foundation

/// A book, a fixture unless named by its URL, with its metadata replaced and saved to a new file.
struct Edit {
    let name: String
    let source: URL
    let original: EPUBDocument
    let document: EPUBDocument
    let saved: URL

    init(_ name: String, _ change: (inout BookMetadata) -> Void) throws {
        try self.init(name: name, source: Fixtures.url(name), change)
    }

    init(_ source: URL, _ change: (inout BookMetadata) -> Void) throws {
        try self.init(name: source.deletingPathExtension().lastPathComponent, source: source, change)
    }

    private init(name: String, source: URL, _ change: (inout BookMetadata) -> Void) throws {
        self.name = name
        self.source = source
        original = try EPUBDocument(contentsOf: source)
        var document = original
        var metadata = document.metadata
        change(&metadata)
        try document.replaceMetadata(with: metadata)
        saved = try temporaryURL()
        try document.save(to: saved)
        self.document = document
    }

    func reopened() throws -> EPUBDocument { try EPUBDocument(contentsOf: saved) }

    var originalPackage: Data {
        get throws { try ArchiveReader(contentsOf: source).data(for: original.packagePath) }
    }
    var package: Data { get throws { try ArchiveReader(contentsOf: saved).data(for: original.packagePath) } }
    var originalPackageText: String { get throws { try String(decoding: originalPackage, as: UTF8.self) } }
    var packageText: String { get throws { try String(decoding: package, as: UTF8.self) } }
}

extension String {
    /// `self` with each pair's first string, which must occur exactly once, replaced by its second.
    func replacing(_ pairs: [(String, String)]) -> String? {
        var result = self
        for (old, new) in pairs {
            guard result.components(separatedBy: old).count == 2 else { return nil }
            result = result.replacingOccurrences(of: old, with: new)
        }
        return result
    }
}
