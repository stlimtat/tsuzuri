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
                #expect(copy.book?.authors == loser.book?.authors, sourceLocation: sourceLocation)
                #expect(copy.fileRefs.isDisjoint(with: loser.fileRefs.union(winner.fileRefs)), sourceLocation: sourceLocation)
                for (work, text) in [(winner, winner.title), (copy, loser.title)] {
                    let epub = try await device.fileURL(for: work.sources[0].fileRef)
                    #expect(try String(contentsOf: epub, encoding: .utf8) == text, sourceLocation: sourceLocation)
                    let cover = try await device.fileURL(for: try #require(work.book?.cover))
                    #expect(try String(contentsOf: cover, encoding: .utf8) == "\(text) cover", sourceLocation: sourceLocation)
                }
                #expect(await device.syncStatus.first { _ in true } == .synced, sourceLocation: sourceLocation)
                copies.append(copy)
            }
            #expect(copies[0] == copies[1], sourceLocation: sourceLocation)
            #expect(await devices.files.all == winner.fileRefs.union(copies[0].fileRefs), sourceLocation: sourceLocation)
        }

        /// Both devices hold `work` and nothing else.
        func expectOnly(_ work: Work, sourceLocation: SourceLocation = #_sourceLocation) async throws {
            #expect(try await devices.a.works(kind: nil) == [work], sourceLocation: sourceLocation)
            #expect(try await devices.b.works(kind: nil) == [work], sourceLocation: sourceLocation)
        }

        /// Every file of every Work on both devices opens.
        func expectEveryFileOpens(sourceLocation: SourceLocation = #_sourceLocation) async throws {
            for device in [devices.a, devices.b] {
                for work in try await device.works(kind: nil) {
                    for ref in work.fileRefs {
                        await #expect(throws: Never.self, "\(work.title)", sourceLocation: sourceLocation) { try await device.fileURL(for: ref) }
                    }
                }
            }
        }

        func syncBothTwice(startingWith first: CloudLibraryStore? = nil) async throws {
            try await first?.sync()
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

    /// When the upload that lands second loses, its device has the copy, and uploads it in the same sync.
    @Test(.timeLimit(.minutes(1))) func aCopyMadeByACrossedUploadGoesUpInTheSameSync() async throws {
        let scene = try await Scene()
        try await scene.save("from A", over: scene.original, on: scene.devices.a, at: 10)
        try await scene.save("from B", over: scene.original, on: scene.devices.b, at: 20)
        let b = scene.devices.b
        await scene.devices.records.onUpload { try? await b.sync() }

        try await scene.devices.a.sync()

        #expect(await scene.devices.records.all.count == 2)
        #expect(await scene.devices.a.syncStatus.first { _ in true } == .synced)
    }

    /// B keeps A1 while A, already past its fetch, replaces A1 and removes its files.
    @Test(.timeLimit(.minutes(1))) func aCopyOpensAfterItsVersionWasReplacedMeanwhile() async throws {
        let scene = try await Scene()
        let first = try await scene.save("A1", over: scene.original, on: scene.devices.a, at: 10)
        try await scene.devices.a.sync()
        try await scene.save("from B", over: scene.original, on: scene.devices.b, at: 20)
        try await scene.save("A2", over: first, on: scene.devices.a, at: 30)
        let b = scene.devices.b
        await scene.devices.records.onUpload { try? await b.sync() }

        try await scene.devices.a.sync()
        try await scene.syncBothTwice()

        #expect(Set(try await b.works(kind: nil).map(\.title)).isSuperset(of: ["A2", "from B (conflict copy)"]))
        try await scene.expectEveryFileOpens()
    }

    /// A replaces A1 and removes its files while B is downloading them for a copy: A2 is the version B then meets, so
    /// A1, which A moved on from, gets no copy.
    @Test(.timeLimit(.minutes(1))) func aVersionReplacedDuringItsDownloadGetsNoCopy() async throws {
        let scene = try await Scene()
        let first = try await scene.save("A1", over: scene.original, on: scene.devices.a, at: 10)
        try await scene.devices.a.sync()
        let onB = try await scene.save("from B", over: scene.original, on: scene.devices.b, at: 30)
        let second = try await scene.save("A2", over: first, on: scene.devices.a, at: 20)
        let a = scene.devices.a
        await scene.devices.files.onDownload { try? await a.sync() }

        try await scene.syncBothTwice(startingWith: scene.devices.b)

        try await scene.expectBothKept(winner: onB, loser: second)
    }

    /// B made the copy but the network dropped before the copy went up; meanwhile A replaced that version.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aCopyThatCouldNotUploadOpensAfterItsVersionWasReplaced(relaunched: Bool) async throws {
        let scene = try await Scene()
        let first = try await scene.save("A1", over: scene.original, on: scene.devices.a, at: 10)
        try await scene.devices.a.sync()
        try await scene.save("from B", over: scene.original, on: scene.devices.b, at: 20)
        let account = scene.devices.accountB
        await scene.devices.records.onUpload { account.set(.full) }
        await #expect(throws: ICloudError.quotaExceeded) { try await scene.devices.b.sync() }
        try await scene.save("A2", over: first, on: scene.devices.a, at: 30)
        try await scene.devices.a.sync()

        account.set(.available)
        try await (relaunched ? scene.devices.reopenB() : scene.devices.b).sync()
        try await scene.syncBothTwice()

        try await scene.expectEveryFileOpens()
    }

    /// A's first save landed but A never heard, so B built two saves on it and removed its files; only A still has them.
    @Test(.timeLimit(.minutes(1))) func aCopyOfASaveWhoseFilesWereRemovedOpensEverywhere() async throws {
        let scene = try await Scene()
        let onA = try await scene.save("A1", over: scene.original, on: scene.devices.a, at: 10)
        await scene.devices.records.failNextSaveAfterItLands()
        await #expect(throws: ICloudError.accountUnavailable) { try await scene.devices.a.sync() }
        try await scene.devices.b.sync()
        let first = try await scene.save("B1", over: onA, on: scene.devices.b, at: 20)
        try await scene.save("B2", over: first, on: scene.devices.b, at: 30)
        try await scene.devices.b.sync()

        try await scene.syncBothTwice()

        try await scene.expectEveryFileOpens()
    }

    /// The record reached iCloud before its files did, which iCloud Drive uploads in its own time: the version is kept
    /// all the same, and opens once they arrive.
    @Test(.timeLimit(.minutes(1))) func aVersionWhoseFilesHaveNotArrivedIsStillKept() async throws {
        let scene = try await Scene()
        let onA = try await scene.save("from A", over: scene.original, on: scene.devices.a, at: 10)
        try await scene.devices.a.sync()
        let onB = try await scene.save("from B", over: scene.original, on: scene.devices.b, at: 20)
        let late = await scene.devices.files.take(onA.fileRefs)

        try await scene.devices.b.sync()
        #expect(Set(try await scene.devices.b.works(kind: nil).map(\.title)) == [onB.title, "from A (conflict copy)"])
        await scene.devices.files.putBack(late)
        try await scene.syncBothTwice()

        try await scene.expectEveryFileOpens()
    }

    /// The app was killed after the copy was queued and before its record was written.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func aCopyCutShortIsMadeByTheNextSync(laterOnB: Bool) async throws {
        let scene = try await Scene()
        let onA = try await scene.save("from A", over: scene.original, on: scene.devices.a, at: laterOnB ? 10 : 20)
        try await scene.devices.a.sync()
        let onB = try await scene.save("from B", over: scene.original, on: scene.devices.b, at: laterOnB ? 20 : 10)
        let queue = scene.devices.rootB.appending(path: "outbox.json")
        var outbox = try JSONDecoder().decode(Outbox.self, from: Data(contentsOf: queue))
        var copy = laterOnB ? onA : onB
        copy.id = try #require(copy.conflictCopyID)
        outbox.queue(copy)
        try JSONEncoder().encode(outbox).write(to: queue)

        try await scene.devices.reopenB().sync()
        try await scene.devices.a.sync()

        let works = try await scene.devices.a.works(kind: nil)
        #expect(Set(works.map(\.title)) == [laterOnB ? onB.title : onA.title, "\(laterOnB ? onA.title : onB.title) (conflict copy)"])
        for ref in works.flatMap(\.fileRefs) { _ = try await scene.devices.a.fileURL(for: ref) }
    }

    /// B had to share A1's files in its copy, and C made the same copy with files of its own and removed A1's. Whichever
    /// the tie between the two would pick, the one that opens wins. Random file names decide the tie, so it runs often.
    @Test(.timeLimit(.minutes(1)), arguments: 0..<12)
    func aCopyWithItsOwnFilesBeatsOneThatSharesThem(_ run: Int) async throws {
        let scene = try await Scene()
        let (a, b, c) = (scene.devices.a, scene.devices.b, try scene.devices.addDevice())
        try await c.sync()
        let onA = try await scene.save("from A", over: scene.original, on: a, at: 10)
        try await scene.save("from B", over: scene.original, on: b, at: 20)
        let onC = try await scene.save("from C", over: scene.original, on: c, at: 30)
        try await a.sync()
        let late = await scene.devices.files.take(onA.fileRefs)
        let account = scene.devices.accountB
        await scene.devices.records.onUpload { account.set(.full) }
        await #expect(throws: ICloudError.quotaExceeded) { try await b.sync() }
        await scene.devices.files.putBack(late)
        account.set(.available)
        try await c.sync()

        for _ in 0..<2 { for device in [b, a, c] { try await device.sync() } }

        for device in [a, b, c] {
            let works = try await device.works(kind: nil)
            #expect(Set(works.map(\.title)) == [onC.title, "from A (conflict copy)", "from B (conflict copy)"])
            for ref in works.flatMap(\.fileRefs) { _ = try await device.fileURL(for: ref) }
        }
    }

    /// B could get only A1's cover and C only its EPUB. A copy sharing one file shares both, so C's doesn't make A1's EPUB
    /// look unused while B's copy still needs it.
    @Test(.timeLimit(.minutes(1)), arguments: 0..<12)
    func copiesMadeFromDifferentHalvesOfAVersionStillOpen(_ run: Int) async throws {
        let scene = try await Scene()
        let rootC = FileManager.default.temporaryDirectory.appending(path: "DeviceC-\(UUID())")
        let (a, b, c) = (scene.devices.a, scene.devices.b, try scene.devices.addDevice(root: rootC))
        try await c.sync()
        let onA = try await scene.save("from A", over: scene.original, on: a, at: 10)
        try await scene.save("from B", over: scene.original, on: b, at: 20)
        try await scene.save("from C", over: scene.original, on: c, at: 30)
        try await a.sync()
        let epub = await scene.devices.files.take([onA.sources[0].fileRef])
        let account = scene.devices.accountB
        await scene.devices.records.onUpload { account.set(.full) }
        await #expect(throws: ICloudError.quotaExceeded) { try await b.sync() }
        await scene.devices.files.putBack(epub)
        let cover = await scene.devices.files.take([try #require(onA.book?.cover)])
        account.set(.available)
        try await c.sync()
        await scene.devices.files.putBack(cover)

        for _ in 0..<2 { for device in [b, a, c] { try await device.sync() } }

        for device in [a, b, c] {
            for ref in try await device.works(kind: nil).flatMap(\.fileRefs) { _ = try await device.fileURL(for: ref) }
        }
        // The half each had copied before it shared instead isn't left behind.
        for (device, root) in [(b, scene.devices.rootB), (c, rootC)] { try await expectNoStrayFiles(on: device, at: root) }
    }

    /// Every file on this device belongs to a Work.
    func expectNoStrayFiles(on device: CloudLibraryStore, at root: URL) async throws {
        let named = Set(try await device.works(kind: nil).flatMap(\.fileRefs).map(\.id))
        let onDisk = try FileManager.default.subpathsOfDirectory(atPath: root.appending(path: "files").path).filter { $0.contains(".") }
        #expect(Set(onDisk).isSubset(of: named), "\(onDisk)")
    }

    /// A and B each make the copy of A1, with files of its own, because A never heard that A1 had landed. Either copy can
    /// win the tie, so it runs often; the other's files don't stay in iCloud.
    @Test(.timeLimit(.minutes(1)), arguments: 0..<12) func theSameCopyMadeTwiceLeavesNoFilesBehind(_ run: Int) async throws {
        let scene = try await Scene()
        let (a, b, records) = (scene.devices.a, scene.devices.b, scene.devices.records)
        let onA = try await scene.save("from A", over: scene.original, on: a, at: 10)
        await records.failNextSaveAfterItLands()
        await #expect(throws: ICloudError.accountUnavailable) { try await a.sync() }
        let onB = try await scene.save("from B", over: scene.original, on: b, at: 20)
        await records.onUpload { try? await b.sync() }

        try await scene.syncBothTwice()

        try await scene.expectBothKept(winner: onB, loser: onA)
    }

    /// C renamed A's version of a comic, with the page A added, before it heard that B's had won. C's wins in turn, so the
    /// page must still be in iCloud, whether B's upload replaced A's record or A had yet to hear that its own had landed.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func aComicsPagesOutliveAVersionThatLost(replyLost: Bool) async throws {
        let devices = try TwoDevices()
        let (a, b, c) = (devices.a, devices.b, try devices.addDevice())
        let original = comic(title: "Akira", pageImage: try await a.store(file: tempFile("page", ext: "png"), kind: .pageImage),
                             source: try await a.store(file: tempFile("cbz", ext: "cbz"), kind: .source))
        try await a.save(original)
        for device in [a, b, c] { try await device.sync() }
        func saved(_ work: Work, as title: String, at seconds: TimeInterval) -> Work {
            var saved = work
            saved.title = title
            saved.updatedAt = original.updatedAt.addingTimeInterval(seconds)
            return saved
        }
        var onA = saved(original, as: "from A", at: 10)
        onA.chapters[0].pages.append(Page(imageRef: try await a.store(file: tempFile("added", ext: "png"), kind: .pageImage),
                                          pixelSize: PixelSize(width: 10, height: 10), index: 1, origin: .sourceEntry("2.png")))
        try await a.save(onA)
        if replyLost {
            await devices.records.failNextSaveAfterItLands()
            await #expect(throws: ICloudError.accountUnavailable) { try await a.sync() }
        } else {
            try await a.sync()
        }
        try await c.sync()
        try await c.save(saved(onA, as: "from C", at: 30))
        try await b.save(saved(original, as: "from B", at: 20))

        for _ in 0..<2 { for device in [b, a, c] { try await device.sync() } }

        for device in [a, b, c] {
            let work = try #require(try await device.works(kind: nil).first)
            #expect(work.title == "from C")
            #expect(work.fileRefs == onA.fileRefs)
            for ref in work.fileRefs { _ = try await device.fileURL(for: ref) }
        }
    }

    /// iCloud won't give up the version B's save would replace, so that save waits; B's other saves and deletes don't.
    @Test(.timeLimit(.minutes(1))) func aVersionICloudWontGiveUpHoldsUpOnlyThatBook() async throws {
        let scene = try await Scene()
        let (a, b) = (scene.devices.a, scene.devices.b)
        let doomed = Work(kind: .book, title: "Doomed", readingDirection: .leftToRight)
        try await a.save(doomed)
        try await scene.syncBothTwice()
        let onB = try await scene.save("from B", over: scene.original, on: b, at: 20)
        let other = Work(kind: .book, title: "Other", readingDirection: .leftToRight)
        try await b.save(other)
        try await b.delete(doomed.id)
        // A's save lands after B has fetched, so only B's upload meets it.
        let onA = try await scene.save("from A", over: scene.original, on: a, at: 10)
        let records = scene.devices.records
        await records.onUpload {
            try? await a.sync()
            await records.makeUnreadable([onA.id])
        }

        await #expect(throws: RemoteEntry.PayloadNotDownloaded.self) { try await b.sync() }
        try await a.sync()
        #expect(Set(try await a.works(kind: nil).map(\.title)) == ["from A", "Other"])

        await scene.devices.records.makeUnreadable([])
        try await b.delete(other.id)
        try await scene.syncBothTwice(startingWith: b)
        try await scene.expectBothKept(winner: onB, loser: onA)
    }

    /// B1 loses, and B2 is saved over it while B1's copy is being made: B2 is the version that must be kept, and B1, whose
    /// files went when B2 replaced them, must not leave a copy that can't open.
    @Test(.timeLimit(.minutes(1)), arguments: 0..<8)
    func aSaveMadeWhileTheVersionBeforeItIsCopiedIsTheOneKept(_ run: Int) async throws {
        let scene = try await Scene()
        let (a, b) = (scene.devices.a, scene.devices.b)
        let first = try await scene.save("B1", over: scene.original, on: b, at: 10)
        await scene.devices.records.failNextSaveBeforeItLands()
        await #expect(throws: ICloudError.accountUnavailable) { try await b.sync() }
        try await scene.save("from A", over: scene.original, on: a, at: 30)
        try await a.sync()
        // So copying B1 has to download something, which gives B2 its moment. The files reached iCloud, its record didn't.
        try await b.evictLocalCopy(try #require(first.book?.cover))
        let files = scene.devices.files
        await files.onDownload {
            _ = try? await scene.save("B2", over: first, on: b, at: 15)
            _ = await files.take(first.fileRefs)
        }

        try await scene.syncBothTwice(startingWith: b)

        #expect(Set(try await a.works(kind: nil).map(\.title)) == ["from A", "B2 (conflict copy)"])
        try await scene.expectEveryFileOpens()
    }

    /// B's save is on disk but not queued yet when B's sync applies A's later one: B's version is still kept. The sleeps only
    /// order the sync's read before the save; were one too short, the test would pass without reaching that moment.
    @Test(.timeLimit(.minutes(1))) func aSaveThatIsNotQueuedYetIsKeptToo() async throws {
        let scene = try await Scene()
        let (a, b) = (scene.devices.a, scene.devices.b)
        let onA = try await scene.save("from A", over: scene.original, on: a, at: 30)
        try await a.sync()
        var onB = resaved(scene.original, epub: try await b.store(file: tempFile("from B", ext: "epub"), kind: .source),
                          cover: try await b.store(file: tempFile("from B cover", ext: "jpg"), kind: .cover))
        onB.title = "from B"
        onB.updatedAt = scene.original.updatedAt.addingTimeInterval(10)
        onB.sources[0].derivedFrom = scene.original.sources[0].fileRef
        let gate = DispatchSemaphore(value: 0)
        let holding = Task { await b.local.hold(until: gate) }
        try await Task.sleep(for: .milliseconds(20))
        let syncing = Task { try await b.sync() }
        try await Task.sleep(for: .milliseconds(20))
        let saving = Task { [onB] in try await b.save(onB) }
        try await Task.sleep(for: .milliseconds(20))
        gate.signal()
        await holding.value
        try await syncing.value
        try await saving.value

        try await scene.syncBothTwice(startingWith: b)

        try await scene.expectBothKept(winner: onA, loser: onB)
    }

    /// A deletes the book while a sync is sending another book's delete. This book's own delete waits for the next sync,
    /// so its files wait too: until then iCloud's record names them, and B can still keep that version.
    @Test(.timeLimit(.minutes(1))) func aDeletedBooksFilesStayUntilItsDeleteIsSent() async throws {
        let scene = try await Scene()
        let (a, b) = (scene.devices.a, scene.devices.b)
        let onA = try await scene.save("from A", over: scene.original, on: a, at: 10)
        let other = Work(kind: .book, title: "Other", readingDirection: .leftToRight)
        try await a.save(other)
        try await a.sync()
        try await a.delete(other.id)
        await scene.devices.records.onDelete { try? await a.delete(onA.id) }

        try await a.sync()
        #expect(await scene.devices.files.all.isSuperset(of: onA.fileRefs))
        try await scene.syncBothTwice()

        #expect(await scene.devices.files.all.isEmpty)
        #expect(try await b.works(kind: nil).isEmpty)
    }

    /// A2 is saved while A1's record uploads, so iCloud still names A1's files when that sync ends: they stay until A2 is up.
    @Test(.timeLimit(.minutes(1))) func filesICloudsRecordStillNamesStayUntilItIsReplaced() async throws {
        let scene = try await Scene()
        let first = try await scene.save("A1", over: scene.original, on: scene.devices.a, at: 10)
        try await scene.save("from B", over: scene.original, on: scene.devices.b, at: 30)
        let a = scene.devices.a
        await scene.devices.records.onUpload { _ = try? await scene.save("A2", over: first, on: a, at: 20) }
        try await a.sync()
        #expect(await scene.devices.files.all.isSuperset(of: first.fileRefs))

        try await scene.syncBothTwice(startingWith: scene.devices.b)

        try await scene.expectEveryFileOpens()
        #expect(await scene.devices.files.all.isDisjoint(with: first.fileRefs))
    }

    /// B can't download A1 to keep it, so B's save of that book waits; everything else still syncs, and nothing piles up.
    @Test(.timeLimit(.minutes(1))) func aDownloadThatFailsHoldsUpOnlyThatBook() async throws {
        let scene = try await Scene()
        let (a, b) = (scene.devices.a, scene.devices.b)
        let doomed = Work(kind: .book, title: "Doomed", readingDirection: .leftToRight)
        try await a.save(doomed)
        try await scene.syncBothTwice()
        let onA = try await scene.save("from A", over: scene.original, on: a, at: 10)
        try await a.sync()
        let onB = try await scene.save("from B", over: scene.original, on: b, at: 20)
        let others = (0..<5).map { Work(kind: .book, title: "\($0)", readingDirection: .leftToRight) }
        for other in others { try await b.save(other) }
        try await b.delete(doomed.id)
        await scene.devices.files.refuseDownloads(of: [try #require(onA.book?.cover)])

        for _ in 0..<6 { await #expect(throws: CocoaError.self) { try await b.sync() } }
        guard case .error = await b.syncStatus.first(where: { _ in true }) else { Issue.record("B doesn't say why"); return }
        try await a.sync()
        #expect(Set(try await a.works(kind: nil).map(\.id)) == Set(others.map(\.id) + [onA.id]))
        #expect(try await a.works(kind: nil).contains(onA), "B replaced a version it couldn't keep")

        await scene.devices.files.refuseDownloads(of: [])
        for other in others { try await b.delete(other.id) }
        try await scene.syncBothTwice(startingWith: b)
        try await scene.expectBothKept(winner: onB, loser: onA)
        try await expectNoStrayFiles(on: b, at: scene.devices.rootB)
    }

    /// A saves again before it hears that B kept its first save as a copy.
    @Test(.timeLimit(.minutes(1))) func aCopyOutlivesALaterSaveOfTheVersionItKeeps() async throws {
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

    /// B hears that its save lost, and that A already kept it as a copy, in one fetch, in either order.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aCopyTheOtherDeviceAlreadyMadeIsNotMadeAgain(winnerFirst: Bool) async throws {
        let scene = try await Scene()
        if winnerFirst { await scene.devices.records.giveLatestFirst() }
        let onB = try await scene.save("from B", over: scene.original, on: scene.devices.b, at: 10)
        await scene.devices.records.failNextSaveAfterItLands()
        await #expect(throws: ICloudError.accountUnavailable) { try await scene.devices.b.sync() }
        let onA = try await scene.save("from A", over: scene.original, on: scene.devices.a, at: 20)
        try await scene.devices.a.sync()

        try await scene.syncBothTwice(startingWith: scene.devices.b)

        try await scene.expectBothKept(winner: onA, loser: onB)
    }

    /// B keeps A1 as a copy, then loses to A2, which still has A1's cover.
    @Test(.timeLimit(.minutes(1))) func aCoverTheWinnerStillNamesStays() async throws {
        let scene = try await Scene()
        let first = try await scene.save("A1", over: scene.original, on: scene.devices.a, at: 10)
        try await scene.devices.a.sync()
        try await scene.save("from B", over: scene.original, on: scene.devices.b, at: 20)
        let epub = try await scene.devices.a.store(file: tempFile("A2", ext: "epub"), kind: .source)
        var second = first
        second.updatedAt = scene.original.updatedAt.addingTimeInterval(30)
        second.sources[0].derivedFrom = first.sources[0].fileRef
        second.sources[0].fileRef = epub
        let a = scene.devices.a, later = second
        // While B uploads its copy of A1, so A2 is what B's own upload meets next.
        await scene.devices.records.onUpload { await scene.devices.files.onCopyIn {
            try? await a.save(later)
            try? await a.sync()
        } }

        try await scene.syncBothTwice(startingWith: scene.devices.b)

        #expect(try await scene.devices.b.works(kind: nil).contains(second))
        try await scene.expectEveryFileOpens()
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
