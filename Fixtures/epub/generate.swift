// Writes the EPUB fixtures and their README from the descriptions below. Every fixture is generated: the markup is
// original, the prose is short excerpts of public-domain works, and the images are drawn here. The ZIP writer is our
// own so fixtures can have what a normal writer refuses (a misplaced or deflated mimetype, an extra field, unsafe
// names). Deterministic: re-running on the same OS version reproduces every file byte for byte.
//
// Usage (from anywhere): swift Fixtures/epub/generate.swift

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

// MARK: - ZIP

struct Entry {
    var path: String
    var contents: Data
    var deflated = true
    /// Bytes for the local and central headers' extra field, as Info-ZIP writes.
    var extra = Data()
}

func le16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
func le32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
/// Joins byte strings without a chain of `+`, which the type checker takes minutes over.
func bytes(_ parts: Data...) -> Data { parts.reduce(into: Data()) { $0.append($1) } }

let crcTable: [UInt32] = (0..<256).map { (n: UInt32) in
    (0..<8).reduce(n) { crc, _ in crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
}

func crc32(_ data: Data) -> UInt32 {
    ~data.reduce(0xFFFF_FFFF) { crc, byte in crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
}

/// A ZIP with every timestamp at 1980-01-01 00:00, Unix mode 0644, and the UTF-8 flag on non-ASCII names.
func zip(_ entries: [Entry]) -> Data {
    var archive = Data()
    var central = Data()
    for entry in entries {
        let name = Data(entry.path.utf8)
        let deflate = entry.deflated && !entry.contents.isEmpty
        let payload = deflate ? try! (entry.contents as NSData).compressed(using: .zlib) as Data : entry.contents
        let flags: UInt16 = name.contains { $0 >= 0x80 } ? 1 << 11 : 0
        let method: UInt16 = deflate ? 8 : 0
        let shared = bytes(le16(20), le16(flags), le16(method), le16(0), le16(0x21), le32(crc32(entry.contents)),
                           le32(UInt32(payload.count)), le32(UInt32(entry.contents.count)), le16(UInt16(name.count)),
                           le16(UInt16(entry.extra.count)))
        let offset = UInt32(archive.count)
        archive.append(bytes(le32(0x0403_4B50), shared, name, entry.extra, payload))
        central.append(bytes(le32(0x0201_4B50), le16(0x031E), shared, le16(0), le16(0), le16(0),
                             le32(0o100644 << 16), le32(offset), name, entry.extra))
    }
    let count = le16(UInt16(entries.count))
    return bytes(archive, central, le32(0x0605_4B50), le16(0), le16(0), count, count, le32(UInt32(central.count)),
                 le32(UInt32(archive.count)), le16(0))
}

// MARK: - Content

func cover(red: CGFloat, green: CGFloat, blue: CGFloat) -> Data {
    let width = 60, height = 90
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(red: red * 0.5, green: green * 0.5, blue: blue * 0.5, alpha: 1)
    context.fill(CGRect(x: 0, y: 30, width: width, height: 20))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

/// Stand-in font bytes. EPUBCore never decodes a font; it only has to tell an obfuscated font from other content.
let fontBytes = Data((0..<512).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) })
let cipherBytes = Data((0..<256).map { UInt8(truncatingIfNeeded: $0 &* 151 &+ 7) })

func utf8(_ text: String) -> Data { Data(text.utf8) }

func container(_ rootfiles: String = #"<rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>"#) -> Data {
    utf8("""
    <?xml version="1.0" encoding="UTF-8"?>
    <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
      <rootfiles>
        \(rootfiles)
      </rootfiles>
    </container>

    """)
}

func xhtml(_ title: String, _ body: String, language: String = "en", head: String = "") -> Data {
    utf8("""
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE html>
    <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="\(language)" lang="\(language)">
    <head><title>\(title)</title><link rel="stylesheet" href="style.css" type="text/css"/>\(head)</head>
    <body>
    \(body)
    </body>
    </html>

    """)
}

func nav(_ title: String, language: String = "en") -> Data {
    xhtml(title, #"<nav epub:type="toc"><ol><li><a href="chapter.xhtml">\#(title)</a></li></ol></nav>"#, language: language)
}

func ncx(_ title: String) -> Data {
    utf8("""
    <?xml version="1.0" encoding="UTF-8"?>
    <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
      <head><meta name="dtb:uid" content="fixture"/></head>
      <docTitle><text>\(title)</text></docTitle>
      <navMap><navPoint id="p1" playOrder="1"><navLabel><text>\(title)</text></navLabel><content src="chapter.xhtml"/></navPoint></navMap>
    </ncx>

    """)
}

let css = utf8("body { margin: 1em; line-height: 1.5; }\n")
let verticalCSS = utf8("html { writing-mode: vertical-rl; -epub-writing-mode: vertical-rl; }\nbody { margin: 1em; }\n")

let modified = #"<meta property="dcterms:modified">2026-11-27T00:00:00Z</meta>"#

/// An EPUB 3 package with a nav document, one chapter and a stylesheet, around the given metadata.
func package3(_ metadata: String, manifest: String = "", spine: String = #"<itemref idref="chapter"/>"#,
              spineAttributes: String = "", packageAttributes: String = "") -> Data {
    utf8("""
    <?xml version="1.0" encoding="UTF-8"?>
    <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid"\(packageAttributes)>
      <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    \(metadata)
        \(modified)
      </metadata>
      <manifest>
        <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
        <item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>
        <item id="style" href="style.css" media-type="text/css"/>
    \(manifest)
      </manifest>
      <spine\(spineAttributes)>
        \(spine)
      </spine>
    </package>

    """)
}

/// An EPUB 2 package with an NCX, one chapter and a stylesheet, around the given metadata.
func package2(_ metadata: String, manifest: String = "", guide: String = "") -> Data {
    utf8("""
    <?xml version="1.0" encoding="UTF-8"?>
    <package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">
      <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
    \(metadata)
      </metadata>
      <manifest>
        <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
        <item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>
        <item id="style" href="style.css" media-type="text/css"/>
    \(manifest)
      </manifest>
      <spine toc="ncx">
        <itemref idref="chapter"/>
      </spine>
    \(guide)
    </package>

    """)
}

let mimetype = Entry(path: "mimetype", contents: utf8("application/epub+zip"), deflated: false)

/// mimetype, container, package document, then the rest, as most EPUB tools lay a book out.
func book(_ package: Data, files: [Entry], metaInf: [Entry] = []) -> [Entry] {
    [mimetype, Entry(path: "META-INF/container.xml", contents: container())] + metaInf
        + [Entry(path: "OEBPS/content.opf", contents: package)] + files
}

func files3(_ title: String, _ body: String, language: String = "en", css: Data = css, extra: [Entry] = []) -> [Entry] {
    [Entry(path: "OEBPS/nav.xhtml", contents: nav(title, language: language)),
     Entry(path: "OEBPS/chapter.xhtml", contents: xhtml(title, body, language: language)),
     Entry(path: "OEBPS/style.css", contents: css)] + extra
}

func files2(_ title: String, _ body: String, extra: [Entry] = []) -> [Entry] {
    [Entry(path: "OEBPS/toc.ncx", contents: ncx(title)),
     Entry(path: "OEBPS/chapter.xhtml", contents: xhtml(title, body)),
     Entry(path: "OEBPS/style.css", contents: css)] + extra
}

func encryption(_ entries: [(algorithm: String, uri: String)]) -> Entry {
    let data = entries.map { entry in
        """
          <enc:EncryptedData>
            <enc:EncryptionMethod Algorithm="\(entry.algorithm)"/>
            <enc:CipherData><enc:CipherReference URI="\(entry.uri)"/></enc:CipherData>
          </enc:EncryptedData>
        """
    }.joined(separator: "\n")
    return Entry(path: "META-INF/encryption.xml", contents: utf8("""
    <?xml version="1.0" encoding="UTF-8"?>
    <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
    \(data)
    </encryption>

    """))
}

let idpfObfuscation = "http://www.idpf.org/2008/embedding"
let adobeObfuscation = "http://ns.adobe.com/pdf/enc#RC"
let aes128 = "http://www.w3.org/2001/04/xmlenc#aes128-cbc"

// Public-domain excerpts.
let studyInScarlet = "<p>In the year 1878 I took my degree of Doctor of Medicine of the University of London.</p>"
let adventures = "<p>To Sherlock Holmes she is always <em>the</em> woman.</p>"
let signOfFour = "<p>Sherlock Holmes took his bottle from the corner of the mantelpiece.</p>"
let prideAndPrejudice = "<p>It is a truth universally acknowledged, that a single man in possession of a good fortune, must be in want of a wife.</p>"
let mobyDick = "<p>Call me Ishmael.</p>"
let alice = "<p>Alice was beginning to get very tired of sitting by her sister on the bank.</p>"
let frankenstein = "<p>You will rejoice to hear that no disaster has accompanied the commencement of an enterprise.</p>"
let wrecker = "<p>It was nearly nine o'clock when we came in sight of Midway Island.</p>"
let treasureIsland = "<p>Squire Trelawney, Dr. Livesey, and the rest of these gentlemen having asked me to write down the whole particulars about Treasure Island.</p>"
let wagahai = "<p>吾輩は猫である。名前はまだ無い。</p><p>どこで生れたかとんと見当がつかぬ。</p>"
let rashomon = "<p>ある日の暮方の事である。一人の下人が、羅生門の下で雨やみを待っていた。</p>"
let germinal = "<p>Dans la plaine rase, sous la nuit sans étoiles, un homme suivait seul la grande route.</p>"

func excerpt(_ work: String) -> String { "Generated; markup CC0 1.0. Text: \(work), public domain." }

// MARK: - Fixtures

struct Fixture {
    let name: String
    let exercises: String
    let source: String
    let entries: [Entry]
}

var fixtures: [Fixture] = []

fixtures.append(Fixture(
    name: "epub3-reflowable", exercises: "EPUB 3 with every metadata field in its EPUB 3 form; subtitle listed before the main title",
    source: excerpt("Arthur Conan Doyle, The Adventures of Sherlock Holmes (1892)"),
    entries: book(package3("""
        <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000001</dc:identifier>
        <dc:identifier id="isbn">urn:isbn:9780306406157</dc:identifier>
        <dc:title id="subtitle">Twelve Stories</dc:title>
        <meta refines="#subtitle" property="title-type">subtitle</meta>
        <dc:title id="title">The Adventures of Sherlock Holmes</dc:title>
        <meta refines="#title" property="title-type">main</meta>
        <meta refines="#title" property="file-as">Adventures of Sherlock Holmes, The</meta>
        <dc:creator id="author">Arthur Conan Doyle</dc:creator>
        <meta refines="#author" property="role" scheme="marc:relators">aut</meta>
        <meta refines="#author" property="file-as">Doyle, Arthur Conan</meta>
        <dc:contributor id="illustrator">Sidney Paget</dc:contributor>
        <meta refines="#illustrator" property="role" scheme="marc:relators">ill</meta>
        <meta refines="#illustrator" property="file-as">Paget, Sidney</meta>
        <meta property="belongs-to-collection" id="series">Sherlock Holmes</meta>
        <meta refines="#series" property="collection-type">series</meta>
        <meta refines="#series" property="group-position">3</meta>
        <dc:publisher>George Newnes</dc:publisher>
        <dc:date>1892-10-14</dc:date>
        <dc:language>en</dc:language>
        <dc:description>Twelve stories of the consulting detective.</dc:description>
        <dc:subject>Detective and mystery stories</dc:subject>
        <dc:subject>England -- Fiction</dc:subject>
    """, manifest: #"    <item id="cover" href="cover.png" media-type="image/png" properties="cover-image"/>"#),
        files: files3("The Adventures of Sherlock Holmes", adventures,
                      extra: [Entry(path: "OEBPS/cover.png", contents: cover(red: 0.2, green: 0.3, blue: 0.6), deflated: false)]))))

fixtures.append(Fixture(
    name: "epub2-reflowable", exercises: "EPUB 2 with every metadata field in its EPUB 2 form: opf attributes, calibre meta, cover meta, dates with events",
    source: excerpt("Arthur Conan Doyle, A Study in Scarlet (1887)"),
    entries: book(package2("""
        <dc:title>A Study in Scarlet</dc:title>
        <dc:creator opf:role="aut" opf:file-as="Doyle, Arthur Conan">Arthur Conan Doyle</dc:creator>
        <dc:contributor opf:role="ill" opf:file-as="Doyle, Charles">Charles Doyle</dc:contributor>
        <dc:identifier id="uid" opf:scheme="UUID">5c0e4a0e-1d1a-4f57-8f1c-000000000002</dc:identifier>
        <dc:identifier opf:scheme="ISBN">9781861972712</dc:identifier>
        <dc:publisher>Ward Lock &amp; Co</dc:publisher>
        <dc:date opf:event="modification">2026-11-27</dc:date>
        <dc:date opf:event="publication">1887-11</dc:date>
        <dc:language>en</dc:language>
        <dc:description>&lt;p&gt;The first appearance of Sherlock Holmes.&lt;/p&gt;</dc:description>
        <dc:subject>Detective and mystery stories</dc:subject>
        <meta name="calibre:title_sort" content="Study in Scarlet, A"/>
        <meta name="calibre:series" content="Sherlock Holmes"/>
        <meta name="calibre:series_index" content="1.0"/>
        <meta name="cover" content="cover-image"/>
    """, manifest: """
        <item id="cover-image" href="images/cover.png" media-type="image/png"/>
        <item id="cover-page" href="cover.xhtml" media-type="application/xhtml+xml"/>
    """, guide: #"  <guide><reference type="cover" title="Cover" href="cover.xhtml"/></guide>"#),
        files: files2("A Study in Scarlet", studyInScarlet, extra: [
            Entry(path: "OEBPS/images/cover.png", contents: cover(red: 0.6, green: 0.1, blue: 0.1), deflated: false),
            Entry(path: "OEBPS/cover.xhtml", contents: xhtml("Cover", #"<img src="images/cover.png" alt="Cover"/>"#)),
        ]))))

fixtures.append(Fixture(
    name: "epub3-calibre", exercises: "EPUB 3 as calibre writes it: refines and calibre meta side by side, series 2.5, cover property and cover meta",
    source: excerpt("Arthur Conan Doyle, The Sign of the Four (1890)"),
    entries: book(package3("""
        <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000003</dc:identifier>
        <dc:identifier opf:scheme="calibre" xmlns:opf="http://www.idpf.org/2007/opf">5c0e4a0e-calibre-3</dc:identifier>
        <dc:title id="id-1">The Sign of the Four</dc:title>
        <meta refines="#id-1" property="file-as">Sign of the Four, The</meta>
        <dc:creator id="id-2">Arthur Conan Doyle</dc:creator>
        <meta refines="#id-2" property="file-as">Doyle, Arthur Conan</meta>
        <meta refines="#id-2" property="role" scheme="marc:relators">aut</meta>
        <dc:language>en</dc:language>
        <dc:date>1890-02-01T00:00:00+00:00</dc:date>
        <dc:publisher>Spencer Blackett</dc:publisher>
        <meta property="belongs-to-collection" id="id-3">Sherlock Holmes</meta>
        <meta refines="#id-3" property="collection-type">series</meta>
        <meta refines="#id-3" property="group-position">2.5</meta>
        <meta name="calibre:series" content="Sherlock Holmes"/>
        <meta name="calibre:series_index" content="2.5"/>
        <meta name="calibre:title_sort" content="Sign of the Four, The"/>
        <meta property="calibre:timestamp" scheme="dcterms:W3CDTF">2026-11-27T00:00:00+00:00</meta>
        <meta name="cover" content="cover"/>
    """, manifest: #"    <item id="cover" href="cover.png" media-type="image/png" properties="cover-image"/>"#,
        packageAttributes: #" prefix="calibre: https://calibre-ebook.com""#),
        files: files3("The Sign of the Four", signOfFour,
                      extra: [Entry(path: "OEBPS/cover.png", contents: cover(red: 0.1, green: 0.5, blue: 0.3), deflated: false)]))))

fixtures.append(Fixture(
    name: "epub3-fixed-layout", exercises: "Fixed layout: rendition metadata, image pages, page-spread properties on spine items",
    source: "Generated; markup and drawings CC0 1.0.",
    entries: [mimetype, Entry(path: "META-INF/container.xml", contents: container()),
              Entry(path: "OEBPS/content.opf", contents: utf8("""
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid" prefix="rendition: http://www.idpf.org/vocab/rendition/#">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000004</dc:identifier>
            <dc:title>Two Squares</dc:title>
            <dc:creator>Tsuzuri Fixtures</dc:creator>
            <dc:language>en</dc:language>
            \(modified)
            <meta property="rendition:layout">pre-paginated</meta>
            <meta property="rendition:spread">landscape</meta>
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="page1" href="page1.xhtml" media-type="application/xhtml+xml"/>
            <item id="page2" href="page2.xhtml" media-type="application/xhtml+xml"/>
            <item id="image1" href="image1.png" media-type="image/png" properties="cover-image"/>
            <item id="image2" href="image2.png" media-type="image/png"/>
          </manifest>
          <spine>
            <itemref idref="page1" properties="page-spread-right"/>
            <itemref idref="page2" properties="page-spread-left"/>
          </spine>
        </package>

        """)),
              Entry(path: "OEBPS/nav.xhtml", contents: xhtml("Two Squares", #"<nav epub:type="toc"><ol><li><a href="page1.xhtml">Two Squares</a></li></ol></nav>"#)),
              Entry(path: "OEBPS/page1.xhtml", contents: xhtml("1", #"<img src="image1.png" alt=""/>"#, head: #"<meta name="viewport" content="width=60, height=90"/>"#)),
              Entry(path: "OEBPS/page2.xhtml", contents: xhtml("2", #"<img src="image2.png" alt=""/>"#, head: #"<meta name="viewport" content="width=60, height=90"/>"#)),
              Entry(path: "OEBPS/image1.png", contents: cover(red: 0.9, green: 0.6, blue: 0.1), deflated: false),
              Entry(path: "OEBPS/image2.png", contents: cover(red: 0.1, green: 0.6, blue: 0.9), deflated: false),
              Entry(path: "OEBPS/style.css", contents: utf8("body { margin: 0; }\n"))]))

fixtures.append(Fixture(
    name: "epub3-japanese-vertical", exercises: "Japanese vertical writing: page-progression-direction rtl, vertical-rl CSS, Japanese metadata with kana file-as",
    source: excerpt("夏目漱石『吾輩は猫である』(1905)"),
    entries: book(package3("""
        <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000005</dc:identifier>
        <dc:title id="title">吾輩は猫である</dc:title>
        <meta refines="#title" property="file-as">ワガハイハネコデアル</meta>
        <dc:creator id="author">夏目 漱石</dc:creator>
        <meta refines="#author" property="role" scheme="marc:relators">aut</meta>
        <meta refines="#author" property="file-as">ナツメ, ソウセキ</meta>
        <dc:contributor id="illustrator">中村 不折</dc:contributor>
        <meta refines="#illustrator" property="role" scheme="marc:relators">ill</meta>
        <dc:publisher>大倉書店</dc:publisher>
        <dc:date>1905-10-06</dc:date>
        <dc:language>ja</dc:language>
        <dc:identifier id="isbn">urn:isbn:9784003101018</dc:identifier>
    """, spineAttributes: #" page-progression-direction="rtl""#, packageAttributes: #" xml:lang="ja""#),
        files: files3("吾輩は猫である", wagahai, language: "ja", css: verticalCSS))))

fixtures.append(Fixture(
    name: "epub2-opf-in-subfolder", exercises: "Package document two folders down, a non-OPF rootfile listed first, ../ hrefs, percent-encoded and decomposed-Unicode hrefs, a remote href, an href above the root, a dangling itemref",
    source: excerpt("Herman Melville, Moby-Dick (1851)"),
    entries: [mimetype,
              Entry(path: "META-INF/container.xml", contents: container("""
                <rootfile full-path="book/moby-dick.pdf" media-type="application/pdf"/>
                    <rootfile full-path="book/package/content.opf" media-type="application/oebps-package+xml"/>
                """)),
              Entry(path: "book/package/content.opf", contents: utf8("""
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
            <dc:title>Moby-Dick</dc:title>
            <dc:creator opf:file-as="Melville, Herman">Herman Melville</dc:creator>
            <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000006</dc:identifier>
            <dc:language>en</dc:language>
            <meta name="cover" content="cover"/>
          </metadata>
          <manifest>
            <item id="ncx" href="../toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="chapter" href="../text/chapter%201.xhtml" media-type="application/xhtml+xml"/>
            <item id="school" href="../text/\("がっこう".decomposedStringWithCanonicalMapping).xhtml" media-type="application/xhtml+xml"/>
            <item id="cover" href="../images/%E8%A1%A8%E7%B4%99.png" media-type="image/png"/>
            <item id="style" href="./../text/style.css" media-type="text/css"/>
            <item id="remote" href="https://example.org/audio/loomings.mp3" media-type="audio/mpeg"/>
            <item id="outside" href="../../../outside.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine toc="ncx">
            <itemref idref="chapter"/>
            <itemref idref="school" linear="no"/>
            <itemref idref="missing"/>
          </spine>
        </package>

        """)),
              Entry(path: "book/toc.ncx", contents: ncx("Moby-Dick")),
              Entry(path: "book/text/chapter 1.xhtml", contents: xhtml("Loomings", mobyDick)),
              Entry(path: "book/text/がっこう.xhtml", contents: xhtml("School", "<p>Whaling voyage.</p>")),
              Entry(path: "book/text/style.css", contents: css),
              Entry(path: "book/images/表紙.png", contents: cover(red: 0.1, green: 0.2, blue: 0.4), deflated: false)]))

fixtures.append(Fixture(
    name: "epub3-odd-prefixes", exercises: "Prefixed OPF elements, Dublin Core under an unusual prefix and as a default namespace, an OPF attribute under another prefix",
    source: excerpt("Lewis Carroll, Alice's Adventures in Wonderland (1865)"),
    entries: book(utf8("""
        <?xml version='1.0' encoding='utf-8'?>
        <opf:package xmlns:opf="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
          <opf:metadata xmlns:purl="http://purl.org/dc/elements/1.1/">
            <purl:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000007</purl:identifier>
            <title xmlns="http://purl.org/dc/elements/1.1/">Alice's Adventures in Wonderland</title>
            <purl:creator id="carroll">Lewis Carroll</purl:creator>
            <opf:meta refines="#carroll" property="file-as">Carroll, Lewis</opf:meta>
            <purl:contributor xmlns:x="http://www.idpf.org/2007/opf" x:role="ill" x:file-as="Tenniel, John">John Tenniel</purl:contributor>
            <purl:language>en</purl:language>
            <purl:publisher>Macmillan</purl:publisher>
            <opf:meta property="dcterms:modified">2026-11-27T00:00:00Z</opf:meta>
          </opf:metadata>
          <opf:manifest>
            <opf:item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <opf:item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>
            <opf:item id="style" href="style.css" media-type="text/css"/>
          </opf:manifest>
          <opf:spine><opf:itemref idref="chapter"/></opf:spine>
        </opf:package>

        """), files: files3("Alice's Adventures in Wonderland", alice))))

fixtures.append(Fixture(
    name: "epub3-multiple-identifiers", exercises: "Identifiers as UUID, ONIX-typed ISBN-13, opf:scheme ISBN-10, ONIX-typed DOI and calibre id",
    source: excerpt("Mary Shelley, Frankenstein (1818)"),
    entries: book(package3("""
        <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000008</dc:identifier>
        <dc:identifier id="isbn13">9784101010014</dc:identifier>
        <meta refines="#isbn13" property="identifier-type" scheme="onix:codelist5">15</meta>
        <dc:identifier xmlns:opf="http://www.idpf.org/2007/opf" opf:scheme="ISBN">0-306-40615-2</dc:identifier>
        <dc:identifier id="doi">10.1000/182</dc:identifier>
        <meta refines="#doi" property="identifier-type" scheme="onix:codelist5">06</meta>
        <dc:identifier xmlns:opf="http://www.idpf.org/2007/opf" opf:scheme="calibre">frankenstein-8</dc:identifier>
        <dc:title>Frankenstein</dc:title>
        <dc:creator>Mary Shelley</dc:creator>
        <dc:language>en</dc:language>
    """), files: files3("Frankenstein", frankenstein))))

fixtures.append(Fixture(
    name: "epub3-refines-chains", exercises: "display-seq ordering, a refinement of a refinement, refines without #, non-MARC roles, an editor dc:creator, set and nested collections",
    source: excerpt("Robert Louis Stevenson and Lloyd Osbourne, The Wrecker (1892)"),
    entries: book(package3("""
        <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000009</dc:identifier>
        <dc:title>The Wrecker</dc:title>
        <dc:creator id="osb">Lloyd Osbourne</dc:creator>
        <meta refines="osb" property="file-as">Osbourne, Lloyd</meta>
        <meta refines="#osb" property="role" scheme="onix:codelist17">A01</meta>
        <meta refines="#osb" property="role" scheme="marc:relators">aut</meta>
        <meta refines="#osb" property="display-seq">2</meta>
        <dc:creator id="rls">Robert Louis Stevenson</dc:creator>
        <meta refines="#rls" property="file-as" id="rls-sort">Stevenson, Robert Louis</meta>
        <meta refines="#rls-sort" property="alternate-script" xml:lang="ja">スティーヴンソン, ロバート・ルイス</meta>
        <meta refines="#rls" property="display-seq">1</meta>
        <dc:creator id="colvin">Sidney Colvin</dc:creator>
        <meta refines="#colvin" property="role" scheme="marc:relators">edt</meta>
        <meta property="belongs-to-collection" id="set">Stevenson's Collaborations</meta>
        <meta refines="#set" property="collection-type">set</meta>
        <meta refines="#tusitala" property="belongs-to-collection" id="volume">Volume Twelve</meta>
        <meta refines="#volume" property="collection-type">series</meta>
        <meta property="belongs-to-collection" id="tusitala">Tusitala Edition</meta>
        <meta refines="#tusitala" property="collection-type">series</meta>
        <meta refines="#tusitala" property="group-position">12</meta>
        <dc:language>en</dc:language>
    """), files: files3("The Wrecker", wrecker))))

fixtures.append(Fixture(
    name: "epub3-minimal", exercises: "Only the required EPUB 3 metadata: no optional field, no cover",
    source: excerpt("Ryūnosuke Akutagawa, 羅生門 (1915)"),
    entries: book(package3("""
        <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000010</dc:identifier>
        <dc:title>羅生門</dc:title>
        <dc:language>ja</dc:language>
    """), files: files3("羅生門", rashomon, language: "ja"))))

fixtures.append(Fixture(
    name: "epub2-minimal", exercises: "Only the required EPUB 2 metadata: no optional field, no cover",
    source: excerpt("Jane Austen, Pride and Prejudice (1813)"),
    entries: book(package2("""
        <dc:title>Pride and Prejudice</dc:title>
        <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000011</dc:identifier>
        <dc:language>en</dc:language>
    """), files: files2("Pride and Prejudice", prideAndPrejudice))))

func plain3(_ number: Int, _ title: String, _ author: String, _ body: String) -> (package: Data, files: [Entry]) {
    (package3("""
        <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-0000000000\(number)</dc:identifier>
        <dc:title>\(title)</dc:title>
        <dc:creator>\(author)</dc:creator>
        <dc:language>en</dc:language>
    """), files3(title, body))
}

let outOfPlace = plain3(12, "Treasure Island", "Robert Louis Stevenson", treasureIsland)
fixtures.append(Fixture(
    name: "epub3-mimetype-out-of-place", exercises: "mimetype stored but third, after the container and package document",
    source: excerpt("Robert Louis Stevenson, Treasure Island (1883)"),
    entries: [Entry(path: "META-INF/container.xml", contents: container()),
              Entry(path: "OEBPS/content.opf", contents: outOfPlace.package), mimetype] + outOfPlace.files))

let extraField = plain3(13, "Moby-Dick", "Herman Melville", mobyDick)
fixtures.append(Fixture(
    name: "epub3-mimetype-deflated-extra-field", exercises: "mimetype first but deflated and with an Info-ZIP timestamp extra field, as `zip -r` writes it",
    source: excerpt("Herman Melville, Moby-Dick (1851)"),
    entries: [Entry(path: "mimetype", contents: utf8("application/epub+zip"), deflated: true,
                    extra: bytes(le16(0x5455), le16(5), Data([1]), le32(0))),
              Entry(path: "META-INF/container.xml", contents: container()),
              Entry(path: "OEBPS/content.opf", contents: extraField.package)] + extraField.files))

let noMimetype = plain3(14, "Alice's Adventures in Wonderland", "Lewis Carroll", alice)
fixtures.append(Fixture(
    name: "epub3-no-mimetype", exercises: "No mimetype entry at all",
    source: excerpt("Lewis Carroll, Alice's Adventures in Wonderland (1865)"),
    entries: [Entry(path: "META-INF/container.xml", contents: container()),
              Entry(path: "OEBPS/content.opf", contents: noMimetype.package)] + noMimetype.files))

fixtures.append(Fixture(
    name: "epub3-font-obfuscation", exercises: "IDPF font obfuscation of an embedded font, which is not DRM",
    source: excerpt("Arthur Conan Doyle, The Adventures of Sherlock Holmes (1892)"),
    entries: book(package3("""
        <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000015</dc:identifier>
        <dc:title>The Adventures of Sherlock Holmes</dc:title>
        <dc:language>en</dc:language>
    """, manifest: #"    <item id="font" href="fonts/serif.otf" media-type="font/otf"/>"#),
        files: files3("The Adventures of Sherlock Holmes", adventures,
                      extra: [Entry(path: "OEBPS/fonts/serif.otf", contents: fontBytes)]),
        metaInf: [encryption([(idpfObfuscation, "OEBPS/fonts/serif.otf")])])))

fixtures.append(Fixture(
    name: "epub2-adobe-font-obfuscation", exercises: "Adobe font obfuscation of an embedded font, which is not DRM",
    source: excerpt("Jane Austen, Pride and Prejudice (1813)"),
    entries: book(package2("""
        <dc:title>Pride and Prejudice</dc:title>
        <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000016</dc:identifier>
        <dc:language>en</dc:language>
    """, manifest: #"    <item id="font" href="fonts/serif.ttf" media-type="application/x-font-ttf"/>"#),
        files: files2("Pride and Prejudice", prideAndPrejudice,
                      extra: [Entry(path: "OEBPS/fonts/serif.ttf", contents: fontBytes)]),
        metaInf: [encryption([(adobeObfuscation, "OEBPS/fonts/serif.ttf")])])))

fixtures.append(Fixture(
    name: "epub2-guide-cover", exercises: "Cover found only through the guide: a cover-page reference (not an image) and an ms-coverimage reference; a second image to move the cover to",
    source: excerpt("Arthur Conan Doyle, A Study in Scarlet (1887)"),
    entries: book(package2("""
        <dc:title>A Study in Scarlet</dc:title>
        <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000017</dc:identifier>
        <dc:language>en</dc:language>
    """, manifest: """
        <item id="titlepage" href="titlepage.xhtml" media-type="application/xhtml+xml"/>
        <item id="picture" href="images/front.png" media-type="image/png"/>
        <item id="back" href="images/back.png" media-type="image/png"/>
    """, guide: """
      <guide>
        <reference type="cover" title="Cover" href="titlepage.xhtml"/>
        <reference type="other.ms-coverimage-standard" title="Cover image" href="images/front.png"/>
      </guide>
    """), files: files2("A Study in Scarlet", studyInScarlet, extra: [
        Entry(path: "OEBPS/titlepage.xhtml", contents: xhtml("Cover", #"<img src="images/front.png" alt="Cover"/>"#)),
        Entry(path: "OEBPS/images/front.png", contents: cover(red: 0.5, green: 0.5, blue: 0.1), deflated: false),
        Entry(path: "OEBPS/images/back.png", contents: cover(red: 0.1, green: 0.4, blue: 0.4), deflated: false),
    ]))))

let kidnapped = "<p>I will begin the story of my adventures with a certain morning early in the month of June, the year of grace 1751, when I took the key for the last time out of the door of my father's house.</p>"
/// Tab-indented lines joined with CRLF, as some Windows tools write.
func crlf(_ lines: [(depth: Int, text: String)]) -> Data {
    utf8(lines.map { String(repeating: "\t", count: $0.depth) + $0.text }.joined(separator: "\r\n") + "\r\n")
}
fixtures.append(Fixture(
    name: "epub3-unknown-metadata", exercises: "Metadata BookMetadata does not model: unknown attributes on known elements, single-quoted attributes, alternate-script refinements, unknown Dublin Core and meta elements; tab indentation and CRLF line endings",
    source: excerpt("Robert Louis Stevenson, Kidnapped (1886)"),
    entries: book(crlf([
        (0, #"<?xml version="1.0" encoding="UTF-8"?>"#),
        (0, #"<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid" prefix="schema: http://schema.org/">"#),
        (1, #"<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">"#),
        (2, #"<dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000024</dc:identifier>"#),
        (2, #"<dc:title id='title' xml:lang='en' dir='ltr'>Kidnapped</dc:title>"#),
        (2, #"<meta refines='#title' property='alternate-script' xml:lang='ja'>誘拐されて</meta>"#),
        (2, #"<dc:creator id="author" xml:lang="en">Robert Louis Stevenson</dc:creator>"#),
        (2, ##"<meta refines="#author" property="alternate-script" xml:lang="ja">ロバート・ルイス・スティーヴンソン</meta>"##),
        (2, ##"<meta refines="#author" property="role" scheme="marc:relators">aut</meta>"##),
        (2, #"<dc:language>en</dc:language>"#),
        (2, #"<dc:rights>Public domain in the United States.</dc:rights>"#),
        (2, #"<dc:source>Cassell and Company, 1886</dc:source>"#),
        (2, #"<meta property="schema:accessMode">textual</meta>"#),
        (2, #"<meta property="schema:accessibilityFeature">structuralNavigation</meta>"#),
        (2, modified),
        (1, "</metadata>"),
        (1, "<manifest>"),
        (2, #"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#),
        (2, #"<item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>"#),
        (2, #"<item id="style" href="style.css" media-type="text/css"/>"#),
        (1, "</manifest>"),
        (1, "<spine>"),
        (2, #"<itemref idref="chapter"/>"#),
        (1, "</spine>"),
        (0, "</package>"),
    ]), files: files3("Kidnapped", kidnapped))))

fixtures.append(Fixture(
    name: "epub2-oeb-legacy", exercises: "OEB-era package: external DOCTYPE (never fetched), no OPF namespace, dc-metadata and x-metadata groups",
    source: excerpt("Robert Louis Stevenson, Treasure Island (1883)"),
    entries: book(utf8("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE package PUBLIC "+//ISBN 0-9673008-1-9//DTD OEB 1.2 Package//EN" "http://openebook.org/dtds/oeb-1.2/oebpkg12.dtd">
        <package version="2.0" unique-identifier="uid">
          <metadata>
            <dc-metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
              <dc:title>Treasure Island</dc:title>
              <dc:creator opf:role="aut">Robert Louis Stevenson</dc:creator>
              <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000018</dc:identifier>
              <dc:language>en</dc:language>
            </dc-metadata>
            <x-metadata>
              <meta name="cover" content="cover"/>
            </x-metadata>
          </metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>
            <item id="style" href="style.css" media-type="text/css"/>
            <item id="cover" href="cover.png" media-type="image/png"/>
          </manifest>
          <spine toc="ncx"><itemref idref="chapter"/></spine>
        </package>

        """), files: files2("Treasure Island", treasureIsland, extra: [
            Entry(path: "OEBPS/cover.png", contents: cover(red: 0.3, green: 0.2, blue: 0.1), deflated: false),
        ]))))

let latin1 = Data("""
    <?xml version="1.0" encoding="ISO-8859-1"?>
    <package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">
      <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
        <dc:title>Germinal</dc:title>
        <dc:creator opf:file-as="Zola, Émile">Émile Zola</dc:creator>
        <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000019</dc:identifier>
        <dc:publisher>G. Charpentier</dc:publisher>
        <dc:language>fr</dc:language>
        <dc:subject>Mineurs -- Romans</dc:subject>
      </metadata>
      <manifest>
        <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
        <item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>
        <item id="style" href="style.css" media-type="text/css"/>
      </manifest>
      <spine toc="ncx"><itemref idref="chapter"/></spine>
    </package>

    """.data(using: .isoLatin1)!)
fixtures.append(Fixture(
    name: "epub2-latin1", exercises: "Package document in ISO-8859-1 rather than UTF-8",
    source: excerpt("Émile Zola, Germinal (1885)"),
    entries: book(latin1, files: files2("Germinal", germinal))))

func drmBook(_ number: Int, metaInf: [Entry]) -> [Entry] {
    book(package3("""
        <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-0000000000\(number)</dc:identifier>
        <dc:title>Frankenstein</dc:title>
        <dc:language>en</dc:language>
    """, manifest: #"    <item id="font" href="fonts/serif.otf" media-type="font/otf"/>"#),
         files: files3("Frankenstein", frankenstein).map { entry in
             entry.path == "OEBPS/chapter.xhtml" ? Entry(path: entry.path, contents: cipherBytes) : entry
         } + [Entry(path: "OEBPS/fonts/serif.otf", contents: fontBytes)],
         metaInf: metaInf)
}

fixtures.append(Fixture(
    name: "drm-rights", exercises: "Adobe ADEPT layout: rights.xml beside an encryption.xml",
    source: "Generated; CC0 1.0. The encrypted chapter is filler bytes.",
    entries: drmBook(20, metaInf: [
        encryption([(aes128, "OEBPS/chapter.xhtml")]),
        Entry(path: "META-INF/rights.xml", contents: utf8("""
        <?xml version="1.0"?>
        <adept:rights xmlns:adept="http://ns.adobe.com/adept"><adept:licenseToken><adept:resource>urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000020</adept:resource></adept:licenseToken></adept:rights>

        """)),
    ])))

fixtures.append(Fixture(
    name: "drm-encrypted-content", exercises: "encryption.xml encrypting a chapter with AES, no rights.xml",
    source: "Generated; CC0 1.0. The encrypted chapter is filler bytes.",
    entries: drmBook(21, metaInf: [encryption([(idpfObfuscation, "OEBPS/fonts/serif.otf"), (aes128, "OEBPS/chapter.xhtml")])])))

fixtures.append(Fixture(
    name: "drm-obfuscated-content", exercises: "The IDPF font-obfuscation algorithm applied to a chapter, which only fonts may use",
    source: "Generated; CC0 1.0. The obfuscated chapter is filler bytes.",
    entries: drmBook(22, metaInf: [encryption([(idpfObfuscation, "OEBPS/chapter.xhtml")])])))

fixtures.append(Fixture(
    name: "drm-fairplay", exercises: "Apple FairPlay layout: sinf.xml beside an encryption.xml using Apple's algorithm",
    source: "Generated; CC0 1.0. The encrypted chapter is filler bytes.",
    entries: drmBook(23, metaInf: [
        encryption([("http://itunes.apple.com/dataenc", "OEBPS/chapter.xhtml")]),
        Entry(path: "META-INF/sinf.xml", contents: utf8("<?xml version=\"1.0\"?>\n<fairplay:sinf xmlns:fairplay=\"http://itunes.apple.com/ns/epub\"/>\n")),
    ])))

// Hostile and broken files. Each must fail to open with a typed error and no crash.

let plainBad = plain3(30, "Frankenstein", "Mary Shelley", frankenstein)

fixtures.append(Fixture(
    name: "bad-path-traversal", exercises: "An entry named ../../evil.xhtml",
    source: "Generated; CC0 1.0.",
    entries: book(plainBad.package, files: plainBad.files + [Entry(path: "../../evil.xhtml", contents: utf8("<p>evil</p>"))])))

fixtures.append(Fixture(
    name: "bad-zip-bomb", exercises: "A chapter of 8 MiB of zeros deflated about a thousandfold",
    source: "Generated; CC0 1.0.",
    entries: book(plainBad.package, files: plainBad.files + [Entry(path: "OEBPS/bomb.xhtml", contents: Data(count: 8 << 20))])))

fixtures.append(Fixture(
    name: "bad-missing-container", exercises: "No META-INF/container.xml",
    source: "Generated; CC0 1.0.",
    entries: book(plainBad.package, files: plainBad.files).filter { $0.path != "META-INF/container.xml" }))

fixtures.append(Fixture(
    name: "bad-missing-package", exercises: "container.xml names a package document the archive lacks",
    source: "Generated; CC0 1.0.",
    entries: book(plainBad.package, files: plainBad.files).filter { $0.path != "OEBPS/content.opf" }))

fixtures.append(Fixture(
    name: "bad-corrupt-package", exercises: "A package document cut off mid-element",
    source: "Generated; CC0 1.0.",
    entries: book(plainBad.package.prefix(400), files: plainBad.files)))

fixtures.append(Fixture(
    name: "bad-not-a-package", exercises: "The package document is well-formed XML whose root is not <package>",
    source: "Generated; CC0 1.0.",
    entries: book(utf8("<?xml version=\"1.0\"?>\n<html xmlns=\"http://www.w3.org/1999/xhtml\"><body/></html>\n"), files: plainBad.files)))

fixtures.append(Fixture(
    name: "bad-unsupported-version", exercises: "A package declaring version 1.0",
    source: "Generated; CC0 1.0.",
    entries: book(Data(String(decoding: plainBad.package, as: UTF8.self)
        .replacingOccurrences(of: "version=\"3.0\"", with: "version=\"1.0\"").utf8), files: plainBad.files)))

fixtures.append(Fixture(
    name: "bad-external-entity", exercises: "XXE: the package declares an external entity for /etc/passwd and uses it in the title",
    source: "Generated; CC0 1.0.",
    entries: book(utf8("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE package [<!ENTITY secret SYSTEM "file:///etc/passwd">]>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="uid">urn:uuid:5c0e4a0e-1d1a-4f57-8f1c-000000000031</dc:identifier>
            <dc:title>&secret;</dc:title>
            <dc:language>en</dc:language>
          </metadata>
          <manifest><item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/></manifest>
          <spine><itemref idref="chapter"/></spine>
        </package>

        """), files: plainBad.files)))

fixtures.append(Fixture(
    name: "bad-entity-expansion", exercises: "Billion laughs: nested internal entities in container.xml",
    source: "Generated; CC0 1.0.",
    entries: [mimetype, Entry(path: "META-INF/container.xml", contents: utf8("""
        <?xml version="1.0"?>
        <!DOCTYPE container [
          <!ENTITY a "aaaaaaaaaa">
          <!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;">
          <!ENTITY c "&b;&b;&b;&b;&b;&b;&b;&b;&b;&b;">
          <!ENTITY d "&c;&c;&c;&c;&c;&c;&c;&c;&c;&c;">
          <!ENTITY e "&d;&d;&d;&d;&d;&d;&d;&d;&d;&d;">
          <!ENTITY f "&e;&e;&e;&e;&e;&e;&e;&e;&e;&e;">
          <!ENTITY g "&f;&f;&f;&f;&f;&f;&f;&f;&f;&f;">
          <!ENTITY h "&g;&g;&g;&g;&g;&g;&g;&g;&g;&g;">
        ]>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf&h;" media-type="application/oebps-package+xml"/></rootfiles>
        </container>

        """)), Entry(path: "OEBPS/content.opf", contents: plainBad.package)] + plainBad.files))

fixtures.append(Fixture(
    name: "bad-not-a-zip", exercises: "A text file with an .epub name",
    source: "Generated; CC0 1.0.",
    entries: []))

// MARK: - Output

let fileManager = FileManager.default
for old in try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where old.pathExtension == "epub" {
    try fileManager.removeItem(at: old)
}
for fixture in fixtures {
    let bytes = fixture.entries.isEmpty ? utf8("This is not an EPUB.\n") : zip(fixture.entries)
    try bytes.write(to: root.appending(path: "\(fixture.name).epub"))
}

let rows = fixtures.map { "| `\($0.name).epub` | \($0.exercises) | \($0.source) |" }.joined(separator: "\n")
try utf8("""
    # EPUB fixtures

    Generated by `generate.swift` (`swift Fixtures/epub/generate.swift`); never edit an `.epub` here by hand. Used by
    `EPUBCore`'s tests and available to any module or manual test that needs real EPUB files. Only original markup,
    drawings made by the generator and public-domain prose; no commercial books.

    `bad-*` files are hostile or broken on purpose and must fail to open with a typed error. `drm-*` files must be
    refused as DRM-protected. Everything else must open and save without loss.

    A ten-thousand-entry archive is built at test time instead: it would add about a megabyte here.

    | File | Exercises | Source and licence |
    |---|---|---|
    \(rows)

    """).write(to: root.appending(path: "README.md"))

print("Wrote \(fixtures.count) fixtures to \(root.path)")
