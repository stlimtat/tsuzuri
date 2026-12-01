import Foundation

/// The app's transport: an ephemeral URLSession that keeps no cookies, cache or credentials, gives up after 15 s, and
/// sends `User-Agent: Tsuzuri/<version> (<support email>)` so a catalog can contact us before blocking us (ADR 0009).
public struct URLSessionTransport: HTTPTransport {
    /// The Info.plist key for the support email, which a build setting fills. When it is empty the User-Agent names
    /// no contact.
    public static let supportEmailKey = "TsuzuriSupportEmail"
    static let timeout: TimeInterval = 15

    public let userAgent: String
    let session: URLSession

    /// Takes the app's version and support email from its Info.plist, such as `Bundle.main.infoDictionary`.
    public init(infoDictionary: [String: Any]) {
        self.init(
            appVersion: infoDictionary["CFBundleShortVersionString"] as? String ?? "0",
            supportEmail: infoDictionary[Self.supportEmailKey] as? String ?? "")
    }

    public init(appVersion: String, supportEmail: String) {
        self.init(appVersion: appVersion, supportEmail: supportEmail, protocolClasses: [])
    }

    /// `protocolClasses` answer requests ahead of the network, for tests.
    init(appVersion: String, supportEmail: String, protocolClasses: [AnyClass]) {
        let contact = supportEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        userAgent = contact.isEmpty ? "Tsuzuri/\(appVersion)" : "Tsuzuri/\(appVersion) (\(contact))"

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = Self.timeout
        configuration.timeoutIntervalForResource = Self.timeout
        configuration.protocolClasses = protocolClasses + (configuration.protocolClasses ?? [])
        session = URLSession(configuration: configuration)
    }

    public func get(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(
            url: request.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.timeout)
        urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: urlRequest)
        defer { bytes.task.cancel() }
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var body = Data()
        for try await byte in bytes {
            body.append(byte)
            if body.count > request.maxBodyBytes { break }
        }
        return HTTPResponse(status: response.statusCode, body: body)
    }
}
