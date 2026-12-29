import Archive
import Foundation
import Testing

/// Writing a new archive from an opened one, whose entries are copied a piece at a time.
@Suite struct CopyTests {
    /// Entries larger than the 64 KiB piece, stored and deflated, around small and empty ones.
    let items = [
        ArchiveItem(path: "mimetype", contents: Data("application/epub+zip".utf8), method: .stored),
        ArchiveItem(path: "page.xhtml", contents: Data((0..<300_000).map { UInt8(truncatingIfNeeded: ($0 &* $0) >> 9) }), method: .deflated),
        ArchiveItem(path: "empty.css", contents: Data(), method: .deflated),
        ArchiveItem(path: "image.jpg", contents: Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 131) }), method: .stored),
    ]

    func temporaryURL() -> URL { FileManager.default.temporaryDirectory.appending(path: "\(UUID()).zip") }

    func written(_ items: [ArchiveItem]) throws -> URL {
        let url = temporaryURL()
        try ArchiveWriter.write(items, to: url)
        return url
    }

    func copies(_ items: [ArchiveItem]) -> [ArchiveCopyItem] {
        items.map { ArchiveCopyItem(path: $0.path, contents: .entry($0.path), method: $0.method) }
    }

    @Test func copyingEveryEntryGivesTheSameFileAsWritingTheirBytes() throws {
        let source = try written(items)
        let copy = temporaryURL()
        try ArchiveReader(contentsOf: source).write(copies(items), to: copy)
        #expect(try Data(contentsOf: copy) == Data(contentsOf: source))
    }

    @Test func entriesCanBeReorderedRenamedRepeatedDroppedAndMixedWithNewOnes() throws {
        let copy = temporaryURL()
        try ArchiveReader(contentsOf: written(items)).write([
            ArchiveCopyItem(path: "renamed.jpg", contents: .entry("image.jpg"), method: .deflated),
            ArchiveCopyItem(path: "new.txt", contents: .data(Data("new".utf8)), method: .stored),
            ArchiveCopyItem(path: "page.xhtml", contents: .entry("page.xhtml"), method: .stored),
            ArchiveCopyItem(path: "again.xhtml", contents: .entry("page.xhtml"), method: .deflated),
        ], to: copy)
        #expect(try ArchiveReader(contentsOf: copy).items() == [
            ArchiveItem(path: "renamed.jpg", contents: items[3].contents, method: .deflated),
            ArchiveItem(path: "new.txt", contents: Data("new".utf8), method: .stored),
            ArchiveItem(path: "page.xhtml", contents: items[1].contents, method: .stored),
            ArchiveItem(path: "again.xhtml", contents: items[1].contents, method: .deflated),
        ])
    }

    @Test func aChangeSeesEveryPieceWithItsOffset() throws {
        let copy = temporaryURL()
        try ArchiveReader(contentsOf: written(items)).write([
            ArchiveCopyItem(path: "image.jpg", contents: .entry("image.jpg") { piece, offset in
                for index in piece.indices { piece[index] ^= UInt8(truncatingIfNeeded: (offset + index) / 1_000) }
            }, method: .stored),
        ], to: copy)
        let expected = Data(items[3].contents.enumerated().map { $1 ^ UInt8(truncatingIfNeeded: $0 / 1_000) })
        #expect(try ArchiveReader(contentsOf: copy).data(for: "image.jpg") == expected)
    }

    /// The archive as replaced after it was opened: entries added, removed, reordered, or of another size.
    @Test(arguments: ["added", "removed", "reordered", "longer", "shorter"])
    func anArchiveReplacedSinceOpeningFailsAndLeavesNoFile(_ change: String) throws {
        let source = try written(items)
        let reader = try ArchiveReader(contentsOf: source)
        var changed = items
        switch change {
        case "added": changed.append(ArchiveItem(path: "added.css", contents: Data(), method: .stored))
        case "removed": changed.removeLast()
        case "reordered": changed.swapAt(1, 2)
        case "longer": changed[3].contents.append(0)
        default: changed[3].contents.removeLast()
        }
        try ArchiveWriter.write(changed, to: source)
        let copy = temporaryURL()
        #expect(throws: ArchiveError.corrupt("the archive changed after it was opened")) {
            try reader.write(copies(items), to: copy)
        }
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    /// Only the first entry is copied, so the change is past everything the copy reads.
    @Test func aChangeAfterTheLastCopiedEntryIsFound() throws {
        let source = try written(items)
        let reader = try ArchiveReader(contentsOf: source)
        try ArchiveWriter.write(Array(items.dropLast()), to: source)
        let copy = temporaryURL()
        #expect(throws: ArchiveError.corrupt("the archive changed after it was opened")) {
            try reader.write(Array(copies(items).prefix(1)), to: copy)
        }
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    @Test func copyingStillEnforcesTheCompressionRatio() throws {
        var bomb = items
        bomb[1].contents = Data((0..<(4 << 20)).map { UInt8(truncatingIfNeeded: ($0 &* $0) >> 9) })
        let source = try written(bomb)
        let reader = try ArchiveReader(contentsOf: source)
        bomb[1].contents = Data(count: 4 << 20)
        try ArchiveWriter.write(bomb, to: source)
        let copy = temporaryURL()
        #expect(throws: ArchiveError.compressionRatioExceeded(path: "page.xhtml", limit: 100)) {
            try reader.write(copies(bomb), to: copy)
        }
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    @Test func damageFoundWhileCopyingLeavesNoFile() throws {
        let source = try written(items)
        let reader = try ArchiveReader(contentsOf: source)
        var bytes = try Data(contentsOf: source)
        let image = try #require(bytes.range(of: items[3].contents))
        bytes[image.upperBound - 1] ^= 1
        try bytes.write(to: source)
        let copy = temporaryURL()
        let error = #expect(throws: ArchiveError.self) { try reader.write(copies(items), to: copy) }
        guard case .corrupt = error else { Issue.record("Expected a corrupt archive, got \(String(describing: error))"); return }
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    @Test func anEntryTheArchiveLacksIsRefusedBeforeWriting() throws {
        let copy = temporaryURL()
        #expect(throws: ArchiveError.entryNotFound("missing.css")) {
            try ArchiveReader(contentsOf: written(items)).write(
                [ArchiveCopyItem(path: "a.css", contents: .entry("missing.css"), method: .stored)], to: copy)
        }
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    @Test func writingOverTheArchiveBeingReadIsRefusedAndLeavesItAlone() throws {
        let source = try written(items)
        let before = try Data(contentsOf: source)
        let link = temporaryURL()
        try FileManager.default.linkItem(at: source, to: link)
        for destination in [source, link] {
            #expect(throws: ArchiveError.writeFailed("the destination is the archive being read")) {
                try ArchiveReader(contentsOf: source).write(copies(items), to: destination)
            }
        }
        #expect(try Data(contentsOf: source) == before)
    }
}
