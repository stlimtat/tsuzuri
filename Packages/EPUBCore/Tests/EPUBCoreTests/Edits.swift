import Archive
import EPUBCore
import Foundation

/// A fixture with its metadata replaced and saved to a new file.
struct Edit {
    let name: String
    let original: EPUBDocument
    let document: EPUBDocument
    let saved: URL

    init(_ name: String, _ change: (inout BookMetadata) -> Void) throws {
        self.name = name
        original = try Fixtures.open(name)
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
        get throws { try ArchiveReader(contentsOf: Fixtures.url(name)).data(for: original.packagePath) }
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
