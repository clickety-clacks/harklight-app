import QuartzCore
import XCTest

/// Opt-in performance journeys against a disposable Server and Agent.
@MainActor
final class AppPerformanceTests: XCTestCase {
    private let inboxCount = 500
    private let burstCount = 20
    private let chatCount = 240
    private let scrollCount = 6
    private var measurementStarted: Double?
    private let displayChannel = "co.clicketyclacks.Harklight.perf." + UUID().uuidString

    override func setUp() {
        continueAfterFailure = false
    }

    func testCalibrateDisplayProbe() throws {
        let phone = E2EApp()
        phone.app.launchEnvironment["HARKLIGHT_PERF_DISPLAY_CHANNEL"] = displayChannel
        phone.app.launchEnvironment["HARKLIGHT_PERF_DISPLAY_MODE"] = "calibration"
        defer { phone.app.terminate() }
        try receive("ended") { phone.launch() }
    }

    func testColdOpen() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("perf-cold")
        var newest = ""
        for index in 1...inboxCount {
            newest = try agent.send("request", title: "Cached message \(index)", extra: ["--reply"]).title
        }
        let phone = try join(driver)
        defer { phone.app.terminate() }
        assertInboxRow(newest, on: phone)
        try eventually("all synthetic items are in the durable Inbox cache") {
            try driver.verb(["perf-cached-items"]).json?["cached_items"] as? Int == inboxCount
        }
        try driver.stopServer()
        defer { _ = try? driver.startServer() }
        phone.app.launchEnvironment["HARKLIGHT_PERF_DISPLAY_MODE"] = "launch"

