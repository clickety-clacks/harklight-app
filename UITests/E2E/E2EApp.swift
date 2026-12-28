import Foundation
import XCTest

/// The real app on this simulator, signed in to the stack's Server through the
/// same screens a person uses. Each journey gets its own sign-in namespace
/// (a DEBUG-only seam that keeps this run's enrollment apart from any other),
/// so journeys never share an account on the device.
@MainActor
struct E2EApp {
    let app: XCUIApplication
    let namespace: String
    static let timeout: TimeInterval = 45

    /// `ownSignInStore: false` uses the app's default account store, as an installed app
    /// does; push registration works only there. Each journey's keychain is cleared, so it starts empty.
    init(namespace: String? = nil, extraArguments: [String] = [], ownSignInStore: Bool = true) {
        self.namespace = namespace ?? "Harklight.e2e." + UUID().uuidString
        app = XCUIApplication()
        app.launchArguments = (ownSignInStore ? ["--harklight-test-real-sign-in"] : []) + extraArguments
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_NAMESPACE"] = self.namespace
    }

    var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    func launch(arguments: [String] = []) {
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments += arguments
        app.launch()
    }

    /// The Inbox is on screen (the iPad split view has no Settings button there; both have Sort).
    var inboxReady: XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier IN %@", ["inbox-settings", "inbox-sort"])).firstMatch
    }

    /// Join by invitation: paste it, check it, name this device, Join, and
    /// let the owner approve the exact code the app shows.
    /// Returns the device id the owner approved.
    @discardableResult
    func join(driver: E2EDriver, invitation: String, deviceName: String, person: String? = nil,
              server: String? = nil, allowNotifications: Bool = false, previousBuild: Bool = false,
              keepsAccountNameOpen: Bool = false) throws -> String? {
        submitInvitation(invitation, previousBuild: previousBuild)
        return try approveJoin(driver: driver, deviceName: deviceName, person: person,
                               server: server, allowNotifications: allowNotifications,
                               keepsAccountNameOpen: keepsAccountNameOpen)
    }

    func submitInvitation(_ invitation: String, previousBuild: Bool = false) {
        let labels = ["Sign in with an invite", "Use an invitation"]
        let invitationEntry = app.buttons.matching(NSPredicate(format: "label IN %@", labels)).firstMatch
        XCTAssertTrue(invitationEntry.waitForExistence(timeout: 30), "Sign in offers the invitation route")
        // UP-03 may start on a release that used the invitation disclosure.
        let legacy = invitationEntry.label == "Use an invitation"
        let field = app.secureTextFields[legacy ? "Full invitation" : "Invitation link"]
        if !field.exists { tapScrolling(invitationEntry) }
        XCTAssertTrue(field.waitForExistence(timeout: 10), "The invitation route shows the full-link field")
        field.tap()
        field.typeText(invitation)
        let check = app.buttons[legacy ? "Check invitation" : "sign-in-invitation-continue"]
        if previousBuild {
            XCTAssertTrue(["Check invitation", "Continue"].contains(check.label), "the previous build offers the invitation action")
        } else {
            XCTAssertEqual(check.label, "Check invitation")
        }
        tapScrolling(check)
    }

    @discardableResult
    func approveJoin(driver: E2EDriver, deviceName: String, person: String? = nil,
                     server: String? = nil, allowNotifications: Bool = false,
                     keepsAccountNameOpen: Bool = false) throws -> String? {
        let code = submitJoin(deviceName: deviceName)
        let device = try driver.approve(code: code, person: person, server: server)
        try waitForInbox(within: 180, allowNotifications: allowNotifications,
                         keepsAccountNameOpen: keepsAccountNameOpen)
        return device
    }

    /// The default name the app offers for an account signed in with `email`:
    /// the mailbox name at a personal mail provider, else the organisation
    /// from the domain.
    static func defaultAccountName(email: String) -> String {
        let personal: Set<String> = [
            "gmail.com", "googlemail.com", "icloud.com", "me.com", "mac.com", "outlook.com", "hotmail.com",
            "live.com", "msn.com", "yahoo.com", "aol.com", "proton.me", "protonmail.com", "fastmail.com",
            "gmx.com", "hey.com"
        ]
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        let domain = parts.last.map { $0.lowercased() } ?? ""
        if personal.contains(domain) { return parts.dropLast().joined(separator: "@") }
        var labels = domain.split(separator: ".").map(String.init)
        let countryDomain = labels.count > 2 && labels.last?.count == 2
        if labels.count > 1 { labels.removeLast() }
        if countryDomain, ["co", "com", "org", "net", "ac", "gov", "edu", "or", "ne"].contains(labels.last!) {
            labels.removeLast()
        }
        let organisation = labels.last ?? ""
        return organisation.prefix(1).uppercased() + organisation.dropFirst()
    }

    /// The name field an added account opens with.
    var accountNameField: XCUIElement { app.textFields["account-name"] }

    /// Checks the default name offered for an added account, optionally
    /// replaces it, and saves it.
    @discardableResult
    func nameAccount(expecting expected: String? = nil, renameTo name: String? = nil,
                     screenshot: String? = nil) -> String {
        let field = accountNameField
        XCTAssertTrue(field.waitForExistence(timeout: Self.timeout), "an added account offers a name")
        XCTAssertTrue(app.staticTexts["Name this account"].exists, "the name sheet says what it is for")
        if let expected {
            XCTAssertEqual(field.value as? String, expected, "the default name follows the account's email or server")
        }
        if let screenshot { attachScreen(screenshot) }
        let offered = field.value as? String ?? ""
        XCTAssertFalse(offered.isEmpty, "the name field starts with a default")
        if let name {
            replaceText(in: field, with: name)
        }
        app.buttons["account-name-save"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), "saving the name closes the sheet")
        return name ?? offered
    }

    func replaceText(in field: XCUIElement, with text: String) {
        field.tap()
        let previous = field.value as? String ?? ""
        if !previous.isEmpty, previous != field.placeholderValue {
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
        }
        field.typeText(text)
    }

    func submitJoin(deviceName: String) -> String {
        submitJoinRequest(deviceName: deviceName).code
    }

    func submitJoinRequest(deviceName: String) -> (code: String, deviceLabel: String) {
        let join = app.buttons["Join"]
        XCTAssertTrue(join.waitForExistence(timeout: Self.timeout), "the invitation reaches Join")
        let name = app.textFields["This device's name"]
        var submittedLabel = deviceName
        if name.waitForExistence(timeout: 5) {
            tapScrolling(name)
            name.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap()
            let previous = name.value as? String ?? ""
            if !previous.isEmpty, previous != name.placeholderValue {
                name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
            }
            name.typeText(deviceName)
            submittedLabel = (name.value as? String ?? deviceName).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        tapScrolling(join)
        XCTAssertTrue(app.staticTexts["Waiting for approval"].waitForExistence(timeout: Self.timeout),
                      "the app waits for the owner")
        let code = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Approval code ")).firstMatch
        XCTAssertTrue(code.waitForExistence(timeout: Self.timeout), "the app shows its approval code")
        let approvalCode = String(code.label.dropFirst("Approval code ".count)).filter { !$0.isWhitespace }
        return (approvalCode, submittedLabel)
    }

    /// Sign in through the real Hosted email flow and read its synthetic mailbox.
    func signInWithHostedEmail() async throws {
        struct Mail: Decodable {
            let id: String
            let to: [String]
            let subject: String
            let text: String
        }
        let environment = ProcessInfo.processInfo.environment
        let origin = try XCTUnwrap(environment["HARKLIGHT_HOSTED_FIXTURE_ORIGIN"])
        let address = try XCTUnwrap(environment["HARKLIGHT_HOSTED_FIXTURE_EMAIL"])
        let mailURL = try XCTUnwrap(environment["HARKLIGHT_HOSTED_FIXTURE_MAIL"].flatMap(URL.init(string:)))
        func mailbox() async throws -> [Mail] {
            let (data, response) = try await URLSession.shared.data(from: mailURL.appending(path: "messages"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, "the synthetic mailbox responds")
            return try JSONDecoder().decode([Mail].self, from: data)
        }

        let priorMail = Set(try await mailbox().map(\.id))
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ORIGIN"] = origin
        launch()
        let email = app.textFields["sign-in-email"]
        XCTAssertTrue(email.waitForExistence(timeout: 30), "the Welcome screen offers email sign-in")
        email.tap()
        email.typeText(address)
        app.buttons["Email me a code"].tap()
        let field = app.secureTextFields["sign-in-code"]
        XCTAssertTrue(field.waitForExistence(timeout: Self.timeout), "Hosted asks for the emailed code")

        let deadline = ContinuousClock.now + .seconds(30)
        var code: String?
        repeat {
            let message = try await mailbox().last {
                !priorMail.contains($0.id) && $0.to.contains(address) && $0.subject == "Your Harklight sign-in code"
            }
            code = message?.text.split(whereSeparator: \.isNewline).first.map(String.init)
            if code == nil { try await Task.sleep(for: .milliseconds(400)) }
        } while code == nil && ContinuousClock.now < deadline
        let delivered = try XCTUnwrap(code, "Hosted delivers the code to the fixture mailbox")
        field.tap()
        field.typeText(delivered)
        app.buttons["Sign in"].tap()
        if let account = environment["HARKLIGHT_HOSTED_FIXTURE_ACCOUNT"] {
            let picker = app.buttons[account]
            XCTAssertTrue(picker.waitForExistence(timeout: Self.timeout), "Hosted offers the fixture account")
            picker.tap()
        }
        try waitForInbox(within: 180, keepsAccountNameOpen: true)
        nameAccount(expecting: Self.defaultAccountName(email: address), screenshot: "Hosted account name default")
        try waitForInbox()
    }

    /// The signed-out Welcome screen: it offers Sign in and an invitation.
    var welcome: XCUIElement { app.buttons["Sign in with an invite"] }

    /// Steps through first-run screens (Continue, Not now, Check again) until
    /// the Inbox is shown.
    /// With `allowNotifications`, turns notifications on and allows them
    /// when the system asks.
    func waitForInbox(within seconds: TimeInterval = 90, allowNotifications: Bool = false,
                      keepsAccountNameOpen: Bool = false) throws {
        let deadline = Date().addingTimeInterval(seconds)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let labels = allowNotifications ? ["Continue", "Turn on notifications", "Not now", "Check again"]
            : ["Continue", "Not now", "Check again"]
        // An added account offers its name over the Inbox first.
        while !inboxReady.exists && !accountNameField.exists && Date() < deadline {
            let allow = springboard.buttons["Allow"]
            if allowNotifications, allow.exists { allow.tap() }
            if app.staticTexts["Waiting for approval"].exists {
                // The top-bar Not now belongs to the already connected account.
                // Finish the approved join before considering notification controls.
                // The approval may arrive while this screen is being queried.
                tapFirstShown(["Check again"])
            } else if app.navigationBars["Notifications"].exists {
                // Resolve the page control at tap time: an earlier snapshot's
                // coordinate can move while XCTest waits for this page to idle.
                // The navigation bar's identically named button goes back.
                let label = allowNotifications ? "Turn on notifications" : "Not now"
                let action = app.scrollViews.buttons[label].firstMatch
                if action.exists { action.tap() }
            } else {
                tapFirstShown(labels)
            }
            if inboxReady.waitForExistence(timeout: 3) || accountNameField.exists { break }
        }
        if accountNameField.exists {
            if keepsAccountNameOpen { return }
            nameAccount()
        }
        guard inboxReady.waitForExistence(timeout: 10) else {
            attachScreen("inbox-not-reached")
            throw E2EUIError("the Inbox did not appear")
        }
        // Notification permission is asked by the system; answer it if shown.
        let answer = springboard.buttons[allowNotifications ? "Allow" : "Don’t Allow"]
        if answer.exists { answer.tap() }
        // The name sheet can follow the Inbox by a moment; keep the default
        // unless the journey checks it.
        if accountNameField.waitForExistence(timeout: 2), !keepsAccountNameOpen {
            nameAccount()
        }
    }

    /// The inbox row for a message title. The list builds only the rows on
    /// screen, so after each pull the iPhone list also scrolls once toward older rows.
    /// With `pull` false it only waits, so the app must bring the row by itself.
    func row(titled title: String, tab: String = "Inbox", timeout: TimeInterval = E2EApp.timeout,
             pull: Bool = true) -> XCUIElement? {
        goBack()
        // With a message open, the iPad split can hide the Inbox behind Show Sidebar.
        if app.buttons["Show Sidebar"].exists { revealInboxIfHidden(in: app) }
        leaveWorkspaceSearch(in: app)
        let target = workspaceTab(tab, in: app)
        if target.waitForExistence(timeout: 10), !target.isSelected { target.tap() }
        let query = app.descendants(matching: .any).matching(
            // FYIs are gathered in the FYI digest; it names each one it holds.
            NSPredicate(format: "(identifier BEGINSWITH %@ OR identifier BEGINSWITH %@ OR identifier IN %@) AND label CONTAINS %@",
                        "request-row-", "progress-row-", ["inbox-fyi", "replied-fyi"], title))
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let row = query.firstMatch
            if row.exists { return row }
            let list = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.scrollViews.firstMatch
            if pull, list.exists { list.swipeDown() }  // pull to refresh, as a person would
            if row.waitForExistence(timeout: 3) { return row }
            // On iPhone an older row can sit below the screen. The iPad split
            // has no collection view; its first scroll view can be the open message.
            let rows = app.collectionViews.firstMatch
            if pull, rows.exists {
                rows.swipeUp()
                if row.waitForExistence(timeout: 1) { return row }
            }
        }
        return nil
    }

    /// Open the digest by its control identifier, then locate the exact FYI.
    /// The generated digest summary can omit words from the message title.
    func fyiRow(_ sent: E2EUIAgent.Sent, tab: String = "Inbox") -> XCUIElement {
        goBack()
        let target = workspaceTab(tab, in: app)
        XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription)
        if !target.isSelected { target.tap() }

        let digest = app.buttons[tab == "Replied" ? "replied-fyi" : "inbox-fyi"]
        XCTAssertTrue(digest.waitForExistence(timeout: E2EApp.timeout), app.debugDescription)
        tapScrolling(digest)

        let row = app.collectionViews["fyi-list"].descendants(matching: .any)
            .matching(identifier: "fyi-row-\(sent.itemID)")
            .matching(NSPredicate(format: "label CONTAINS %@", sent.title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: E2EApp.timeout), "the FYI list shows \(sent.title)")
        return row
    }

    /// Opens a message by title and waits for its detail.
    func open(titled title: String, tab: String = "Inbox") throws {
        guard let row = row(titled: title, tab: tab) else {
            attachScreen("row-missing")
            throw E2EUIError("no row titled \(title) in \(tab)")
        }
        let throughDigest = ["inbox-fyi", "replied-fyi"].contains(row.identifier)
        tapScrolling(row)
        if throughDigest {
            // The digest lists its FYIs; open the one with this title.
            // If the digest's list has not opened, tap the digest again while it still shows.
            // A person whose tap did nothing would tap again too; each extra tap is recorded
            // in the evidence (`digest-tap-again`) so a recurrence can be seen and looked into.
            let inner = app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "fyi-row-", title)).firstMatch
            let deadline = Date().addingTimeInterval(30)
            while !inner.waitForExistence(timeout: 5), Date() < deadline, row.exists, row.isHittable {
                attachScreen("digest-tap-again: the FYI digest did not open on a tap")
                tapScrolling(row)
            }
            if inner.waitForExistence(timeout: 5) { tapScrolling(inner) }
        }
        guard app.scrollViews["message-card-scroll"].waitForExistence(timeout: 15) else {
            attachScreen("detail-missing")
            throw E2EUIError("the message detail did not open")
        }
    }

    /// Back from a message, if one is open. The message's toolbar can be going
    /// away as this runs (the app closes a message once it is answered), so
    /// only a Back control that is still there is used.
    /// Closes an open Chat as a person does: its close button, the sheet's
    /// grabber on iPhone, or a tap outside the popover on iPad.
    func closeChat() {
        let history = app.scrollViews["conversation-history-scroll"]
        guard history.exists else { return }
        let close = app.buttons["conversation-close"]
        let grabber = app.buttons["Sheet Grabber"]
        let outside = app.descendants(matching: .any)["PopoverDismissRegion"].firstMatch
        if close.exists, close.isHittable {
            close.tap()
        } else if grabber.exists {
            // Drag the sheet's top edge, just below the grabber, in screen
            // coordinates. On a folded Duo a drag that starts on the grabber
            // itself does not move the sheet.
            let start = grabber.frame
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: start.midX, dy: start.maxY + 6))
                .press(forDuration: 0.05,
                       thenDragTo: origin.withOffset(CGVector(dx: start.midX, dy: app.frame.height * 0.92)),
                       withVelocity: .fast, thenHoldForDuration: 0)
        } else if outside.exists {
            outside.tap()
        } else if app.popovers.firstMatch.exists {
            // The history is inset inside the popover; tapping just left of
            // history can still hit Chat. Use the largest exposed backdrop.
            let host = app.windows.containing(.scrollView, identifier: history.identifier).firstMatch
            guard host.exists else {
                XCTFail("no app window contains Chat; popover=\(app.popovers.firstMatch.frame)")
                return
            }
            let window = host.frame
            let popover = host.popovers.firstMatch.frame
            let panel = popover.intersection(window)
            let geometry = "window=\(window), popover=\(popover), intersection=\(panel)"
            func usable(_ frame: CGRect) -> Bool {
                frame.size.width.isFinite && frame.size.height.isFinite
                    && frame.size.width > 0 && frame.size.height > 0
                    && [frame.minX, frame.minY, frame.maxX, frame.maxY].allSatisfy(\.isFinite)
            }
            guard usable(window), usable(popover), usable(panel) else {
                XCTFail("invalid Chat dismissal geometry: \(geometry)")
                return
            }
            let regions = [
                CGRect(x: window.minX, y: window.minY, width: window.width, height: panel.minY - window.minY),
                CGRect(x: window.minX, y: panel.maxY, width: window.width, height: window.maxY - panel.maxY),
                CGRect(x: window.minX, y: panel.minY, width: panel.minX - window.minX, height: panel.height),
                CGRect(x: panel.maxX, y: panel.minY, width: window.maxX - panel.maxX, height: panel.height)
            ]
            // With the keyboard open, the large bottom band is keyboard,
            // not dismissal backdrop; the top band may be the status bar.
            // Use a measured side band at the panel's height in that case.
            let hasKeyboard = app.keyboards.firstMatch.exists
            let keyboards = app.keyboards.allElementsBoundByIndex.map(\.frame)
            guard (!hasKeyboard || !keyboards.isEmpty), keyboards.allSatisfy(usable) else {
                XCTFail("invalid keyboard dismissal geometry: \(geometry), keyboards=\(keyboards)")
                return
            }
            var candidates = (hasKeyboard ? Array(regions.suffix(2)) : regions).filter(usable)
            for keyboard in keyboards {
                candidates = candidates.flatMap { region -> [CGRect] in
                    let covered = region.intersection(keyboard)
                    guard usable(covered) else { return [region] }
                    return [
                        CGRect(x: region.minX, y: region.minY, width: region.width, height: covered.minY - region.minY),
                        CGRect(x: region.minX, y: covered.maxY, width: region.width, height: region.maxY - covered.maxY),
                        CGRect(x: region.minX, y: covered.minY, width: covered.minX - region.minX, height: covered.height),
                        CGRect(x: covered.maxX, y: covered.minY, width: region.maxX - covered.maxX, height: covered.height)
                    ].filter(usable)
                }
            }
            if let backdrop = candidates.max(by: { $0.width * $0.height < $1.width * $1.height }) {
                host.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: backdrop.midX - window.minX, dy: backdrop.midY - window.minY)).tap()
            } else {
                XCTFail("the Chat popover has no exposed dismissal backdrop: \(geometry), keyboards=\(keyboards)")
            }
        } else {
            // No dismiss region exposed: tap just left of the popover, over the message list.
            let frame = history.frame
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: max(20, frame.minX - 40), dy: frame.midY)).tap()
        }
        XCTAssertTrue(history.waitForNonExistence(timeout: 10), "the Chat closes")
    }

    func goBack() {
        // Back sits under an open Chat; close it first.
        closeChat()
        // A message opened from a list inside the Inbox (the FYI digest, a
        // linked message) is more than one step deep; step back to the top.
        let back = app.buttons.matching(identifier: "BackButton").firstMatch
        var steps = 0
        // Use the visible part of Back. XCTest can throw while resolving
        // the element's activation point after a Chat sheet closes.
        func visibleFrame() -> CGRect {
            let frame = back.frame
            guard !frame.isEmpty, !frame.isInfinite else { return .null }
            return app.frame.intersection(frame)
        }
        while steps < 4, back.waitForExistence(timeout: 1) {
            let deadline = Date().addingTimeInterval(5)
            var target = visibleFrame()
            while target.isEmpty, Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                target = visibleFrame()
            }
            guard !target.isEmpty else { break }
            let origin = app.frame.origin
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: target.midX - origin.x, dy: target.midY - origin.y)).tap()
            steps += 1
        }
    }

    /// Waits until a sent answer has left the message screen or shows as sent.
    func settleAfterSending() {
        let detail = app.scrollViews["message-card-scroll"]
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: detail)
        _ = XCTWaiter.wait(for: [gone], timeout: 10)
    }

    /// Taps the first of these buttons that one snapshot of the screen shows,
    /// at its place on screen. These first-run screens change by themselves,
    /// and a button that has just gone must not fail the journey.
    func tapFirstShown(_ labels: [String]) {
        guard let snapshot = try? app.snapshot() else { return }
        func frames(_ label: String, _ node: any XCUIElementSnapshot) -> [CGRect] {
            var found: [CGRect] = []
            if node.elementType == .button, node.label == label, node.isEnabled, !node.frame.isEmpty {
                found.append(node.frame)
            }
            for child in node.children { found += frames(label, child) }
            return found
        }
        // In the order given: the first label shown wins. When a label is
        // shown twice (the iPad's corner "Not now" goes back a step), the
        // one in the page, lowest on screen, is used.
        guard let frame = labels.lazy.compactMap({ frames($0, snapshot).max { $0.minY < $1.minY } }).first else { return }
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
    }

    /// Scrolls until `element` is on screen; lazily built lists only create
    /// rows as they scroll into view. True if it was found.
    func reveal(_ element: XCUIElement, timeout: TimeInterval = 30) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.waitForExistence(timeout: 1), element.isHittable { return true }
            app.swipeUp()
        }
        return element.exists
    }

    func tapScrolling(_ element: XCUIElement) {
        // On iPhone the Inbox bar floats over the list's bottom rows, which still
        // report themselves hittable; a tap there lands on the bar.
        let bar = workspaceTab("Inbox", in: app)
        func covered() -> Bool {
            bar.exists && bar.frame.minY > app.frame.midY && element.frame.midY > bar.frame.minY - 8
        }
        var tries = 0
        while element.exists && (!element.isHittable || covered()) && tries < 4 {
            app.swipeUp()
            tries += 1
        }
        element.tap()
    }

    /// The open detail shows a completed answer: the Acknowledged card, or,
    /// for Seen, no Seen control and no Seen mark at all.
    func showsCompletedSeen(acknowledges: Bool) -> Bool {
        let card = app.descendants(matching: .any)["request-seen-confirmation"].firstMatch
        if acknowledges { return card.exists && card.staticTexts["Acknowledged"].exists }
        return app.scrollViews["message-card-scroll"].exists && !card.exists &&
            !app.descendants(matching: .any)["informational-seen-status"].firstMatch.exists &&
            !app.buttons["request-seen-action"].exists && !app.buttons["request-finish-seen"].exists
    }

    func attachScreen(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        XCTContext.runActivity(named: name) { $0.add(attachment) }
    }
}

extension XCTestCase {
    /// A condition with a deadline, never a fixed sleep.
    @MainActor
    func eventually(_ what: String, timeout: TimeInterval = 45, _ probe: () throws -> Bool) throws {
        let deadline = Date().addingTimeInterval(timeout)
        var lastError: (any Error)?
        while Date() < deadline {
            do { if try probe() { return } } catch { lastError = error }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        throw E2EUIError("timed out: \(what)" + (lastError.map { " (\($0))" } ?? ""))
    }
}
