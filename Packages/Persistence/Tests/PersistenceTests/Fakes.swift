import ComicStructure
import Foundation
import Synchronization
import Testing
@testable import Persistence

/// An in-memory private record database with a change feed, like one CloudKit zone: every save or delete
/// gets the next position in the feed, and a token is the position read up to. Like CloudKit's conditional
/// save, a write that loses last-writer-wins to what the zone holds is dropped.
actor FakeRecordSyncBackend: RecordSyncBackend {
    private typealias Entry = RemoteEntry
    private var records: [Work.ID: (entry: Entry, position: UInt64)] = [:]
    private var position: UInt64 = 0
    /// Runs inside `save` before the records land, as if the upload were still in flight.
    private var whileUploading: (@Sendable () async -> Void)?

    /// CloudKit promises no order within a fetch; the fake gives the oldest change first unless told otherwise.
    private var latestFirst = false
    func giveLatestFirst() { latestFirst = true }

    func onUpload(_ hook: @escaping @Sendable () async -> Void) { whileUploading = hook }

    /// The token each fetch asked from, in order.
    private(set) var fetchedSince: [ChangeToken?] = []
    /// The token each fetch returned, in order.
    private(set) var issued: [ChangeToken] = []

    func fetchChanges(since token: ChangeToken?) async throws -> RecordChanges {
        fetchedSince.append(token)
        let after = token.map { $0.rawValue.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) } } ?? 0
        let entries = records.values.filter { $0.position > after }
            .sorted { ($0.position < $1.position) != latestFirst }.map(\.entry)
        let token = ChangeToken(rawValue: withUnsafeBytes(of: position) { Data($0) })
        issued.append(token)
        return RecordChanges(
            changed: entries.compactMap { if case .record(let r) = $0 { r } else { nil } },
            deleted: entries.compactMap { if case .tombstone(let t) = $0 { t } else { nil } },
            token: token)
    }

    /// How many records have been uploaded, counting each upload of the same Work.
    private(set) var uploads = 0

    private enum SaveFailure { case beforeLanding, afterLanding }
    private var saveFailure: SaveFailure?
    /// Makes the next `save` fail as if the network dropped after iCloud refused each record for the one it holds, and
    /// before the second try landed.
    func failNextSaveBeforeItLands() { saveFailure = .beforeLanding }
    /// Makes the next `save` land, then fail as if its reply was lost.
    func failNextSaveAfterItLands() { saveFailure = .afterLanding }

    /// Makes the records held for these Works unreadable to a save that meets them.
    private var unreadable: Set<Work.ID> = []
    func makeUnreadable(_ ids: Set<Work.ID>) { unreadable = ids }

    func save(_ records: [WorkRecord],
              onConflict: @escaping @Sendable (WorkRecord) async throws -> Bool) async throws -> [Work.ID: any Error] {
        var unread: [Work.ID: any Error] = [:]
        if let hook = whileUploading { whileUploading = nil; await hook() }
        let failure = saveFailure
        saveFailure = nil
        for record in records {
            if unreadable.contains(record.workID), case .record? = self.records[record.workID]?.entry {
                unread[record.workID] = RemoteEntry.PayloadNotDownloaded()
                continue
            }
            // Like CloudKit's conditional save: each refusal hands over what the zone holds, until none changed meanwhile.
            var seen: WorkRecord?, goesOn = true
            while goesOn, case .record(let held)? = self.records[record.workID]?.entry, held != seen {
                goesOn = try await onConflict(held)
                seen = held
            }
            if failure == .beforeLanding || !goesOn { continue }
            uploads += 1
            write(.record(record), for: record.workID)
        }
        if failure != nil { throw ICloudError.accountUnavailable }
        return unread
    }

    /// Runs inside the next `delete`, once the tombstones have landed.
    private var whileDeleting: (@Sendable () async -> Void)?
    func onDelete(_ hook: @escaping @Sendable () async -> Void) { whileDeleting = hook }

    func delete(_ tombstones: [Tombstone]) async throws {
        defer { whileDeleting = nil }
        for tombstone in tombstones { write(.tombstone(tombstone), for: tombstone.workID) }
        if !tombstones.isEmpty, let hook = whileDeleting { await hook() }
    }

    private func write(_ entry: Entry, for id: Work.ID) {
        if let held = records[id]?.entry, !entry.replaces(held) { return }
        position += 1
        records[id] = (entry, position)
    }

    /// Every live (not deleted) record the service holds, for asserting what was uploaded.
    var all: [WorkRecord] { records.values.compactMap { if case .record(let r) = $0.entry { r } else { nil } } }
}

