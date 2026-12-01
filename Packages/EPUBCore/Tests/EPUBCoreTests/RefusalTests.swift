import Archive
import EPUBCore
import Foundation
import Testing

/// DRM-protected, hostile and broken EPUBs fail to open with a typed error, never a crash.
@Suite struct RefusalTests {
    @Test(arguments: ["drm-rights", "drm-encrypted-content", "drm-obfuscated-content", "drm-fairplay"])
    func drmProtectedBooksAreRefused(_ name: String) {
        #expect(throws: EPUBError.drmProtected) { try Fixtures.open(name) }
    }

    @Test(arguments: ["epub3-font-obfuscation", "epub2-adobe-font-obfuscation"])
    func fontObfuscationAloneOpens(_ name: String) throws {
        #expect(try Fixtures.open(name).manifest.contains { $0.mediaType.contains("font") })
    }

    @Test(arguments: [
        ("bad-path-traversal", EPUBError.archive(.unsafePath("../../evil.xhtml"))),
        ("bad-zip-bomb", .archive(.compressionRatioExceeded(path: "OEBPS/bomb.xhtml", limit: 100))),
        ("bad-missing-container", .missingContainer),
        ("bad-missing-package", .missingPackage),
        ("bad-corrupt-package", .malformedXML(path: "OEBPS/content.opf")),
        ("bad-unsupported-version", .unsupportedVersion("1.0")),
        ("bad-external-entity", .malformedXML(path: "OEBPS/content.opf")),
        ("bad-entity-expansion", .malformedXML(path: "META-INF/container.xml")),
    ])
    func brokenAndHostileFilesFailWithTypedErrors(_ name: String, _ error: EPUBError) {
        #expect(throws: error) { try Fixtures.open(name) }
    }

    @Test func aPackageWhoseRootIsNotPackageIsInvalid() {
        #expect { try Fixtures.open("bad-not-a-package") } throws: { error in
            guard case .invalidPackage = error as? EPUBError else { return false }
            return true
        }
    }

    @Test func aFileThatIsNotAZipIsACorruptArchive() {
        #expect { try Fixtures.open("bad-not-a-zip") } throws: { error in
            guard case .archive(.corrupt) = error as? EPUBError else { return false }
            return true
        }
    }

    @Test func tenThousandEntriesAreRefused() throws {
        let url = try temporaryURL()
        let pages = (0..<10_000).map { ArchiveItem(path: "OEBPS/p\($0).xhtml", contents: Data("<p/>".utf8), method: .stored) }
        try ArchiveWriter.write(Self.minimalBook + pages, to: url)
        #expect(throws: EPUBError.archive(.tooManyEntries(limit: 5_000))) { try EPUBDocument(contentsOf: url) }
    }

    @Test func theCallersLimitsApply() {
        #expect(throws: EPUBError.archive(.tooManyEntries(limit: 3))) {
            try EPUBDocument(contentsOf: Fixtures.url("epub3-minimal"), limits: ArchiveLimits(maxEntryCount: 3))
        }
    }

    @Test func aUTF16PackageIsRefused() throws {
        let url = try temporaryURL()
        let utf16 = try #require(Self.minimalPackage.data(using: .utf16))
        try ArchiveWriter.write(Self.minimalBook.dropLast() + [ArchiveItem(path: "content.opf", contents: utf16, method: .deflated)], to: url)
        #expect(throws: EPUBError.malformedXML(path: "content.opf")) { try EPUBDocument(contentsOf: url) }
    }

    @Test func theMinimalBookUsedAboveOpens() throws {
        let url = try temporaryURL()
        try ArchiveWriter.write(Self.minimalBook, to: url)
        #expect(try EPUBDocument(contentsOf: url).metadata.title == "Minimal")
    }

    static let minimalPackage = """
        <?xml version="1.0"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="uid">x</dc:identifier><dc:title>Minimal</dc:title></metadata>
          <manifest><item id="p" href="OEBPS/p0.xhtml" media-type="application/xhtml+xml"/></manifest>
          <spine><itemref idref="p"/></spine>
        </package>
        """

    static let minimalBook = [
        ArchiveItem(path: "mimetype", contents: Data("application/epub+zip".utf8), method: .stored),
        ArchiveItem(path: "META-INF/container.xml", contents: Data("""
            <?xml version="1.0"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """.utf8), method: .deflated),
        ArchiveItem(path: "content.opf", contents: Data(minimalPackage.utf8), method: .deflated),
    ]
}
