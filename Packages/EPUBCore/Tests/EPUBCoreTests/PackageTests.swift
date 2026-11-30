import Archive
import EPUBCore
import Foundation
import Testing

/// Version, manifest, spine and cover item, read from `container.xml` and the package document.
@Suite struct PackageTests {
    @Test(arguments: Fixtures.books)
    func theVersionIsThePackages(_ name: String) throws {
        #expect(try Fixtures.open(name).version == (name.hasPrefix("epub3") ? .epub3 : .epub2))
    }

    @Test func hrefsResolveAgainstAPackageTwoFoldersDown() throws {
        let document = try Fixtures.open("epub2-opf-in-subfolder")
        #expect(document.packagePath == "book/package/content.opf")
        #expect(document.manifest.map(\.id) == ["ncx", "chapter", "school", "cover", "style", "remote", "outside"])
        #expect(document.manifest.map(\.path) == [
            "book/toc.ncx", "book/text/chapter 1.xhtml", "book/text/がっこう.xhtml", "book/images/表紙.png",
            "book/text/style.css", nil, nil,
        ])
        let archive = try ArchiveReader(contentsOf: Fixtures.url("epub2-opf-in-subfolder"))
        for item in document.manifest {
            guard let path = item.path else { continue }
            #expect(try document.data(for: item) == archive.data(for: path), "\(item.id)")
        }
    }

    @Test func anItemOutsideTheArchiveHasNoData() throws {
        let document = try Fixtures.open("epub2-opf-in-subfolder")
        let remote = try #require(document.manifest.first { $0.id == "remote" })
        #expect(throws: EPUBError.archive(.entryNotFound("https://example.org/audio/loomings.mp3"))) {
            try document.data(for: remote)
        }
    }

    @Test func theSpineKeepsReadingOrderLinearityAndSkipsDanglingItemrefs() throws {
        let spine = try Fixtures.open("epub2-opf-in-subfolder").spine
        #expect(spine.items.map(\.item.id) == ["chapter", "school"])
        #expect(spine.items.map(\.isLinear) == [true, false])
        #expect(spine.pageProgressionDirection == .default)
    }

    @Test func verticalJapaneseProgressesRightToLeft() throws {
        #expect(try Fixtures.open("epub3-japanese-vertical").spine.pageProgressionDirection == .rightToLeft)
    }

    @Test func fixedLayoutPagesKeepTheirSpreadProperties() throws {
        let document = try Fixtures.open("epub3-fixed-layout")
        #expect(document.spine.items.map(\.item.id) == ["page1", "page2"])
        #expect(document.spine.items.map(\.properties) == [["page-spread-right"], ["page-spread-left"]])
        #expect(document.coverItem?.id == "image1")
    }

    @Test(arguments: [
        ("epub3-reflowable", "cover"),          // EPUB 3 cover-image property
        ("epub2-reflowable", "cover-image"),    // EPUB 2 <meta name="cover">, over a guide cover page
        ("epub2-oeb-legacy", "cover"),          // <meta name="cover"> inside x-metadata
        ("epub2-guide-cover", "picture"),       // the guide's image reference, not its cover page
    ])
    func theCoverItemIsFoundInEachForm(_ name: String, _ id: String) throws {
        let document = try Fixtures.open(name)
        let cover = try #require(document.coverItem)
        #expect(cover.id == id)
        #expect(document.metadata.cover == .manifestItem(id: id))
        #expect(try document.data(for: cover).starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }

    @Test(arguments: ["epub3-minimal", "epub2-minimal"])
    func aBookWithoutACoverHasNone(_ name: String) throws {
        let document = try Fixtures.open(name)
        #expect(document.coverItem == nil)
        #expect(document.metadata.cover == nil)
    }
}
