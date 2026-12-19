import ComicStructure
import ContentEditor
import EPUBCore
import Foundation

enum Fixture {
    static let directory = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../Fixtures/epub").standardizedFileURL

    static func open(_ name: String = "epub3-minimal") throws -> EPUBDocument {
        try EPUBDocument(contentsOf: directory.appending(path: "\(name).epub"))
    }

    /// The minimal fixture with `chapter.xhtml` holding `bytes`, saved and opened again.
    static func withChapter(_ bytes: Data) throws -> EPUBDocument {
        var document = try open()
        try document.replaceContents(of: chapter, with: bytes)
        let file = FileManager.default.temporaryDirectory.appending(path: "ContentEditorTests-\(UUID()).epub")
        try document.save(to: file)
        return try EPUBDocument(contentsOf: file)
    }

    static let chapter = "OEBPS/chapter.xhtml"
    static let nav = "OEBPS/nav.xhtml"
    static let style = "OEBPS/style.css"
    static let package = "OEBPS/content.opf"
}

/// Stands in for the clock: typing waits until the test lets the pause end.
final class ManualPause: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var durations: [Duration] = []

    func wait(_ duration: Duration) async throws {
        await withCheckedContinuation { continuation in
            lock.withLock {
                durations.append(duration)
                waiting.append(continuation)
            }
        }
    }

    /// Ends every pause under way, then lets what waited on them run.
    @MainActor func end() async {
        for _ in 0..<20 { await Task.yield() }
        let ended = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { waiting.removeAll() }
            return waiting
        }
        ended.forEach { $0.resume() }
        for _ in 0..<20 { await Task.yield() }
    }
}

extension BookEditingSession {
    convenience init(_ document: EPUBDocument, pause: ManualPause = ManualPause()) {
        self.init(document: document, base: FileRef("base"), wait: { try await pause.wait($0) })
    }

    func text(of path: String) -> String? { buffer(path)?.text }

    func bytes(of path: String) throws -> Data { try document.contents(of: path) }
}
