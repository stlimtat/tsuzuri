import ContentEditor
import EPUBCore
import Foundation
import Network
import Testing
import WebKit

/// The live preview (#66), in a real `WKWebView`: it shows the working copy with typing not yet committed, keeps its last
/// render while the markup is broken, follows the cursor, shows a stylesheet's edits, and loads nothing from outside.
@MainActor @Suite(.serialized) struct BookPreviewTests {
    static let chapter = Fixture.chapter

    /// A page with one paragraph per line from line 5, each `<p id="pN">` on line N.
    static func longPage(_ count: Int = 200) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head><title>Long</title><link rel="stylesheet" href="style.css" type="text/css"/></head>
        <body>

        """ + (5..<(5 + count)).map { "<p id=\"p\($0)\">Paragraph \($0)</p>" }.joined(separator: "\n") + "\n</body>\n</html>\n"
    }

    func preview(_ page: String? = nil) async throws -> (BookEditingSession, BookPreview) {
        let document = try page.map { try Fixture.withChapter(Data($0.utf8)) } ?? Fixture.open()
        let session = BookEditingSession(document)
        let preview = BookPreview(session: session)
        preview.webView.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        return (session, preview)
    }

    /// Runs `script` in a world of the test's own: the page's scripts are off.
    func evaluate(_ preview: BookPreview, _ script: String) async throws -> Any? {
        try await preview.webView.callAsyncJavaScript(script, contentWorld: .defaultClient)
    }

    func text(_ preview: BookPreview, of id: String) async throws -> String? {
        try await evaluate(preview, "return document.getElementById('\(id)')?.textContent ?? null") as? String
    }

    // MARK: The working copy

    @Test func typingNotYetCommittedShowsAfterARefresh() async throws {
        let (session, preview) = try await preview()
        let opened = try #require(session.text(of: Self.chapter))
        preview.show(Self.chapter)
        session.type(opened.replacing("<body>", with: "<body><p id=\"typed\">Typed</p>"), in: Self.chapter)
        #expect(session.hasUncommittedText)

        await preview.refresh()
        #expect(preview.page == Self.chapter)
        #expect(preview.pause == nil)
        #expect(try await text(preview, of: "typed") == "Typed")
    }

    @Test func brokenMarkupKeepsTheLastRenderAndTellsItsLine() async throws {
        let (session, preview) = try await preview()
        let opened = try #require(session.text(of: Self.chapter))
        preview.show(Self.chapter)
        session.type(opened.replacing("<body>", with: "<body><p id=\"good\">Good</p>"), in: Self.chapter)
        await preview.refresh()
        #expect(try await text(preview, of: "good") == "Good")

        let broken = opened.replacing("<body>", with: "<body><p id=\"bad\">Bad</b>")
        session.type(broken, in: Self.chapter)
        await preview.refresh()
        let line = try #require(broken.split(separator: "\n", omittingEmptySubsequences: false)
            .firstIndex { $0.contains("Bad</b>") }) + 1
        #expect(preview.pause == BookPreview.Pause(page: Self.chapter, line: line))
        #expect(try await text(preview, of: "good") == "Good", "The last render went")
        #expect(try await text(preview, of: "bad") == nil)
        // The last render's lines aren't the typing's, so the cursor moving doesn't scroll it.
        let before = try await evaluate(preview, "return window.scrollY") as? Double
        await preview.scroll(toLine: 1_000)
        #expect(try await evaluate(preview, "return window.scrollY") as? Double == before)

        session.type(opened, in: Self.chapter)
        await preview.refresh()
        #expect(preview.pause == nil)
    }

    @Test func theSavedFileNeverGainsTheLineAttribute() async throws {
        let (session, preview) = try await preview()
        let opened = try #require(session.text(of: Self.chapter))
        preview.show(Self.chapter)
        session.type(opened.replacing("<body>", with: "<body><p>Kept</p>"), in: Self.chapter)
        await preview.refresh()
        #expect(try await evaluate(preview, "return document.querySelectorAll('[\(PreviewCopy.lineAttribute)]').length") as? Int ?? 0 > 0)

        let saved = try #require(session.versionToSave()).document
        let bytes = String(decoding: try saved.contents(of: Self.chapter), as: UTF8.self)
        #expect(bytes.contains("<p>Kept</p>"))
        #expect(!bytes.contains(PreviewCopy.lineAttribute))
    }

    // MARK: Following the cursor

    @Test func theElementOnTheCursorsLineIsAtTheTop() async throws {
        let (_, preview) = try await preview(Self.longPage())
        preview.show(Self.chapter)
        await preview.refresh()

        for line in [150, 60] {
            await preview.scroll(toLine: line)
            let top = try await evaluate(preview, "return document.getElementById('p\(line)').getBoundingClientRect().top") as? Double
            #expect(abs(try #require(top)) < 1, "p\(line) is at \(top ?? .nan)")
        }
        // A line between elements, as a blank line or an end tag, scrolls to the element that starts before it.
        await preview.scroll(toLine: 1_000)
        let last = try await evaluate(preview, "return document.getElementById('p204').getBoundingClientRect().bottom") as? Double
        #expect(try #require(last) <= 400, "The last paragraph isn't shown")
    }

    @Test func aFileOpenedAnewStartsAtItsTop() async throws {
        let (_, preview) = try await preview(Self.longPage())
        preview.show(Self.chapter)
        await preview.refresh()
        await preview.scroll(toLine: 150)
        preview.show(Fixture.nav)
        await preview.refresh()
        preview.show(Self.chapter)
        await preview.refresh()
        #expect(try await evaluate(preview, "return window.scrollY") as? Double == 0, "The last file’s line was kept")
    }

    @Test(arguments: [("a\nb\nc", 4, 3), ("a\r\nb\nc", 5, 3), ("a\r\nb", 3, 2), ("", 0, 1), ("ab", 1, 1)])
    func theCursorsLineCountsEveryLineBreak(text: String, offset: Int, line: Int) {
        #expect(BookPreview.line(atUTF16Offset: offset, in: text) == line)
    }

    // MARK: Stylesheets

    @Test func aStylesheetsEditShowsOnAPageThatUsesIt() async throws {
        let (session, preview) = try await preview(Self.longPage(3))
        let style = Fixture.style
        let opened = try #require(session.text(of: style))
        preview.show(style)
        session.type(opened + "\np { color: rgb(1, 2, 3); }\n", in: style)
        await preview.refresh()

        #expect(preview.page == Self.chapter, "No page that uses the stylesheet is shown")
        let color = try await evaluate(preview, "return getComputedStyle(document.getElementById('p5')).color") as? String
        #expect(color == "rgb(1, 2, 3)")
    }

    @Test func eachStylesheetEditShowsAndThePageKeepsItsPlace() async throws {
        let (session, preview) = try await preview(Self.longPage())
        preview.show(Self.chapter)
        await preview.refresh()
        _ = try await evaluate(preview, "window.scrollTo(0, 500); return null")

        let style = Fixture.style
        let opened = try #require(session.text(of: style))
        preview.show(style)
        for color in ["rgb(1, 2, 3)", "rgb(4, 5, 6)"] {
            session.type(opened + "\np { color: \(color); }\n", in: style)
            await preview.refresh()
            let shown = try await evaluate(preview, "return getComputedStyle(document.getElementById('p5')).color") as? String
            #expect(shown == color, "The edit to \(color) isn't shown")
            #expect(try await evaluate(preview, "return window.scrollY") as? Double == 500, "The page lost its place")
        }
    }

    @Test func aStylesheetsLinkTypedInAnotherFileCounts() async throws {
        let (session, preview) = try await preview()
        preview.show(Fixture.nav)
        await preview.refresh()
        let nav = try #require(session.text(of: Fixture.nav))
        session.type(nav.replacing(#"<link rel="stylesheet" href="style.css" type="text/css"/>"#, with: ""), in: Fixture.nav)
        preview.show(Fixture.style)
        await preview.refresh()
        #expect(preview.page == Self.chapter, "The nav document's link, typed away, still counted")
    }

    @Test func aPageBrokenWhileItsStylesheetIsOpenIsNamed() async throws {
        let (session, preview) = try await preview()
        let opened = try #require(session.text(of: Self.chapter))
        preview.show(Self.chapter)
        await preview.refresh()
        session.type(opened.replacing("<body>", with: "<body><p>Bad</b>"), in: Self.chapter)
        preview.show(Fixture.style)
        await preview.refresh()
        #expect(preview.pause?.page == Self.chapter)
    }

    @Test func aStylesheetNoFileUsesSaysSo() async throws {
        let (session, preview) = try await preview()
        for file in [Self.chapter, Fixture.nav] {
            let text = try #require(session.text(of: file))
            session.type(text.replacing(#"<link rel="stylesheet" href="style.css" type="text/css"/>"#, with: ""), in: file)
        }
        preview.show(Fixture.style)
        #expect(!preview.stylesheetIsUnused, "Said before a refresh looked")
        await preview.refresh()
        #expect(preview.stylesheetIsUnused)
        #expect(preview.page == nil)

        preview.show(Self.chapter)
        #expect(!preview.stylesheetIsUnused, "Still said once another file is open")
        await preview.refresh()
        #expect(!preview.stylesheetIsUnused)

        // With a page shown that doesn't use it, the page stays and the preview still says so.
        preview.show(Fixture.style)
        await preview.refresh()
        #expect(preview.page == Self.chapter)
        #expect(preview.stylesheetIsUnused, "A page that doesn't use the stylesheet was shown without a word")
    }

    @Test func aStylesheetOpenedFirstOnABrokenPageIsPausedNotUnused() async throws {
        let (session, preview) = try await preview()
        let opened = try #require(session.text(of: Self.chapter))
        session.type(opened.replacing("<body>", with: "<body><p>Bad</b>"), in: Self.chapter)
        preview.show(Fixture.style)
        await preview.refresh()
        #expect(preview.pause?.page == Self.chapter)
        #expect(!preview.stylesheetIsUnused, "A file that uses the stylesheet was said not to")
    }

    @Test func aStylesheetKeepsThePageShownLastWhenItUsesIt() async throws {
        let (session, preview) = try await preview()
        preview.show(Fixture.nav)
        await preview.refresh()
        preview.show(Fixture.style)
        await preview.refresh()
        #expect(preview.page == Fixture.nav, "The page shown last, which uses the stylesheet, went")

        // Once the nav document no longer uses it, the first reading-order file that does shows it.
        let nav = try #require(session.text(of: Fixture.nav))
        session.type(nav.replacing(#"<link rel="stylesheet" href="style.css" type="text/css"/>"#, with: ""), in: Fixture.nav)
        session.commitTyping()
        preview.show(Fixture.nav)
        await preview.refresh()
        preview.show(Fixture.style)
        await preview.refresh()
        #expect(preview.page == Self.chapter)

        preview.show(Fixture.package)
        await preview.refresh()
        #expect(preview.page == Self.chapter, "The package document was shown")
    }

    @Test func aPageThatRefreshesItselfStays() async throws {
        let (_, preview) = try await preview("""
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml">
            <head><title>R</title><meta http-equiv="refresh" content="0"/></head>
            <body><p id="p">x</p></body>
            </html>
            """)
        preview.show(Self.chapter)
        await preview.refresh()
        _ = try await evaluate(preview, "window.tsuzuriMark = 1; return null")
        try await Task.sleep(for: .seconds(2))
        #expect(try await evaluate(preview, "return window.tsuzuriMark ?? null") as? Int == 1, "The page loaded again")
    }

    @Test func aLinkToAnAnchorMovesWithinThePage() async throws {
        let (_, preview) = try await preview(Self.longPage().replacing("<body>", with: ##"<body><a id="go" href="#p150">Go</a>"##))
        preview.show(Self.chapter)
        await preview.refresh()
        _ = try await evaluate(preview, "window.tsuzuriMark = 1; document.getElementById('go').click(); return null")
        try await Task.sleep(for: .seconds(1))
        #expect(try await evaluate(preview, "return window.tsuzuriMark ?? null") as? Int == 1, "The page loaded again")
        let top = try await evaluate(preview, "return document.getElementById('p150').getBoundingClientRect().top") as? Double
        #expect(abs(try #require(top)) < 1, "The anchor isn't at the top: \(top ?? .nan)")

        // A move to an anchor that reaches the navigation check, not the page's own link, is let through too.
        var anchored = try #require(URLComponents(url: preview.url(of: Self.chapter), resolvingAgainstBaseURL: false))
        anchored.fragment = "p100"
        preview.webView.load(URLRequest(url: try #require(anchored.url)))
        try await Task.sleep(for: .seconds(1))
        #expect(try await evaluate(preview, "return window.tsuzuriMark ?? null") as? Int == 1, "The page loaded again")
        let moved = try await evaluate(preview, "return document.getElementById('p100').getBoundingClientRect().top") as? Double
        #expect(abs(try #require(moved)) < 1, "The anchor isn't at the top: \(moved ?? .nan)")
    }

    // MARK: What it serves

    @Test func onlyEntriesOfTheBookAreServedAndNothingAbove() async throws {
        let (_, preview) = try await preview()
        let chapter = preview.url(of: Self.chapter)
        #expect(preview.resource(at: chapter)?.mediaType == "application/xhtml+xml")
        #expect(preview.resource(at: preview.url(of: Fixture.style))?.mediaType == "text/css")

        let root = chapter.absoluteString.replacing(Self.chapter, with: "")
        for path in ["OEBPS/../OEBPS/chapter.xhtml", "OEBPS/%2E%2E/OEBPS/chapter.xhtml", "OEBPS/./chapter.xhtml",
                     "OEBPS//chapter.xhtml", "META-INF/container.xml", "mimetype", "OEBPS/missing.xhtml", "../../etc/passwd"] {
            let url = try #require(URL(string: root + path))
            #expect(preview.resource(at: url) == nil, "\(path) was served")
        }
        let otherBook = try #require(URL(string: chapter.absoluteString.replacing("://", with: "://other")))
        #expect(preview.resource(at: otherBook) == nil, "Another preview's file was served")
    }

    @Test func aHostileBookConnectsNowhereAndRunsNoScript() async throws {
        let listener = try ConnectionCounter()
        defer { listener.stop() }
        try await listener.checkItCounts()
        let remote = "http://127.0.0.1:\(listener.port)"
        let page = """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml">
            <head><title>Hostile</title>
            <meta http-equiv="refresh" content="0;url=\(remote)/refresh"/>
            <link rel="stylesheet" href="\(remote)/remote.css" type="text/css"/>
            <link rel="stylesheet" href="style.css" type="text/css"/>
            <style>@import url("\(remote)/import.css"); body { background-image: url("\(remote)/background.png"); }</style>
            <script>document.title = 'ran'; fetch('\(remote)/fetch');</script>
            </head>
            <body onload="document.title = 'ran onload'">
            <img src="\(remote)/image.png" alt="remote"/>
            <iframe src="\(remote)/frame.html"></iframe>
            <object data="\(remote)/object.svg"></object>
            <a id="link" href="\(remote)/link">Link</a>
            <form action="\(remote)/form" method="get"><button id="send" type="submit">Send</button></form>
            </body>
            </html>
            """
        let (_, preview) = try await preview(page)
        preview.show(Self.chapter)
        await preview.refresh()
        // A link or a form leaving the page is the reader's doing, not the book's, and it goes nowhere either.
        _ = try await evaluate(preview, "document.getElementById('link').click(); document.getElementById('send').click(); return null")
        try await Task.sleep(for: .seconds(2))

        #expect(listener.connections == 0, "The preview connected out: \(listener.requests)")
        #expect(try await evaluate(preview, "return document.title") as? String == "Hostile", "The book's script ran")
        #expect(preview.webView.url == preview.url(of: Self.chapter), "The preview left the page")
    }
}

/// A listener on 127.0.0.1 that counts the connections made to it.
final class ConnectionCounter: Sendable {
    private final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        private var asked: [String] = []
        var current: Int { lock.withLock { value } }
        var requests: [String] { lock.withLock { asked } }
        func add() { lock.withLock { value += 1 } }
        func heard(_ request: String) { lock.withLock { asked.append(request) } }
        func reset() { lock.withLock { value = 0; asked = [] } }
    }

    private let listener: NWListener
    private let count = Count()
    var connections: Int { count.current }
    /// The first line of what each connection sent, as far as it came.
    var requests: [String] { count.requests }
    let port: UInt16

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.newConnectionHandler = { [count] connection in
            count.add()
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 512) { data, _, _, _ in
                count.heard(data.map { String(decoding: $0, as: UTF8.self).components(separatedBy: "\r\n")[0] } ?? "")
                connection.cancel()
            }
        }
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: .global())
        _ = ready.wait(timeout: .now() + 10)
        port = listener.port?.rawValue ?? 0
    }

    /// A connection made on purpose is counted, so a count of none means none was made. The count then starts over.
    func checkItCounts() async throws {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: .global())
        for _ in 0..<100 where connections == 0 { try await Task.sleep(for: .milliseconds(50)) }
        connection.cancel()
        #expect(connections == 1, "The listener counts nothing")
        count.reset()
    }

    func stop() { listener.cancel() }
}
