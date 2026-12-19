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

/// Stands in for the clock: typing waits until the test ends the pause.
@MainActor final class ManualPause {
    private var waiting: [(id: Int, action: @MainActor () -> Void)] = []
    private var nextID = 0
    private(set) var durations: [Duration] = []

    func schedule(_ duration: Duration, _ action: @escaping @MainActor () -> Void) -> BookEditingSession.Cancel {
        durations.append(duration)
        let id = nextID
        nextID += 1
        waiting.append((id, action))
        return { [weak self] in self?.waiting.removeAll { $0.id == id } }
    }

    /// Ends every pause under way that wasn't cancelled.
    func end() {
        let ended = waiting
        waiting.removeAll()
        ended.forEach { $0.action() }
    }
}

extension BookEditingSession {
    convenience init(_ document: EPUBDocument, pause: ManualPause = ManualPause()) {
        self.init(document: document, base: FileRef("base"), schedule: pause.schedule)
    }

    func text(of path: String) -> String? { buffer(path)?.text }

    func bytes(of path: String) throws -> Data { try document.contents(of: path) }
}
