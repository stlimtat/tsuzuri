import Foundation

/// Which Library the app opens on this launch.
enum LibraryLaunch: Equatable, Sendable {
    /// The user's Library in Application Support, synced through their iCloud.
    case live
    /// A UI test run: the Library at `root`, which never touches iCloud and so always reports `.offline`. When
    /// `seeded`, an empty Library starts with `LibrarySeed`'s Works. When `imports` names fixture EPUBs bundled with
    /// the app, Import EPUBs imports them instead of showing the Files picker, which a UI test can't drive. `catalog`
    /// names the recorded responses, bundled with the app, that lookups get instead of the catalogs' (`StubCatalog`).
    case uiTesting(root: URL, seeded: Bool, imports: [String], catalog: [String] = [])

    /// The launch argument a UI test passes to get `.uiTesting`.
    static let uiTestingArgument = "-TsuzuriUITesting"
    /// The launch environment key naming the UI test Library's directory under the app's temporary directory, so
    /// a relaunch can reopen the same one. A name, not a path: the test runner can't see the app's container.
    static let libraryDirectoryKey = "TSUZURI_UI_TEST_LIBRARY"
    /// The launch environment key that, set to `1`, seeds the UI test Library.
    static let seedKey = "TSUZURI_UI_TEST_SEED"
    /// The launch environment key naming, comma-separated, the bundled fixture EPUBs that Import EPUBs imports.
    static let importKey = "TSUZURI_UI_TEST_IMPORT"
    /// The launch environment key naming, comma-separated, the bundled catalog responses that lookups get.
    static let catalogKey = "TSUZURI_UI_TEST_CATALOG"

    /// `.live` unless `arguments` holds `uiTestingArgument`. The UI test Library is the directory under
    /// `temporaryDirectory` named by `libraryDirectoryKey` in `environment` when that is set and not empty,
    /// otherwise a new one named by `newName`, so every launch starts with an empty Library.
    /// ponytail: nothing removes these directories; the system purges the app's temporary directory.
    init(arguments: [String], environment: [String: String], temporaryDirectory: URL,
         newName: () -> String = { "TsuzuriUITesting-\(UUID().uuidString)" }) {
        guard arguments.contains(Self.uiTestingArgument) else {
            self = .live
            return
        }
        let name = environment[Self.libraryDirectoryKey].flatMap { $0.isEmpty ? nil : $0 } ?? newName()
        func names(_ key: String) -> [String] {
            (environment[key] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        self = .uiTesting(root: temporaryDirectory.appending(path: name, directoryHint: .isDirectory),
                          seeded: environment[Self.seedKey] == "1", imports: names(Self.importKey),
                          catalog: names(Self.catalogKey))
    }
}
