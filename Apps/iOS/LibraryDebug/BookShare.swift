import ComicStructure
import Foundation
import Persistence

/// What Share hands to another app: a temporary copy of a book Work's saved EPUB, named from its title. A copy, so
/// the receiving app never reads the Library's own file, which a save may remove while it is still reading.
enum BookShare {
    /// A new copy of the saved EPUB of the book Work with this ID, in a directory of its own under the temporary
    /// directory, so a later share never overwrites a copy another app may still be reading.
    static func copy(_ id: Work.ID, in store: any LibraryStore) async throws -> URL {
        let (work, file) = try await BookFile.savedEPUB(id, in: store)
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

    /// Removes a copy once its share is over, with the directory it alone is in. Leaves anything else alone.
    static func discard(_ copy: URL) {
        let directory = copy.deletingLastPathComponent()
        guard directory.lastPathComponent.hasPrefix("Share-"),
              directory.deletingLastPathComponent().standardizedFileURL == URL.temporaryDirectory.standardizedFileURL
        else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    /// The title as a file name: separators replaced, runs of white space as one space, no leading dot that would hide
    /// the file, and short enough for the file system. A title left with nothing but dashes and dots is Untitled.
    static func fileName(forTitle title: String) -> String {
        let suffix = ".epub"
        var name = title.replacing(/[\/:\\]/, with: "-")
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        while name.hasPrefix(".") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespaces)
        if name.allSatisfy({ $0 == "-" || $0 == "." || $0.isWhitespace }) { name = String(localized: "Untitled") }
        // File names are limited to 255 bytes. Cut whole characters, so no character is left half written.
        while name.utf8.count + suffix.utf8.count > 255 { name.removeLast() }
        return name.trimmingCharacters(in: .whitespaces) + suffix
    }
}
