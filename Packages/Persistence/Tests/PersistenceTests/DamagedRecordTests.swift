import ComicStructure
import Foundation
import Testing
@testable import Persistence

/// Syncing a Library in which one Work's record is damaged on this device (#16): the rest syncs, and the damaged one
/// comes back from iCloud when iCloud has it.
@Suite struct DamagedRecordTests {
    let devices: TwoDevices
    init() throws { devices = try TwoDevices() }

    func titles(_ store: CloudLibraryStore) async throws -> Set<String> { Set(try await store.works(kind: nil).map(\.title)) }

    func newBook(_ title: String) -> Work { Work(kind: .book, title: title, readingDirection: .leftToRight) }

    func status(of store: CloudLibraryStore) async -> SyncStatus? { await store.syncStatus.first { _ in true } }

    func expectError(naming id: Work.ID, on store: CloudLibraryStore, sourceLocation: SourceLocation = #_sourceLocation) async {
        let status = await status(of: store)
        guard case .error(let message)? = status, message.contains(id.uuidString) else {
            Issue.record("status is \(String(describing: status))", sourceLocation: sourceLocation)
            return
        }
    }

    /// The change token is already past the Work's record, so only a fetch from the start brings it again.
    @Test(.timeLimit(.minutes(1)), arguments: Damage.allCases)
    func aDamagedWorkComesBackFromICloud(_ damage: Damage) async throws {
        let work = newBook("Synced")
        try await devices.a.save(work)
        try await devices.a.save(newBook("Other"))
        try await devices.a.sync()
        let bytes = try damage.strike(work.id, in: devices.rootA)

        try await devices.a.sync()

        #expect(try await titles(devices.a) == ["Synced", "Other"])
        #expect(try setAside(in: devices.rootA) == [bytes])
        #expect(await status(of: devices.a) == .synced)
    }

    /// Its save never reached iCloud, so there is nothing to restore it from: it stays queued and on disk.
    @Test(.timeLimit(.minutes(1)), arguments: Damage.allCases)
    func theOtherWorksSyncBothWaysPastADamagedOne(_ damage: Damage) async throws {
        let damaged = newBook("Damaged")
        try await devices.a.save(damaged)
        try await devices.a.save(newBook("From A"))
        try await devices.b.save(newBook("From B"))
        try await devices.b.sync()
        let bytes = try damage.strike(damaged.id, in: devices.rootA)

        try await devices.a.sync()
        try await devices.b.sync()

        #expect(try await titles(devices.a) == ["From A", "From B"])
        #expect(try await titles(devices.b) == ["From A", "From B"])
        #expect(try Data(contentsOf: recordFile(damaged.id, in: devices.rootA)) == bytes)
        await expectError(naming: damaged.id, on: devices.a)

        // Repaired by hand, or by an update that reads its version: its save is still queued.
        try ComicSchema.encode(damaged).write(to: recordFile(damaged.id, in: devices.rootA))
        try await devices.a.sync()
        try await devices.b.sync()
        #expect(try await titles(devices.b) == ["Damaged", "From A", "From B"])
        #expect(await status(of: devices.a) == .synced)
    }

    /// Reading everything again is costly, so a Work iCloud can't restore is asked for once each launch.
    @Test(.timeLimit(.minutes(1))) func aWorkICloudLacksIsAskedForOnceEachLaunch() async throws {
        let damaged = newBook("Damaged")
        try await devices.a.save(newBook("Other"))
        try await devices.a.sync()
        try await devices.a.save(damaged)
        try Damage.empty.strike(damaged.id, in: devices.rootA)

        try await devices.a.sync()
        try await devices.a.sync()
        #expect(await devices.records.fetchedSince.map { $0 == nil } == [true, true, false])
        await expectError(naming: damaged.id, on: devices.a)

        try await devices.reopenA().sync()
        #expect(await devices.records.fetchedSince.map { $0 == nil } == [true, true, false, true])
    }

    @Test(.timeLimit(.minutes(1))) func aFetchThatFailedIsTriedAgain() async throws {
        let work = newBook("Synced")
        try await devices.a.save(work)
        try await devices.a.sync()
        try Damage.truncated.strike(work.id, in: devices.rootA)
        devices.accountA.set(.unavailable)
        await #expect(throws: ICloudError.accountUnavailable) { try await devices.a.sync() }

        devices.accountA.set(.available)
        try await devices.a.sync()

        #expect(try await devices.a.works(kind: nil) == [work])
    }

