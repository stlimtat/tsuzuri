import EPUBCore
import Foundation
import Observation
import WebKit

/// The live preview of an open book's page (#53, #66): a web view that shows the working copy, with typing not yet
/// committed, and loads nothing from outside the book.
///
/// - The book's files are served at `tsuzuri-preview://<this preview's ID>/<path>` with their manifest media types. Only
///   a path that names a manifest item exactly is served: anything else, `..` included, gets a 404.
/// - A content rule list blocks every URL outside that scheme, and navigations other than within the page are cancelled.
/// - The book's scripts don't run. Scrolling to the cursor's line runs in a content world of the preview's own, which
///   WebKit runs with the page's scripts off.
/// - The page is a copy whose elements carry the line each starts on (`PreviewCopy`); the book's file never does.
@MainActor @Observable
public final class BookPreview {
    public static let scheme = "tsuzuri-preview"

    /// What the preview serves at a URL: a file's bytes and its media type.
    public struct Resource: Equatable, Sendable {
        public let data: Data
        public let mediaType: String
    }

    @ObservationIgnored public let webView: WKWebView
    @ObservationIgnored private let session: BookEditingSession
    @ObservationIgnored private let host = UUID().uuidString.lowercased()
    @ObservationIgnored private let handler = SchemeHandler()
    @ObservationIgnored private let navigation = NavigationGate()
    @ObservationIgnored private var rules: WKContentRuleList?
    /// The file open in the editor.
    @ObservationIgnored private var open: String?
    @ObservationIgnored private var cursorLine = 1
    /// The page's copy as last rendered.
    @ObservationIgnored private var rendered: Data?

    /// The page shown: the XHTML file open, or for a stylesheet a page that uses it. Nil until a page is shown.
    public private(set) var page: String?
    /// The line of the first problem in the page's markup, while the preview keeps its last good render. Nil when the
    /// markup is well-formed.
    public private(set) var pausedLine: Int?

