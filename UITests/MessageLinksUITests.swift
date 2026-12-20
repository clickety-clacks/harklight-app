import Network
import XCTest

/// Taps the links in messages and chats. The cases are the shared list in
/// e2e/links-in-messages.md, which the web app uses too.
@MainActor
final class MessageLinksUITests: XCTestCase {
    private struct Case {
        let name: String
        let text: String
        /// The address each link in the text must open, in order.
        let opens: [String]
        /// The shown text of each link, when it isn't the address itself.
        var shows: [String]? = nil
    }

    /// The text view that shows a request's or FYI's body.
    private static let body = "request-message-body"
    private static let id = "0123456789abcdef0123456789abcdef"
    private static let cases: [Case] = [
        .init(name: "1 http",
              text: "see http://a.b/c now",
              opens: ["http://a.b/c"]),
        .init(name: "2 https",
              text: "see https://a.b/c now",
              opens: ["https://a.b/c"]),
        .init(name: "3 query and fragment",
              text: "https://a.b/p/q?x=1&y=2#frag",
              opens: ["https://a.b/p/q?x=1&y=2#frag"]),
        .init(name: "4 percent-encoding",
              text: "https://a.b/a%20b%E2%9C%93?q=%2F",
              opens: ["https://a.b/a%20b%E2%9C%93?q=%2F"]),
        .init(name: "5 final slash",
              text: "https://a.b/c/",
              opens: ["https://a.b/c/"]),
        .init(name: "6 period",
              text: "go to https://a.b/c.",
              opens: ["https://a.b/c"]),
        .init(name: "7 comma",
              text: "https://a.b/c,",
              opens: ["https://a.b/c"]),
        .init(name: "8 semicolon",
              text: "https://a.b/c;",
              opens: ["https://a.b/c"]),
        .init(name: "9 colon",
              text: "https://a.b/c:",
              opens: ["https://a.b/c"]),
        .init(name: "10 exclamation",
              text: "https://a.b/c!",
              opens: ["https://a.b/c"]),
        .init(name: "11 question",
              text: "https://a.b/c?",
              opens: ["https://a.b/c"]),
        .init(name: "12 parenthesis",
              text: "https://a.b/c)",
              opens: ["https://a.b/c"]),
        .init(name: "13 brackets",
              text: "[https://a.b/c]",
              opens: ["https://a.b/c"]),
        .init(name: "14 double quotes",
              text: "\"https://a.b/c\"",
              opens: ["https://a.b/c"]),
        .init(name: "15 single quotes",
              text: "'https://a.b/c'",
              opens: ["https://a.b/c"]),
        .init(name: "16 angle brackets",
              text: "<https://a.b/c>",
              opens: ["https://a.b/c"]),
        .init(name: "17 several marks",
              text: "https://a.b/c.),",
              opens: ["https://a.b/c"]),
        .init(name: "18 balanced",
              text: "https://en.wikipedia.org/wiki/Foo_(bar)",
              opens: ["https://en.wikipedia.org/wiki/Foo_(bar)"]),
        .init(name: "19 balanced, period",
              text: "https://en.wikipedia.org/wiki/Foo_(bar).",
              opens: ["https://en.wikipedia.org/wiki/Foo_(bar)"]),
        .init(name: "20 extra parenthesis",
              text: "https://en.wikipedia.org/wiki/Foo_(bar))",
              opens: ["https://en.wikipedia.org/wiki/Foo_(bar)"]),
        .init(name: "21 in parentheses",
              text: "(see https://a.b/c)",
              opens: ["https://a.b/c"]),
        .init(name: "22 balanced in parentheses",
              text: "(see https://en.wikipedia.org/wiki/Foo_(bar))",
              opens: ["https://en.wikipedia.org/wiki/Foo_(bar)"]),
        .init(name: "23 two addresses",
              text: "https://a.b/x https://c.d/y",
              opens: ["https://a.b/x", "https://c.d/y"]),
        .init(name: "25 line break ends",
              text: "https://a.b/c\nnext line",
              opens: ["https://a.b/c"]),
        .init(name: "26 two lines",
              text: "https://a.b/c\nhttps://a.b/d",
              opens: ["https://a.b/c", "https://a.b/d"]),
        .init(name: "27 long, wrapped",
              text: "https://a.b/abcdefghij-0123456789_abcdefghij-0123456789_abcdefghij-0123456789_abcdefghij-0123456789_abcdefghij-0123456789_abcdefghij-0123456789_abcdefghij-0123456789_abcdefghij-0123456789_abcdefghij-0123456789_abcdefghij-0123456789_",
              opens: ["https://a.b/abcdefghij-0123456789_abcdefghij-0123456789_abcdefghij-0123456789_abcdefghij-0123456789_abcdefghij-0123456789_abcdefghij-0123456789_abcdefghij-0123456789_abcdefghij-0123456789_abcdefghij-0123456789_abcdefghij-0123456789_"]),
        .init(name: "28 unicode",
              text: "https://bücher.example/straße?q=ü",
              opens: ["https://xn--bcher-kva.example/stra%C3%9Fe?q=%C3%BC"],
              shows: ["https://bücher.example/straße?q=ü"]),
        .init(name: "29 http only",
              text: "http://",
              opens: []),
        .init(name: "30 https only",
              text: "https://",
              opens: []),
        .init(name: "31 no host",
              text: "https://. and https:///x",
              opens: []),
        .init(name: "32 capitals",
              text: "HTTPS://A.B",
              opens: ["HTTPS://A.B"]),
        .init(name: "33 mixed case",
              text: "Https://Example.COM/Path",
              opens: ["Https://Example.COM/Path"]),
        .init(name: "A1 curly quotes",
              text: "“https://a.b/c” and ‘https://a.b/d’",
              opens: ["https://a.b/c", "https://a.b/d"]),
        .init(name: "A2 own line, final slash",
              text: "Open: \nhttps://example.com/terminals/s/0123456789abcdef0123456789abcdef/",
              opens: ["https://example.com/terminals/s/0123456789abcdef0123456789abcdef/"]),
        .init(name: "A3 slash, period",
              text: "https://a.b/c/.",
              opens: ["https://a.b/c/"]),
        .init(name: "A5 bold",
              text: "**https://a.b/c/**",
              opens: ["https://a.b/c/"]),
        .init(name: "A5 code",
              text: "Run `https://a.b/c/` now",
              opens: ["https://a.b/c/"]),
        .init(name: "A5 named link",
              text: "Read [guide](https://a.b/c/) now",
              opens: ["https://a.b/c/"],
              shows: ["guide"]),
        .init(name: "A5 underscores",
              text: "See https://a.b/__init__/x now",
              opens: ["https://a.b/__init__/x"]),
        .init(name: "A5 asterisks",
              text: "See https://a.b/*d*/x now",
              opens: ["https://a.b/*d*/x"]),
    ]

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    func testRequestBodyLinksOpenTheSentAddress() { checkEveryCase(on: "request", places: 1) }
    func testFYIBodyLinksOpenTheSentAddress() { checkEveryCase(on: "fyi", places: 1) }
    /// The body, the current note and the earlier update's note.
    func testProgressLinksOpenTheSentAddress() { checkEveryCase(on: "progress", places: 3) }
    /// The person's own message and the agent's.
    func testChatLinksOpenTheSentAddress() { checkEveryCase(on: "chat", places: 2) }

