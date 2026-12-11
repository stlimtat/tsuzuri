import EPUBCore
import Foundation

/// Finds book metadata in free, keyless public catalogs (ADR 0009): openBD for Japanese ISBNs, Open Library for
/// everything else. Only the ISBN, or the title and author, leave the device.
///
/// Every method throws `LookupError`, or `CancellationError` when its task is cancelled.
public struct BookLookup: Sendable {
    private let transport: any HTTPTransport

    public init(transport: any HTTPTransport) { self.transport = transport }

    /// The book with this ISBN. A Japanese ISBN goes to openBD first and falls back to Open Library only when openBD
    /// has no match or fails, and after a failure the result's warning names openBD. Other ISBNs go to Open Library
    /// alone. An Open Library answer takes its description from a second request, for the work record; when that
    /// request fails the candidate comes back without one.
    public func lookup(isbn: ISBN) async throws -> LookupResult {
        guard isbn.isJapanese else { return LookupResult(candidates: try await openLibrary(isbn)) }
        let failure: LookupError?
        do {
            let data = try await get(OpenBD.url(isbn), from: .openBD)
            return LookupResult(candidates: try OpenBD.candidates(data, isbn: isbn))
        } catch LookupError.noMatch {
            failure = nil
        } catch LookupError.offline {
            throw LookupError.offline
        } catch let error as LookupError {
            failure = error
        }
        do {
            let candidates = try await openLibrary(isbn)
            return LookupResult(candidates: candidates, warning: failure.map { _ in .catalogFailed(.openBD) })
        } catch LookupError.noMatch {
            // openBD's failure says more than no match: a retry might still find the book there.
            throw failure ?? .noMatch
        }
    }

    /// Editions matching a title and author, from Open Library alone (openBD only answers ISBNs), most relevant first
    /// and one per ISBN-13. Either may be empty; when both are, no catalog is asked.
    public func search(title: String, author: String) async throws -> [MetadataCandidate] {
        guard let url = OpenLibrary.url(title: title, author: author) else { throw LookupError.noMatch }
        return try OpenLibrary.editions(await get(url, from: .openLibrary), preferring: nil).map(\.candidate)
    }

    /// The candidate's cover, decoded and re-encoded as JPEG through ImageIO so that nothing of the catalog's file but
    /// its pixels survives. A file over 10 MB, or one that is not an image, is a malformed response.
    public func fetchCover(_ candidate: MetadataCandidate) async throws -> BookMetadata.CoverImage {
        guard let url = candidate.coverURL else { throw LookupError.noMatch }
        let data = try await get(url, from: candidate.catalog, maxBytes: Self.maxCoverBytes)
        guard let jpeg = Cover.jpeg(from: data) else { throw LookupError.malformedResponse(candidate.catalog) }
        return .image(jpeg, mediaType: "image/jpeg")
    }

    static let maxJSONBytes = 2 << 20
    static let maxCoverBytes = 10 << 20
    /// The URL errors that mean the device has no usable connection, as opposed to a catalog not answering.
    private static let offline: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff, .callIsActive,
    ]

    /// Open Library's candidates for an ISBN, the first with its work's description. An ISBN lookup gives one
    /// candidate in practice, since every edition it finds shares the ISBN.
    private func openLibrary(_ isbn: ISBN) async throws -> [MetadataCandidate] {
        let data = try await get(OpenLibrary.url(isbn: isbn), from: .openLibrary)
        let editions = try OpenLibrary.editions(data, preferring: isbn)
        var candidates = editions.map(\.candidate)
        guard let work = editions.first?.work else { return candidates }
        do {
            var metadata = candidates[0].metadata
            metadata.description = try OpenLibrary.description(await get(work, from: .openLibrary))
            candidates[0] = MetadataCandidate(
                metadata: metadata, catalog: .openLibrary, coverURL: candidates[0].coverURL, year: candidates[0].year)
        } catch is LookupError {
            // The description is extra. Losing it must not lose the match.
        }
        return candidates
    }

    private func get(_ url: URL, from catalog: Catalog, maxBytes: Int = maxJSONBytes) async throws -> Data {
        let response: HTTPResponse
        do {
            response = try await transport.get(HTTPRequest(url: url, maxBodyBytes: maxBytes))
        } catch {
            try Task.checkCancellation()
            if let error = error as? URLError, Self.offline.contains(error.code) { throw LookupError.offline }
            throw LookupError.catalogUnavailable(catalog)
        }
        switch response.status {
        case 200..<300 where response.body.count <= maxBytes: return response.body
        case 200..<300: throw LookupError.malformedResponse(catalog)
        case 429: throw LookupError.rateLimited(catalog)
        default: throw LookupError.catalogUnavailable(catalog)
        }
    }
}

public enum Catalog: Sendable, Hashable {
    case openLibrary
    case openBD
}

/// One edition a catalog offers as a match: the `BookMetadata` fields the catalog filled, never with a cover image,
/// plus where it came from, its cover's URL and the edition's year. Every string has passed through `Untrusted`.
public struct MetadataCandidate: Sendable, Equatable {
    public let metadata: BookMetadata
    public let catalog: Catalog
    /// An https URL on the catalog's own cover host. `BookLookup.fetchCover(_:)` fetches it.
    public let coverURL: URL?
    public let year: Int?

    public init(metadata: BookMetadata, catalog: Catalog, coverURL: URL?, year: Int?) {
        self.metadata = metadata
        self.catalog = catalog
        self.coverURL = coverURL
        self.year = year
    }
}

public struct LookupResult: Sendable, Equatable {
    /// Most relevant first, and never empty: no candidates is `LookupError.noMatch`.
    public let candidates: [MetadataCandidate]
    public let warning: LookupWarning?

    init(candidates: [MetadataCandidate], warning: LookupWarning? = nil) {
        self.candidates = candidates
        self.warning = warning
    }
}

/// Something that went wrong without stopping an answer.
public enum LookupWarning: Sendable, Equatable {
    /// The catalog failed, so another catalog answered in its place.
    case catalogFailed(Catalog)
}

public enum LookupError: Error, Sendable, Equatable {
    /// Every catalog asked answered, and none knows the book.
    case noMatch
    /// The device has no usable network connection.
    case offline
    /// The catalog could not be reached in time, or answered with an HTTP error other than 429.
    case catalogUnavailable(Catalog)
    /// The answer was not the JSON or image expected, or was over its size cap.
    case malformedResponse(Catalog)
    /// The catalog answered HTTP 429.
    case rateLimited(Catalog)
}
