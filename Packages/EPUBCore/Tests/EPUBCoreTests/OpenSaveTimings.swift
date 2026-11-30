import Archive
import EPUBCore
import Foundation
import Testing

/// Open and save times, printed rather than asserted. Run with
/// `EPUBCORE_TIMINGS=1 scripts/test.sh EPUBCore --filter OpenSaveTimings`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["EPUBCORE_TIMINGS"] != nil), .serialized)
struct OpenSaveTimings {
    @Test func largestFixture() throws {
        let largest = try #require(Fixtures.books.max {
            try! Fixtures.url($0).resourceValues(forKeys: [.fileSizeKey]).fileSize!
                < Fixtures.url($1).resourceValues(forKeys: [.fileSizeKey]).fileSize!
        })
        try report(largest, Fixtures.url(largest))
    }

    /// Half chapters, half 64 KiB incompressible images, as in an illustrated book or a manga volume.
    @Test(arguments: [250, 500, 1_000, 2_000])
    func syntheticBook(entries: Int) throws {
        let url = try temporaryURL()
        try ArchiveWriter.write(Self.book(entries: entries), to: url)
        try report("synthetic, \(entries) entries", url)
    }

    func report(_ label: String, _ url: URL) throws {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        var opens: [Duration] = []
        var saves: [Duration] = []
        for _ in 0..<3 {
            let clock = ContinuousClock()
            var document: EPUBDocument?
            opens.append(try clock.measure { document = try EPUBDocument(contentsOf: url) })
            let destination = try temporaryURL()
            saves.append(try clock.measure { try document!.save(to: destination) })
            #expect(try ArchiveReader(contentsOf: destination).entries.count >= ArchiveReader(contentsOf: url).entries.count)
        }
        print("TIMING \(label): \(size) bytes; open \(opens.sorted()); save \(saves.sorted())")
    }

    static func book(entries: Int) -> [ArchiveItem] {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func noise(_ count: Int) -> Data {
            Data((0..<count).map { _ in
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return UInt8(truncatingIfNeeded: state >> 33)
            })
        }
        let pages = entries / 2
        let manifest = (0..<pages).map {
            "<item id=\"c\($0)\" href=\"c\($0).xhtml\" media-type=\"application/xhtml+xml\"/><item id=\"i\($0)\" href=\"i\($0).bin\" media-type=\"image/png\"/>"
        }.joined()
        let spine = (0..<pages).map { "<itemref idref=\"c\($0)\"/>" }.joined()
        let package = """
            <?xml version="1.0"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
            <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="uid">x</dc:identifier><dc:title>Large</dc:title></metadata>
            <manifest>\(manifest)</manifest><spine>\(spine)</spine></package>
            """
        let chapter = Data(String(repeating: "<p>It was the best of times, it was the worst of times.</p>\n", count: 40).utf8)
        var items = Array(RefusalTests.minimalBook.prefix(2))
        items.append(ArchiveItem(path: "content.opf", contents: Data(package.utf8), method: .deflated))
        for page in 0..<pages {
            items.append(ArchiveItem(path: "c\(page).xhtml", contents: chapter, method: .deflated))
            items.append(ArchiveItem(path: "i\(page).bin", contents: noise(64 << 10), method: .stored))
        }
        return items
    }
}