    /// A message still on its way is linked like a sent one.
    func testOwnChatStillSendingHasALink() {
        let app = launch(surface: "chat", texts: ["No address here"])
        let composer = app.textViews["sample-chat-composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 10), app.debugDescription)
        composer.tap()
        composer.typeText("See https://example.com/typed/ now")
        app.buttons["sample-chat-send"].firstMatch.tap()
        let link = app.links["https://example.com/typed/"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10), app.debugDescription)
        // Taps do nothing while the sent message is still gliding into place.
        for _ in 0..<5 where opened(app).isEmpty {
            link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = wait(2) { !opened(app).isEmpty }
        }
        XCTAssertEqual(opened(app), ["https://example.com/typed/"])
    }

    /// Nothing between the tap and the browser's request changes the address:
    /// a local page server sees the final slash that was sent.
    func testTheBrowserRequestsTheFinalSlash() throws {
        let server = try PageServer()
        let path = "/terminals/s/\(Self.id)/"
        for surface in ["request", "chat"] {
            let app = launch(surface: surface, texts: ["Open: \nhttp://127.0.0.1:\(server.port)\(path)"], open: true)
            let link = app.links.firstMatch
            XCTAssertTrue(link.waitForExistence(timeout: 10), app.debugDescription)
            link.tap()
            XCTAssertTrue(wait(20) { !server.paths.isEmpty }, "The browser asked for nothing from \(surface).")
            XCTAssertEqual(server.paths.first, path, surface)
            server.reset()
            app.terminate()
        }
    }

