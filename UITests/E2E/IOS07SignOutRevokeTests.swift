import XCTest

/// IOS-07: the person disconnects an invited phone or signs out of a
/// code-signed-in account, and the owner removes a device; each way the app
/// stops following the account (area: enroll).
@MainActor
final class IOS07SignOutRevokeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// A phone that joined by invitation disconnects: its saved messages stay,
    /// read-only, and it no longer follows the account, also after a relaunch.
    func testDisconnectKeepsMessagesReadOnlyAndStaysDisconnected() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("ios07-bot")
        let message = try agent.send("request", title: "IOS-07 before disconnect", extra: ["--choice", "Proceed"])

        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "IOS-07 \(driver.run)")
        let app = phone.app
        XCTAssertNotNil(phone.row(titled: message.title), "the message arrives")

        openSettings(phone)
        let disconnect = app.buttons["Disconnect this phone…"]
        if !phone.reveal(disconnect) { phone.attachScreen("settings") }
        XCTAssertTrue(disconnect.exists, "Settings offers to disconnect this phone")
        disconnect.tap()
        let confirm = app.buttons["Disconnect this phone"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "disconnecting asks to confirm")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Disconnected · Read-only"].waitForExistence(timeout: E2EApp.timeout),
                      "Settings says the phone is disconnected and its messages are read-only")
        let reconnect = app.buttons["Connect with an invitation"]
        XCTAssertTrue(phone.reveal(reconnect), "Settings offers to connect again with an invitation")
        phone.attachScreen("disconnected")
        closeSettings(phone)

        // The saved message stays; a message sent afterwards never arrives.
        XCTAssertNotNil(phone.row(titled: message.title), "the saved message is still shown")
        let later = try agent.send("request", title: "IOS-07 after disconnect", extra: ["--choice", "Proceed"])
        XCTAssertNil(phone.row(titled: later.title, timeout: 30), "a message sent after disconnecting does not arrive")

        app.terminate()
        phone.launch()
        XCTAssertNotNil(phone.row(titled: message.title, pull: false), "after a relaunch the saved message is still shown")
        XCTAssertFalse(text(later.title, in: app).exists, "after a relaunch the later message is still not shown")
        openSettings(phone)
        XCTAssertTrue(app.staticTexts["Disconnected · Read-only"].waitForExistence(timeout: E2EApp.timeout),
                      "after a relaunch the phone is still disconnected")
    }

    func testDifferentServerInvitationCanKeepOrAddAccount() throws {
        let driver = try E2EDriver.connect()
        let stack = try driver.stack()
        let servers = try XCTUnwrap(stack["servers"] as? [String: [String: Any]])
        guard let currentServer = servers["main"]?["name"] as? String,
              let invitedServer = servers["invited"]?["name"] as? String,
              currentServer != invitedServer else {
            throw XCTSkip("Requires isolated main and invited Servers with distinct names.")
        }
        let currentAgent = try driver.enrollAgent("current")
        let invitedAgent = try driver.enrollAgent("invited", server: "invited")
        let currentMessage = try currentAgent.send("fyi", title: "Current account message")
        let invitedMessage = try invitedAgent.send("fyi", title: "Invited account message")

        let phone = E2EApp()
        let app = phone.app
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "Original phone")
        XCTAssertNotNil(phone.row(titled: currentMessage.title))

        let invitation = try driver.invitation(server: "invited")
        showSecondInvitation(invitation, in: phone)
        XCTAssertTrue(app.staticTexts["Add an account?"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Current account"].exists)
        XCTAssertTrue(app.staticTexts["Invited server"].exists)
        XCTAssertTrue(app.staticTexts[currentServer].exists)
        XCTAssertTrue(app.staticTexts[invitedServer].firstMatch.exists)
        XCTAssertTrue(app.staticTexts[
            "Add account keeps your current account and adds the account from this invitation."
        ].exists)
        phone.tapScrolling(app.buttons["Keep current account"])
        try phone.waitForInbox()
        XCTAssertNotNil(phone.row(titled: currentMessage.title))
        XCTAssertNil(phone.row(titled: invitedMessage.title, timeout: 4, pull: false))

        showSecondInvitation(invitation, in: phone)
        let add = app.buttons["Add account"]
        XCTAssertTrue(add.waitForExistence(timeout: 15))
        phone.tapScrolling(add)
        try phone.approveJoin(driver: driver, deviceName: "Second account phone", server: "invited")
        try selectStandaloneAccount(server: invitedServer, in: phone)
        XCTAssertNotNil(phone.row(titled: invitedMessage.title))

        app.terminate()
        phone.launch()
        XCTAssertNotNil(phone.row(titled: invitedMessage.title))
        openSettings(phone)
        let original = app.buttons.matching(NSPredicate(
            format: "label == %@ OR label == %@", currentServer, driver.person)).firstMatch
        XCTAssertTrue(phone.reveal(original))
        original.tap()
        XCTAssertNotNil(phone.row(titled: currentMessage.title))
    }

    /// IOS-07 account names: each Server account added by invitation opens
    /// with a default name (the Server's name, as an invitation carries no
    /// email); the person renames accounts at that step and in Settings ›
    /// Accounts, switches by name, and the names survive a relaunch.
    func testAddedServerAccountsAreNamedRenamedAndSwitched() throws {
        let driver = try E2EDriver.connect()
        _ = try driver.addServer("named")
        let firstAgent = try driver.enrollAgent("names-first")
        let secondAgent = try driver.enrollAgent("names-second", server: "named")
        let firstMessage = try firstAgent.send("fyi", title: "First named account message")
        let secondMessage = try secondAgent.send("fyi", title: "Second named account message")
        let servers = try XCTUnwrap(try driver.stack()["servers"] as? [String: [String: Any]])
        let mainServer = try XCTUnwrap(servers["main"]?["name"] as? String)
        let namedServer = try XCTUnwrap(servers["named"]?["name"] as? String)

        let phone = E2EApp()
        let app = phone.app
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "Account names phone",
                       keepsAccountNameOpen: true)
        // An invitation carries no email, so the default is the Server's name.
        phone.nameAccount(expecting: mainServer, renameTo: "studio-mac", screenshot: "Server account name default")
        XCTAssertNotNil(phone.row(titled: firstMessage.title))

        showSecondInvitation(try driver.invitation(server: "named"), in: phone)
        let add = app.buttons["Add account"]
        XCTAssertTrue(add.waitForExistence(timeout: 15))
        phone.tapScrolling(add)
        try phone.approveJoin(driver: driver, deviceName: "Account names phone", server: "named",
                              keepsAccountNameOpen: true)
        let secondDefault = phone.nameAccount(expecting: namedServer,
                                              screenshot: "Second Server account name default")
        XCTAssertNotNil(phone.row(titled: secondMessage.title))

        openSettings(phone)
        let first = app.buttons["studio-mac"]
        let second = app.buttons[secondDefault]
        assertAccount(second, isCurrent: true, in: phone)
        assertAccount(first, isCurrent: false, in: phone)
        phone.attachScreen("Accounts show their names")

        renameAccount(from: secondDefault, to: "Example Server", in: phone)
        let renamed = app.buttons["Example Server"]
        assertAccount(renamed, isCurrent: true, in: phone)
        XCTAssertFalse(app.buttons[secondDefault].exists)
        phone.attachScreen("Account renamed in Settings")

        // The account list switches by name.
        phone.tapScrolling(first)
        XCTAssertNotNil(phone.row(titled: firstMessage.title))
        app.terminate()
        phone.launch()
        try phone.waitForInbox(keepsAccountNameOpen: true)
        XCTAssertFalse(phone.accountNameField.waitForExistence(timeout: 3), "a saved name is not asked again")
        openSettings(phone)
        assertAccount(app.buttons["studio-mac"], isCurrent: true, in: phone)
        assertAccount(app.buttons["Example Server"], isCurrent: false, in: phone)
        phone.attachScreen("Account switcher after relaunch")
    }

    private func renameAccount(from current: String, to name: String, in phone: E2EApp) {
        let app = phone.app
        let actions = app.buttons["Actions for \(current)"].exists
            ? app.buttons["Actions for \(current)"]
            : app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Actions for \(current) on ")).firstMatch
        XCTAssertTrue(phone.reveal(actions), "each account offers its actions")
        actions.tap()
        let rename = app.buttons["Rename"]
        XCTAssertTrue(rename.waitForExistence(timeout: 10), "the account actions offer Rename")
        rename.tap()
        let field = phone.accountNameField
        XCTAssertTrue(field.waitForExistence(timeout: 10), "Rename opens the name field")
        XCTAssertTrue(app.staticTexts["Rename account"].exists)
        XCTAssertEqual(field.value as? String, current, "Rename starts from the current name")
        phone.replaceText(in: field, with: name)
        phone.attachScreen("Rename account")
        app.buttons["account-name-save"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 10))
    }

    func testStandaloneAgentSetupFromSettingsAndSampleReply() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["HARKLIGHT_STANDALONE_FIXTURE_ORIGIN"],
              let fixture = environment["HARKLIGHT_AGENT_SETUP_FIXTURE_URL"].flatMap(URL.init(string:)) else {
            throw XCTSkip("Requires the isolated standalone owner-code and named Agent setup fixture.")
        }

        let phone = E2EApp(extraArguments: ["--harklight-test-no-apns"])
        let app = phone.app
        phone.launch()
        defer { app.terminate() }
        try await signInToStandalone(origin, fixture: fixture, in: phone)
        let viewport = app.frame.size
        print("Native onboarding viewport \(Int(viewport.width))×\(Int(viewport.height)) pt")
        openSettings(phone)
        let setup = app.buttons["Connect an agent"]
        XCTAssertTrue(phone.reveal(setup))
        XCTAssertTrue(app.staticTexts["This device is registered to this account."].exists)
        phone.attachScreen("Settings entry for Agent setup")
        phone.tapScrolling(setup)
        XCTAssertTrue(app.buttons["Claude Code"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Codex"].exists)
        XCTAssertTrue(phone.reveal(app.buttons["Tightbeam"]))
        XCTAssertFalse(app.buttons["MCP for web-based agents"].exists)
        phone.attachScreen("Agent setup choices for the selected standalone Server")

        phone.tapScrolling(app.buttons["Claude Code"])
        XCTAssertTrue(phone.reveal(text("~/.claude/skills/harklight/SKILL.md", in: app)))
        XCTAssertTrue(text(origin + "/agent-skills/SKILL.md", in: app).exists)
        XCTAssertTrue(text(origin + "/agent-skills/harklight/SKILL.md", in: app).exists)
        XCTAssertTrue(text("send me the sign-in link it gives you", in: app).exists,
                      "the agent connects through the web sign-in")
        XCTAssertFalse(text("Agent invitation", in: app).exists)
        phone.attachScreen("Claude Code instructions and selected Server links")
        phone.tapScrolling(app.buttons["Copy instructions"])
        XCTAssertTrue(app.buttons["Copied"].waitForExistence(timeout: 5))

        app.navigationBars.buttons.firstMatch.tap()
        phone.tapScrolling(app.buttons["I’m done connecting my agents"])
        try phone.waitForInbox()
        openSettings(phone)
        XCTAssertTrue(phone.reveal(setup), "Agent setup remains available after leaving it")
        phone.attachScreen("Settings re-entry after leaving Agent setup")
        phone.tapScrolling(setup)
        phone.tapScrolling(app.buttons["Codex"])
        XCTAssertTrue(phone.reveal(text("~/.agents/skills/harklight/SKILL.md", in: app)))
        phone.attachScreen("Codex instructions retain the selected Server")
        app.navigationBars.buttons.firstMatch.tap()
        phone.tapScrolling(app.buttons["I’m done connecting my agents"])
        try phone.waitForInbox()

        let sample: AgentSetupSample = try await connectionsCall("sample", at: fixture, body: [:])
        let row = try XCTUnwrap(phone.row(titled: sample.title, timeout: 60))
        phone.tapScrolling(row)
        let proceed = app.buttons["Proceed"]
        XCTAssertTrue(phone.reveal(proceed))
        phone.attachScreen("First useful Agent sample in native message detail")
        phone.tapScrolling(proceed)
        let finish = app.buttons["request-finish"]
        XCTAssertTrue(phone.reveal(finish))
        phone.tapScrolling(finish)
        let receipt: AgentSetupReply = try await connectionsCall("reply", at: fixture, body: ["title": sample.title])
        XCTAssertEqual(receipt.answer, "Proceed", "The named Agent receives the answer to its sample.")
        phone.attachScreen("Inbox after sending the answer to the named Agent")

        app.terminate()
        phone.launch()
        try phone.waitForInbox()
        XCTAssertFalse(app.staticTexts["Connect your first agent"].exists)
        openSettings(phone)
        XCTAssertTrue(phone.reveal(setup), "Returning accounts still have the manual setup entry")
    }

    private struct AgentSetupSample: Decodable { let title: String }
    private struct AgentSetupReply: Decodable { let answer: String }

    func testHostedFirstAgentPromptDefersAndFollowsSelectedAccount() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["HARKLIGHT_HOSTED_FIXTURE_ORIGIN"],
              let mail = environment["HARKLIGHT_HOSTED_FIXTURE_MAIL"].flatMap(URL.init(string:)),
              let firstEmail = environment["HARKLIGHT_FIRST_AGENT_FIXTURE_EMAIL"],
              let secondEmail = environment["HARKLIGHT_FIRST_AGENT_FIXTURE_SECOND_EMAIL"] else {
            throw XCTSkip("Requires two eligible synthetic Hosted accounts and their isolated mailbox.")
        }
        // Each added account is named from its email; a second account whose
        // default is already taken is named with its full email.
        let firstTitle = E2EApp.defaultAccountName(email: firstEmail)
        let secondDefault = E2EApp.defaultAccountName(email: secondEmail)
        let secondTitle = secondDefault.lowercased() == firstTitle.lowercased() ? secondEmail : secondDefault

        let phone = E2EApp(extraArguments: ["--harklight-test-no-apns"])
        let app = phone.app
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ORIGIN"] = origin
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ADD_ORIGIN"] = origin
        app.launchEnvironment["HARKLIGHT_FIRST_AGENT_FIXTURE_ORIGIN"] = origin
        phone.launch()
        defer { app.terminate() }

        let prompt = app.staticTexts["Connect your first agent"]
        try await signInToHosted(email: firstEmail, mailbox: mail, in: phone, waitForInbox: false,
                                 expectedName: firstTitle)
        XCTAssertTrue(prompt.waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Get a question from your agent and answer it here."].exists)
        phone.attachScreen("Hosted first agent offer over Inbox")
        let outageControl = phone.isPad ? nil :
            environment["HARKLIGHT_FIRST_AGENT_FIXTURE_OUTAGE_ORIGIN"].flatMap(URL.init(string:))
        if let outageControl {
            let paused = try await firstAgentOutageCheckpoint("pause", at: outageControl)
            XCTAssertFalse(paused.opened)
            XCTAssertFalse(paused.dismissed)
        }
        app.buttons["Not now"].tap()
        try phone.waitForInbox()

        if let outageControl {
            let deadline = ContinuousClock.now + .seconds(20)
            var observed: FirstAgentOutageCheckpoint
            repeat {
                observed = try await firstAgentOutageCheckpoint("observe", at: outageControl, method: "GET")
                if (observed.post503 ?? 0) >= 1 { break }
                try await Task.sleep(for: .milliseconds(300))
            } while ContinuousClock.now < deadline
            XCTAssertGreaterThanOrEqual(observed.post503 ?? 0, 1)
            XCTAssertFalse(observed.opened)
            XCTAssertFalse(observed.dismissed)
        }
        app.terminate()
        if let outageControl {
            let recovered = try await firstAgentOutageCheckpoint("recover", at: outageControl)
            XCTAssertGreaterThanOrEqual(recovered.post503 ?? 0, 1)
            XCTAssertFalse(recovered.opened)
            XCTAssertFalse(recovered.dismissed)
        }
        phone.launch()
        XCTAssertTrue(phone.inboxReady.waitForExistence(timeout: E2EApp.timeout))
        XCTAssertFalse(prompt.waitForExistence(timeout: 5))
        openSettings(phone)
        let setup = app.buttons["Connect an agent"]
        XCTAssertTrue(phone.reveal(setup))
        phone.attachScreen("Settings return after deferring Hosted setup")

        phone.tapScrolling(app.buttons["Sign in to another account"])
        try await signInToHosted(email: secondEmail, mailbox: mail, in: phone, waitForInbox: false,
                                 expectedName: secondTitle)
        XCTAssertTrue(prompt.waitForExistence(timeout: 30), "The first account's dismissal does not suppress the second.")
        app.buttons["Connect an agent"].tap()
        XCTAssertTrue(app.staticTexts["Connect your agents"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts[secondTitle].exists)
        XCTAssertTrue(app.staticTexts[origin].exists)
        XCTAssertTrue(app.buttons["Codex"].exists)
        phone.attachScreen("Hosted setup for the selected second account")
        phone.tapScrolling(app.buttons["I’m done connecting my agents"])
        try phone.waitForInbox()

        openSettings(phone)
        assertAccount(app.buttons[secondTitle], isCurrent: true, in: phone)
        phone.tapScrolling(app.buttons[firstTitle])
        XCTAssertTrue(phone.inboxReady.waitForExistence(timeout: E2EApp.timeout))
        XCTAssertFalse(prompt.waitForExistence(timeout: 5))
        openSettings(phone)
        assertAccount(app.buttons[firstTitle], isCurrent: true, in: phone)

        app.terminate()
        phone.launch()
        XCTAssertTrue(phone.inboxReady.waitForExistence(timeout: E2EApp.timeout))
        XCTAssertFalse(prompt.waitForExistence(timeout: 5))
        openSettings(phone)
        XCTAssertTrue(phone.reveal(setup), "Manual setup remains available after relaunch.")
    }

    private struct FirstAgentOutageCheckpoint: Decodable {
        let opened: Bool
        let dismissed: Bool
        let post503: Int?

        enum CodingKeys: String, CodingKey {
            case opened, dismissed
            case post503 = "post_503"
        }
    }

    private func firstAgentOutageCheckpoint(_ checkpoint: String, at origin: URL,
                                            method: String = "POST") async throws -> FirstAgentOutageCheckpoint {
        var request = URLRequest(url: origin.appending(path: "fixture-control/iphone-a/\(checkpoint)"),
                                 timeoutInterval: 20)
        request.httpMethod = method
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw E2EUIError("The isolated first-agent fixture refused the \(checkpoint) checkpoint.")
        }
        return try JSONDecoder().decode(FirstAgentOutageCheckpoint.self, from: data)
    }

    func testHostedFirstAgentPromptRespectsWebDismissal() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["HARKLIGHT_HOSTED_FIXTURE_ORIGIN"],
              let mail = environment["HARKLIGHT_HOSTED_FIXTURE_MAIL"].flatMap(URL.init(string:)),
              let email = environment["HARKLIGHT_FIRST_AGENT_FIXTURE_WEB_DISMISSED_EMAIL"] else {
            throw XCTSkip("Requires an isolated Hosted account dismissed through the Web prompt.")
        }

        let phone = E2EApp(extraArguments: ["--harklight-test-no-apns"])
        let app = phone.app
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ORIGIN"] = origin
        app.launchEnvironment["HARKLIGHT_FIRST_AGENT_FIXTURE_ORIGIN"] = origin
        phone.launch()
        defer { app.terminate() }

        try await signInToHosted(email: email, mailbox: mail, in: phone, waitForInbox: false)
        XCTAssertTrue(phone.inboxReady.waitForExistence(timeout: E2EApp.timeout))
        XCTAssertFalse(app.staticTexts["Connect your first agent"].waitForExistence(timeout: 5))
        openSettings(phone)
        XCTAssertTrue(phone.reveal(app.buttons["Connect an agent"]))
    }

    func testHostedFirstAgentOfferPurposeAndActions() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["HARKLIGHT_HOSTED_FIXTURE_ORIGIN"],
              let mailbox = environment["HARKLIGHT_HOSTED_FIXTURE_MAIL"].flatMap(URL.init(string:)),
              let email = environment["HARKLIGHT_FIRST_AGENT_FIXTURE_VISUAL_EMAIL"] else {
            throw XCTSkip("Requires one eligible synthetic Hosted account and its isolated mailbox.")
        }

        let phone = E2EApp(extraArguments: ["--harklight-test-no-apns"])
        let app = phone.app
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ORIGIN"] = origin
        app.launchEnvironment["HARKLIGHT_FIRST_AGENT_FIXTURE_ORIGIN"] = origin
        phone.launch()
        defer { app.terminate() }

        try await signInToHosted(email: email, mailbox: mailbox, in: phone, waitForInbox: false)
        XCTAssertTrue(app.staticTexts["Connect your first agent"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Get a question from your agent and answer it here."].exists)
        XCTAssertTrue(app.buttons["Connect an agent"].exists)
        XCTAssertTrue(app.buttons["Not now"].exists)
        phone.attachScreen("Hosted first agent offer with purpose and actions")
    }

    func testStandaloneOwnerCodeFirstSignInAndAddingToHosted() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let standaloneOrigin = environment["HARKLIGHT_STANDALONE_FIXTURE_ORIGIN"],
              let hostedOrigin = environment["HARKLIGHT_HOSTED_FIXTURE_ORIGIN"],
              let email = environment["HARKLIGHT_HOSTED_FIXTURE_EMAIL"],
              let mail = environment["HARKLIGHT_HOSTED_FIXTURE_MAIL"].flatMap(URL.init(string:)),
              let fixture = environment["HARKLIGHT_STANDALONE_FIXTURE_URL"].flatMap(URL.init(string:)) else {
            throw XCTSkip("Requires isolated S1 owner-code and Hosted email sign-in fixtures.")
        }

        let first = E2EApp(extraArguments: ["--harklight-test-no-apns"])
        first.launch()
        defer { first.app.terminate() }
        let firstAdded = try await signInToStandalone(standaloneOrigin, fixture: fixture, in: first,
                                                      screenshot: "Server sign-in account name default")
        let firstName = try XCTUnwrap(firstAdded)
        first.app.terminate()
        first.launch()
        try first.waitForInbox()
        openSettings(first)
        assertAccount(first.app.buttons[firstName], isCurrent: true, in: first)
        first.app.terminate()

        let phone = E2EApp(extraArguments: ["--harklight-test-no-apns"])
        let app = phone.app
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ORIGIN"] = hostedOrigin
        phone.launch()
        defer { app.terminate() }
        let hostedTitle = E2EApp.defaultAccountName(email: email)
        try await signInToHosted(email: email, mailbox: mail, in: phone,
                                 screenshot: "Hosted account name default")
        openSettings(phone)
        let hosted = app.buttons[hostedTitle]
        assertAccount(hosted, isCurrent: true, in: phone)
        phone.tapScrolling(app.buttons["Sign in to another account"])
        let standaloneAdded = try await signInToStandalone(standaloneOrigin, fixture: fixture, in: phone,
                                                           renameTo: "studio-mac")
        let standaloneAccount = try XCTUnwrap(standaloneAdded)
        XCTAssertEqual(standaloneAccount, "studio-mac")

        app.terminate()
        phone.launch()
        try phone.waitForInbox()
        openSettings(phone)
        let standalone = app.buttons[standaloneAccount]
        assertAccount(standalone, isCurrent: true, in: phone)
        assertAccount(hosted, isCurrent: false, in: phone)
        assertOneAccountsSection(in: app)
        phone.attachScreen("Standalone active with Hosted retained")
        phone.tapScrolling(hosted)
        try phone.waitForInbox()
        openSettings(phone)
        assertAccount(hosted, isCurrent: true, in: phone)
        assertAccount(standalone, isCurrent: false, in: phone)
        phone.attachScreen("Hosted active with standalone retained")
        phone.tapScrolling(standalone)
        try phone.waitForInbox()
        openSettings(phone)
        assertAccount(standalone, isCurrent: true, in: phone)
        assertAccount(hosted, isCurrent: false, in: phone)

        // Signing in again keeps the account and its name.
        phone.tapScrolling(app.buttons["Sign in to another account"])
        try await signInToStandalone(standaloneOrigin, fixture: fixture, in: phone, expectsName: false)
        openSettings(phone)
        assertAccount(standalone, isCurrent: true, in: phone)
        assertAccount(hosted, isCurrent: false, in: phone)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", standaloneAccount)).count, 1)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", hostedTitle)).count, 1)
        phone.attachScreen("Reauthenticated standalone account still has one Accounts row")
    }

    func testPreS1StandaloneSignInFallsBackToFullInvitation() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["HARKLIGHT_PRE_S1_FIXTURE_ORIGIN"],
              let fixture = environment["HARKLIGHT_STANDALONE_FIXTURE_URL"].flatMap(URL.init(string:)) else {
            throw XCTSkip("Requires an isolated pre-S1 Server and invitation fixture.")
        }
        let phone = E2EApp(extraArguments: ["--harklight-test-no-apns"])
        let app = phone.app
        phone.launch()
        defer { app.terminate() }
        enterStandaloneAddress(origin, in: phone)
        XCTAssertTrue(app.staticTexts[
            "This server doesn’t offer sign-in with a code. Return to sign-in options to use a full invitation."
        ].waitForExistence(timeout: 25))
        XCTAssertFalse(app.secureTextFields["sign-in-code"].exists)
        phone.attachScreen("Pre-S1 full invitation fallback")
        phone.tapScrolling(app.buttons["Sign-in options"])

        let invite: ConnectionsInvitation = try await connectionsCall("invite", at: fixture, body: [:])
        phone.submitInvitation(invite.invitation)
        XCTAssertFalse(app.textFields["sign-in-server"].exists)
        XCTAssertTrue(app.staticTexts["Verified address"].waitForExistence(timeout: 15))
        assertNoSignInRecovery(in: app)
        phone.attachScreen("Verified invitation review")
        let request = phone.submitJoinRequest(deviceName: "Pre-S1 fallback phone")
        let approval: ConnectionsApproval = try await connectionsCall(
            "approve", at: fixture, body: ["code": request.code, "deviceName": request.deviceLabel])
        XCTAssertTrue(approval.approved)
        try phone.waitForInbox(within: 180)
        openSettings(phone)
        assertAccount(app.buttons[invite.serverName], isCurrent: true, in: phone)
        let setup = app.buttons["Connect an agent"]
        XCTAssertTrue(phone.reveal(setup))
        phone.tapScrolling(setup)
        let dashboard = app.textFields["agent-setup-dashboard-address"]
        XCTAssertTrue(dashboard.waitForExistence(timeout: 10))
        XCTAssertEqual(dashboard.value as? String, dashboard.placeholderValue)
        XCTAssertFalse(app.buttons["Continue"].isEnabled, "An invitation supplies no dashboard address")
    }

    private struct StandaloneCode: Decodable { let code: String }

    /// Signs in with the owner's code and, for an added account, saves its
    /// name (optionally replaced). Returns the saved name.
    @discardableResult
    private func signInToStandalone(_ origin: String, fixture: URL, in phone: E2EApp,
                                    renameTo: String? = nil, expectsName: Bool = true,
                                    screenshot: String? = nil) async throws -> String? {
        enterStandaloneAddress(origin, in: phone)
        let app = phone.app
        let destination = app.staticTexts["sign-in-server-destination"]
        XCTAssertTrue(destination.waitForExistence(timeout: 25))
        XCTAssertEqual(destination.label, origin)
        XCTAssertFalse(app.buttons["Sign in with an invite"].exists)
        assertNoSignInRecovery(in: app)
        phone.attachScreen("Selected standalone dashboard and owner-code entry")
        let issued: StandaloneCode = try await connectionsCall("owner-code", at: fixture, body: [:])
        let field = app.secureTextFields["sign-in-code"]
        XCTAssertTrue(field.exists)
        field.tap()
        field.typeText(issued.code)
        phone.tapScrolling(app.buttons["Sign in"])
        try phone.waitForInbox(within: 120, keepsAccountNameOpen: true)
        guard expectsName else {
            XCTAssertFalse(phone.accountNameField.waitForExistence(timeout: 3), "signing in again keeps the name")
            return nil
        }
        return phone.nameAccount(renameTo: renameTo, screenshot: screenshot)
    }

    private func enterStandaloneAddress(_ origin: String, in phone: E2EApp) {
        let app = phone.app
        XCTAssertTrue(app.textFields["sign-in-email"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Sign in"].exists)
        XCTAssertTrue(app.buttons["Email me a code"].exists)
        XCTAssertFalse(app.textFields["sign-in-server"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "Sign in with an invite").count, 1)
        assertNoSignInRecovery(in: app)
        phone.attachScreen("Sign-in entry offers Hosted, Server and one invitation action")
        let standalone = app.buttons["Sign in to a Server"]
        XCTAssertTrue(phone.reveal(standalone))
        phone.tapScrolling(standalone)
        let field = app.textFields["sign-in-server"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Sign in with an invite"].exists)
        assertNoSignInRecovery(in: app)
        phone.attachScreen("HTTPS dashboard chooser")
        field.tap()
        field.typeText(origin)
        phone.tapScrolling(app.buttons["Continue"])
    }

    private func assertNoSignInRecovery(in app: XCUIApplication) {
        for title in ["View unsent messages", "View unsent items", "View unsent text", "Unsent prompts"] {
            XCTAssertFalse(app.buttons[title].exists, "\(title) belongs in the signed-in composer")
        }
    }

    func testHostedAndStandaloneAccountSwitching() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["HARKLIGHT_HOSTED_FIXTURE_ORIGIN"],
              let email = environment["HARKLIGHT_HOSTED_FIXTURE_EMAIL"],
              let mail = environment["HARKLIGHT_HOSTED_FIXTURE_MAIL"].flatMap(URL.init(string:)),
              let connections = environment["HARKLIGHT_CONNECTIONS_FIXTURE_URL"].flatMap(URL.init(string:)) else {
            throw XCTSkip("Requires a synthetic Hosted mailbox and the standalone Connections browser fixture.")
        }
        let driver = try E2EDriver.connect()
        let phone = E2EApp(extraArguments: ["--harklight-test-no-apns"])
        let app = phone.app
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ORIGIN"] = origin
        phone.launch()
        defer { app.terminate() }

        try await signInToHosted(email: email, mailbox: mail, in: phone)
        openSettings(phone)
        let hosted = app.buttons[E2EApp.defaultAccountName(email: email)]
        assertAccount(hosted, isCurrent: true, in: phone)
        let hostedTitle = hosted.label
        let hostedRow = app.buttons[hostedTitle]
        assertOneAccountsSection(in: app)
        phone.attachScreen("Hosted connected before the standalone invitation")
        closeSettings(phone)

        let invite: ConnectionsInvitation = try await connectionsCall("invite", at: connections, body: [:])
        showSecondInvitation(invite.invitation, in: phone)
        XCTAssertTrue(app.staticTexts["Add an account?"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Current server"].exists)
        XCTAssertTrue(app.staticTexts["Invited server"].exists)
        XCTAssertTrue(app.staticTexts[hostedTitle].firstMatch.exists)
        XCTAssertTrue(app.staticTexts[invite.serverName].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Verified address"].exists)
        phone.attachScreen("Verified standalone invitation and current Hosted account")
        phone.tapScrolling(app.buttons["Keep current account"])
        try phone.waitForInbox()
        openSettings(phone)
        assertAccount(hostedRow, isCurrent: true, in: phone)
        closeSettings(phone)

        showSecondInvitation(invite.invitation, in: phone)
        phone.tapScrolling(app.buttons["Add account"])
        XCTAssertTrue(app.buttons["Join"].waitForExistence(timeout: 15))
        phone.attachScreen("Standalone Server confirmation before approval")
        let request = phone.submitJoinRequest(deviceName: "Second account phone")
        XCTAssertTrue(app.staticTexts[request.deviceLabel].firstMatch.exists,
                      "the pending request shows the same device label entered on the phone")
        let guidance = app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@", "Code on the device")).firstMatch
        XCTAssertTrue(phone.reveal(guidance))
        XCTAssertTrue(guidance.label.contains("Review and approve"))
        XCTAssertTrue(guidance.label.contains("Approve this connection"))
        XCTContext.runActivity(named: "Owner approval guidance") {
            let attachment = XCTAttachment(screenshot: guidance.screenshot())
            attachment.lifetime = .keepAlways
            $0.add(attachment)
        }
        let approval: ConnectionsApproval = try await connectionsCall(
            "approve", at: connections, body: ["code": request.code, "deviceName": request.deviceLabel])
        XCTAssertTrue(approval.approved)
        try phone.waitForInbox(within: 180)
        try selectStandaloneAccount(server: invite.serverName, in: phone)

        app.terminate()
        phone.launch()
        try phone.waitForInbox()
        openSettings(phone)
        let standalone = app.buttons[invite.serverName]
        assertAccount(standalone, isCurrent: true, in: phone)
        assertAccount(hostedRow, isCurrent: false, in: phone)
        assertOneAccountsSection(in: app)
        phone.attachScreen("Both connected accounts with standalone active")
        hostedRow.tap()
        try phone.waitForInbox()
        openSettings(phone)
        assertAccount(hostedRow, isCurrent: true, in: phone)
        assertAccount(standalone, isCurrent: false, in: phone)
        assertOneAccountsSection(in: app)
        phone.attachScreen("After switching back to Hosted")
        standalone.tap()
        try phone.waitForInbox()
        openSettings(phone)
        assertAccount(standalone, isCurrent: true, in: phone)
        assertAccount(hostedRow, isCurrent: false, in: phone)
        assertOneAccountsSection(in: app)
        phone.attachScreen("After switching back to standalone")
        closeSettings(phone)
        let savedServer = try prepareDisconnectedAccount(driver: driver, in: phone)
        try selectStandaloneAccount(server: invite.serverName, in: phone)
        openSettings(phone)
        assertAccount(standalone, isCurrent: true, in: phone)
        assertAccount(hostedRow, isCurrent: false, in: phone)
        assertSavedAccount(on: savedServer, in: phone)
        phone.attachScreen("Two connected accounts and the disconnected fixture in one Accounts list")
        try verifyLocalAccountDeletion(standalone: standalone, standaloneName: invite.serverName,
                                       standaloneServer: invite.serverName, hosted: hostedRow,
                                       savedServer: savedServer, in: phone)
    }

    func testDeletesOnlySelectedLocalAccount() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["HARKLIGHT_HOSTED_FIXTURE_ORIGIN"],
              let email = environment["HARKLIGHT_HOSTED_FIXTURE_EMAIL"],
              let mail = environment["HARKLIGHT_HOSTED_FIXTURE_MAIL"].flatMap(URL.init(string:)),
              URL(string: origin)?.host != nil else {
            throw XCTSkip("Requires a synthetic Hosted mailbox and the isolated native Server fixture.")
        }
        let driver = try E2EDriver.connect()
        let stack = try driver.stack()
        let servers = try XCTUnwrap(stack["servers"] as? [String: [String: Any]])
        let standaloneServer = try XCTUnwrap(servers["main"]?["name"] as? String)
        let phone = E2EApp(extraArguments: ["--harklight-test-no-apns"])
        let app = phone.app
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ORIGIN"] = origin
        phone.launch()
        defer { app.terminate() }

        try await signInToHosted(email: email, mailbox: mail, in: phone)
        openSettings(phone)
        let hosted = app.buttons[E2EApp.defaultAccountName(email: email)]
        assertAccount(hosted, isCurrent: true, in: phone)
        let hostedRow = app.buttons[hosted.label]
        closeSettings(phone)

        showSecondInvitation(try driver.invitation(), in: phone)
        phone.tapScrolling(app.buttons["Add account"])
        try phone.approveJoin(driver: driver, deviceName: "Local delete fixture phone")
        let savedServer = try prepareDisconnectedAccount(driver: driver, in: phone)
        try selectStandaloneAccount(server: standaloneServer, in: phone)
        openSettings(phone)
        let standalone = app.buttons.matching(NSPredicate(
            format: "label == %@ OR value BEGINSWITH[c] %@", standaloneServer, standaloneServer + ",")).firstMatch
        assertAccount(standalone, isCurrent: true, in: phone)
        assertAccount(hostedRow, isCurrent: false, in: phone)
        assertSavedAccount(on: savedServer, in: phone)
        try verifyLocalAccountDeletion(standalone: standalone, standaloneName: standalone.label,
                                       standaloneServer: standaloneServer, hosted: hostedRow,
                                       savedServer: savedServer, in: phone)
    }

    private func verifyLocalAccountDeletion(standalone: XCUIElement, standaloneName: String,
                                            standaloneServer: String, hosted: XCUIElement,
                                            savedServer: String, in phone: E2EApp) throws {
        let app = phone.app
        let namedAccount = standaloneName == standaloneServer ? standaloneName : "\(standaloneName) on \(standaloneServer)"
        let actions = app.buttons["Actions for \(namedAccount)"]
        let confirm = app.staticTexts["Delete account from this iPhone?"]
        XCTAssertTrue(phone.reveal(actions))
        actions.tap()
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@", namedAccount, "unsent text")).firstMatch.exists)
        let cancel = app.buttons["Cancel"]
        if cancel.waitForExistence(timeout: 1) {
            cancel.tap()
        } else if app.popovers.firstMatch.exists {
            tapOutside(app.popovers.firstMatch, in: app)
        } else {
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        }
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        assertAccount(standalone, isCurrent: true, in: phone)
        assertAccount(hosted, isCurrent: false, in: phone)
        assertSavedAccount(on: savedServer, in: phone)

        let disconnected = savedAccountRows(on: savedServer, in: app).firstMatch
        XCTAssertTrue(phone.reveal(disconnected))
        let savedTitle = disconnected.label
        let savedName = savedTitle == savedServer ? savedTitle : "\(savedTitle) on \(savedServer)"
        disconnected.swipeLeft()
        let swipeDelete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(swipeDelete.waitForExistence(timeout: 5))
        swipeDelete.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@", savedName, "unsent text")).firstMatch.exists)
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(disconnected.waitForNonExistence(timeout: 10))
        assertAccount(standalone, isCurrent: true, in: phone)
        assertAccount(hosted, isCurrent: false, in: phone)

        XCTAssertTrue(phone.reveal(actions))
        actions.tap()
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(standalone.waitForNonExistence(timeout: 15))
        closeSettings(phone)
        try phone.waitForInbox()
        openSettings(phone)
        assertAccount(hosted, isCurrent: true, in: phone)
        let hostedActions = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Actions for " + hosted.label)).firstMatch
        XCTAssertTrue(phone.reveal(hostedActions))
        hostedActions.tap()
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(app.textFields["sign-in-email"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["Unsent prompts"].exists)
        XCTAssertFalse(app.buttons["View unsent messages"].exists)
    }

    private struct ConnectionsInvitation: Decodable {
        let invitation: String
        let serverName: String
        let accountName: String
    }

    private struct ConnectionsApproval: Decodable { let approved: Bool }

    private func connectionsCall<Response: Decodable>(_ action: String, at base: URL,
                                                       body: [String: String]) async throws -> Response {
        var request = URLRequest(url: base.appending(path: action), timeoutInterval: 240)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        guard status == 200 else {
            let detail = status.map(String.init) ?? "no HTTP status"
            throw E2EUIError("The private Connections browser fixture could not complete \(action) (\(detail)).")
        }
        return try JSONDecoder().decode(Response.self, from: data)
    }

    /// Sets up one archived account without disconnecting either account under test.
    /// This setup uses the separate released Server fixture, never the browser candidate.
    private func prepareDisconnectedAccount(driver: E2EDriver, in phone: E2EApp) throws -> String {
        showSecondInvitation(try driver.invitation(server: "invited"), in: phone)
        phone.tapScrolling(phone.app.buttons["Add account"])
        try phone.approveJoin(driver: driver, deviceName: "Archive fixture phone", server: "invited")
        let stack = try driver.stack()
        let servers = try XCTUnwrap(stack["servers"] as? [String: [String: Any]])
        let server = try XCTUnwrap(servers["invited"]?["name"] as? String)
        try selectStandaloneAccount(server: server, in: phone)
        try verifyUnsentPromptInsertion(driver: driver, in: phone)
        openSettings(phone)
        let disconnect = phone.app.buttons["Disconnect this phone…"]
        XCTAssertTrue(phone.reveal(disconnect))
        disconnect.tap()
        let confirm = phone.app.buttons["Disconnect this phone"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        confirm.tap()
        XCTAssertTrue(disconnect.waitForNonExistence(timeout: E2EApp.timeout),
                      "the standalone account leaves its connected Settings state")
        phone.app.terminate()
        phone.launch()
        try phone.waitForInbox()
        return server
    }

    private func verifyUnsentPromptInsertion(driver: E2EDriver, in phone: E2EApp) throws {
        let agent = try driver.enrollAgent("composer", server: "invited")
        let first = try agent.send("request", title: "Prompt source " + driver.run, extra: ["--choice", "Proceed"])
        let second = try agent.send("request", title: "Prompt destination " + driver.run, extra: ["--choice", "Proceed"])
        let app = phone.app
        let add = app.buttons["sample-chat-add-attachment"]
        let composer = app.textViews["sample-chat-composer"]

        func openChat(_ title: String) throws {
            let row = try XCTUnwrap(phone.row(titled: title))
            phone.tapScrolling(row)
            let chat = app.buttons["Chat"].firstMatch
            XCTAssertTrue(phone.reveal(chat))
            phone.tapScrolling(chat)
            XCTAssertTrue(composer.waitForExistence(timeout: 10))
        }

        func dismissChat() {
            let close = app.buttons["conversation-close"]
            let popover = app.popovers.firstMatch
            if close.isHittable {
                close.tap()
            } else if popover.exists {
                tapOutside(popover, in: app)
            } else {
                let window = app.windows.firstMatch
                let top = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
                let lower = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
                top.press(forDuration: 0.05, thenDragTo: lower, withVelocity: .fast, thenHoldForDuration: 0)
            }
            XCTAssertTrue(composer.waitForNonExistence(timeout: 5))
            phone.goBack()
        }

        try openChat(first.title)
        add.tap()
        XCTAssertTrue(app.buttons["Photos"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Unsent prompts"].exists)
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        let savedText = "Synthetic prompt for the matching account"
        composer.tap()
        composer.typeText(savedText)
        dismissChat()

        try openChat(second.title)
        add.tap()
        let entry = app.buttons.matching(identifier: "chat-unsent-prompts")
        XCTAssertTrue(entry.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(entry.count, 1)
        entry.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Unsent prompts"].waitForExistence(timeout: 10))
        let prompt = app.buttons["unsent-prompt-row"]
        XCTAssertTrue(prompt.exists)
        XCTAssertFalse(app.buttons["Copy"].exists)
        prompt.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        XCTAssertEqual(composer.value as? String, savedText)
        XCTAssertFalse(app.navigationBars["Unsent prompts"].exists)
        XCTAssertFalse(app.staticTexts[savedText].exists)
        dismissChat()
    }

    private func selectStandaloneAccount(server: String, in phone: E2EApp) throws {
        openSettings(phone)
        let row = phone.app.buttons.matching(NSPredicate(
            format: "label == %@ OR value BEGINSWITH[c] %@", server, server + ",")).firstMatch
        XCTAssertTrue(phone.reveal(row))
        if row.isSelected {
            closeSettings(phone)
        } else {
            row.tap()
            try phone.waitForInbox()
            openSettings(phone)
            assertAccount(row, isCurrent: true, in: phone)
            closeSettings(phone)
        }
    }

    private func assertAccount(_ row: XCUIElement, isCurrent: Bool, in phone: E2EApp) {
        XCTAssertTrue(phone.reveal(row))
        XCTAssertEqual(row.isSelected, isCurrent)
        XCTAssertEqual(row.isEnabled, !isCurrent)
    }

    private func savedAccountRows(on server: String, in app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "value == %@", "\(server), Disconnected · Read-only"))
    }

    private func assertSavedAccount(on server: String, in phone: E2EApp) {
        let savedRows = savedAccountRows(on: server, in: phone.app)
        let disconnected = savedRows.firstMatch
        XCTAssertTrue(phone.reveal(disconnected))
        XCTAssertEqual(savedRows.count, 1)
        XCTAssertFalse(disconnected.isSelected)
        XCTAssertFalse(phone.app.buttons["View unsent items"].exists)
        XCTAssertFalse(phone.app.buttons["Unsent prompts"].exists)
        XCTAssertFalse(phone.app.staticTexts.matching(NSPredicate(
            format: "label ==[c] %@", "Saved accounts")).firstMatch.exists)
    }

    private func assertOneAccountsSection(in app: XCUIApplication) {
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Accounts")).count, 1)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Account")).firstMatch.exists)
    }

    /// Signs in with an emailed code. The added account offers its default
    /// name, taken from the email (or `expectedName`), which is kept.
    private func signInToHosted(email: String, mailbox: URL, in phone: E2EApp,
                                waitForInbox: Bool = true, expectedName: String? = nil,
                                screenshot: String? = nil) async throws {
        struct Mail: Decodable {
            let id: String
            let to: [String]
            let subject: String
            let text: String
        }
        func messages() async throws -> [Mail] {
            let (data, response) = try await URLSession.shared.data(from: mailbox.appending(path: "messages"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode([Mail].self, from: data)
        }

        let prior = Set(try await messages().map(\.id))
        let app = phone.app
        let field = app.textFields["sign-in-email"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(email)
        app.buttons["Email me a code"].tap()
        let codeField = app.secureTextFields["sign-in-code"]
        XCTAssertTrue(codeField.waitForExistence(timeout: 15))
        let deadline = ContinuousClock.now + .seconds(30)
        var code: String?
        repeat {
            let mail = try await messages().last {
                !prior.contains($0.id) && $0.to.contains(email) && $0.subject == "Your Harklight sign-in code"
            }
            code = mail?.text.split(whereSeparator: \.isNewline).first.map(String.init)
            if code == nil { try await Task.sleep(for: .milliseconds(400)) }
        } while code == nil && ContinuousClock.now < deadline
        codeField.tap()
        codeField.typeText(try XCTUnwrap(code, "The isolated mailbox received no code."))
        app.buttons["Sign in"].tap()
        phone.nameAccount(expecting: expectedName ?? E2EApp.defaultAccountName(email: email), screenshot: screenshot)
        if waitForInbox { try phone.waitForInbox() }
    }


    private func showSecondInvitation(_ invitation: String, in phone: E2EApp) {
        openSettings(phone)
        let add = phone.app.buttons["Sign in to another account"]
        XCTAssertTrue(phone.reveal(add))
        add.tap()
        phone.submitInvitation(invitation)
    }

    /// An account signed in with a one-time code signs out: the app returns to
    /// sign-in and stays signed out after a relaunch.
    func testSignOutOfACodeSignedInAccount() async throws {
        print("Hosted auth diagnostic: ios07 fixture")
        let driver = try E2EDriver.connect(enrollPerson: false)
        let agent = try driver.hostedAgent("ios07-signout-bot")
        let message = try agent.send("request", title: "IOS-07 before sign out", extra: ["--choice", "Proceed"])

        let phone = E2EApp()
        print("Hosted auth diagnostic: ios07 sign_in")
        try await phone.signInWithHostedEmail()
        let app = phone.app
        print("Hosted auth diagnostic: ios07 message")
        XCTAssertNotNil(phone.row(titled: message.title), "the message arrives")

        print("Hosted auth diagnostic: ios07 settings")
        openSettings(phone)
        let signOut = app.buttons["Sign out…"]
        if !phone.reveal(signOut) { phone.attachScreen("settings") }
        XCTAssertTrue(signOut.exists, "Settings offers Sign out")
        signOut.tap()
        print("Hosted auth diagnostic: ios07 confirmation")
        let confirm = app.buttons["Sign out"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "signing out asks to confirm")
        confirm.tap()
        print("Hosted auth diagnostic: ios07 welcome")
        let signedOut = phone.welcome.waitForExistence(timeout: E2EApp.timeout)
        if !signedOut { phone.attachScreen("sign-out-did-not-return-to-welcome") }
        XCTAssertTrue(signedOut, "signing out returns to sign-in")
        XCTAssertFalse(phone.inboxReady.exists, "no Inbox once signed out")
        phone.attachScreen("signed-out")

        print("Hosted auth diagnostic: ios07 relaunch")
        app.terminate()
        phone.launch()
        XCTAssertTrue(phone.welcome.waitForExistence(timeout: E2EApp.timeout), "a cold relaunch stays signed out")
        XCTAssertFalse(phone.inboxReady.exists, "no Inbox after relaunch")
    }

    func testOwnerRevokesThisDevice() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("ios07-revoke-bot")
        let message = try agent.send("request", title: "IOS-07 before revoke", extra: ["--choice", "Proceed"])

        let phone = E2EApp()
        phone.launch()
        let device = try XCTUnwrap(
            try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "IOS-07 revoke \(driver.run)"),
            "the owner's approval names the device")
        let app = phone.app
        XCTAssertNotNil(phone.row(titled: message.title), "the message arrives")

        // The owner removes this device; the open app notices by itself.
        try driver.verb(["owner", "--person", driver.person, "revoke-device", "--device", device])
        XCTAssertTrue(phone.welcome.waitForExistence(timeout: 120), "the app leaves the account once the owner removes it")
        XCTAssertFalse(phone.inboxReady.exists, "no Inbox once removed")
        phone.attachScreen("revoked")

        // A message sent afterwards never reaches the removed device.
        let later = try agent.send("request", title: "IOS-07 after revoke", extra: ["--choice", "Proceed"])
        app.terminate()
        phone.launch()
        XCTAssertTrue(phone.welcome.waitForExistence(timeout: E2EApp.timeout), "a cold relaunch stays out of the account")
        XCTAssertFalse(text(later.title, in: app).exists, "a later message is not shown")
    }

    /// iPhone shows Settings in the Inbox toolbar; the iPad keeps it in the toolbar's More menu.
    private func openSettings(_ phone: E2EApp) {
        let app = phone.app
        let settings = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                        "inbox-settings", "Settings")).firstMatch
        if !settings.waitForExistence(timeout: 4) {
            let sidebar = app.buttons["Show Sidebar"].firstMatch
            if sidebar.exists && sidebar.isHittable { sidebar.tap() }
        }
        if !settings.waitForExistence(timeout: 5) {
            let more = app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier CONTAINS[c] %@ OR label IN %@", "Overflow", ["More", "More Options"])).firstMatch
            if more.exists && more.isHittable {
                more.tap()
            } else if UIDevice.current.userInterfaceIdiom == .pad {
                // The portrait iPad's compact sidebar toolbar can render the ellipsis
                // without an accessibility identifier in this runtime.
                app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.213, dy: 0.046)).tap()
            }
        }
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "Settings is offered")
        phone.tapScrolling(settings)
    }

    private func closeSettings(_ phone: E2EApp) {
        let done = phone.app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                          "checkmark", "Done")).firstMatch
        if done.waitForExistence(timeout: 10) { done.tap() }
    }

    private func text(_ words: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }
}
