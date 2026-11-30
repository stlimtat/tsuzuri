import Archive
import EPUBCore
import Foundation
import Testing

/// Covers: new image data replaces the cover item's bytes or adds a cover item, an existing image can become the
/// cover, and the cover is stated in each EPUB version's form.
@Suite struct CoverTests {
    /// EPUBCore never decodes an image, so any bytes do.
    static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0xFF, 0xD9])

    @Test(arguments: ["epub3-reflowable", "epub2-reflowable", "epub2-oeb-legacy", "epub2-guide-cover", "epub2-opf-in-subfolder"])
    func aNewImageReplacesTheCoverItemsBytes(_ name: String) throws {
        let edit = try Edit(name) { $0.cover = .image(Self.jpeg, mediaType: "image/jpeg") }
        let original = try #require(edit.original.coverItem)
        let reopened = try edit.reopened()
        let cover = try #require(reopened.coverItem)
        #expect(cover.id == original.id && cover.path == original.path)
        #expect(cover.mediaType == "image/jpeg")
        #expect(try reopened.data(for: cover) == Self.jpeg)
        #expect(try SavedPackage(edit.package).metas("name", "cover").map { $0.plainAttribute("content") } == [original.id])

        let source = try ArchiveReader(contentsOf: Fixtures.url(name))
        let saved = try ArchiveReader(contentsOf: edit.saved)
        #expect(saved.entries.map(\.path) == source.entries.map(\.path))
        #expect(saved.entries.map(\.method) == source.entries.map(\.method))
        for entry in source.entries where ![edit.original.packagePath, original.path].contains(entry.path) {
            #expect(try saved.data(for: entry.path) == source.data(for: entry.path), "\(entry.path)")
        }
    }

    @Test func onlyTheCoverItemsMediaTypeChangesInThePackage() throws {
        let edit = try Edit("epub2-reflowable") { $0.cover = .image(Self.jpeg, mediaType: "image/jpeg") }
        #expect(try edit.packageText == #require(edit.originalPackageText.replacing([
            (#"href="images/cover.png" media-type="image/png""#, #"href="images/cover.png" media-type="image/jpeg""#)])))
    }

    @Test(arguments: ["epub3-minimal", "epub2-minimal", "epub3-odd-prefixes"])
    func aBookWithoutACoverGainsOne(_ name: String) throws {
        let edit = try Edit(name) { $0.cover = .image(Self.jpeg, mediaType: "image/jpeg") }
        let reopened = try edit.reopened()
        let cover = try #require(reopened.coverItem)
        #expect(try reopened.data(for: cover) == Self.jpeg)
        let package = try SavedPackage(edit.package)
        let item = try #require(package.items.first { $0.plainAttribute("id") == cover.id })
        #expect(item.plainAttribute("media-type") == "image/jpeg")
        #expect(item.plainAttribute("properties") == (reopened.version == .epub3 ? "cover-image" : nil))
        #expect(package.metas("name", "cover").map { $0.plainAttribute("content") } == [cover.id])
        #expect(package.misplacedElements == [])

        let source = try ArchiveReader(contentsOf: Fixtures.url(name))
        let saved = try ArchiveReader(contentsOf: edit.saved)
        #expect(saved.entries.map(\.path) == source.entries.map(\.path) + [cover.path ?? "(none)"])
        #expect(saved.entries.last?.method == .stored)
    }

    @Test func epub3CoverMovesToAnotherImage() throws {
        let edit = try Edit("epub3-fixed-layout") { $0.cover = .manifestItem(id: "image2") }
        let package = try SavedPackage(edit.package)
        #expect(package.items.filter { ($0.plainAttribute("properties") ?? "").contains("cover-image") }
            .map { $0.plainAttribute("id") } == ["image2"])
        #expect(package.items.first { $0.plainAttribute("id") == "image1" }?.plainAttribute("properties") == nil)
        #expect(package.metas("name", "cover").map { $0.plainAttribute("content") } == ["image2"])
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }

    @Test func epub2CoverMovesWithItsGuideReference() throws {
        let edit = try Edit("epub2-guide-cover") { $0.cover = .manifestItem(id: "back") }
        let package = try SavedPackage(edit.package)
        #expect(package.metas("name", "cover").map { $0.plainAttribute("content") } == ["back"])
        #expect(package.guideReferences.map { $0.plainAttribute("href") } == ["titlepage.xhtml", "images/back.png"])
        #expect(package.items.allSatisfy { $0.plainAttribute("properties") == nil })
        #expect(try edit.reopened().metadata == edit.document.metadata)
    }

    @Test(arguments: ["epub3-calibre", "epub3-fixed-layout", "epub2-reflowable", "epub2-guide-cover", "epub2-oeb-legacy"])
    func clearingTheCoverRemovesEveryFormOfIt(_ name: String) throws {
        let edit = try Edit(name) { $0.cover = nil }
        let package = try SavedPackage(edit.package)
        #expect(package.metas("name", "cover").isEmpty)
        #expect(!package.items.contains { ($0.plainAttribute("properties") ?? "").contains("cover-image") })
        #expect(try edit.reopened().coverItem == nil)
        #expect(try edit.reopened().metadata == edit.document.metadata)
        #expect(try ArchiveReader(contentsOf: edit.saved).entries.map(\.path)
                == ArchiveReader(contentsOf: Fixtures.url(name)).entries.map(\.path))
    }

    @Test func aGuideKeepsItsCoverPageWhenTheCoverImageGoes() throws {
        let edit = try Edit("epub2-guide-cover") { $0.cover = nil }
        #expect(try SavedPackage(edit.package).guideReferences.map { $0.plainAttribute("href") } == ["titlepage.xhtml"])
    }

    @Test(arguments: [
        BookMetadata.CoverImage.manifestItem(id: "chapter"),
        .manifestItem(id: "missing"),
        .image(CoverTests.jpeg, mediaType: "image/tiff"),
        .image(Data(), mediaType: "image/png"),
    ])
    func aCoverThatIsNotAnImageIsRefused(_ cover: BookMetadata.CoverImage) throws {
        var document = try Fixtures.open("epub3-reflowable")
        let original = document.metadata
        var metadata = original
        metadata.cover = cover
        #expect(throws: EPUBError.invalidCover) { try document.replaceMetadata(with: metadata) }
        #expect(document.metadata == original)
    }

    @Test func undoingANewCoverLeavesEveryEntryAlone() throws {
        var document = try Fixtures.open("epub3-reflowable")
        let original = document.metadata
        var metadata = original
        metadata.cover = .image(Self.jpeg, mediaType: "image/jpeg")
        try document.replaceMetadata(with: metadata)
        try document.replaceMetadata(with: original)
        let url = try temporaryURL()
        try document.save(to: url)
        let source = try ArchiveReader(contentsOf: Fixtures.url("epub3-reflowable"))
        let saved = try ArchiveReader(contentsOf: url)
        #expect(try saved.items() == source.items())
    }
}