/// An in-memory iCloud Drive container. Copied-in files count as uploaded at once unless uploads are held.
actor FakeUbiquitousFileContainer: UbiquitousFileContainer {
    private var files: [FileRef: Data] = [:]
    private var uploading: Set<FileRef> = []
    private var holdingUploads = false

    private var refusingRemovals = false
    /// Runs inside the next `copyIn`, after the file is read and before it lands, as if the upload were in flight.
    private var whileCopyingIn: (@Sendable () async -> Void)?

    func onCopyIn(_ hook: @escaping @Sendable () async -> Void) { whileCopyingIn = hook }

    /// From now on, copied-in files stay "uploading": readable on this device, not yet in iCloud.
    func holdUploads() { holdingUploads = true }
    /// Makes `remove` fail as if the account dropped just then, or stops it failing.
    func refuseRemovals(_ refuse: Bool) { refusingRemovals = refuse }

    func copyIn(_ local: URL, as ref: FileRef) async throws {
        let data = try Data(contentsOf: local)
        if let hook = whileCopyingIn { whileCopyingIn = nil; await hook() }
        files[ref] = data
        if holdingUploads { uploading.insert(ref) }
    }

    private var refusedDownloads: Set<FileRef> = []
    /// Makes downloads of exactly these files fail, though the container has them.
    func refuseDownloads(of refs: Set<FileRef>) { refusedDownloads = refs }

    /// Runs inside the next `download`, before the file is read.
    private var whileDownloading: (@Sendable () async -> Void)?

    func onDownload(_ hook: @escaping @Sendable () async -> Void) { whileDownloading = hook }

    func download(_ ref: FileRef, to local: URL) async throws {
        if let hook = whileDownloading { whileDownloading = nil; await hook() }
        if refusedDownloads.contains(ref) { throw CocoaError(.ubiquitousFileUnavailable) }
        guard let data = files[ref] else { throw PersistenceError.notFound(ref.id) }
        try data.write(to: local)
    }

    func isUploaded(_ ref: FileRef) async throws -> Bool { files[ref] != nil && !uploading.contains(ref) }

    /// Runs inside the next `remove`, before the file goes.
    private var whileRemoving: (@Sendable () async -> Void)?
    func onRemove(_ hook: @escaping @Sendable () async -> Void) { whileRemoving = hook }

    func remove(_ ref: FileRef) async throws {
        if refusingRemovals { throw ICloudError.accountUnavailable }
        if let hook = whileRemoving { whileRemoving = nil; await hook() }
        files[ref] = nil
    }

    /// Takes files out of the container, as if iCloud hadn't received them yet, for `putBack` to bring.
    func take(_ refs: Set<FileRef>) -> [FileRef: Data] {
        defer { for ref in refs { files[ref] = nil } }
        return files.filter { refs.contains($0.key) }
    }
    func putBack(_ taken: [FileRef: Data]) { files.merge(taken) { $1 } }

    /// Every file the container holds, for asserting what was uploaded or removed.
    var all: Set<FileRef> { Set(files.keys) }
}

