import ComicStructure
import Foundation
import Testing
@testable import Persistence

/// Two devices saving the same book before either has synced (ADR 0010).
@Suite struct ConflictCopyTests {
    /// A book on both devices, and what each device's save of it wrote.
    struct Scene {
        let devices: TwoDevices
        let original: Work

        init() async throws {
            devices = try TwoDevices()
            let epub = try await devices.a.store(file: tempFile("imported epub", ext: "epub"), kind: .source)
            let cover = try await devices.a.store(file: tempFile("imported cover", ext: "jpg"), kind: .cover)
            original = book(title: "Kokoro", epub: epub, cover: cover)
            try await devices.a.save(original)
            try await devices.a.sync()
            try await devices.b.sync()
        }

        /// Saves `base` on `device` the way the app does: new files, the Work pointed at them, the replaced files removed.
        @discardableResult
        func save(_ text: String, over base: Work, on device: CloudLibraryStore, at seconds: TimeInterval,
                  knowingItsBase: Bool = true) async throws -> Work {
            let epub = try await device.store(file: tempFile(text, ext: "epub"), kind: .source)
            let cover = try await device.store(file: tempFile("\(text) cover", ext: "jpg"), kind: .cover)
            var saved = resaved(base, epub: epub, cover: cover)
            saved.title = text
            saved.updatedAt = original.updatedAt.addingTimeInterval(seconds)
            if knowingItsBase { saved.sources[0].derivedFrom = base.sources[0].fileRef }
            try await device.save(saved)
            for ref in base.fileRefs { try await device.removeFile(ref) }
            return saved
        }

        /// Both devices hold `winner` under the original ID and one conflict copy of `loser`, and every file opens.
        func expectBothKept(winner: Work, loser: Work, sourceLocation: SourceLocation = #_sourceLocation) async throws {
            var copies: [Work] = []
            for device in [devices.a, devices.b] {
                let works = try await device.works(kind: nil)
                #expect(works.count == 2, "\(works.map(\.title))", sourceLocation: sourceLocation)
                #expect(works.first { $0.id == original.id } == winner, sourceLocation: sourceLocation)
                let copy = try #require(works.first { $0.id != original.id }, sourceLocation: sourceLocation)
                #expect(copy.title == "\(loser.title) (conflict copy)", sourceLocation: sourceLocation)
                #expect(copy.sources == loser.sources && copy.book == loser.book, sourceLocation: sourceLocation)
                for work in [winner, loser] {
                    let epub = try await device.fileURL(for: work.sources[0].fileRef)
                    #expect(try String(contentsOf: epub, encoding: .utf8) == work.title, sourceLocation: sourceLocation)
                    _ = try await device.fileURL(for: try #require(work.book?.cover))
                }
                #expect(await device.syncStatus.first { _ in true } == .synced, sourceLocation: sourceLocation)
                copies.append(copy)
            }
            #expect(copies[0] == copies[1], sourceLocation: sourceLocation)
        }

        /// Both devices hold `work` and nothing else.
        func expectOnly(_ work: Work, sourceLocation: SourceLocation = #_sourceLocation) async throws {
            #expect(try await devices.a.works(kind: nil) == [work], sourceLocation: sourceLocation)
            #expect(try await devices.b.works(kind: nil) == [work], sourceLocation: sourceLocation)
        }

        func syncBothTwice() async throws {
            for _ in 0..<2 {
                try await devices.a.sync()
                try await devices.b.sync()
            }
        }
    }

    // MARK: Both versions are kept

    @Test(.timeLimit(.minutes(1))) func theDeviceThatUploadsFirstWins() async throws {
        let scene = try await Scene()
        let onA = try await scene.save("from A", over: scene.original, on: scene.devices.a, at: 20)
        try await scene.devices.a.sync()
        let onB = try await scene.save("from B", over: scene.original, on: scene.devices.b, at: 10)

        let before = Date()
        try await scene.devices.b.sync()
        let after = Date()
        try await scene.devices.a.sync()

        try await scene.expectBothKept(winner: onA, loser: onB)
        let copy = try #require(try await scene.devices.b.works(kind: nil).first { $0.id != scene.original.id })
        #expect((before...after).contains(copy.createdAt))
    }

