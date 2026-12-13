import ComicStructure
import Foundation
import Synchronization

/// The Library on this device, synced through the user's iCloud: Work records through a `RecordSyncBackend`,
/// files through a `UbiquitousFileContainer`.
public actor CloudLibraryStore: LibraryStore {
    private let local: LocalLibraryStore
    private let records: any RecordSyncBackend
    private let files: any UbiquitousFileContainer
    /// Local writes not yet uploaded; kept on disk so they survive a relaunch. Change it only through `updateOutbox`.
    private var outbox: Outbox
    private let outboxURL: URL
    private let status: StatusFeed
    /// What went wrong in the last sync (`.offline`, `.iCloudFull`, or `.error` for another failure or skipped
    /// remote records), or nil; shown in place of `.syncing`/`.synced` until a sync finishes cleanly. Change it only through `report`.
    private var problem: SyncStatus?
    /// When each Work this device knows was deleted was deleted; a save no later than that is dropped.
    /// Kept on disk; change it only through `recordDeletion`.
    private var deletions: [Work.ID: Date]
    private let deletionsURL: URL
    /// Where this device has read the record feed up to. Kept on disk; change it only through `advance`.
    private var token: ChangeToken?
    private let tokenURL: URL
    /// Works whose save is being written and isn't in the outbox yet. A record arriving just then finds a waiting save.
    private var saving: Set<Work.ID> = []
    /// The most recently started sync, which the next one waits for.
    private var lastSync: Task<Void, Error>?
    /// What to call the conflict copy of a book, given the book's own name; the app's localised words.
    private let nameConflictCopy: @Sendable (String) -> String
    /// Times the waits between sync retries.
    private let clock: any Clock<Duration>
    /// Resumes `keepSynced` from its current wait; numbered so a stale retry timer can't end a later wait.
    private var wakeUp: CheckedContinuation<Void, Never>?
    private var waitID = 0
    /// A `requestSync` that came while no wait was in progress, so the next one ends at once.
    private var syncRequested = false

    public init(root: URL, records: any RecordSyncBackend, files: any UbiquitousFileContainer,
                nameConflictCopy: @escaping @Sendable (String) -> String,
                clock: any Clock<Duration> = ContinuousClock()) throws {
        self.clock = clock
        local = try LocalLibraryStore(root: root)
        self.records = records
        self.files = files
        self.nameConflictCopy = nameConflictCopy
        outboxURL = root.appending(path: "outbox.json")
        deletionsURL = root.appending(path: "deletions.json")
        tokenURL = root.appending(path: "change-token.json")
        // A corrupt outbox throws rather than reporting `.error` and starting empty, which would silently never
        // upload the writes it held. ponytail: rebuild it instead (queue every local Work and file) if it happens.
        outbox = try Self.load(outboxURL) ?? Outbox()
        deletions = try Self.load(deletionsURL) ?? [:]
        // A corrupt token only costs a fetch from the start.
        token = (try? Self.load(tokenURL)) ?? nil
        status = StatusFeed(outbox.isEmpty ? .synced : .syncing)
    }

    private static func load<T: Decodable>(_ url: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do { return try JSONDecoder().decode(T.self, from: Data(contentsOf: url)) } catch {
            throw PersistenceError.corruptRecord(url.lastPathComponent, underlying: String(describing: error))
        }
    }

    /// Remembers when this Work was deleted.
    private func recordDeletion(_ tombstone: Tombstone) throws {
        deletions[tombstone.workID] = tombstone.deletedAt
        try JSONEncoder().encode(deletions).write(to: deletionsURL, options: [.atomic, .completeFileProtection])
    }

    /// Remembers that every change up to `token` is applied locally.
    private func advance(to token: ChangeToken) throws {
        self.token = token
        try JSONEncoder().encode(token).write(to: tokenURL, options: [.atomic, .completeFileProtection])
    }

    private func updateOutbox(_ change: (inout Outbox) -> Void) throws {
        change(&outbox)
        try JSONEncoder().encode(outbox).write(to: outboxURL, options: [.atomic, .completeFileProtection])
        publishStatus()
    }

    private func report(_ problem: SyncStatus?) {
        self.problem = problem
        publishStatus()
    }

    private func publishStatus() { status.publish(problem ?? (outbox.isEmpty ? .synced : .syncing)) }

    public func works(kind: WorkKind?) async throws -> [Work] { try await local.works(kind: kind) }
    /// Drops a save of a deleted Work unless it is later than the delete.
    public func save(_ work: Work) async throws {
        if let deletedAt = deletions[work.id], work.updatedAt <= deletedAt { return }
        saving.insert(work.id)
        defer { saving.remove(work.id) }
        try await local.save(work)
        try updateOutbox { $0.queue(work) }
    }
    /// Deletes the local copy now and queues the tombstone and the removal of the files only this Work named from iCloud.
    public func delete(_ workID: Work.ID) async throws {
        let (work, files) = try await local.remove(workID)
        // Never earlier than the deleted save, so the tombstone always covers it even with a skewed clock.
        let tombstone = Tombstone(workID: workID, deletedAt: max(Date(), work.updatedAt))
        try recordDeletion(tombstone)
        try updateOutbox { $0.queue(tombstone, removing: files) }
    }
    public func fileURL(for ref: FileRef) async throws -> URL {
        let url = try local.layout.fileURL(ref)
        if !FileManager.default.fileExists(atPath: url.path) { try await files.download(ref, to: url) }
        return url
    }
    public func isDownloaded(_ ref: FileRef) async throws -> Bool { try await local.isDownloaded(ref) }
    public func store(file: URL, kind: FileKind) async throws -> FileRef {
        let ref = try await local.store(file: file, kind: kind)
        try updateOutbox { _ = $0.files.insert(ref) }
        return ref
    }
    /// Drops this device's copy only once iCloud holds the file; `fileURL` downloads it again.
    public func evictLocalCopy(_ ref: FileRef) async throws {
        let url = try local.layout.fileURL(ref)
        guard try await files.isUploaded(ref) else { throw PersistenceError.notSafelyInCloud(ref) }
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
    /// Deletes the local copy now and queues the removal from iCloud, which replaces the upload if that hasn't run.
    public func removeFile(_ ref: FileRef) async throws {
        try await local.removeFile(ref)
        try updateOutbox { $0.queueRemoval(of: [ref]) }
    }
    /// Brings this device and iCloud up to date: applies remote changes, then uploads queued files and
    /// records (files first, so no uploaded record points at a file iCloud lacks).
    /// Throws when iCloud is unreachable or refuses the upload; whatever didn't upload stays queued. A failure
    /// other than `ICloudError` is reported as `.error` with its description. A remote
    /// record that fails `verified()` is skipped and reported as `.error`, not thrown. A sync
    /// called while another runs starts once that one ends.
    public func sync() async throws {
        let previous = lastSync
        let pass = Task {
            _ = await previous?.result
            try await syncAndReport()
        }
        lastSync = pass
        try await pass.value
    }

    private func syncAndReport() async throws {
        do {
            let rejected = try await syncOnce()
            report(rejected.isEmpty ? nil : .error("Skipped \(rejected.count) bad record(s) from iCloud: " + rejected.joined(separator: "; ")))
        } catch let error as ICloudError {
            report(error == .accountUnavailable ? .offline : .iCloudFull)
            throw error
        } catch {
            report(.error(String(describing: error)))
            throw error
        }
    }

    /// One pass; returns why each remote record it skipped was rejected.
    private func syncOnce() async throws -> [String] {
        let changes = try await records.fetchChanges(since: token)
        var rejected: [String] = []
        for remote in changes.changed {
            // Untrusted: a bad record is skipped, leaving the local copy alone and the rest of the batch going.
            let record: WorkRecord
            do { record = try remote.verified() } catch {
                rejected.append("Work \(remote.workID): \(error)")
                continue
            }
            try await receive(record)
        }
        // A save the tombstone covers is gone with the local copy, so the upload below finds nothing to send.
        for tombstone in changes.deleted {
            try recordDeletion(tombstone)
            try await local.apply(tombstone)
        }
        try advance(to: changes.token)

        for ref in outbox.files {
            // A queued file is gone from disk only because no Work names it any more: a remote record or tombstone
            // applied above dropped it, or it was removed or its Work deleted while this sync awaited. Nothing to
            // upload, so it just leaves the queue.
            let url = try local.layout.fileURL(ref)
            if FileManager.default.fileExists(atPath: url.path) { try await files.copyIn(url, as: ref) }
            try updateOutbox { _ = $0.files.remove(ref) }
        }
        try await upload(outbox.works)

        // Tombstones before removing files, so no live record points at a removed file.
        let tombstones = outbox.tombstones
        try await records.delete(tombstones)
        try updateOutbox { outbox in for tombstone in tombstones { outbox.tombstones.removeAll { $0 == tombstone } } }
        // A conflict copy made by another device since can name a file this device's save replaced: that file stays.
        let removable = await local.unnamed(outbox.removals)
        for ref in outbox.removals {
            if removable.contains(ref) { try await files.remove(ref) }
            try updateOutbox { _ = $0.removals.remove(ref) }
        }
        return rejected
    }

    /// Uploads these queued Works' records, each with the generation of the save queued.
    private func upload(_ queued: [Work.ID: UInt64]) async throws {
        var sent = queued
        var upload: [WorkRecord] = []
        for id in queued.keys {
            guard let work = try await local.work(id) else { continue }
            // Saved since the files were uploaded, with new ones: it waits for the next sync to upload them first.
            if outbox.files.isDisjoint(with: work.fileRefs) { upload.append(try WorkRecord(work)) } else { sent[id] = nil }
        }
        try await records.save(upload) { [weak self] held in try await self?.keepBeforeReplacing(held) }
        // A save made while this upload was in flight bumped its generation, so it stays queued for next time.
        try updateOutbox { outbox in
            for (id, generation) in sent { outbox.dequeue(id, ifStill: generation) }
        }
    }

    /// Applies a `verified()` record from iCloud, keeping the local version as a conflict copy if it was saved
    /// concurrently and loses. Returns whether the local version stays.
    @discardableResult
    private func receive(_ record: WorkRecord) async throws -> Bool {
        let id = record.workID
        let queued = outbox.works[id]
        let history = queued != nil || saving.contains(id) ? outbox.history(of: id) : nil
        switch try await local.apply(record, deletions: deletions, waitingSaveHistory: history, nameCopy: nameConflictCopy) {
        case .applied(let copy):
            try updateOutbox {
                $0.dequeue(id, ifStill: queued)
                if let copy { $0.queue(copy) }
            }
            return false
        case .superseded: return true
        // An older save replaced the tombstone in iCloud; put the tombstone back so every device drops it.
        case .deleted(let deletedAt):
            try updateOutbox { $0.queue(Tombstone(workID: id, deletedAt: deletedAt), removing: []) }
            return false
        }
    }

    /// Keeps both versions of a book when an upload meets a record in iCloud that this device hasn't seen, so it was
    /// saved concurrently. The copy is uploaded before the caller replaces the record, so every other device hears of the
    /// copy no later than of the version that won.
    private func keepBeforeReplacing(_ held: WorkRecord) async throws {
        // Untrusted like any remote record; a bad one is simply replaced.
        guard let record = try? held.verified(), try await receive(record) else { return }
        let history = outbox.history(of: record.workID)
        guard let copy = try await local.saveConflictCopy(of: record, deletions: deletions, history: history,
                                                          nameCopy: nameConflictCopy) else { return }
        try updateOutbox { $0.queue(copy) }
        try await upload(outbox.works.filter { $0.key == copy.id })
    }

    /// Syncs now, then again on every `requestSync`; after a failure it retries on its own, backing off
    /// (`retryDelay`). Runs until its task is cancelled; run one at a time.
    public func keepSynced() async {
        var failures = 0
        while !Task.isCancelled {
            do {
                try await sync()
                failures = 0
            } catch { failures += 1 }
            await wait(upTo: failures == 0 ? nil : Self.retryDelay(afterFailures: failures))
        }
    }

    /// Asks `keepSynced` to sync now, cutting short any retry wait. Call it on launch, on an iCloud account
    /// change, and when iCloud says records changed.
    public func requestSync() {
        if let wakeUp {
            self.wakeUp = nil
            wakeUp.resume()
        } else {
            syncRequested = true
        }
    }

    /// Waits for a `requestSync`, or until `delay` has passed on `clock`.
    private func wait(upTo delay: Duration?) async {
        if syncRequested {
            syncRequested = false
            return
        }
        waitID += 1
        let id = waitID
        let timer = delay.map { delay in
            Task { [clock] in
                guard (try? await clock.sleep(for: delay)) != nil else { return }
                await self.endWait(id)
            }
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { wakeUp = $0 }
        } onCancel: {
            Task { await self.requestSync() }
        }
        timer?.cancel()
    }

    /// Ends wait `id` if it is still the one in progress.
    private func endWait(_ id: Int) {
        guard id == waitID, let wakeUp else { return }
        self.wakeUp = nil
        wakeUp.resume()
    }

    /// 10 s after the first failure, doubling each time, never more than 15 minutes.
    static func retryDelay(afterFailures failures: Int) -> Duration {
        min(.seconds(10) * (1 << min(failures - 1, 10)), .seconds(15 * 60))
    }

    /// `.syncing` while local writes wait to upload, `.synced` once the queue is empty; `.offline` or
    /// `.iCloudFull` while iCloud can't take the queue, and `.error` after a sync failed otherwise or skipped
    /// bad remote records, until a sync finishes cleanly. Each subscriber gets the current status first, then every change.
    public nonisolated var syncStatus: AsyncStream<SyncStatus> { status.subscribe() }
}

/// What this device still has to upload.
struct Outbox: Codable {
    /// Each queued Work with the generation of its latest save.
    private(set) var works: [Work.ID: UInt64] = [:]
    var files: Set<FileRef> = []
    var tombstones: [Tombstone] = []
    /// Files to remove from iCloud: those of deleted Works, and those `removeFile` was given.
    var removals: Set<FileRef> = []
    private var generation: UInt64 = 0
    /// For each queued book Work, the EPUB files its saves since it was last in step with iCloud were built from. Nil in
    /// an outbox written before conflict copies.
    private var histories: [Work.ID: Set<FileRef>]?
    var isEmpty: Bool { works.isEmpty && files.isEmpty && tombstones.isEmpty && removals.isEmpty }

    mutating func queue(_ work: Work) {
        generation += 1
        works[work.id] = generation
        if let base = work.sources.first?.derivedFrom { histories = (histories ?? [:]).merging([work.id: [base]]) { $0.union($1) } }
    }

    func history(of id: Work.ID) -> Set<FileRef> { histories?[id] ?? [] }

    /// Queues a deleted Work's tombstone and the removal of its files.
    mutating func queue(_ tombstone: Tombstone, removing refs: Set<FileRef>) {
        tombstones.append(tombstone)
        queueRemoval(of: refs)
    }

    /// Queues the files' removal from iCloud in place of any upload of them still waiting.
    mutating func queueRemoval(of refs: Set<FileRef>) {
        files.subtract(refs)
        removals.formUnion(refs)
    }

    /// Removes the Work unless it was saved again since `generation` was read.
    mutating func dequeue(_ id: Work.ID, ifStill generation: UInt64?) {
        guard works[id] == generation else { return }
        works[id] = nil
        histories?[id] = nil
    }
}

extension WorkRecord {
    /// The record rebuilt from its decoded Work alone, so no header field that disagrees with the payload is
    /// trusted; throws if the payload isn't a valid `ComicSchema` Work or any FileRef in it fails `validate()`.
    func verified() throws -> WorkRecord {
        let work = try ComicSchema.decode(payload)
        for ref in work.fileRefs { try ref.validate() }
        return try WorkRecord(work)
    }
}

extension LocalLibraryStore {
    enum Applied {
        /// The incoming record replaced the local one, whose version is kept as this conflict copy if there is one.
        case applied(copy: Work?)
        case superseded, deleted(at: Date)
    }

    /// Applies a `verified()` remote record unless the Work was deleted at or after its `updatedAt` or the local
    /// copy beats it, in one step so no local save lands in between. Then deletes this device's copies of the
    /// files the replaced copy named and no Work names any more.
    /// `waitingSaveHistory` is nil unless the local copy has a save waiting to upload; a concurrent one becomes a conflict copy.
    func apply(_ incoming: WorkRecord, deletions: [Work.ID: Date], waitingSaveHistory: Set<FileRef>?,
               nameCopy: (String) -> String) throws -> Applied {
        if let deletedAt = deletions[incoming.workID], incoming.updatedAt <= deletedAt { return .deleted(at: deletedAt) }
        let mine = try work(incoming.workID)
        if let mine, try !incoming.supersedes(mine) { return .superseded }
        var copy: Work?
        if let mine, let waitingSaveHistory,
           mine.isConcurrent(with: try ComicSchema.decode(incoming.payload), history: waitingSaveHistory) {
            copy = try makeConflictCopy(of: mine, deletions: deletions, nameCopy: nameCopy)
        }
        try incoming.payload.write(to: layout.recordURL(incoming.workID), options: [.atomic, .completeFileProtection])
        if let mine { try deleteUnnamed(mine.fileRefs) }
        return .applied(copy: copy)
    }

    /// Keeps the version in `record`, which the local copy is about to replace in iCloud, as a conflict copy if the two
    /// were saved concurrently. Returns the copy if it made one.
    func saveConflictCopy(of record: WorkRecord, deletions: [Work.ID: Date], history: Set<FileRef>,
                          nameCopy: (String) -> String) throws -> Work? {
        let theirs = try ComicSchema.decode(record.payload)
        guard let mine = try work(record.workID), mine.isConcurrent(with: theirs, history: history) else { return nil }
        return try makeConflictCopy(of: theirs, deletions: deletions, nameCopy: nameCopy)
    }

    /// Saves `version` as a conflict copy, or returns nil if this device already has that copy or the user deleted it.
    private func makeConflictCopy(of version: Work, deletions: [Work.ID: Date], nameCopy: (String) -> String) throws -> Work? {
        guard let copy = version.conflictCopy(named: nameCopy, at: Date()), deletions[copy.id] == nil,
              try work(copy.id) == nil else { return nil }
        try write(copy)
        return copy
    }

    /// Deletes the local copy and its files if the tombstone covers it, in one step so no local save lands
    /// in between.
    func apply(_ tombstone: Tombstone) throws {
        guard let mine = try work(tombstone.workID), mine.updatedAt <= tombstone.deletedAt else { return }
        try remove(mine.id)
    }
}

/// The current `SyncStatus`, fanned out to every `syncStatus` subscriber.
final class StatusFeed: Sendable {
    private let state: Mutex<(current: SyncStatus, subscribers: [UUID: AsyncStream<SyncStatus>.Continuation])>

    init(_ initial: SyncStatus) { state = Mutex((initial, [:])) }

    func subscribe() -> AsyncStream<SyncStatus> {
        AsyncStream { continuation in
            let id = UUID()
            state.withLock { state in
                continuation.yield(state.current)
                state.subscribers[id] = continuation
            }
            continuation.onTermination = { [weak self] _ in self?.state.withLock { _ = $0.subscribers.removeValue(forKey: id) } }
        }
    }

    func publish(_ status: SyncStatus) {
        state.withLock { state in
            guard state.current != status else { return }
            state.current = status
            for subscriber in state.subscribers.values { subscriber.yield(status) }
        }
    }
}
