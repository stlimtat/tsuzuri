import BookLookup
import CloudKit
import Persistence
import SwiftUI

@main
struct TsuzuriApp: App {
    @Environment(\.scenePhase) private var scenePhase
    private let library = SyncedLibrary.open()

    var body: some Scene {
        WindowGroup {
            if let library {
                LibraryView(model: library.model, lookup: library.lookup, fixtureEPUBs: library.fixtureEPUBs)
                    .defaultAppStorage(library.defaults)
            } else {
                ContentUnavailableView("The Library could not be opened.", systemImage: "exclamationmark.triangle")
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { library?.becameActive() }
        }
    }
}

/// The Library on this device, synced through the user's iCloud for the app's lifetime. With iCloud
/// unavailable (signed out, or an unsigned build) it works locally and reports `.offline`.
///
/// A UI test launch (`LibraryLaunch.uiTesting`, Debug builds only) opens its own Library with iCloud unavailable,
/// and its own app storage, so no test sees another's view settings or recently opened Works. It can name fixture
/// EPUBs, bundled in Debug builds only, for Import EPUBs to import, and recorded catalog responses for lookups to get,
/// so that it never reaches a catalog.
///
/// No push: remote changes arrive when the app becomes active (and on pull to refresh), not while it is open.
@MainActor
final class SyncedLibrary {
    let model: LibraryModel
    /// This device's app storage for the Library: view settings and when each Work was last opened.
    let defaults: UserDefaults
    /// What Import EPUBs imports in a UI test launch that names fixtures, instead of showing the Files picker.
    private(set) var fixtureEPUBs: [URL]?
    /// Finds book metadata in the catalogs, or in a UI test launch in the recorded responses it names.
    private(set) var lookup = BookLookup(transport: URLSessionTransport(infoDictionary: Bundle.main.infoDictionary ?? [:]))
    private let store: CloudLibraryStore
    private var tasks: [Task<Void, Never>] = []

    static func open() -> SyncedLibrary? {
        #if DEBUG
        let process = ProcessInfo.processInfo
        if case .uiTesting(let root, let seeded, let imports, let catalog) = LibraryLaunch(
            arguments: process.arguments, environment: process.environment, temporaryDirectory: .temporaryDirectory) {
            guard let store = try? CloudLibraryStore(root: root, records: UnavailableICloud(), files: UnavailableICloud(),
                                                     nameConflictCopy: conflictCopyName),
                  let defaults = UserDefaults(suiteName: "TsuzuriUITesting.\(root.lastPathComponent)")
            else { return nil }
            let library = SyncedLibrary(store: store, root: root, defaults: defaults)
            if !imports.isEmpty { library.fixtureEPUBs = imports.map { Bundle.main.bundleURL.appending(path: $0) } }
            library.lookup = BookLookup(transport: StubCatalog(names: catalog, in: [Bundle.main.bundleURL]))
            if seeded, let page = Bundle.main.url(forResource: "p01-vertical-grid", withExtension: "png") {
                library.tasks.append(Task { [model = library.model] in
                    try? await LibrarySeed.seedIfEmpty(store, samplePage: page)
                    try? await model.reload()
                })
            }
            return library
        }
        #endif
        let configuration = LiveICloudConfiguration.make(bundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        let root = URL.applicationSupportDirectory.appending(path: "Library", directoryHint: .isDirectory)
        guard let store = try? CloudLibraryStore(
            root: root,
            records: CloudKitRecordBackend(configuration: configuration),
            files: ICloudDriveFileContainer(containerIdentifier: configuration.containerIdentifier),
            nameConflictCopy: conflictCopyName)
        else { return nil }
        return SyncedLibrary(store: store, root: root, defaults: .standard)
    }

    /// What the Library calls the version of a book kept beside the one that won, until it is next saved (ADR 0010).
    private nonisolated static func conflictCopyName(_ name: String) -> String {
        String(localized: "\(name) (conflict copy)",
               comment: "A Work saved on two devices at once: the name of the version kept beside the newer one.")
    }

    private init(store: CloudLibraryStore, root: URL, defaults: UserDefaults) {
        self.store = store
        self.defaults = defaults
        model = LibraryModel(store: store, root: root, defaults: defaults, sync: { try await store.sync() })
        tasks = [
            Task { await store.keepSynced() },
            Task { [model] in await model.followSyncStatus() },
            Task { await Self.requestSync(of: store, on: .NSUbiquityIdentityDidChange) },
            Task { await Self.requestSync(of: store, on: .CKAccountChanged) },
        ]
    }

    /// Syncs on every `notification` (an iCloud account change) until cancelled.
    private static func requestSync(of store: CloudLibraryStore, on notification: Notification.Name) async {
        for await _ in NotificationCenter.default.notifications(named: notification).map({ _ in () }) {
            await store.requestSync()
        }
    }

    /// On launch and on every return to the foreground: wake `keepSynced`, then refresh the list so Works made
    /// on another device show up.
    func becameActive() {
        Task { [store, model] in
            await store.requestSync()
            try? await model.refresh()
        }
    }

    deinit { for task in tasks { task.cancel() } }
}