    private func checkEveryCase(on surface: String, places: Int) {
        // Progress shows text as written, so there Markdown marks are ordinary
        // characters, as in the web app.
        let cases = surface == "progress"
            ? Self.cases.filter { !["A5 bold", "A5 code", "A5 named link"].contains($0.name) } : Self.cases
        let app = launch(surface: surface, texts: cases.map(\.text))
        for (index, example) in cases.enumerated() {
            let context = "\(surface) / \(example.name)"
            XCTAssertTrue(app.staticTexts["message-links-index"].waitForExistence(timeout: 10))
            XCTAssertTrue(wait { app.staticTexts["message-links-index"].label == "\(index)" }, context)
            XCTContext.runActivity(named: context) { _ in
                for (position, address) in example.opens.enumerated() {
                    let shown = example.shows?[position] ?? address
                    let links = app.links.matching(NSPredicate(
                        format: "label == %@ AND identifier != %@", shown, Self.body))
                    XCTAssertTrue(wait(5) { links.count == places },
                                  "\(context): \(links.count) of \(places) links show \(shown); links are "
                                  + "\(app.links.allElementsBoundByIndex.map(\.label))")
                    // A body that is nothing but an address is also a link
                    // itself, and only its own frame covers every line.
                    let body = app.links[Self.body]
                    if body.exists {
                        tapEveryLine(of: body, opens: address, context: context, in: app)
                    } else {
                        for place in 0..<links.count {
                            tapEveryLine(of: links.element(boundBy: place), opens: address, context: context, in: app)
                        }
                    }
                }
                // Nothing else became a link.
                let links = app.links.matching(NSPredicate(format: "identifier != %@", Self.body))
                XCTAssertEqual(links.count, places * example.opens.count, context)
            }
            if example.name.hasPrefix("27 ") { capture("long-link-\(surface)") }
            if index + 1 < cases.count { app.buttons["message-links-next"].tap() }
        }
    }

