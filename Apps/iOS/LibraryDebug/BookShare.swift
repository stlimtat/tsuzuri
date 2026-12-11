import ComicStructure
import Foundation
import Persistence

/// What Share hands to another app: a temporary copy of a book Work's saved EPUB, named from its title. A copy, so
/// the receiving app never reads the Library's own file, which a save may remove while it is still reading.
enum BookShare {
    /// A new copy of the saved EPUB of the book Work with this ID, in a directory of its own under the temporary
    /// directory, so a later share never overwrites a copy another app may still be reading.
    static func copy(_ id: Work.ID, in store: any LibraryStore) async throws -> URL {
        guard let work = try await store.works(kind: nil).first(where: { $0.id == id }) else { throw BookProblem.deleted }
        guard let source = work.sources.first else { throw BookProblem.fileUnavailable }
        let file = try await store.fileURL(for: source.fileRef)
        let directory = URL.temporaryDirectory.appending(path: "Share-\(UUID().uuidString)", directoryHint: .isDirectory)
        let copy = directory.appending(path: fileName(forTitle: work.title))
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: file, to: copy)
        } catch {
            throw BookProblem.notShared
        }
        return copy
    }

    /// The title as a file name: separators replaced, runs of white space as one space, no leading dot that would hide
    /// the file, and short enough for the file system. A title with nothing to name the file by is Untitled.
    static func fileName(forTitle title: String) -> String {
        let suffix = ".epub"
        var name = title.replacing(/[\/:\\]/, with: "-")
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        while name.hasPrefix(".") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespaces)
        if !name.contains(where: { $0.isLetter || $0.isNumber }) { name = String(localized: "Untitled") }
        // File names are limited to 255 bytes. Cut whole characters, so no character is left half written.
        while name.utf8.count + suffix.utf8.count > 255 { name.removeLast() }
        return name.trimmingCharacters(in: .whitespaces) + suffix
    }
}
