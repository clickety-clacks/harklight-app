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
    /// does; push registration works only there. A leg's simulator is new, so it starts empty.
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
              server: String? = nil, allowNotifications: Bool = false) throws -> String? {
        submitInvitation(invitation)
        return try approveJoin(driver: driver, deviceName: deviceName, person: person,
                               server: server, allowNotifications: allowNotifications)
    }

    func submitInvitation(_ invitation: String) {
        let invitationEntry = app.buttons["Sign in with an invite"]
        XCTAssertTrue(invitationEntry.waitForExistence(timeout: 30), "Sign in offers the invitation route")
        tapScrolling(invitationEntry)
        let field = app.secureTextFields["Invitation link"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "The invitation route shows the full-link field")
        field.tap()
        field.typeText(invitation)
        let check = app.buttons["sign-in-invitation-continue"]
        XCTAssertEqual(check.label, "Check invitation")
        tapScrolling(check)
    }

    @discardableResult
    func approveJoin(driver: E2EDriver, deviceName: String, person: String? = nil,
                     server: String? = nil, allowNotifications: Bool = false) throws -> String? {
        let code = submitJoin(deviceName: deviceName)
        let device = try driver.approve(code: code, person: person, server: server)
        try waitForInbox(within: 180, allowNotifications: allowNotifications)
        return device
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

    /// Steps through first-run screens (Continue, Not now, Check again) until
    /// the Inbox is shown.
    /// With `allowNotifications`, turns notifications on and allows them
    /// when the system asks.
    func waitForInbox(within seconds: TimeInterval = 90, allowNotifications: Bool = false) throws {
        let deadline = Date().addingTimeInterval(seconds)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let labels = allowNotifications ? ["Continue", "Turn on notifications", "Not now", "Check again"]
            : ["Continue", "Not now", "Check again"]
        while !inboxReady.exists && Date() < deadline {
            let allow = springboard.buttons["Allow"]
            if allowNotifications, allow.exists { allow.tap() }
            if app.staticTexts["Waiting for approval"].exists {
                // The top-bar Not now belongs to the already connected account.
                // Finish the approved join before considering notification controls.
                let check = app.buttons["Check again"]
                if reveal(check, timeout: 5) { tapScrolling(check) }
            } else {
                tapFirstShown(labels)
            }
            if inboxReady.waitForExistence(timeout: 3) { break }
        }
        guard inboxReady.exists else {
            attachScreen("inbox-not-reached")
            throw E2EUIError("the Inbox did not appear")
        }
        // Notification permission is asked by the system; answer it if shown.
        let answer = springboard.buttons[allowNotifications ? "Allow" : "Don’t Allow"]
        if answer.exists { answer.tap() }
    }

    /// The inbox row for a message title, found through Search so a full inbox
    /// never hides it.
    /// With `pull` false it only waits, so the app must bring the row by itself.
    func row(titled title: String, tab: String = "Inbox", timeout: TimeInterval = E2EApp.timeout,
             pull: Bool = true) -> XCUIElement? {
        goBack()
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
            if pull {  // pull to refresh, as a person would
                let list = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.scrollViews.firstMatch
                if list.exists { list.swipeDown() }
            }
            _ = row.waitForExistence(timeout: 3)
        }
        return nil
    }

    func goBack() {
        // A message opened from a list inside the Inbox (the FYI digest, a
        // linked message) is more than one step deep; step back to the top.
        let back = app.buttons.matching(identifier: "BackButton").firstMatch
        var steps = 0
        // While a sheet is closing, Back can exist with no frame yet; asking whether it
        // is hittable then fails the test, so ask only once it is on screen.
        func onScreen() -> Bool {
            let frame = back.frame
            return !frame.isEmpty && !frame.isInfinite && app.frame.intersects(frame)
        }
        while steps < 4, back.waitForExistence(timeout: 1) {
            let deadline = Date().addingTimeInterval(5)
            while !onScreen(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
            guard onScreen(), back.isHittable else { break }
            back.tap()
            steps += 1
        }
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

    func attachScreen(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        XCTContext.runActivity(named: name) { $0.add(attachment) }
    }
}