        measureJourney(on: phone.app, driver: driver) {
            phone.app.terminate()
            startJourneyMeasurement()
            phone.launch()
            assertInboxRow(newest, on: phone)
        }
    }

    func testLiveBurst() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("perf-burst")
        let phone = try join(driver)
        defer { phone.app.terminate() }
        var expectedCount = 0

        measureJourney(on: phone.app, driver: driver) {
            let batch = UUID().uuidString
            let driver = agent.driver
            let identity = agent.identity
            let sender = agent.senderID
            let failures = BurstFailures()
            let count = burstCount
            expectedCount += count
            startDisplayWindow()
            DispatchQueue.concurrentPerform(iterations: count) { index in
                do {
                    try driver.agent(identity, ["send", "--session", "new", "--sender-id", sender,
                                                "--type", "fyi", "--title", "Live \(batch) \(index)"])
                } catch {
                    failures.record()
                }
            }
            XCTAssertEqual(failures.count, 0, "The isolated Agent must accept the live burst")
            // Each measured batch adds to the original empty account's unseen digest.
            let expected = "\(expectedCount) unseen"
            let batchDigest = NSPredicate { _, _ in
                let digest = phone.app.buttons["inbox-fyi"]
                return digest.exists && (digest.staticTexts[expected].exists ||
                    digest.label.range(of: "(?<![0-9])" + expected, options: .regularExpression) != nil)
            }
            let received = XCTNSPredicateExpectation(predicate: batchDigest, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [received], timeout: E2EApp.timeout), .completed)
        }
    }

    func testUncachedChatOpen() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("perf-chat")
        // XCTest discards its first measurement; each iteration opens a different uncached chat.
        let chats = try (0..<2).map { try seedChat(agent, number: $0) }
        let phone = try join(driver)
        defer { phone.app.terminate() }
        var iteration = 0

        measureJourney(on: phone.app, driver: driver) {
            let chat = try XCTUnwrap(chats.indices.contains(iteration) ? chats[iteration] : nil)
            if iteration > 0 {
                phone.launch()
                try phone.waitForInbox()
            }
            iteration += 1
            try phone.open(titled: chat.title)
            let button = phone.app.buttons["Chat"].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 15))
            startDisplayWindow()
            phone.tapScrolling(button)
            assertNewestChatEntry(on: phone.app)
        } cleanup: {
            // Restore the Inbox between iterations without depending on whether
            // this device presents Chat as a sheet or a popover.
            phone.app.terminate()
        }
    }

    func testChatScroll() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("perf-scroll")
        let chat = try seedChat(agent, number: 0)
        let phone = try join(driver)
        defer { phone.app.terminate() }
        try phone.open(titled: chat.title)
        phone.tapScrolling(phone.app.buttons["Chat"].firstMatch)
        assertNewestChatEntry(on: phone.app)
        let history = phone.app.scrollViews["conversation-history-scroll"].firstMatch
        let newest = history.staticTexts["Synthetic chat entry \(chatCount)"].firstMatch
        XCTAssertTrue(isVisible(newest, in: history))

        measureJourney(on: phone.app, driver: driver) {
            startDisplayWindow()
            for _ in 0..<scrollCount { history.swipeDown() }
        } cleanup: {
            XCTAssertFalse(self.isVisible(newest, in: history), "Scrolling toward older messages leaves the newest row.")
            XCTAssertTrue(history.staticTexts.allElementsBoundByIndex.contains {
                $0.label.hasPrefix("Synthetic chat entry ") && self.isVisible($0, in: history)
            }, "An older message must be visible after scrolling.")
            let bottom = phone.app.buttons["Scroll to bottom"].firstMatch
            XCTAssertTrue(bottom.waitForExistence(timeout: E2EApp.timeout))
            bottom.tap()
            try self.eventually("the newest message is visible before the next iteration") {
                self.isVisible(newest, in: history)
            }
        }
    }

    private func join(_ driver: E2EDriver) throws -> E2EApp {
        let phone = E2EApp()
        phone.app.launchEnvironment["HARKLIGHT_PERF_DISPLAY_CHANNEL"] = displayChannel
        phone.launch()
        phone.submitInvitation(try driver.invitation())
        let code = phone.submitJoin(deviceName: "Performance simulator")
        _ = try driver.approve(code: code)
        let notificationChoice = phone.app.buttons["Turn on notifications"]
        try eventually("the performance fixture reaches the Inbox", timeout: 180) {
            if phone.inboxReady.exists || phone.accountNameField.exists { return true }
            if notificationChoice.exists {
                // Use the body action below the notification opt-in button.
                // The identical top-bar action would leave this page.
                let bodyDecline = phone.app.buttons.matching(identifier: "Not now").allElementsBoundByIndex
                    .first { $0.isHittable && $0.frame.minY > notificationChoice.frame.maxY }
                bodyDecline?.tap()
            } else if phone.app.staticTexts["Waiting for approval"].exists {
                phone.tapFirstShown(["Check again"])
            } else {
                phone.tapFirstShown(["Continue"])
            }
            return false
        }
        try phone.waitForInbox()
        return phone
    }

    private func seedChat(_ agent: E2EUIAgent, number: Int) throws -> E2EUIAgent.Sent {
        let chat = try agent.send("request", title: "Long chat \(number)", extra: ["--reply"])
        for index in 1...chatCount {
            try agent.run(["reply", "--item-id", chat.itemID, "--body", "Synthetic chat entry \(index)"])
        }
        return chat
    }

    private func assertInboxRow(_ title: String, on phone: E2EApp) {
        let query = phone.app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                        "request-row-", title)).firstMatch
        XCTAssertTrue(query.waitForExistence(timeout: E2EApp.timeout))
    }

    private func isVisible(_ element: XCUIElement, in scrollView: XCUIElement) -> Bool {
        guard element.exists, element.isHittable else { return false }
        let frame = element.frame
        return scrollView.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    private func assertNewestChatEntry(on app: XCUIApplication) {
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: E2EApp.timeout))
        let newest = history.staticTexts["Synthetic chat entry \(chatCount)"].firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: E2EApp.timeout))
    }

    private func measureJourney(on app: XCUIApplication, driver: E2EDriver,
                                _ body: () throws -> Void,
                                cleanup: () throws -> Void = {}) {
        let options = XCTMeasureOptions()
        options.iterationCount = 1
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        var iteration = 0
        measure(metrics: [XCTClockMetric(), XCTHitchMetric(application: app),
                          XCTStorageMetric(application: app), XCTMemoryMetric(application: app)],
                options: options) {
            do {
                try body()
                let ended = CACurrentMediaTime()
                stopMeasuring()
                // Display evidence is independent of XCTest metrics.
                try? receive("ended") { notify_post(displayChannel + ".end") }
                if let started = measurementStarted {
                    _ = try? driver.verb(["perf-display-bounds", String(iteration),
                                          String(started), String(ended)])
                }
                iteration += 1
                try cleanup()
            } catch {
                XCTFail("The isolated performance journey failed: \(error)")
            }
        }
    }

    private func startDisplayWindow() {
        try? receive("began") { notify_post(displayChannel + ".begin") }
        startJourneyMeasurement()
    }

    private func startJourneyMeasurement() {
        startMeasuring()
        measurementStarted = CACurrentMediaTime()
    }

    private func receive(_ event: String, trigger: () -> Void) throws {
        var token: Int32 = 0
        guard notify_register_check(displayChannel + "." + event, &token) == UInt32(NOTIFY_STATUS_OK) else {
            throw E2EUIError("Could not register the performance probe acknowledgement.")
        }
        defer { notify_cancel(token) }
        var changed: Int32 = 0
        notify_check(token, &changed)
        trigger()
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            if notify_check(token, &changed) == UInt32(NOTIFY_STATUS_OK), changed != 0 { return }
            Thread.sleep(forTimeInterval: 0.01)
        } while ContinuousClock.now < deadline
        throw E2EUIError("The performance probe did not acknowledge \(event).")
    }
}

private final class BurstFailures: @unchecked Sendable {
    private let lock = NSLock()
    private var failures = 0

    var count: Int { lock.withLock { failures } }

    func record() {
        lock.withLock { failures += 1 }
    }
}
