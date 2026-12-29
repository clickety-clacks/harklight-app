import XCTest

/// A message with `html` shows that page inline in place of its body text,
/// kept off the network, with links opening in the browser, and follows a
/// revision that changes or clears it.
@MainActor
final class MessageHTMLUITests: XCTestCase {
    private static let bodyText = "Plain body fallback"
    private static let page = """
    <!doctype html><html><head><style>
      body { font: -apple-system-body; margin: 0; }
      .card { border-radius: 12px; padding: 12px; background: #e8f0fe; color: #123; }
      @media (prefers-color-scheme: dark) { .card { background: #1c2b45; color: #e8f0fe; } }
    </style></head><body>
      <div class="card"><h2>Inline heading</h2>
        <p>Rendered from the message's HTML.</p>
        <p><a href="https://example.com/html-link">Open site</a></p>
        <p><a href="harklight://open/item">App link</a></p>
        <button onclick="add()">Add row</button>
        <p id="network">network: checking</p>
        <p id="peer">peer: checking</p>
        <ul id="rows"></ul>
      </div>
      <div style="height: 24px">
        <p>This wrapper has a fixed height, and its words wrap onto more lines than fit, so they overflow
           below it on a narrow screen. The web view must still be tall enough to show all of them.</p>
        <p>Overflow end</p>
      </div>
      <script>
        function add() {
          for (let i = 0; i < 6; i++) {
            const li = document.createElement('li'); li.textContent = 'Row added ' + i;
            document.getElementById('rows').appendChild(li);
          }
        }
        document.getElementById('peer').textContent =
          typeof RTCPeerConnection === 'undefined' && typeof webkitRTCPeerConnection === 'undefined'
            ? 'peer: absent' : 'peer: present';
        // An opaque request resolves once it reaches the network; only a
        // blocked load rejects.
        fetch('https://example.com/probe', { mode: 'no-cors' }).then(
          () => { document.getElementById('network').textContent = 'network: open'; },
          () => { document.getElementById('network').textContent = 'network: blocked'; });
      </script>
    </body></html>
    """

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    func testRequestShowsHTMLInPlaceOfBody() { checkPage(on: "request") }
    func testFYIShowsHTMLInPlaceOfBody() { checkPage(on: "fyi") }
    func testProgressShowsHTMLInPlaceOfBody() { checkPage(on: "progress") }
    func testEarlierVersionShowsItsHTML() { checkPage(on: "history", interacts: false) }

    /// HTML replaces only the body text: the message's files still show as cards.
    func testRequestKeepsItsAttachmentsBelowTheHTML() { checkAttachments(on: "request") }
    func testProgressKeepsItsAttachmentsBelowTheHTML() { checkAttachments(on: "progress") }