    public init(session: BookEditingSession) {
        self.session = session
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(handler, forURLScheme: Self.scheme)
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.scrollScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Self.world))
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.stayScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Self.world))
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = navigation
        handler.resource = { [weak self] url in self?.resource(at: url) }
        navigation.allowed = { [weak self] url in self?.isPage(url) ?? false }
    }

    /// The URL the preview serves `path` at.
    public func url(of path: String) -> URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = host
        components.path = "/" + path
        return components.url!
    }

    /// What the preview serves at `url`; nil, a 404, for anything but a file of this book's manifest named exactly.
    public func resource(at url: URL) -> Resource? {
        guard url.scheme == Self.scheme, url.host() == host,
              let encoded = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              encoded.hasPrefix("/"), let decoded = encoded.dropFirst().removingPercentEncoding else { return nil }
        let path = decoded.precomposedStringWithCanonicalMapping
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              let item = session.document.manifest.first(where: { $0.path?.precomposedStringWithCanonicalMapping == path }),
              let entry = item.path else { return nil }
        if entry == page, let rendered { return Resource(data: rendered, mediaType: item.mediaType) }
        guard let data = bytes(of: entry) else { return nil }
        return Resource(data: data, mediaType: item.mediaType)
    }

    /// The file open in the editor is `path`; the next refresh shows its page.
    public func show(_ path: String) { open = path }

    /// Renders the page again from the working copy and typing not yet committed. Markup that isn't well-formed keeps
    /// the last render and sets `pausedLine`.
    public func refresh() async {
        guard let open, let shown = pageShowing(open), let bytes = bytes(of: shown) else { return }
        switch PreviewCopy.lineNumbered(bytes, at: shown) {
        case let .notWellFormed(problem):
            pausedLine = problem.line
        case let .numbered(copy):
            pausedLine = nil
            let editingPage = shown == open
            let scrolled = editingPage ? nil : try? await webView.evaluateJavaScript("window.scrollY", in: nil, contentWorld: Self.world) as? Double
            page = shown
            rendered = copy
            await installRules()
            await navigation.load(url(of: shown), in: webView)
            if editingPage {
                await scroll(toLine: cursorLine)
            } else if let scrolled {
                _ = try? await webView.evaluateJavaScript("window.scrollTo(0, \(scrolled))", in: nil, contentWorld: Self.world)
            }
        }
    }

    /// Scrolls the last element that starts on or before `line` of the open file to the top of the preview.
    public func scroll(toLine line: Int) async {
        cursorLine = line
        guard page != nil, page == open else { return }
        _ = try? await webView.callAsyncJavaScript("tsuzuriScroll(line)", arguments: ["line": line], contentWorld: Self.world)
    }

    // MARK: Internals

    /// The page to show while `path` is open: an XHTML file itself; for a stylesheet, the page shown last when it uses
    /// the stylesheet, else the first reading-order file that does, else the page shown last. Other files have none.
    private func pageShowing(_ path: String) -> String? {
        let document = session.document
        guard let item = document.manifest.first(where: { $0.path == path }) else { return page }
        switch item.mediaType {
        case "application/xhtml+xml": return path
        case "text/css":
            if let page, document.file(page, linksTo: path) { return page }
            return document.readingOrderFiles(linkingTo: path).first ?? page
        default: return page
        }
    }

    /// A file's bytes as the editor shows them: with typing not yet committed when it's open.
    private func bytes(of path: String) -> Data? {
        if session.isOpen(path), let buffer = session.buffer(path), !buffer.isReadOnly { return buffer.bytes }
        return try? session.document.contents(of: path)
    }

    private func isPage(_ url: URL) -> Bool {
        guard let page else { return false }
        var target = URLComponents(url: url, resolvingAgainstBaseURL: false)
        target?.fragment = nil
        return target?.url == self.url(of: page)
    }

    private func installRules() async {
        guard rules == nil else { return }
        let rules = try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "tsuzuri-preview", encodedContentRuleList: Self.rules)
        guard let rules, self.rules == nil else { return }
        self.rules = rules
        webView.configuration.userContentController.add(rules)
    }

    /// Blocks every load, then lets the preview's own scheme through.
    static let rules = """
        [{"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
         {"trigger": {"url-filter": "^\(scheme):"}, "action": {"type": "ignore-previous-rules"}}]
        """

    static let world = WKContentWorld.world(name: "tsuzuri-preview")

    /// Stops a link or form leaving the page before it becomes a navigation: WebKit connects to where a navigation
    /// goes while it asks whether to allow it, so cancelling it then is too late. A link within the page still moves.
    static let stayScript = """
        (() => {
            const here = (url) => url.split('#')[0] === location.href.split('#')[0];
            const stay = (event) => {
                const link = event.target instanceof Element ? event.target.closest('a[href], area[href]') : null;
                if (link && !here(link.href)) event.preventDefault();
            };
            document.addEventListener('click', stay, true);
            document.addEventListener('auxclick', stay, true);
            document.addEventListener('submit', (event) => event.preventDefault(), true);
        })();
        """

    static let scrollScript = """
        function tsuzuriScroll(line) {
            let found = null;
            for (const element of document.body ? document.body.querySelectorAll('[\(PreviewCopy.lineAttribute)]') : []) {
                if (Number(element.getAttribute('\(PreviewCopy.lineAttribute)')) > line) break;
                if (element.getClientRects().length > 0) found = element;
            }
            (found ?? document.body)?.scrollIntoView({block: 'start'});
        }
        """
}

/// Serves the preview's files to its web view.
@MainActor private final class SchemeHandler: NSObject, WKURLSchemeHandler {
    var resource: @MainActor (URL) -> BookPreview.Resource? = { _ in nil }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
        let found = resource(url)
        let headers = [
            "Content-Type": found?.mediaType ?? "text/plain",
            // A second guard beside the rule list: nothing but the book's own files, and no script at all.
            "Content-Security-Policy": "default-src \(BookPreview.scheme): data:; style-src \(BookPreview.scheme): 'unsafe-inline'; script-src 'none'",
        ]
        let response = HTTPURLResponse(url: url, statusCode: found == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        task.didReceive(response)
        task.didReceive(found?.data ?? Data())
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

/// Lets the web view load the page and move within it, and tells when a load ends.
@MainActor private final class NavigationGate: NSObject, WKNavigationDelegate {
    var allowed: @MainActor (URL) -> Bool = { _ in false }
    private var waiting: CheckedContinuation<Void, Never>?

    func load(_ url: URL, in webView: WKWebView) async {
        await withCheckedContinuation { continuation in
            finish()
            waiting = continuation
            webView.load(URLRequest(url: url))
        }
    }

    private func finish() {
        waiting?.resume()
        waiting = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame == true, let url = action.request.url, allowed(url) else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finish()
    }
}