    /// The version in iCloud is older than the damaged save, so its edit is gone from the Library and the user is told.
    @Test(.timeLimit(.minutes(1))) func anEditLostWithADamagedRecordIsReported() async throws {
        var work = newBook("In iCloud")
        try await devices.a.save(work)
        try await devices.a.sync()
        let synced = work
        work.title = "Edited"
        work.updatedAt = work.updatedAt.addingTimeInterval(60)
        try await devices.a.save(work)
        let bytes = try Damage.truncated.strike(work.id, in: devices.rootA)

        try await devices.a.sync()

        #expect(try await devices.a.works(kind: nil) == [synced])
        #expect(try setAside(in: devices.rootA) == [bytes])
        await expectError(naming: work.id, on: devices.a)
        try await devices.a.sync()
        #expect(await status(of: devices.a) == .synced)
    }

    /// Deleted on another device: the damaged record leaves the Library with it, but not the disk.
    @Test(.timeLimit(.minutes(1)), arguments: Damage.allCases)
    func aDamagedWorkDeletedElsewhereIsSetAside(_ damage: Damage) async throws {
        let work = newBook("Deleted on B")
        try await devices.a.save(work)
        try await devices.a.sync()
        try await devices.b.sync()
        try await devices.b.delete(work.id)
        try await devices.b.sync()
        let bytes = try damage.strike(work.id, in: devices.rootA)

        try await devices.a.sync()

        #expect(try await devices.a.works(kind: nil).isEmpty)
        #expect(try setAside(in: devices.rootA) == [bytes])
        #expect(await status(of: devices.a) == .synced)
    }

    /// A file removal waits, here and in iCloud, until it is known which files the damaged Work names.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func aRemovedFileGoesOnlyOnceEveryRecordReads(namedByTheDamagedWork: Bool) async throws {
        let epub = try await devices.a.store(file: tempFile("epub", ext: "epub"), kind: .source)
        let other = try await devices.a.store(file: tempFile("other", ext: "epub"), kind: .source)
        let work = book(title: "Damaged", epub: namedByTheDamagedWork ? epub : other)
        try await devices.a.save(work)
        try Damage.truncated.strike(work.id, in: devices.rootA)

        try await devices.a.removeFile(epub)
        try await devices.a.sync()
        #expect(try await devices.a.isDownloaded(epub))
        #expect(await devices.files.all.contains(epub))

        try ComicSchema.encode(work).write(to: recordFile(work.id, in: devices.rootA))
        try await devices.a.sync()
        #expect(try await devices.a.isDownloaded(epub) == namedByTheDamagedWork)
        #expect(await devices.files.all.contains(epub) == namedByTheDamagedWork)
    }

    /// The conflict copy a sync needs is damaged: the book it belongs to waits, as when its files can't be read (ADR 0010).
    @Test(.timeLimit(.minutes(1))) func aDamagedConflictCopyHoldsUpOnlyItsBook() async throws {
        let epub = try await devices.a.store(file: tempFile("imported", ext: "epub"), kind: .source)
        let original = book(title: "Kokoro", epub: epub)
        try await devices.a.save(original)
        try await devices.a.sync()
        try await devices.b.sync()
        func save(on device: CloudLibraryStore, at seconds: TimeInterval) async throws -> Work {
            var saved = resaved(original, epub: try await device.store(file: tempFile("\(seconds)", ext: "epub"), kind: .source))
            saved.updatedAt = original.updatedAt.addingTimeInterval(seconds)
            saved.sources[0].derivedFrom = epub
            try await device.save(saved)
            return saved
        }
        let mine = try await save(on: devices.a, at: 10)
        _ = try await save(on: devices.b, at: 20)
        try await devices.b.sync()
        let copy = recordFile(try #require(mine.conflictCopyID), in: devices.rootA)
        try Data("{".utf8).write(to: copy)
        try await devices.a.save(newBook("Other"))

        await #expect(throws: PersistenceError.self) { try await devices.a.sync() }

        #expect(Set(try await devices.a.works(kind: nil).map(\.title)) == ["Kokoro", "Other"])
        #expect(try await devices.a.works(kind: nil).contains(mine))
        #expect(await devices.records.all.count == 2)
        #expect(try Data(contentsOf: copy) == Data("{".utf8))
    }
}