    func testRevisionReplacesTheHTML() {
        let app = launch(surface: "request", revised: "<h2>Revised heading</h2>")
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Inline heading"].waitForExistence(timeout: 15), app.debugDescription)
        app.buttons["message-html-revise"].tap()
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Revised heading"].waitForExistence(timeout: 15),
                      app.debugDescription)
        XCTAssertFalse(app.webViews.firstMatch.staticTexts["Inline heading"].exists)
        // The shorter, doctype-free page settles at its own height rather
        // than keeping the taller page's frame.
        let heading = app.webViews.firstMatch.staticTexts["Revised heading"]
        let fits = { () -> Bool in
            let frame = app.webViews.firstMatch.frame
            return frame.height < 200 && heading.frame.maxY <= frame.maxY + 1
        }
        XCTAssertTrue(wait(10, until: fits), "revised page height \(app.webViews.firstMatch.frame)")
        let settled = app.webViews.firstMatch.frame.height
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(app.webViews.firstMatch.frame.height, settled, accuracy: 1, "revised page keeps growing")
        capture("revised-html-request")
    }

    /// Content a range can't see (a generated banner) and a negative trailing
    /// margin both stay inside the view.
    func testGeneratedContentAndNegativeMarginsStayVisible() {
        let page = """
        <!doctype html><html><head><style>
          body { margin: 0; }
          body::before { content: ''; display: block; height: 120px; background: #e8f0fe; }
          p { margin: 0 0 -20px; }
        </style></head><body><p>Banner end</p></body></html>
        """
        let app = launch(surface: "request", revised: page)
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Inline heading"].waitForExistence(timeout: 15),
                      app.debugDescription)
        app.buttons["message-html-revise"].tap()
        let end = app.webViews.firstMatch.staticTexts["Banner end"]
        XCTAssertTrue(end.waitForExistence(timeout: 15), app.debugDescription)
        let fits = { () -> Bool in
            let frame = app.webViews.firstMatch.frame
            return frame.height >= 120 && frame.height < 260 && end.frame.maxY <= frame.maxY + 1
        }
        XCTAssertTrue(wait(10, until: fits), "generated page \(app.webViews.firstMatch.frame) end \(end.frame)")
        capture("generated-content-html-request")
    }

    func testRevisionThatClearsHTMLShowsTheBody() {
        let app = launch(surface: "request", revised: nil)
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Inline heading"].waitForExistence(timeout: 15),
                      app.debugDescription)
        XCTAssertFalse(app.staticTexts[Self.bodyText].exists)
        app.buttons["message-html-revise"].tap()
        XCTAssertTrue(wait(15) { !app.webViews.firstMatch.exists }, app.debugDescription)
        XCTAssertTrue(app.textViews.containing(NSPredicate(format: "value CONTAINS %@", Self.bodyText)).firstMatch.exists
                      || app.staticTexts[Self.bodyText].exists, app.debugDescription)
        capture("cleared-html-request")
    }

    private func checkAttachments(on surface: String) {
        let app = launch(surface: surface, revised: nil, files: true)
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Inline heading"].waitForExistence(timeout: 15), app.debugDescription)
        for id in ["file-doc", "file-image"] {
            let card = app.descendants(matching: .any)["inline-file-\(id)"].firstMatch
            for _ in 0..<4 where !card.exists { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(card.waitForExistence(timeout: 10), "\(surface): no card for \(id)")
            XCTAssertGreaterThanOrEqual(card.frame.minY, web.frame.maxY - 1, "\(surface): \(id) is not below the HTML")
        }
        XCTAssertFalse(app.staticTexts[Self.bodyText].exists, "\(surface): the body text shows beside the HTML")
        capture("html-\(surface)-with-attachments")
    }

    private func checkPage(on surface: String, interacts: Bool = true) {
        let app = launch(surface: surface, revised: nil)
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Inline heading"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.staticTexts[Self.bodyText].exists, "\(surface): the body text shows beside the HTML")
        XCTAssertTrue(web.staticTexts["network: blocked"].waitForExistence(timeout: 10),
                      "\(surface): the page reached the network")
        XCTAssertTrue(web.staticTexts["peer: absent"].exists, "\(surface): the page can open peer connections")
        // Text overflowing a fixed-height wrapper still lies inside the view.
        let end = web.staticTexts["Overflow end"]
        XCTAssertTrue(end.exists, surface)
        XCTAssertLessThanOrEqual(end.frame.maxY, web.frame.maxY + 1, "\(surface): overflowing text is cut off")
        capture("html-\(surface)-light")
        if interacts { checkInteraction(app, web: web, surface: surface) }
        app.terminate()

        let dark = launch(surface: surface, revised: nil, dark: true)
        XCTAssertTrue(dark.webViews.firstMatch.staticTexts["Inline heading"].waitForExistence(timeout: 15),
                      dark.debugDescription)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        capture("html-\(surface)-dark")
    }

    private func checkInteraction(_ app: XCUIApplication, web: XCUIElement, surface: String) {
        // The page's script runs, and the web view grows with the page.
        let before = web.frame.height
        web.buttons["Add row"].tap()
        // VoiceOver reads list items with their bullet.
        XCTAssertTrue(web.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Row added 5"))
            .firstMatch.waitForExistence(timeout: 5), surface)
        XCTAssertTrue(wait(5) { app.webViews.firstMatch.frame.height > before + 40 },
                      "\(surface): the web view stayed \(before) tall")

        // A tapped link opens in the browser, and the message stays.
        let link = web.links["Open site"]
        for _ in 0..<4 where !link.isHittable { app.swipeUp(velocity: .slow) }
        link.tap()
        XCTAssertTrue(wait(5) { opened(app) == ["https://example.com/html-link"] },
                      "\(surface): opened \(opened(app))")
        // A link to an app scheme is not handed to the system.
        let appLink = web.links["App link"]
        for _ in 0..<4 where !appLink.isHittable { app.swipeUp(velocity: .slow) }
        appLink.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertEqual(opened(app), ["https://example.com/html-link"], "\(surface): an app link was opened")
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Inline heading"].exists, surface)
        capture("html-\(surface)-after-script-and-link")
    }

    private func opened(_ app: XCUIApplication) -> [String] {
        let value = app.staticTexts["message-links-opened"].value as? String ?? ""
        return value.split(separator: "\n").map(String.init)
    }

    private func launch(surface: String, revised: String?, dark: Bool = false, files: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--message-links",
                               dark ? "--harklight-test-chat-status-dark" : "--harklight-test-chat-status-light"]
        app.launchEnvironment["MESSAGE_LINKS_SURFACE"] = surface
        app.launchEnvironment["MESSAGE_LINKS_TEXTS"] = String(
            decoding: try! JSONEncoder().encode([Self.bodyText]), as: UTF8.self)
        app.launchEnvironment["MESSAGE_HTML"] = Self.page
        if let revised { app.launchEnvironment["MESSAGE_HTML_REVISED"] = revised }
        if files { app.launchEnvironment["MESSAGE_FILES_ENABLED"] = "true" }
        app.launch()
        return app
    }

    private func wait(_ timeout: TimeInterval = 5, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return true
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
