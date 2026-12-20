import Archive
import EPUBCore
import Foundation
import Testing

/// Issue #37, amended 2026-12-01: both font-obfuscation schemes derive a font's key from the package's identifier, so
/// saving a book whose key changed obfuscates its fonts with the new key, and a reader still gets the fonts back.
@Suite struct FontObfuscationTests {
    static let uuid = "urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000015"
    static let otherUUID = "urn:uuid:0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"
    static let isbn = "urn:isbn:9780306406157"
    /// Longer than either scheme's obfuscated part, so its tail shows that nothing beyond that part changes.
    static let font = Data((0..<3000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })

    /// The schemes as their specifications state them, with each key worked out apart from EPUBCore.
    enum Scheme: String, CaseIterable {
        case idpf = "http://www.idpf.org/2008/embedding"
        case adobe = "http://ns.adobe.com/pdf/enc#RC"

        /// IDPF: the SHA-1 of the identifier without its white space, by `printf '%s' <identifier> | shasum`.
        /// Adobe: the bytes of the UUID.
        private static let keys: [Scheme: [String: String]] = [
            .idpf: [uuid: "2958b235723394c3d6dd0b5a3039a370c29232fe", isbn: "d396eb6b8bbe19d621aeceeb0d5e36bcf2050e38",
                    "978 0306406157": "10d9e6d5f1c5fe95fdb8bc589c5644abfe8d5209"],
            .adobe: [uuid: "5c0e4a0e1d1a4f578f1c000000000015", otherUUID: "0f1e2d3c4b5a69788796a5b4c3d2e1f0"],
        ]

        /// Obfuscates `font` under the key for `identifier`, or undoes that: XOR is its own inverse.
        func apply(_ identifier: String, to font: Data) throws -> Data {
            let hex = Array(try #require(Self.keys[self]?[identifier]).utf8)
            let key = stride(from: 0, to: hex.count, by: 2).map {
                UInt8(String(decoding: hex[$0..<($0 + 2)], as: UTF8.self), radix: 16)!
            }
            let length = self == .idpf ? 1040 : 1024
            return Data(font.enumerated().map { $0 < length ? $1 ^ key[$0 % key.count] : $1 })
        }
    }

