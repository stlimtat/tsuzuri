import BookLookup
import CoreGraphics
import EPUBCore
import Foundation
import ImageIO
import Testing

/// A candidate's cover comes back as JPEG data decoded and re-encoded through ImageIO, so nothing of the catalog's
/// file but its pixels survives, and a file over 10 MB is refused.
@Suite struct CoverTests {
    static let openBD = FakeTransport.openBD
    static let openBDCovers = FakeTransport.openBDCovers

    /// The `openbd-hit` candidate, whose cover is on cover.openbd.jp, fetched with the given cover reply.
    func fetchCover(_ reply: FakeTransport.Reply) async throws -> BookMetadata.CoverImage {
        let lookup = BookLookup([Self.openBD: .fixture("openbd-hit"), Self.openBDCovers: reply])
        let candidate = try #require(try await lookup.lookup(isbn: ISBN("9784334751364")!).candidates.first)
        return try await lookup.fetchCover(candidate)
    }

    @Test func aCoverIsReencodedAsJPEGWithoutTheCatalogsMetadata() async throws {
        let original = Self.image(width: 400, height: 600, type: "public.jpeg", metadata: true)
        #expect(Self.properties(original)[kCGImagePropertyGPSDictionary] != nil)

        guard case .image(let data, let mediaType) = try await fetchCover(.body(original)) else {
            Issue.record("Not image data"); return
        }
        #expect(mediaType == "image/jpeg")
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == "public.jpeg")
        let properties = Self.properties(data)
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 400)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 600)
        #expect(properties[kCGImagePropertyGPSDictionary] == nil)
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifUserComment] == nil)
    }

    @Test func aPNGCoverBecomesJPEG() async throws {
        let png = Self.image(width: 300, height: 450, type: "public.png", metadata: false)
        let cover = try await fetchCover(.body(png))
        guard case .image(let data, "image/jpeg") = cover else { Issue.record("Not JPEG: \(cover)"); return }
        let source = CGImageSourceCreateWithData(data as CFData, nil)
        #expect(source.flatMap(CGImageSourceGetType) as String? == "public.jpeg")
    }

    /// A small file can declare a huge image; decoding it whole could exhaust memory.
    @Test func aHugeImageIsScaledDownToFitTheDecodingLimit() async throws {
        let huge = Self.image(width: 6000, height: 60, type: "public.png", metadata: false)
        let cover = try await fetchCover(.body(huge))
        guard case .image(let data, _) = cover else { Issue.record("Not image data"); return }
        #expect(Self.properties(data)[kCGImagePropertyPixelWidth] as? Int == 4096)
    }

    @Test func aCoverOverTenMegabytesIsRefused() async {
        let tooBig = Self.image(width: 40, height: 60, type: "public.jpeg", metadata: false) + Data(count: 10 << 20)
        await #expect(throws: LookupError.malformedResponse(.openBD)) { try await fetchCover(.body(tooBig)) }
    }

    @Test(arguments: [Data(), Data("<html>Not found</html>".utf8), Data(repeating: 0xFF, count: 4096)])
    func dataThatIsNotAnImageIsMalformed(_ body: Data) async {
        await #expect(throws: LookupError.malformedResponse(.openBD)) { try await fetchCover(.body(body)) }
    }

    @Test(arguments: [
        (FakeTransport.Reply.status(503), LookupError.catalogUnavailable(.openBD)),
        (.status(429), .rateLimited(.openBD)),
        (.failure(.notConnectedToInternet), .offline),
    ])
    func coverFailures(_ reply: FakeTransport.Reply, _ error: LookupError) async {
        await #expect(throws: error) { try await fetchCover(reply) }
    }

    @Test func aCandidateWithoutACoverAsksNoCatalog() async throws {
        let transport = FakeTransport([Self.openBD: .fixture("openbd-hit-sparse")])
        let lookup = BookLookup(transport: transport)
        let candidate = try #require(try await lookup.lookup(isbn: ISBN("9784003101117")!).candidates.first)
        await #expect(throws: LookupError.noMatch) { try await lookup.fetchCover(candidate) }
        #expect(transport.hosts == [Self.openBD])
    }

    @Test func anOpenLibraryCoverComesFromItsCoverHost() async throws {
        let transport = FakeTransport([
            FakeTransport.openLibrary: .fixture("openlibrary-isbn-hit"),
            FakeTransport.openLibraryCovers: .body(
                Self.image(width: 40, height: 60, type: "public.jpeg", metadata: false)),
        ])
        let lookup = BookLookup(transport: transport)
        let candidate = try #require(try await lookup.lookup(isbn: ISBN("9780141439518")!).candidates.first)
        _ = try await lookup.fetchCover(candidate)
        #expect(transport.requests.last?.url == candidate.coverURL)
    }

    /// A solid-colour image encoded as `type`, with GPS and EXIF metadata when asked.
    static func image(width: Int, height: Int, type: String, metadata: Bool) -> Data {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0.8, green: 0.2, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, type as CFString, 1, nil)!
        let properties: [CFString: Any] = metadata ? [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 35.68, kCGImagePropertyGPSLongitude: 139.76],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "taken at home"],
        ] : [:]
        CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
        CGImageDestinationFinalize(destination)
        return output as Data
    }

    static func properties(_ data: Data) -> [CFString: Any] {
        CGImageSourceCreateWithData(data as CFData, nil)
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any] ?? [:]
    }
}
