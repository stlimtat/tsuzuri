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

    /// An 800 MB comic whose title changes: saving must not hold the book in memory. Run it alone, with `--filter
    /// memoryOfSavingALargeBook`, as the peak is the whole process's since it started.
    @Test func memoryOfSavingALargeBook() throws {
        let url = try temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        // Every page shares one image's bytes, so making the book takes little memory itself.
        let page = Data((0..<(1 << 20)).map { UInt8(truncatingIfNeeded: ($0 &* 0x9E37_79B1) >> 13) })
        let pages = (0..<800).map { ArchiveItem(path: "images/\($0).jpg", contents: page, method: .stored) }
        try ArchiveWriter.write(RefusalTests.minimalBook + pages, to: url)

        let start = Self.peakFootprint()
        var document = try EPUBDocument(contentsOf: url)
        let opened = Self.peakFootprint()
        var metadata = document.metadata
        metadata.title = "Renamed"
        try document.replaceMetadata(with: metadata)
        let destination = try temporaryURL()
        defer { try? FileManager.default.removeItem(at: destination) }
        let time = try ContinuousClock().measure { try document.save(to: destination) }
        let saved = Self.peakFootprint()
        #expect(try EPUBDocument(contentsOf: destination).metadata.title == "Renamed")

        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        print("MEMORY \(size >> 20) MB book: peak \(start >> 20) MB before opening, \(opened >> 20) MB once opened, "
              + "\(saved >> 20) MB once saved; save took \(time)")
        #expect(saved - opened < 32 << 20)
    }

    /// The most memory the process has used so far, counted as iOS counts it against an app's limit.
    static func peakFootprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(status == KERN_SUCCESS)
        return info.ledger_phys_footprint_peak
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