    /// A book whose first identifier is its unique one, with `fonts` obfuscated under the key for `key`.
    static func book(_ identifiers: [String], fonts: [(path: String, scheme: Scheme)], key: String,
                     font: Data = font) throws -> URL {
        let metadata = identifiers.enumerated().map { #"<dc:identifier id="id\#($0)">\#($1)</dc:identifier>"# }
        let items = fonts.enumerated().map { #"<item id="font\#($0)" href="\#($1.path)" media-type="font/otf"/>"# }
        let encrypted = fonts.map {
            """
            <enc:EncryptedData><enc:EncryptionMethod Algorithm="\($0.scheme.rawValue)"/>
              <enc:CipherData><enc:CipherReference URI="\($0.path)"/></enc:CipherData></enc:EncryptedData>
            """
        }
        let package = """
            <?xml version="1.0"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id0">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">\(metadata.joined())<dc:title>Set in Type</dc:title></metadata>
              <manifest><item id="p" href="p.xhtml" media-type="application/xhtml+xml"/>\(items.joined())</manifest>
              <spine><itemref idref="p"/></spine>
            </package>
            """
        let encryption = """
            <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
            \(encrypted.joined())</encryption>
            """
        var archive = Array(RefusalTests.minimalBook.dropLast())
        archive.append(ArchiveItem(path: "META-INF/encryption.xml", contents: Data(encryption.utf8), method: .deflated))
        archive.append(ArchiveItem(path: "content.opf", contents: Data(package.utf8), method: .deflated))
        archive.append(ArchiveItem(path: "p.xhtml", contents: Data("<p/>".utf8), method: .deflated))
        for entry in fonts {
            archive.append(ArchiveItem(path: entry.path, contents: try entry.scheme.apply(key, to: font), method: .deflated))
        }
        let url = try temporaryURL()
        try ArchiveWriter.write(archive, to: url)
        return url
    }

    /// The book at `url` saved with `change` made to its metadata.
    static func saved(_ url: URL, _ change: (inout BookMetadata) -> Void) throws -> ArchiveReader {
        try ArchiveReader(contentsOf: Edit(url, change).saved)
    }

    @Test(arguments: [(Scheme.idpf, isbn), (.idpf, "978 0306406157"), (.adobe, otherUUID)])
    func aRekeyedFontDeobfuscatesToItsOriginalBytes(_ scheme: Scheme, _ identifier: String) throws {
        let url = try Self.book([Self.uuid], fonts: [("serif.otf", scheme)], key: Self.uuid)
        let saved = try Self.saved(url) { $0.identifiers[0].value = identifier }
        #expect(try scheme.apply(identifier, to: saved.data(for: "serif.otf")) == Self.font)

        let source = try ArchiveReader(contentsOf: url)
        #expect(saved.entries.map(\.path) == source.entries.map(\.path))
        #expect(saved.entries.map(\.method) == source.entries.map(\.method))
        for entry in source.entries where !["content.opf", "serif.otf"].contains(entry.path) {
            #expect(try saved.data(for: entry.path) == source.data(for: entry.path), "\(entry.path)")
        }
    }

    @Test func eachFontIsRekeyedUnderItsOwnScheme() throws {
        let url = try Self.book([Self.uuid, Self.otherUUID], fonts: [("a.otf", .idpf), ("b.otf", .adobe)], key: Self.uuid)
        let saved = try Self.saved(url) { $0.identifiers[0].value = Self.isbn }
        #expect(try Scheme.idpf.apply(Self.isbn, to: saved.data(for: "a.otf")) == Self.font)
        // Only a UUID can key an Adobe font, so it takes the one the book has left.
        #expect(try Scheme.adobe.apply(Self.otherUUID, to: saved.data(for: "b.otf")) == Self.font)
    }

    @Test(arguments: Scheme.allCases)
    func aFontShorterThanTheObfuscatedPartIsRekeyed(_ scheme: Scheme) throws {
        let short = Self.font.prefix(100)
        let url = try Self.book([Self.uuid, Self.otherUUID], fonts: [("serif.otf", scheme)], key: Self.uuid, font: short)
        let saved = try Self.saved(url) { $0.identifiers[0].value = Self.isbn }
        #expect(try scheme.apply(scheme == .idpf ? Self.isbn : Self.otherUUID, to: saved.data(for: "serif.otf")) == short)
    }

    @Test(arguments: Scheme.allCases)
    func anEditThatKeepsTheKeyKeepsTheFonts(_ scheme: Scheme) throws {
        let url = try Self.book([Self.uuid, "urn:isbn:9781861972712"], fonts: [("serif.otf", scheme)], key: Self.uuid)
        let original = try ArchiveReader(contentsOf: url).data(for: "serif.otf")
        #expect(try Self.saved(url) { $0.title = "Reset" }.data(for: "serif.otf") == original)
        #expect(try Self.saved(url) { $0.identifiers[1].value = Self.isbn }.data(for: "serif.otf") == original)
    }

    @Test(arguments: Scheme.allCases)
    func puttingTheIdentifierBackPutsTheFontsBack(_ scheme: Scheme) throws {
        let url = try Self.book([Self.uuid, Self.otherUUID], fonts: [("serif.otf", scheme)], key: Self.uuid)
        var document = try EPUBDocument(contentsOf: url)
        var metadata = document.metadata
        metadata.identifiers[0].value = Self.isbn
        let previous = try document.replaceMetadata(with: metadata)
        try document.replaceMetadata(with: previous)
        let saved = try temporaryURL()
        try document.save(to: saved)
        #expect(try ArchiveReader(contentsOf: saved).data(for: "serif.otf")
                == ArchiveReader(contentsOf: url).data(for: "serif.otf"))
    }

    /// Code review #65: a font rekeyed alike in two values of a book matches, without its bytes compared, so the file
    /// browser's unsaved marks don't read every font on each change.
    @Test(arguments: Scheme.allCases)
    func aFontRekeyedAlikeMatchesAndOneRekeyedOtherwiseDoesNot(_ scheme: Scheme) throws {
        let url = try Self.book([Self.uuid, Self.otherUUID], fonts: [("serif.otf", scheme)], key: Self.uuid)
        let opened = try EPUBDocument(contentsOf: url)
        var rekeyed = opened
        var metadata = rekeyed.metadata
        metadata.identifiers[0].value = Self.isbn
        try rekeyed.replaceMetadata(with: metadata)
        #expect(!rekeyed.contentsMatch(of: "serif.otf", in: opened) && !opened.contentsMatch(of: "serif.otf", in: rekeyed))

        var renamed = rekeyed
        metadata.title = "Reset"
        try renamed.replaceMetadata(with: metadata)
        #expect(renamed.contentsMatch(of: "serif.otf", in: rekeyed), "Rekeyed alike")
        #expect(try renamed.contents(of: "serif.otf") == rekeyed.contents(of: "serif.otf"))
    }

    /// Adobe's key is a UUID, so taking a book's only one away would leave its fonts unreadable for good.
    @Test func anAdobeObfuscatedBookCannotLoseItsOnlyUUID() throws {
        let url = try Self.book([Self.uuid, "urn:isbn:9781861972712"], fonts: [("serif.otf", .adobe)], key: Self.uuid)
        var document = try EPUBDocument(contentsOf: url)
        let original = document.metadata
        var metadata = original
        metadata.identifiers[0].value = Self.isbn
        #expect(throws: EPUBError.obfuscatedFontsNeedUUID) { try document.replaceMetadata(with: metadata) }
        #expect(document.metadata == original)

        let saved = try temporaryURL()
        try document.save(to: saved)
        let (before, after) = (try ArchiveReader(contentsOf: url), try ArchiveReader(contentsOf: saved))
        for entry in before.entries {
            #expect(try after.data(for: entry.path) == before.data(for: entry.path), "\(entry.path)")
        }
    }

    /// An Adobe font in a book without a UUID never had a key, so no edit can break it.
    @Test func anAdobeFontWithoutAKeyIsLeftAlone() throws {
        let url = try Self.book([Self.isbn], fonts: [("serif.otf", .adobe)], key: Self.uuid)
        let saved = try Self.saved(url) { $0.identifiers[0].value = "urn:isbn:9781861972712" }
        #expect(try saved.data(for: "serif.otf") == ArchiveReader(contentsOf: url).data(for: "serif.otf"))
    }
}