    @Test(.timeLimit(.minutes(1))) func theDeviceThatUploadsFirstLoses() async throws {
        let scene = try await Scene()
        let onA = try await scene.save("from A", over: scene.original, on: scene.devices.a, at: 10)
        try await scene.devices.a.sync()
        let onB = try await scene.save("from B", over: scene.original, on: scene.devices.b, at: 20)

        try await scene.devices.b.sync()
        try await scene.devices.a.sync()

        try await scene.expectBothKept(winner: onB, loser: onA)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func bothDevicesHaveSavesQueued(laterOnA: Bool) async throws {
        let scene = try await Scene()
        let onA = try await scene.save("from A", over: scene.original, on: scene.devices.a, at: laterOnA ? 20 : 10)
        let onB = try await scene.save("from B", over: scene.original, on: scene.devices.b, at: laterOnA ? 10 : 20)

        try await scene.syncBothTwice()

        try await scene.expectBothKept(winner: laterOnA ? onA : onB, loser: laterOnA ? onB : onA)
    }

    /// B's upload lands after A's sync fetched and before A's upload does, so neither device fetched the other's save
    /// while its own was queued. Only the upload that lands second can notice.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func theUploadsCross(laterOnA: Bool) async throws {
        let scene = try await Scene()
        let onA = try await scene.save("from A", over: scene.original, on: scene.devices.a, at: laterOnA ? 20 : 10)
        let onB = try await scene.save("from B", over: scene.original, on: scene.devices.b, at: laterOnA ? 10 : 20)
        let b = scene.devices.b
        await scene.devices.records.onUpload { try? await b.sync() }

        try await scene.devices.a.sync()
        try await scene.syncBothTwice()

        try await scene.expectBothKept(winner: laterOnA ? onA : onB, loser: laterOnA ? onB : onA)
    }

    /// Several saves on each side since the devices last agreed: the last of each is kept, not every step.
    @Test(.timeLimit(.minutes(1))) func chainsOfSavesKeepTheLastOfEach() async throws {
        let scene = try await Scene()
        var onA = scene.original, onB = scene.original
        for step in 1...3 {
            onA = try await scene.save("A\(step)", over: onA, on: scene.devices.a, at: 10 + Double(step))
            onB = try await scene.save("B\(step)", over: onB, on: scene.devices.b, at: 20 + Double(step))
        }

        try await scene.syncBothTwice()

        try await scene.expectBothKept(winner: onB, loser: onA)
    }

    /// The copy is made, then uploading fails: the retry doesn't make another.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func aSyncRetriedAfterTheCopyWasMadeMakesNoSecondCopy(laterOnB: Bool) async throws {
        let scene = try await Scene()
        let onA = try await scene.save("from A", over: scene.original, on: scene.devices.a, at: laterOnB ? 10 : 20)
        try await scene.devices.a.sync()
        let onB = try await scene.save("from B", over: scene.original, on: scene.devices.b, at: laterOnB ? 20 : 10)
        await scene.devices.records.failNextSaveBeforeItLands()
        await #expect(throws: ICloudError.accountUnavailable) { try await scene.devices.b.sync() }
        #expect(try await scene.devices.b.works(kind: nil).count == 2)

        // As a relaunch does, with the outbox read back from disk.
        let relaunched = try scene.devices.reopenB()
        try await relaunched.sync()
        try await scene.syncBothTwice()

        try await scene.expectBothKept(winner: laterOnB ? onB : onA, loser: laterOnB ? onA : onB)
    }

    /// A saves again before it hears that B kept its first save as a copy: the copy's files stay in iCloud although A's
    /// second save replaced them.
    @Test(.timeLimit(.minutes(1))) func aFileTheCopyHoldsIsNotRemovedByTheDeviceThatReplacedIt() async throws {
        let scene = try await Scene()
        let first = try await scene.save("A1", over: scene.original, on: scene.devices.a, at: 10)
        try await scene.devices.a.sync()
        try await scene.save("from B", over: scene.original, on: scene.devices.b, at: 20)
        try await scene.devices.b.sync()
        try await scene.save("A2", over: first, on: scene.devices.a, at: 30)

        try await scene.syncBothTwice()

        for device in [scene.devices.a, scene.devices.b] {
            let works = try await device.works(kind: nil)
            #expect(Set(works.map(\.title)) == ["A2", "A1 (conflict copy)", "from B (conflict copy)"])
            for ref in works.flatMap(\.fileRefs) { _ = try await device.fileURL(for: ref) }
        }
    }

