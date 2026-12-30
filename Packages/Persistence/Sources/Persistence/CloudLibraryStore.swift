import ComicStructure
import Foundation
import Synchronization

/// The Library on this device, synced through the user's iCloud: Work records through a `RecordSyncBackend`,
/// files through a `UbiquitousFileContainer`.
public actor CloudLibraryStore: LibraryStore {
    let local: LocalLibraryStore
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
    /// Why this sync left a book's save waiting: the version it would replace couldn't be kept.
    private var postponed: [Work.ID: any Error] = [:]
    /// The damaged records (by file name) a fetch from the start already failed to bring back. Not kept on disk: each
    /// launch tries once more, as an update may read what this build can't.
    private var unrestorable: Set<String> = []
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
    /// A save of a book must name a new EPUB and cover, not the replaced version's (see `Work.hasFilesOfItsOwn`), and be
    /// more than 1 ms later than that version (see `Work.conflictCopy`).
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
    /// While a record is damaged both copies stay, and so does the upload, until a sync can tell that no Work names the
    /// file.
    public func removeFile(_ ref: FileRef) async throws {
        try await local.removeFile(ref)
        let isKept = try await local.isDownloaded(ref)
        try updateOutbox { if isKept { $0.removals.insert(ref) } else { $0.queueRemoval(of: [ref]) } }
    }
    /// Brings this device and iCloud up to date: applies remote changes, then uploads queued files and
    /// records (files first, so no uploaded record points at a file iCloud lacks).
    /// Throws when iCloud is unreachable or refuses the upload; whatever didn't upload stays queued. A failure
    /// other than `ICloudError` is reported as `.error` with its description. A remote
    /// record that fails `verified()` is skipped and reported as `.error`, not thrown, and so is a damaged record on
    /// this device that iCloud couldn't restore. A sync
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
            let problems = try await syncOnce()
            report(problems.isEmpty ? nil : .error(problems.joined(separator: " ")))
        } catch let error as ICloudError {
            report(error == .accountUnavailable ? .offline : .iCloudFull)
            throw error
        } catch {
            report(.error(String(describing: error)))
            throw error
        }
    }

    /// One pass; returns what to tell the user of the records it skipped or couldn't restore. A book whose conflict copy
    /// can't be made yet doesn't stop the rest; the pass throws why once it is done.
    private func syncOnce() async throws -> [String] {
        postponed = [:]
        let damaged = try await local.damagedRecords()
        let waiting = Set(outbox.works.keys.map { local.layout.recordURL($0).lastPathComponent })
        // The token is already past a damaged Work's record, so only a fetch from the start can bring it again.
        let changes = try await records.fetchChanges(since: damaged.isSubset(of: unrestorable) ? token : nil)
        var rejected: [String] = []
        // Works new to this device first: one can be the copy another device already made of a save that loses here.
        let known = Set(try await local.works(kind: nil).map(\.id))
        for remote in changes.changed.filter({ !known.contains($0.workID) }) + changes.changed.filter({ known.contains($0.workID) }) {
            // Untrusted: a bad record is skipped, leaving the local copy alone and the rest of the batch going.
            let record: WorkRecord
            do { record = try remote.verified() } catch {
                rejected.append("Work \(remote.workID): \(error)")
                continue
            }
            // Left out when postponed: its save still waits, so the upload below meets this record again.
            do { try await receive(record) } catch let error as CopyPostponed { postponed[record.workID] = error.reason }
        }
        // A save the tombstone covers is gone with the local copy, so the upload below finds nothing to send.
        for tombstone in changes.deleted {
            try recordDeletion(tombstone)
            try await local.apply(tombstone, saveIsWaiting: outbox.works[tombstone.workID] != nil)
        }
        try advance(to: changes.token)
        unrestorable = try await local.damagedRecords().intersection(damaged)

        try await uploadFiles(outbox.files)
        try await upload(outbox.works)

        // Tombstones before removing files, so no live record points at a removed file.
        let tombstones = outbox.tombstones
        try await records.delete(tombstones)
        try updateOutbox { outbox in for tombstone in tombstones { outbox.tombstones.removeAll { $0 == tombstone } } }
        // While a save or delete waits, iCloud holds the record it replaces, which can still name any of these.
        let removals = outbox.works.isEmpty && outbox.tombstones.isEmpty ? outbox.removals : []
        // A Work can name one of these again, as when another device's version that shares it won: that file stays.
        // While a record is damaged, whether it does is unknown, so they all wait.
        for (ref, isNamed) in await local.areNamed(removals) ?? [:] {
            if !isNamed {
                try await local.deleteLocalCopy(ref)
                try await files.remove(ref)
            }
            try updateOutbox { _ = $0.removals.remove(ref) }
        }
        if let reason = postponed.values.first { throw reason }

        var problems: [String] = []
        if !rejected.isEmpty { problems.append("Skipped \(rejected.count) bad record(s) from iCloud: \(rejected.joined(separator: "; ")).") }
        problems += unrestorable.sorted().map { "The record \($0) on this device is damaged and couldn’t be restored from iCloud." }
        problems += damaged.subtracting(unrestorable).intersection(waiting).sorted().map {
            "The record \($0) on this device was damaged. Its version in iCloud replaced it, without the latest changes."
        }
        return problems
    }

    /// Uploads these queued files.
    private func uploadFiles(_ refs: Set<FileRef>) async throws {
        for ref in refs {
            // A queued file is gone from disk only because no Work names it any more: a remote record or tombstone
            // applied above dropped it, or it was removed or its Work deleted while this sync awaited. Nothing to
            // upload, so it just leaves the queue.
            let url = try local.layout.fileURL(ref)
            if FileManager.default.fileExists(atPath: url.path) { try await files.copyIn(url, as: ref) }
            try updateOutbox { _ = $0.files.remove(ref) }
        }
    }

    /// Uploads these queued Works' records, each with the generation of the save queued.
    private func upload(_ queued: [Work.ID: UInt64]) async throws {
        var sent = queued
        var upload: [WorkRecord] = []
        for id in queued.keys {
            let work: Work
            switch try await local.record(id) {
            case .missing: continue
            case .intact(let stored): work = stored
            // Stays queued, in case it can be read again.
            case .damaged:
                sent[id] = nil
                continue
            }
            // Saved since the files were uploaded, with new ones: it waits for the next sync to upload them first.
            if outbox.files.isDisjoint(with: work.fileRefs) { upload.append(try WorkRecord(work)) } else { sent[id] = nil }
        }
        let unread = try await records.save(upload) { [weak self] held in try await self?.keepBeforeReplacing(held) ?? false }
        postponed.merge(unread) { $1 }
        // A save made while this upload was in flight bumped its generation, so it stays queued for next time.
        try updateOutbox { outbox in
            for (id, generation) in sent where postponed[id] == nil { outbox.dequeue(id, ifStill: generation) }
        }
    }

    /// Applies a `verified()` record from iCloud, first keeping the local version as a conflict copy if it was saved
    /// concurrently and loses. Returns whether the local version stays, and the copy if it made one.
    @discardableResult
    private func receive(_ record: WorkRecord) async throws -> (localStays: Bool, copy: Work.ID?) {
        let id = record.workID
        var kept: Work?
        while true {
            let queued = outbox.works[id]
            let history = queued != nil || saving.contains(id) ? outbox.history(of: id) : nil
            switch try await local.apply(record, deletedAt: deletions[id], waitingSaveHistory: history, kept: kept) {
            // Kept and queued before it is replaced, so being stopped in between only means doing this again. A save
            // made meanwhile comes round again.
            case .concurrent(let mine):
                try await keepCopy(of: mine)
                kept = mine
            case .applied(let removable):
                try updateOutbox {
                    $0.dequeue(id, ifStill: queued)
                    // A waiting save that lost can have reached iCloud, files first, and no other device knows of them.
                    if history != nil { $0.queueRemoval(of: removable) }
                }
                return (false, kept?.conflictCopyID)
            case .superseded: return (true, nil)
            // An older save replaced the tombstone in iCloud; put the tombstone back so every device drops it.
            case .deleted(let deletedAt):
                try updateOutbox { $0.queue(Tombstone(workID: id, deletedAt: deletedAt), removing: []) }
                return (false, nil)
            }
        }
    }

    /// Keeps both versions of a book when an upload meets a record in iCloud that this device hasn't seen, so it was
    /// saved concurrently. The copy is uploaded before the caller replaces the record, so every other device hears of the
    /// copy no later than of the version that won. Returns whether the upload goes on.
    private func keepBeforeReplacing(_ held: WorkRecord) async throws -> Bool {
        // Untrusted like any remote record; a bad one is simply replaced.
        guard let record = try? held.verified() else { return true }
        do { try await keepAndUpload(record, heldAs: held) } catch let error as CopyPostponed {
            postponed[record.workID] = error.reason
            return false
        }
        postponed[record.workID] = nil
        return true
    }

    private func keepAndUpload(_ record: WorkRecord, heldAs held: WorkRecord) async throws {
        var (localStays, copy) = try await receive(record)
        if localStays, let mine = try await local.work(record.workID) {
            let theirs = try ComicSchema.decode(record.payload)
            if mine.isConcurrent(with: theirs, history: outbox.history(of: mine.id)) {
                try await keepCopy(of: theirs, heldAs: held)
                copy = theirs.conflictCopyID
            }
            // Also when it isn't kept, as when both are the same conflict copy, each with files of its own.
            if theirs.hasFilesOfItsOwn { try await removeUnnamed(theirs.fileRefs) }
        }
        guard let copy, let work = try await local.work(copy) else { return }
        try await uploadFiles(outbox.files.intersection(work.fileRefs))
        try await upload(outbox.works.filter { $0.key == copy })
    }

    /// The version to keep can't be read for now, as when its download fails.
    private struct CopyPostponed: Error { let reason: any Error }

    /// Saves `version` as a conflict copy and queues it, unless this device has that copy or the user deleted it. The
    /// copy gets files of its own: other devices don't know of it yet, and may remove the version's files when they save
    /// over that version. `held` is the record of a version this device only knows from iCloud.
    private func keepCopy(of version: Work, heldAs held: WorkRecord? = nil) async throws {
        guard let id = version.conflictCopyID, deletions[id] == nil else { return }
        // A damaged copy may or may not hold this version, so the book waits rather than lose it.
        do { if try await local.work(id) != nil { return } } catch { throw CopyPostponed(reason: error) }
        var own: [FileRef: FileRef] = [:]
        do {
            for ref in version.fileRefs {
                guard let kind = ref.kind else { continue }
                do { own[ref] = try await local.store(file: try await fileURL(for: ref), kind: kind) } catch PersistenceError.notFound {
                    try await local.deleteUnnamed(Set(own.values))
                    // Either a later save replaced this version, and that one is what to keep, or the file hasn't
                    // reached iCloud yet, and the copy has to share it. It then shares them all: a copy made elsewhere
                    // can't be mistaken for complete, and only one that is removes the version's files.
                    guard try await isStillCurrent(version, heldAs: held) else { return }
                    own = [:]
                    break
                }
            }
        } catch {
            try await local.deleteUnnamed(Set(own.values))
            throw CopyPostponed(reason: error)
        }
        let copy = version.conflictCopy(id: id, title: nameConflictCopy(version.title), at: Date(), files: own)
        // Queued before it is written: if the app stops in between, the next sync makes the copy again.
        try updateOutbox {
            $0.files.formUnion(own.values)
            $0.queue(copy)
        }
        try await local.saveIfNew(copy)
    }

    /// Removes those of `refs` that no Work on this device names, here and from iCloud.
    private func removeUnnamed(_ refs: Set<FileRef>) async throws {
        let removed = try await local.deleteUnnamed(refs)
        try updateOutbox { $0.queueRemoval(of: removed) }
    }

    /// Whether no later save has replaced this version: in iCloud when it is known only from there, else on this device.
    private func isStillCurrent(_ version: Work, heldAs record: WorkRecord?) async throws -> Bool {
        guard let record else { return try await local.work(version.id) == version }
        let changes = try await records.fetchChanges(since: token)
        return !changes.deleted.contains { $0.workID == record.workID }
            && changes.changed.allSatisfy { $0.workID != record.workID || $0 == record }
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
        /// Applied, and these files of the version it replaced can leave iCloud too.
        case applied(removable: Set<FileRef>)
        case superseded, deleted(at: Date)
        /// Nothing was applied: this local version loses to the incoming one, was saved concurrently and isn't kept yet.
        case concurrent(Work)
    }

    /// Applies a `verified()` remote record unless the Work was deleted at or after its `updatedAt` or the local
    /// copy beats it, in one step so no local save lands in between. Then deletes this device's copies of the
    /// files the replaced copy named and no Work names any more.
    /// `waitingSaveHistory` is nil unless the local copy has a save waiting to upload; a concurrent one must be `kept`, as
    /// a conflict copy, before it is replaced. A damaged local copy loses to any record, and is set aside.
    func apply(_ incoming: WorkRecord, deletedAt: Date?, waitingSaveHistory: Set<FileRef>?, kept: Work?) throws -> Applied {
        if let deletedAt, incoming.updatedAt <= deletedAt { return .deleted(at: deletedAt) }
        let mine: Work? = if case .intact(let work) = try record(incoming.workID) { work } else { nil }
        if let mine, try !incoming.supersedes(mine) { return .superseded }
        if let mine, let waitingSaveHistory, mine != kept,
           mine.isConcurrent(with: try ComicSchema.decode(incoming.payload), history: waitingSaveHistory) {
            return .concurrent(mine)
        }
        try replaceRecord(incoming.workID, with: incoming.payload)
        guard let mine else { return .applied(removable: []) }
        let unnamed = try deleteUnnamed(mine.fileRefs)
        return .applied(removable: mine.hasFilesOfItsOwn ? unnamed : [])
    }

    /// Deletes the local copy and its files if the tombstone covers it, in one step so no local save lands
    /// in between. A damaged copy is set aside, unless a save of it is waiting, which may be later than the tombstone.
    func apply(_ tombstone: Tombstone, saveIsWaiting: Bool) throws {
        switch try record(tombstone.workID) {
        case .missing: break
        case .intact(let mine): if mine.updatedAt <= tombstone.deletedAt { try remove(mine.id) }
        case .damaged: if !saveIsWaiting { try retireDamagedRecord(tombstone.workID) }
        }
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
