import Foundation

/// A file the user chose in the Files picker, such as an EPUB to import or a picture for a cover.
enum ChosenFile {
    /// A copy of `source`, named `name`, in a new directory of the app's own, or nil when it can't be read. It is read under the file's
    /// security scope with file coordination, so a file only in iCloud Drive downloads first. Working from the copy means
    /// the file read is the file kept, whatever happens to the original meanwhile.
    static func copy(_ source: URL, as name: String) -> URL? {
        let directory = URL.temporaryDirectory.appending(path: "Chosen-\(UUID().uuidString)", directoryHint: .isDirectory)
        let copy = directory.appending(path: name)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var copied = false
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { url in
            copied = (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil
                && (try? FileManager.default.copyItem(at: url, to: copy)) != nil
        }
        guard copied, coordinationError == nil else {
            try? FileManager.default.removeItem(at: directory)
            return nil
        }
        return copy
    }
}