    /// A save that didn't change the cover keeps naming the same file, so both versions can share one.
    @Test(.timeLimit(.minutes(1))) func deletingTheCopyLeavesACoverItSharesWithTheOtherVersion() async throws {
        let scene = try await Scene()
        let shared = try #require(scene.original.book?.cover)
        for (device, name, seconds) in [(scene.devices.a, "from A", 10.0), (scene.devices.b, "from B", 20.0)] {
            let epub = try await device.store(file: tempFile(name, ext: "epub"), kind: .source)
            var saved = resaved(scene.original, epub: epub, cover: shared)
            saved.updatedAt = scene.original.updatedAt.addingTimeInterval(seconds)
            saved.sources[0].derivedFrom = scene.original.sources[0].fileRef
            try await device.save(saved)
        }
        try await scene.syncBothTwice()
        let copy = try #require(try await scene.devices.a.works(kind: nil).first { $0.id != scene.original.id })
        for device in [scene.devices.a, scene.devices.b] { _ = try await device.fileURL(for: shared) }

        try await scene.devices.a.delete(copy.id)
        try await scene.syncBothTwice()

        #expect(await scene.devices.files.all.contains(shared))
        #expect(await !scene.devices.files.all.contains(copy.sources[0].fileRef))
        #expect(try await scene.devices.a.isDownloaded(shared))
        #expect(try await scene.devices.b.isDownloaded(shared))
    }

    /// The user deleted the copy, then the conflict is seen again: the copy stays deleted.
    @Test(.timeLimit(.minutes(1))) func aDeletedCopyIsNotMadeAgain() async throws {
        let scene = try await Scene()
        try await scene.save("from A", over: scene.original, on: scene.devices.a, at: 10)
        try await scene.devices.a.sync()
        let onB = try await scene.save("from B", over: scene.original, on: scene.devices.b, at: 20)
        await scene.devices.records.failNextSaveBeforeItLands()
        await #expect(throws: ICloudError.accountUnavailable) { try await scene.devices.b.sync() }
        let copy = try #require(try await scene.devices.b.works(kind: nil).first { $0.id != scene.original.id })
        try await scene.devices.b.delete(copy.id)

        try await scene.devices.b.sync()
        #expect(try await scene.devices.b.works(kind: nil) == [onB])
        try await scene.syncBothTwice()

        try await scene.expectOnly(onB)
    }

    /// The user saved the copy before the conflict is seen again: their save of it stays.
    @Test(.timeLimit(.minutes(1))) func aCopySavedSinceIsNotReplacedByTheConflictSeenAgain() async throws {
        let scene = try await Scene()
        try await scene.save("from A", over: scene.original, on: scene.devices.a, at: 10)
        try await scene.devices.a.sync()
        let onB = try await scene.save("from B", over: scene.original, on: scene.devices.b, at: 20)
        await scene.devices.records.failNextSaveBeforeItLands()
        await #expect(throws: ICloudError.accountUnavailable) { try await scene.devices.b.sync() }
        let copy = try #require(try await scene.devices.b.works(kind: nil).first { $0.id != scene.original.id })
        let edited = try await scene.save("edited copy", over: copy, on: scene.devices.b, at: 30)

        try await scene.devices.b.sync()
        #expect(Set(try await scene.devices.b.works(kind: nil)) == [onB, edited])
        try await scene.syncBothTwice()

        for device in [scene.devices.a, scene.devices.b] {
            #expect(Set(try await device.works(kind: nil)) == [onB, edited])
        }
    }