/// A clock that moves only when the test advances it. Each `sleep` is announced on `sleeps` with its duration.
final class ManualClock: Clock, Sendable {
    struct Instant: InstantProtocol {
        let offset: Duration
        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }
    private struct Sleeper { let deadline: Instant; let wake: CheckedContinuation<Void, Error> }
    private let state = Mutex((now: Instant(offset: .zero), sleepers: [UUID: Sleeper]()))
    private let announce: AsyncStream<Duration>.Continuation
    /// The duration of every sleep started on this clock, in order.
    let sleeps: AsyncStream<Duration>

    init() { (sleeps, announce) = AsyncStream.makeStream() }

    var now: Instant { state.withLock { $0.now } }
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, Error>) in
                let (now, waiting) = state.withLock { state in
                    let waiting = !Task.isCancelled && state.now < deadline
                    if waiting { state.sleepers[id] = Sleeper(deadline: deadline, wake: wake) }
                    return (state.now, waiting)
                }
                announce.yield(now.duration(to: deadline))
                if !waiting { Task.isCancelled ? wake.resume(throwing: CancellationError()) : wake.resume() }
            }
        } onCancel: {
            state.withLock { $0.sleepers.removeValue(forKey: id) }?.wake.resume(throwing: CancellationError())
        }
    }

    /// Moves time forward and wakes every sleep whose deadline has passed.
    func advance(by duration: Duration) {
        let due = state.withLock { state in
            state.now = state.now.advanced(by: duration)
            let due = state.sleepers.filter { $0.value.deadline <= state.now }
            for id in due.keys { state.sleepers[id] = nil }
            return due.values
        }
        for sleeper in due { sleeper.wake.resume() }
    }
}

/// Holds a value set in one task and read in another.
actor Box<Value: Sendable> {
    var value: Value?
    func set(_ new: Value) { value = new }
}

/// One device's view of the iCloud account: signed in with space, signed out, or full.
final class FakeAccount: Sendable {
    enum State { case available, unavailable, full }
    private let state = Mutex(State.available)

    func set(_ new: State) { state.withLock { $0 = new } }

    /// Throws the way iCloud does when the account can't take this request; `writes` adds data to iCloud.
    func check(writes: Bool) throws {
        switch state.withLock({ $0 }) {
        case .available: break
        case .unavailable: throw ICloudError.accountUnavailable
        case .full: if writes { throw ICloudError.quotaExceeded }
        }
    }
}

/// The shared record database as one device reaches it, through that device's account.
struct DeviceRecords: RecordSyncBackend {
    let shared: FakeRecordSyncBackend
    let account: FakeAccount

    func fetchChanges(since token: ChangeToken?) async throws -> RecordChanges {
        try account.check(writes: false)
        return try await shared.fetchChanges(since: token)
    }
    func save(_ records: [WorkRecord],
              onConflict: @escaping @Sendable (WorkRecord) async throws -> Bool) async throws -> [Work.ID: any Error] {
        try account.check(writes: true)
        return try await shared.save(records, onConflict: onConflict)
    }
    func delete(_ tombstones: [Tombstone]) async throws {
        try account.check(writes: false)
        try await shared.delete(tombstones)
    }
}

/// The shared file container as one device reaches it, through that device's account.
struct DeviceFiles: UbiquitousFileContainer {
    let shared: FakeUbiquitousFileContainer
    let account: FakeAccount

    func copyIn(_ local: URL, as ref: FileRef) async throws {
        try account.check(writes: true)
        try await shared.copyIn(local, as: ref)
    }
    func download(_ ref: FileRef, to local: URL) async throws {
        try account.check(writes: false)
        try await shared.download(ref, to: local)
    }
    func isUploaded(_ ref: FileRef) async throws -> Bool { try await shared.isUploaded(ref) }
    func remove(_ ref: FileRef) async throws {
        try account.check(writes: false)
        try await shared.remove(ref)
    }
}

extension LocalLibraryStore {
    /// Holds up everything asked of the Library on disk until `gate` is signalled; it then runs in the order it was asked.
    func hold(until gate: DispatchSemaphore) { gate.wait() }
}

