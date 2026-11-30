import EPUBCore
import Foundation

/// The generated EPUBs in `Fixtures/epub` (see its README).
enum Fixtures {
    static let directory = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../Fixtures/epub").standardizedFileURL

    static let names: [String] = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
        .filter { $0.hasSuffix(".epub") }.map { String($0.dropLast(5)) }.sorted()

    /// Every fixture that must open and save without loss.
    static let books = names.filter { !$0.hasPrefix("bad-") && !$0.hasPrefix("drm-") }

    static func url(_ name: String) -> URL { directory.appending(path: "\(name).epub") }

    static func open(_ name: String) throws -> EPUBDocument { try EPUBDocument(contentsOf: url(name)) }
}

func temporaryURL(_ name: String = "book.epub") throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "EPUBCoreTests-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appending(path: name)
}