    /// A save made while files are uploading has files of its own still to upload, so its record waits for them: otherwise
    /// the other device could keep a version whose EPUB iCloud never got.
    @Test(.timeLimit(.minutes(1))) func aRecordNeverUploadsBeforeItsFiles() async throws {
        let scene = try await Scene()
        let first = try await scene.save("A1", over: scene.original, on: scene.devices.a, at: 10)
        let box = Box<Work>()
        await scene.devices.files.onCopyIn {
            if let second = try? await scene.save("A2", over: first, on: scene.devices.a, at: 11) { await box.set(second) }
        }

        try await scene.devices.a.sync()

        let uploaded = Set(try await scene.devices.records.all.flatMap { try ComicSchema.decode($0.payload).fileRefs })
        #expect(uploaded.isSubset(of: await scene.devices.files.all.union(scene.original.fileRefs)))
        try await scene.syncBothTwice()
        try await scene.expectOnly(try #require(await box.value))
    }

    // MARK: No copy

    @Test(.timeLimit(.minutes(1))) func aDeviceWithNoQueuedSaveMakesNoCopyOfAChainOfSaves() async throws {
        let scene = try await Scene()
        // B holds a save that says what it was built from, so only the empty queue tells B this isn't a conflict.
        var latest = try await scene.save("A0", over: scene.original, on: scene.devices.a, at: 0.5)
        try await scene.syncBothTwice()
        for step in 1...3 { latest = try await scene.save("A\(step)", over: latest, on: scene.devices.a, at: Double(step)) }

        try await scene.syncBothTwice()

        try await scene.expectOnly(latest)
    }

    /// iCloud gives a device its own upload back. The saves made since descend from it, though the last isn't built
    /// from it directly.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aDevicesOwnEarlierUploadIsNotAConflict(relaunched: Bool) async throws {
        let scene = try await Scene()
        var latest = try await scene.save("A1", over: scene.original, on: scene.devices.a, at: 1)
        try await scene.devices.a.sync()
        for step in 2...4 { latest = try await scene.save("A\(step)", over: latest, on: scene.devices.a, at: Double(step)) }

        if relaunched { try await scene.devices.reopenA().sync() } else { try await scene.syncBothTwice() }
        try await scene.devices.b.sync()

        #expect(try await scene.devices.b.works(kind: nil) == [latest])
        #expect(await scene.devices.records.all.count == 1)
    }

    /// The upload landed but its reply was lost, so the save is still queued when iCloud gives it back.
    @Test(.timeLimit(.minutes(1))) func anUploadWhoseReplyWasLostIsNotAConflict() async throws {
        let scene = try await Scene()
        let saved = try await scene.save("from A", over: scene.original, on: scene.devices.a, at: 10)
        await scene.devices.records.failNextSaveAfterItLands()
        await #expect(throws: ICloudError.accountUnavailable) { try await scene.devices.a.sync() }

        try await scene.syncBothTwice()

        try await scene.expectOnly(saved)
    }

    /// B's save was built on A's, whose upload landed although A doesn't know it.
    @Test(.timeLimit(.minutes(1))) func aSaveBuiltOnTheQueuedOneIsNotAConflict() async throws {
        let scene = try await Scene()
        let onA = try await scene.save("from A", over: scene.original, on: scene.devices.a, at: 10)
        await scene.devices.records.failNextSaveAfterItLands()
        await #expect(throws: ICloudError.accountUnavailable) { try await scene.devices.a.sync() }
        try await scene.devices.b.sync()
        let onB = try await scene.save("from B", over: onA, on: scene.devices.b, at: 20)
        try await scene.devices.b.sync()

        try await scene.syncBothTwice()

        try await scene.expectOnly(onB)
    }

    /// Unknown history on either side keeps plain last-writer-wins.
    @Test(.timeLimit(.minutes(1)), arguments: [(false, true), (true, false), (false, false)])
    func aNilDerivedFromKeepsLastWriterWins(_ known: (onA: Bool, onB: Bool)) async throws {
        let scene = try await Scene()
        try await scene.save("from A", over: scene.original, on: scene.devices.a, at: 10, knowingItsBase: known.onA)
        let onB = try await scene.save("from B", over: scene.original, on: scene.devices.b, at: 20, knowingItsBase: known.onB)

        try await scene.syncBothTwice()

        try await scene.expectOnly(onB)
    }

    /// A queue written by the build before conflict copies still opens and uploads.
    @Test func aQueueFromAnOlderBuildStillUploads() async throws {
        let devices = try TwoDevices()
        let work = Work(kind: .book, title: "Queued", readingDirection: .leftToRight)
        try await devices.a.save(work)
        try Data(#"{"works":["\#(work.id)",1],"files":[],"tombstones":[],"removals":[],"generation":1}"#.utf8)
            .write(to: devices.rootA.appending(path: "outbox.json"))

        try await devices.reopenA().sync()

        #expect(await devices.records.all.map(\.workID) == [work.id])
    }
}