/// What the app calls a conflict copy, in English.
@Sendable func conflictCopyName(_ title: String) -> String { "\(title) (conflict copy)" }

extension RecordSyncBackend {
    /// Saves records put there by no device under test.
    func save(_ records: [WorkRecord]) async throws { _ = try await save(records) { _ in true } }
}

/// Two devices sharing one iCloud account: each has its own local Library, both share one record database
/// and one file container, and each reaches them through its own `FakeAccount`.
struct TwoDevices {
    let records = FakeRecordSyncBackend()
    let files = FakeUbiquitousFileContainer()
    let accountA = FakeAccount()
    let accountB = FakeAccount()
    /// Device A's clock, which drives its sync retries.
    let clock = ManualClock()
    let rootA = FileManager.default.temporaryDirectory.appending(path: "DeviceA-\(UUID())")
    let rootB = FileManager.default.temporaryDirectory.appending(path: "DeviceB-\(UUID())")
    let a: CloudLibraryStore
    let b: CloudLibraryStore

    init() throws {
        a = try CloudLibraryStore(root: rootA, records: DeviceRecords(shared: records, account: accountA),
                                  files: DeviceFiles(shared: files, account: accountA), nameConflictCopy: conflictCopyName,
                                  clock: clock)
        b = try CloudLibraryStore(root: rootB, records: DeviceRecords(shared: records, account: accountB),
                                  files: DeviceFiles(shared: files, account: accountB), nameConflictCopy: conflictCopyName)
    }

    /// A third device on the same iCloud account, with an empty Library.
    func addDevice(root: URL = FileManager.default.temporaryDirectory.appending(path: "Device-\(UUID())")) throws -> CloudLibraryStore {
        let account = FakeAccount()
        return try CloudLibraryStore(root: root,
                                     records: DeviceRecords(shared: records, account: account),
                                     files: DeviceFiles(shared: files, account: account), nameConflictCopy: conflictCopyName)
    }

    /// Device A relaunched: a new store on A's Library.
    func reopenA() throws -> CloudLibraryStore {
        try CloudLibraryStore(root: rootA, records: DeviceRecords(shared: records, account: accountA),
                              files: DeviceFiles(shared: files, account: accountA), nameConflictCopy: conflictCopyName)
    }

    /// Device B relaunched: a new store on B's Library.
    func reopenB() throws -> CloudLibraryStore {
        try CloudLibraryStore(root: rootB, records: DeviceRecords(shared: records, account: accountB),
                              files: DeviceFiles(shared: files, account: accountB), nameConflictCopy: conflictCopyName)
    }
}

/// The ways a Work's record on this device can be damaged.
enum Damage: CaseIterable, Sendable {
    case truncated, empty, invalid, wrongVersion

    /// Damages the Work's saved record under `root`, returning what the file then holds.
    @discardableResult
    func strike(_ id: Work.ID, in root: URL) throws -> Data {
        let file = recordFile(id, in: root)
        let intact = try Data(contentsOf: file)
        let bytes = switch self {
        case .truncated: intact.prefix(intact.count / 2)
        case .empty: Data()
        case .invalid: Data("not a record".utf8)
        case .wrongVersion: Data(String(decoding: intact, as: UTF8.self)
            .replacing("\"schemaVersion\":\(ComicSchema.currentVersion)", with: "\"schemaVersion\":999").utf8)
        }
        try #require(bytes != intact)
        try bytes.write(to: file)
        return Data(bytes)
    }
}

func recordFile(_ id: Work.ID, in root: URL) -> URL { root.appending(path: "works/\(id.uuidString).json") }

/// What each damaged record that was replaced under `root` held.
func setAside(in root: URL) throws -> [Data] {
    try FileManager.default.contentsOfDirectory(at: root.appending(path: "works"), includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "damaged" }.map { try Data(contentsOf: $0) }
}