    private func tapEveryLine(of link: XCUIElement, opens address: String, context: String, in app: XCUIApplication) {
        let window = app.windows.firstMatch.frame
        for _ in 0..<6 where link.frame.maxY > window.maxY - 110 { app.swipeUp(velocity: .slow) }
        let frame = link.frame
        // Lines are at least 22 points high, so this taps every one of them,
        // near the start because a line can be short.
        let lines = max(1, Int((frame.height / 22).rounded()))
        for line in 0..<lines {
            // Two quick taps on selectable text select a word instead.
            if line > 0 { RunLoop.current.run(until: Date().addingTimeInterval(1)) }
            let before = opened(app).count
            link.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: 15,
                                     dy: frame.height * (CGFloat(line) + 0.5) / CGFloat(lines))).tap()
            XCTAssertTrue(wait(3) { opened(app).count > before }, "\(context): line \(line + 1) of \(lines) opened nothing")
            XCTAssertEqual(opened(app).last, address, "\(context): line \(line + 1) of \(lines)")
        }
    }

    private func opened(_ app: XCUIApplication) -> [String] {
        let value = app.staticTexts["message-links-opened"].value as? String ?? ""
        return value.split(separator: "\n").map(String.init)
    }

    private func launch(surface: String, texts: [String], open: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--message-links", "--harklight-test-chat-status-light"]
            + (open ? ["--message-links-open"] : [])
        app.launchEnvironment["MESSAGE_LINKS_SURFACE"] = surface
        app.launchEnvironment["MESSAGE_LINKS_TEXTS"] = String(
            decoding: try! JSONEncoder().encode(texts), as: UTF8.self)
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

/// Answers every page request on the simulator's own loopback address and
/// keeps the paths that were asked for.
private final class PageServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "message-links-page-server")
    private var requested: [String] = []
    let port: UInt16

    var paths: [String] { queue.sync { requested } }
    func reset() { queue.sync { requested = [] } }

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { _ in }
        let queue = queue
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 10) == .success, let port = listener.port?.rawValue else {
            throw URLError(.cannotConnectToHost)
        }
        self.port = port
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let line = String(decoding: data ?? Data(), as: UTF8.self).split(separator: "\r\n").first ?? ""
                let parts = line.split(separator: " ")
                if parts.count > 1, parts[1].hasPrefix("/terminals") { self?.requested.append(String(parts[1])) }
                let page = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 7\r\nConnection: close\r\n\r\nExample"
                connection.send(content: Data(page.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    deinit { listener.cancel() }
}


@MainActor
final class MessageFilePlacementUITests: XCTestCase {
    private func launch(surface: String, enabled: Bool, draft: Bool = false, refused: Bool = false, crlf: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--message-links", "--harklight-test-chat-status-light"]
        app.launchEnvironment["MESSAGE_LINKS_SURFACE"] = surface
        app.launchEnvironment["MESSAGE_FILES_ENABLED"] = enabled ? "true" : "false"
        app.launchEnvironment["MESSAGE_FILES_DRAFT"] = draft ? "true" : "false"
        app.launchEnvironment["MESSAGE_FILES_REFUSED"] = refused ? "true" : "false"
        let source = "Before file\n\n[Open](attachment:1)\n\nAfter file\n\n![Picture](attachment:2)\n\n[Missing readable](attachment:3)"
        let body = crlf ? source.replacingOccurrences(of: "\n", with: "\r\n") : source
        app.launchEnvironment["MESSAGE_LINKS_TEXTS"] = String(decoding: try! JSONEncoder().encode([body]), as: UTF8.self)
        app.launch()
        return app
    }

    func testMessageAndChatResolveTheirOwnOrderedFiles() {
        for surface in ["request", "chat"] {
            let app = launch(surface: surface, enabled: true)
            let first = app.buttons.matching(identifier: surface == "chat" ? "inline-file-file-image" : "inline-file-file-doc").firstMatch
            let second = app.buttons.matching(identifier: surface == "chat" ? "inline-file-file-doc" : "inline-file-file-image").firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 15))
            XCTAssertTrue(second.waitForExistence(timeout: 15))
            XCTAssertFalse(app.buttons["inline-file-inherited-form-file"].exists)
            XCTAssertLessThan(first.frame.minY, second.frame.minY)
            XCTAssertTrue(app.images.matching(identifier: "inline-image-file-image").firstMatch.waitForExistence(timeout: 15))
            XCTAssertTrue(app.descendants(matching: .any).matching(
                NSPredicate(format: "label CONTAINS %@", "Missing readable")).firstMatch.exists, app.debugDescription)
            let capture = XCTAttachment(screenshot: app.screenshot())
            capture.name = "Inline files " + surface
            capture.lifetime = .keepAlways
            add(capture)
            app.terminate()
        }
    }

    func testRefusedEditKeepsBothMessagesFilePlacements() {
        let app = launch(surface: "chat", enabled: true, refused: true)
        let edit = app.buttons["conversation-pending-edit"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 15), app.debugDescription)
        edit.tap()
        let value = app.textViews["sample-chat-composer"].value as? String ?? ""
        XCTAssertTrue(value.contains("[Guide](attachment:1)"), value)
        XCTAssertTrue(value.contains("[Photo](attachment:2)"), value)
        app.terminate()
    }

    func testRevisionLoadingFailureAndRetryKeepFileAccess() {
        let app = launch(surface: "revision", enabled: true)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "revision-files-loading").firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["Missing readable (attachment not available)"].exists)
        app.buttons["complete-revision-read"].tap()
        let retry = app.buttons["revision-files-retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["inline-file-file-doc"].exists)
        retry.tap()
        XCTAssertTrue(app.images["inline-image-file-image"].waitForExistence(timeout: 15))
        XCTAssertFalse(retry.exists)
        app.buttons["switch-revision"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "revision-files-loading").firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["inline-file-file-doc"].exists)
        XCTAssertFalse(app.buttons["inline-file-file-image"].exists)
        app.buttons["complete-next-revision-read"].tap()
        XCTAssertTrue(app.buttons["inline-file-file-doc"].waitForExistence(timeout: 15))
        app.terminate()
    }

    func testHistoryAndProgressSupportPlacementsAndLegacyFallback() {
        for surface in ["history", "progress"] {
            for enabled in [false, true] {
                let app = launch(surface: surface, enabled: enabled, crlf: true)
                if enabled {
                    XCTAssertTrue(app.buttons["inline-file-file-doc"].waitForExistence(timeout: 15), app.debugDescription)
                    XCTAssertTrue(app.images["inline-image-file-image"].waitForExistence(timeout: 15))
                } else {
                    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Before file")).firstMatch.waitForExistence(timeout: 15), app.debugDescription)
                    XCTAssertFalse(app.buttons["inline-file-file-doc"].exists)
                }
                app.terminate()
            }
        }
    }

    func testDocumentCardOpensSavedPDF() {
        let app = launch(surface: "request", enabled: true)
        let card = app.buttons["inline-file-file-doc"]
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()
        let done = app.buttons["QLOverlayDoneButtonAccessibilityIdentifier"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any).matching(
            identifier: "QLPDFViewControllerViewAccessibilityIdentifier").firstMatch.waitForExistence(timeout: 30), app.debugDescription)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Opened inline document"
        capture.lifetime = .keepAlways
        add(capture)
        done.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        app.terminate()
    }

    func testComposerPlacesRetainedFilesAndKeepsReferencesWhenRemoving() {
        let app = launch(surface: "chat", enabled: true, draft: true)
        let document = app.buttons["insert-attachment-file-doc"]
        XCTAssertTrue(document.waitForExistence(timeout: 15))
        document.tap()
        app.buttons["insert-attachment-file-image"].tap()
        let editor = app.textViews["sample-chat-composer"]
        XCTAssertTrue((editor.value as? String ?? "").contains("(attachment:2)"))
        app.buttons["Remove"].firstMatch.tap()
        let body = editor.value as? String ?? ""
        XCTAssertTrue(body.contains("Draft kept"))
        XCTAssertTrue(body.contains("[Photo.png](attachment:1)"))
        XCTAssertFalse(body.contains("(attachment:2)"))
        app.terminate()
    }

    func testAbsentCapabilityKeepsLegacyMessageAndChat() {
        for surface in ["request", "chat"] {
            let app = launch(surface: surface, enabled: false)
            let loaded = surface == "chat" ? app.textViews["sample-chat-composer"].firstMatch
                : app.descendants(matching: .any).matching(identifier: "request-message-body").firstMatch
            XCTAssertTrue(loaded.waitForExistence(timeout: 15), app.debugDescription)
            XCTAssertFalse(app.buttons.matching(identifier: "inline-file-file-doc").firstMatch.exists)
            XCTAssertFalse(app.buttons.matching(identifier: "inline-file-file-image").firstMatch.exists)
            if surface == "chat" {
                XCTAssertTrue(app.buttons.matching(identifier: "conversation-attachment-file-doc").firstMatch.exists)
            }
            app.terminate()
        }
    }
}
