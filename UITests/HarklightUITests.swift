import XCTest
import UIKit
import Network
import Security
import AttentionDomain

@MainActor
final class HarklightUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    func testCompanyOfferRequiresAdvertisedMethodAndKeepsExistingSignInOptions() async throws {
        for enabled in [false, true] {
            let host = try SignInLoopbackHost(personID: "company-offer-person", captureMethods: true,
                                             companyEnabled: enabled)
            defer { host.close() }
            let app = try await launchSignup(host)
            defer { app.terminate() }
            // Passkey visibility establishes that capability discovery finished.
            XCTAssertTrue(app.buttons["Use a passkey"].waitForExistence(timeout: 15))
            XCTAssertEqual(app.buttons["sign-in-company"].exists, enabled)
            XCTAssertTrue(app.textFields["sign-in-email"].exists)
            XCTAssertTrue(app.buttons["Email me a code"].exists)
            XCTAssertTrue(app.buttons["Sign in to a Server"].exists)
            XCTAssertTrue(app.buttons["Sign in with an invite"].exists)
            attachScreenshot(enabled ? "Company offer enabled" : "Company offer absent", from: app)
            app.terminate()
        }
    }

    func testKnownCompanyLockHidesRetainedMessagesAcrossColdLaunchAndKeepsOtherAccountUsable() async throws {
        // One supported-layout setup attempt for the previously blocked iPad Inbox.
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { XCUIDevice.shared.orientation = .portrait }
        let namespace = "Harklight.company-visibility." + UUID().uuidString
        let target = try SignInLoopbackHost(personID: namespace, inboxTitle: "Saved company message")
        let sibling = try SignInLoopbackHost(personID: namespace + ".sibling", deviceID: "sibling-device",
                                             inboxTitle: "Unrelated saved message")
        defer { target.close(); sibling.close() }
        let port = try await target.start()
        let siblingPort = try await sibling.start()
        let app = signInWithCode(namespace: namespace, port: port, addAccountPort: siblingPort,
                                 additionalArguments: ["--harklight-test-no-apns"], accountName: "Company account")
        defer { app.terminate() }
        func message(_ title: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(
                format: "(identifier BEGINSWITH %@ OR identifier BEGINSWITH %@ OR identifier IN %@) AND label CONTAINS %@",
                "request-row-", "progress-row-", ["inbox-fyi", "replied-fyi"], title)).firstMatch
        }
        func coldLaunch() {
            app.terminate()
            app.launch()
            revealSignedInInbox(in: app)
        }
        let saved = message("Saved company message")
        XCTAssertTrue(saved.waitForExistence(timeout: 20), app.debugDescription)
        target.setCompanyAccess(locked: nil, paused: true)
        coldLaunch()
        XCTAssertTrue(saved.waitForExistence(timeout: 20), "A legacy generic pause keeps saved messages available.")
        target.setCompanyAccess(locked: false, paused: true)
        coldLaunch()
        XCTAssertTrue(saved.waitForExistence(timeout: 20), "Administrator/billing-only pauses do not hide company messages.")

        // Learn the hold while an existing message surface is open.
        saved.tap()
        target.setCompanyAccess(locked: true, paused: true)
        XCUIDevice.shared.press(.home)
        app.activate()
        let locked = app.descendants(matching: .any).matching(identifier: "company-account-locked").firstMatch
        XCTAssertTrue(locked.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertFalse(saved.exists)
        XCTAssertFalse(app.staticTexts["A stored message."].exists)
        target.setMeUnavailable(true)
        coldLaunch()
        XCTAssertTrue(locked.waitForExistence(timeout: 15), "Known hidden state is applied before a failed refresh.")
        XCTAssertFalse(saved.exists)

        app.buttons["company-account-locked-settings"].tap()
        let add = app.buttons["Sign in to another account"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let finishPopover = app.otherElements["PopoverDismissRegion"].firstMatch.exists
        enterSignInCode(in: app, finishEditingBeforeTap: finishPopover)
        saveAccountName(in: app, renameTo: "Unrelated account")
        XCTAssertTrue(message("Unrelated saved message").waitForExistence(timeout: 20), app.debugDescription)
        signInJourneySettings(in: app).tap()
        XCTAssertTrue(app.buttons["Company account"].waitForExistence(timeout: 10))
        app.buttons["Company account"].tap()
        XCTAssertTrue(locked.waitForExistence(timeout: 20))
        XCTAssertFalse(saved.exists)

        target.setMeUnavailable(false)
        target.setCompanyAccess(locked: false, paused: true)
        let previousMeReads = target.companyAccessMeReads
        coldLaunch()
        let observedRemainingPause = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in target.companyAccessMeReads > previousMeReads }, object: nil)
        let remainingPauseResult = await XCTWaiter.fulfillment(of: [observedRemainingPause], timeout: 20)
        XCTAssertEqual(remainingPauseResult, .completed)
        XCTAssertTrue(locked.waitForExistence(timeout: 20), "Clearing company while another hold remains does not reveal.")
        target.setCompanyAccess(locked: nil, paused: false)
        coldLaunch()
        XCTAssertTrue(saved.waitForExistence(timeout: 30), "Matching authenticated active access restores held content.")
        XCTAssertFalse(locked.exists)
        signInJourneySettings(in: app).tap()
        XCTAssertTrue(app.buttons["Unrelated account"].waitForExistence(timeout: 10))
        app.buttons["Unrelated account"].tap()
        XCTAssertTrue(message("Unrelated saved message").waitForExistence(timeout: 20))
    }

    func testCompanyContactHelpFollowsOnlyItsProfileAcrossEditsRemovalAndColdLaunch() async throws {
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { XCUIDevice.shared.orientation = .portrait }
        let namespace = "Harklight.company-help." + UUID().uuidString
        let target = try SignInLoopbackHost(personID: namespace, inboxTitle: "North saved message")
        let sibling = try SignInLoopbackHost(personID: namespace + ".sibling", deviceID: "south-device",
                                             inboxTitle: "South saved message")
        defer { target.close(); sibling.close() }
        let port = try await target.start(); let otherPort = try await sibling.start()
        let app = signInWithCode(namespace: namespace, port: port, addAccountPort: otherPort,
            additionalArguments: ["--harklight-test-no-apns"], accountName: "North account")
        defer { app.terminate() }
        let locked = app.descendants(matching: .any).matching(identifier: "company-account-locked").firstMatch
        let fallback = app.staticTexts["company-sign-in-help-fallback"]
        let name = app.staticTexts["company-sign-in-help-name"]
        let email = app.descendants(matching: .any).matching(identifier: "company-sign-in-help-email").firstMatch
        func coldLaunch() { app.terminate(); app.launch(); revealSignedInInbox(in: app) }
        func refresh() { XCUIDevice.shared.press(.home); app.activate() }
        func assertContact(_ expectedName: String?, _ expectedEmail: String?) {
            XCTAssertTrue(locked.waitForExistence(timeout: 25), app.debugDescription)
            if let expectedName {
                let matchingName = app.staticTexts.matching(identifier: "company-sign-in-help-name")
                    .matching(NSPredicate(format: "label CONTAINS %@", expectedName)).firstMatch
                XCTAssertTrue(matchingName.waitForExistence(timeout: 20), app.debugDescription)
            } else { XCTAssertTrue(name.waitForNonExistence(timeout: 20), app.debugDescription) }
            if let expectedEmail {
                let matchingEmail = app.descendants(matching: .any).matching(identifier: "company-sign-in-help-email")
                    .matching(NSPredicate(format: "label == %@", expectedEmail)).firstMatch
                XCTAssertTrue(matchingEmail.waitForExistence(timeout: 20), app.debugDescription)
            } else { XCTAssertTrue(email.waitForNonExistence(timeout: 20), app.debugDescription) }
            if expectedName == nil && expectedEmail == nil {
                XCTAssertTrue(fallback.waitForExistence(timeout: 15), app.debugDescription)
                XCTAssertEqual(fallback.label, "For sign-in help, contact your company's sign-in administrator.")
            } else { XCTAssertFalse(fallback.exists) }
            XCTAssertTrue(app.staticTexts["Saved messages are hidden on this device. Their local copy is kept."].exists)
            XCTAssertTrue(app.buttons["company-account-locked-settings"].exists)
        }
        target.setCompanyContact(name: "North help", email: "help@north.example.test")
        target.setCompanyAccess(locked: true, paused: true)
        refresh()
        assertContact("North help", "help@north.example.test")
        attachScreenshot("Configured company help", from: app)
        target.setMeUnavailable(true)
        coldLaunch()
        assertContact("North help", "help@north.example.test")
        target.setMeUnavailable(false)
        target.setCompanyContact(name: "North name only")
        coldLaunch()
        assertContact("North name only", nil)
        target.setCompanyContact(email: "email-only@north.example.test")
        coldLaunch()
        assertContact(nil, "email-only@north.example.test")
        target.setCompanyContact()
        coldLaunch()
        assertContact(nil, nil)
        attachScreenshot("Company help administrator fallback after removal", from: app)
        target.setCompanyContact(name: "  ", email: " ")
        coldLaunch()
        assertContact(nil, nil)
        app.buttons["company-account-locked-settings"].tap()
        XCTAssertTrue(app.buttons["Sign in to another account"].waitForExistence(timeout: 10))
        app.buttons["Sign in to another account"].tap()
        enterSignInCode(in: app, finishEditingBeforeTap: app.otherElements["PopoverDismissRegion"].firstMatch.exists)
        saveAccountName(in: app, renameTo: "South account")
        XCTAssertFalse(locked.exists)
        XCTAssertFalse(name.exists)
        sibling.setCompanyContact(name: "South help", email: "help@south.example.test")
        sibling.setCompanyAccess(locked: true, paused: true)
        refresh()
        assertContact("South help", "help@south.example.test")
        app.buttons["company-account-locked-settings"].tap()
        XCTAssertTrue(app.buttons["North account"].waitForExistence(timeout: 10))
        app.buttons["North account"].tap()
        assertContact(nil, nil)
        target.setCompanyContact(name: "North edited", email: "edited@north.example.test")
        coldLaunch()
        assertContact("North edited", "edited@north.example.test")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "South help")).firstMatch.exists)
        target.setCompanyAccess(locked: false, paused: false)
        coldLaunch()
        XCTAssertTrue(locked.waitForNonExistence(timeout: 25), app.debugDescription)
        XCTAssertFalse(name.exists)
        XCTAssertTrue(signInJourneySettings(in: app).waitForExistence(timeout: 15), app.debugDescription)
        signInJourneySettings(in: app).tap()
        XCTAssertTrue(app.buttons["South account"].waitForExistence(timeout: 10))
        app.buttons["South account"].tap()
        assertContact("South help", "help@south.example.test")
    }

    /// Opt-in paired producer journey. The private coordinator uses ordinary admin controls.
    func testGenuineCompanyHelpOnRetainedProfilesAcrossContactChangesAndRecovery() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["HARKLIGHT_COMPANY_HELP_ORIGIN"],
              let control = environment["HARKLIGHT_COMPANY_HELP_CONTROL"].flatMap(URL.init(string:)) else {
            throw XCTSkip("Requires the exact isolated company contact producer fixture.")
        }
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { XCUIDevice.shared.orientation = .portrait }
        func command(_ value: [String: Any]) async throws -> Any {
            var request = URLRequest(url: control)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: value)
            request.timeoutInterval = 120
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, "Private fixture operation failed.")
            return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        }
        let configurationValue = try await command(["op": "configuration"])
        let configuration = try XCTUnwrap(configurationValue as? [String: Any])
        let mode = try XCTUnwrap(configuration["mode"] as? String)
        XCTAssertTrue(["hosted", "self_hosted"].contains(mode))
        let profiles = try XCTUnwrap(configuration["profiles"] as? [String: [String: String]])
        let contacts = try XCTUnwrap(configuration["contacts"] as? [String: [String: String]])
        func profile(_ key: String, _ field: String) throws -> String {
            try XCTUnwrap(profiles[key]?[field], "Missing public fixture profile metadata.")
        }
        func expectedContact(_ stage: String) throws -> [String: String] {
            try XCTUnwrap(contacts[stage], "Missing public expected contact metadata.")
        }
        // Require each representation so a fixture cannot silently skip an approved case.
        func requiredContact(_ stage: String, fields: Set<String>) throws -> [String: String] {
            let value = try expectedContact(stage)
            return try XCTUnwrap(Set(value.keys) == fields && value.values.allSatisfy {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            } ? value : nil, "Unexpected contact representation for \(stage).")
        }
        let initialContact = try requiredContact("initial", fields: ["name", "email"])
        let editedContact = try requiredContact("edited", fields: ["name", "email"])
        XCTAssertNotEqual(editedContact["name"], initialContact["name"])
        XCTAssertNotEqual(editedContact["email"], initialContact["email"])
        XCTAssertEqual(try requiredContact("email_only", fields: ["email"]), ["email": editedContact["email"]!])
        XCTAssertEqual(try requiredContact("name_only", fields: ["name"]), ["name": editedContact["name"]!])
        XCTAssertEqual(try requiredContact("removed", fields: []), [:])
        _ = try requiredContact("off", fields: ["name", "email"])
        if mode == "hosted" {
            XCTAssertNotEqual(try requiredContact("sibling", fields: ["name", "email"]), initialContact)
        } else {
            XCTAssertEqual(try requiredContact("sibling", fields: []), [:])
        }
        func phase(_ name: String) async throws { _ = try await command(["op": "phase", "name": name]) }
        func observe(_ key: String, _ stage: String, hidden: Bool, contact: [String: String]) async throws {
            _ = try await command(["op": "observe", "profile": key, "stage": stage,
                                   "hidden": hidden, "contact": contact])
        }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-real-sign-in", "--harklight-test-no-apns"]
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_NAMESPACE"] = "Harklight.company-help-real." + UUID().uuidString
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ORIGIN"] = origin
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ADD_ORIGIN"] = origin
        let locked = app.descendants(matching: .any).matching(identifier: "company-account-locked").firstMatch
        func settings() -> XCUIElement {
            locked.exists ? app.buttons["company-account-locked-settings"] : signInJourneySettings(in: app)
        }
        func coldLaunch() { app.terminate(); app.launch(); revealSignedInInbox(in: app) }
        func refresh() { XCUIDevice.shared.press(.home); app.activate() }
        func message(_ key: String) throws -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(
                format: "(identifier BEGINSWITH %@ OR identifier BEGINSWITH %@ OR identifier IN %@) AND label CONTAINS %@",
                "request-row-", "progress-row-", ["inbox-fyi", "replied-fyi"], try profile(key, "title"))).firstMatch
        }
        func choose(_ key: String) throws {
            let button = settings()
            XCTAssertTrue(button.waitForExistence(timeout: 15), app.debugDescription)
            button.tap()
            let account = app.buttons[try profile(key, "label")]
            XCTAssertTrue(account.waitForExistence(timeout: 15), app.debugDescription)
            account.tap()
        }
        func enroll(_ key: String) async throws {
            let secret: String
            if mode == "hosted" {
                let mark = try await command(["op": "mail-mark", "profile": key])
                let email = app.textFields["sign-in-email"]
                XCTAssertTrue(email.waitForExistence(timeout: 20), app.debugDescription)
                email.tap(); email.typeText(try profile(key, "email"))
                if app.otherElements["PopoverDismissRegion"].firstMatch.exists { email.typeText("\n") }
                app.buttons["Email me a code"].tap()
                XCTAssertTrue(app.secureTextFields["sign-in-code"].waitForExistence(timeout: 25))
                let delivered = try await command(["op": "mail-code", "profile": key, "mark": mark])
                secret = try XCTUnwrap(delivered as? String)
            } else {
                let serverOption = app.buttons["Sign in to a Server"]
                XCTAssertTrue(serverOption.waitForExistence(timeout: 20), app.debugDescription)
                serverOption.tap()
                let address = app.textFields["sign-in-server"]
                XCTAssertTrue(address.waitForExistence(timeout: 15))
                address.tap(); address.typeText(origin)
                app.buttons["Continue"].tap()
                XCTAssertTrue(app.secureTextFields["sign-in-code"].waitForExistence(timeout: 25), app.debugDescription)
                let delivered = try await command(["op": "member-code", "profile": key])
                secret = try XCTUnwrap(delivered as? String)
            }
            let code = app.secureTextFields["sign-in-code"]
            code.tap(); code.typeText(secret)
            if app.otherElements["PopoverDismissRegion"].firstMatch.exists { code.typeText("\n") }
            app.buttons["Sign in"].tap()
            saveAccountName(in: app, renameTo: try profile(key, "label"), timeout: 60)
            XCTAssertTrue(try message(key).waitForExistence(timeout: 30), app.debugDescription)
        }
        func assertContact(_ value: [String: String]) {
            XCTAssertTrue(locked.waitForExistence(timeout: 30), app.debugDescription)
            let name = app.staticTexts["company-sign-in-help-name"]
            let email = app.descendants(matching: .any).matching(identifier: "company-sign-in-help-email").firstMatch
            if let expectedName = value["name"] {
                let matching = app.staticTexts.matching(identifier: "company-sign-in-help-name")
                    .matching(NSPredicate(format: "label CONTAINS %@", expectedName)).firstMatch
                XCTAssertTrue(matching.waitForExistence(timeout: 30), app.debugDescription)
            } else { XCTAssertTrue(name.waitForNonExistence(timeout: 30), app.debugDescription) }
            if let expectedEmail = value["email"] {
                let matching = app.descendants(matching: .any).matching(identifier: "company-sign-in-help-email")
                    .matching(NSPredicate(format: "label == %@", expectedEmail)).firstMatch
                XCTAssertTrue(matching.waitForExistence(timeout: 30), app.debugDescription)
            } else { XCTAssertTrue(email.waitForNonExistence(timeout: 30), app.debugDescription) }
            let fallback = app.staticTexts["company-sign-in-help-fallback"]
            if value.isEmpty { XCTAssertTrue(fallback.waitForExistence(timeout: 20), app.debugDescription) }
            else { XCTAssertFalse(fallback.exists) }
            XCTAssertTrue(app.staticTexts["Saved messages are hidden on this device. Their local copy is kept."].exists)
            XCTAssertTrue(app.buttons["company-account-locked-settings"].exists)
        }
        try await phase("baseline")
        app.launch()
        defer { app.terminate() }
        let orderedProfiles = mode == "hosted" ? ["target", "sibling", "personal"] : ["target", "sibling"]
        for (index, key) in orderedProfiles.enumerated() {
            if index > 0 {
                settings().tap()
                XCTAssertTrue(app.buttons["Sign in to another account"].waitForExistence(timeout: 15))
                app.buttons["Sign in to another account"].tap()
            }
            try await enroll(key)
            try await observe(key, "enrolled", hidden: false, contact: [:])
        }
        try choose("target")
        XCTAssertTrue(try message("target").waitForExistence(timeout: 30))
        try await phase("administrator-hold")
        coldLaunch()
        XCTAssertTrue(try message("target").waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertFalse(locked.exists)
        try await observe("target", "ordinary-pause", hidden: false, contact: [:])
        try await phase("company-hold")
        refresh()
        let initial = try expectedContact("initial")
        assertContact(initial)
        XCTAssertFalse(try message("target").exists)
        try await observe("target", "held", hidden: true, contact: initial)
        attachScreenshot("Real configured company help", from: app)
        _ = try await command(["op": "network", "enabled": false])
        coldLaunch()
        assertContact(initial)
        try await observe("target", "cold-offline", hidden: true, contact: initial)
        attachScreenshot("Retained company help after offline cold launch", from: app)
        _ = try await command(["op": "network", "enabled": true])
        for (stage, operation) in [("edited", "contact-edited"), ("email_only", "contact-email-only"),
                                   ("name_only", "contact-name-only"), ("removed", "contact-removed"),
                                   ("off", "company-off")] {
            try await phase(operation)
            coldLaunch()
            let contact = try expectedContact(stage)
            assertContact(contact)
            try await observe("target", stage, hidden: true, contact: contact)
        }
        attachScreenshot("Company help retained with company sign-in off", from: app)
        for key in orderedProfiles.dropFirst() {
            try choose(key)
            if mode == "hosted" && key == "sibling" {
                let other = try expectedContact("sibling")
                assertContact(other)
                try await observe(key, "other-company-held", hidden: true, contact: other)
            } else {
                XCTAssertTrue(try message(key).waitForExistence(timeout: 30), app.debugDescription)
                XCTAssertFalse(locked.exists)
                try await observe(key, "unrelated-active", hidden: false, contact: [:])
            }
        }
        try choose("target")
        assertContact(try expectedContact("off"))
        try await phase("fresh-company-proof")
        coldLaunch()
        assertContact([:])
        try await observe("target", "independent-pause", hidden: true, contact: [:])
        try await phase("final-release")
        coldLaunch()
        XCTAssertTrue(locked.waitForNonExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(try message("target").waitForExistence(timeout: 30), app.debugDescription)
        try await observe("target", "recovered", hidden: false, contact: [:])
        attachScreenshot("Same saved message after effective recovery", from: app)
    }

    /// Opt-in joined journey: the external fixture controls real holds; the app uses normal native APIs.
    func testGenuineCompanyLockRetainsSavedMessagesAndRecoversAlongsideAnotherAccount() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["HARKLIGHT_COMPANY_CACHE_ORIGIN"],
              let control = environment["HARKLIGHT_COMPANY_CACHE_CONTROL"].flatMap(URL.init(string:)) else {
            throw XCTSkip("Requires the isolated company-lock Server fixture and phase coordinator.")
        }
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { XCUIDevice.shared.orientation = .portrait }
        func command(_ value: [String: Any]) async throws -> Any {
            var request = URLRequest(url: control)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: value)
            request.timeoutInterval = 90
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, "Fixture operation failed.")
            return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        }
        func phase(_ name: String) async throws { _ = try await command(["op": "phase", "name": name]) }
        func observe(_ profile: String, _ stage: String, hidden: Bool) async throws {
            _ = try await command(["op": "observe", "profile": profile, "stage": stage, "hidden": hidden])
        }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-real-sign-in", "--harklight-test-no-apns"]
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_NAMESPACE"] = "Harklight.company-cache-joined." + UUID().uuidString
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ORIGIN"] = origin
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ADD_ORIGIN"] = origin
        func signIn(_ profile: String, email address: String, name: String) async throws {
            let mark = try await command(["op": "mail-mark", "profile": profile])
            let email = app.textFields["sign-in-email"]
            XCTAssertTrue(email.waitForExistence(timeout: 15), app.debugDescription)
            email.tap(); email.typeText(address)
            if app.otherElements["PopoverDismissRegion"].firstMatch.exists { email.typeText("\n") }
            app.buttons["Email me a code"].tap()
            let code = app.secureTextFields["sign-in-code"]
            XCTAssertTrue(code.waitForExistence(timeout: 20))
            let delivered = try await command(["op": "mail-code", "profile": profile, "mark": mark])
            let value = try XCTUnwrap(delivered as? String)
            code.tap(); code.typeText(value)
            if app.otherElements["PopoverDismissRegion"].firstMatch.exists { code.typeText("\n") }
            app.buttons["Sign in"].tap()
            saveAccountName(in: app, renameTo: name)
        }
        func message(_ title: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(
                format: "(identifier BEGINSWITH %@ OR identifier BEGINSWITH %@ OR identifier IN %@) AND label CONTAINS %@",
                "request-row-", "progress-row-", ["inbox-fyi", "replied-fyi"], title)).firstMatch
        }
        func coldLaunch() { app.terminate(); app.launch(); revealSignedInInbox(in: app) }
        func refresh() { XCUIDevice.shared.press(.home); app.activate() }
        let title = "i1029 saved target message"
        let siblingTitle = "i1029 unrelated message"
        let locked = app.descendants(matching: .any).matching(identifier: "company-account-locked").firstMatch
        try await phase("baseline")
        app.launch()
        defer { app.terminate() }
        try await signIn("target", email: "sam@company.e2e.test", name: "Company fixture")
        XCTAssertTrue(message(title).waitForExistence(timeout: 30), app.debugDescription)
        try await observe("target", "saved", hidden: false)
        attachScreenshot("Joined target saved message before hold", from: app)
        try await phase("administrator-hold")
        coldLaunch()
        XCTAssertTrue(message(title).waitForExistence(timeout: 25), "Administrator-only pause retains ordinary saved visibility.")
        try await observe("target", "administrator-only", hidden: false)
        try await phase("administrator-release")
        coldLaunch()
        XCTAssertTrue(message(title).waitForExistence(timeout: 25))
        message(title).tap()
        try await phase("company-hold")
        refresh()
        XCTAssertTrue(locked.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertFalse(message(title).exists)
        try await observe("target", "hidden", hidden: true)
        coldLaunch()
        XCTAssertTrue(locked.waitForExistence(timeout: 25))
        XCTAssertFalse(message(title).exists)
        try await observe("target", "cold-hidden", hidden: true)
        attachScreenshot("Joined target hidden after cold launch", from: app)
        app.buttons["company-account-locked-settings"].tap()
        XCTAssertTrue(app.buttons["Sign in to another account"].waitForExistence(timeout: 10))
        app.buttons["Sign in to another account"].tap()
        try await signIn("sibling", email: "i1029-unrelated@e2e.test", name: "Unrelated fixture")
        XCTAssertTrue(message(siblingTitle).waitForExistence(timeout: 30), app.debugDescription)
        try await observe("sibling", "usable-during-company-hold", hidden: false)
        signInJourneySettings(in: app).tap()
        XCTAssertTrue(app.buttons["Company fixture"].waitForExistence(timeout: 10))
        app.buttons["Company fixture"].tap()
        XCTAssertTrue(locked.waitForExistence(timeout: 20))
        try await phase("independent-hold")
        try await phase("fresh-company-proof")
        coldLaunch()
        XCTAssertTrue(locked.waitForExistence(timeout: 25))
        try await observe("target", "independent-pause", hidden: true)
        try await phase("final-release")
        coldLaunch()
        XCTAssertTrue(message(title).waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertFalse(locked.exists)
        try await observe("target", "recovered", hidden: false)
        attachScreenshot("Joined target message after confirmed recovery", from: app)
        signInJourneySettings(in: app).tap()
        XCTAssertTrue(app.buttons["Unrelated fixture"].waitForExistence(timeout: 10))
        app.buttons["Unrelated fixture"].tap()
        XCTAssertTrue(message(siblingTitle).waitForExistence(timeout: 25))
        try await observe("sibling", "usable-after-recovery", hidden: false)
    }

    /// Opt-in visual evidence for the approved sign-in flow; uses only the local TLS fixture.
    func testCaptureApprovedSignInScreens() async throws {
        guard ProcessInfo.processInfo.environment["HARKLIGHT_CAPTURE_SIGNIN"] == "1" else {
            throw XCTSkip("Run explicitly to capture sign-in design evidence.")
        }
        let host = try SignInLoopbackHost(personID: "sample-account", offersAccountChoice: true,
                                           interruptFirstRedemption: true, captureMethods: true)
        defer { host.close() }
        let app = try await launchSignup(host)
        defer { app.terminate() }
        XCTAssertTrue(app.textFields["sign-in-email"].waitForExistence(timeout: 10))
        attachScreenshot("01-sign-in", from: app)
        app.buttons["Email me a code"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.textFields["sign-in-email"].typeText("you@example.com")
        app.buttons["Email me a code"].tap()
        let code = app.secureTextFields["sign-in-code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        // Tap the heading to dismiss the email keyboard before the empty code capture.
        app.staticTexts["Enter your sign-in code"].tap()
        attachScreenshot("02-email-code", from: app)
        code.tap()
        code.typeText("12345678")
        app.buttons["Sign in"].tap()
        XCTAssertTrue(app.buttons["Home account"].waitForExistence(timeout: 10))
        attachScreenshot("03-choose-account", from: app)
        app.buttons["Home account"].tap()
        XCTAssertTrue(app.buttons["Try again"].waitForExistence(timeout: 15))
        attachScreenshot("04-opening-account-retry", from: app)
        app.buttons["Sign-in options"].tap()
        app.buttons["Sign in to a Server"].tap()
        let server = app.textFields["sign-in-server"]
        XCTAssertTrue(server.waitForExistence(timeout: 10))
        attachScreenshot("05-server-address", from: app)
        server.tap()
        server.typeText("https://localhost:\(host.portForCapture)")
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.secureTextFields["sign-in-code"].waitForExistence(timeout: 10))
        attachScreenshot("06-server-code", from: app)
        app.buttons["Change server"].tap()
        app.buttons["Sign-in options"].tap()
        app.buttons["Sign in with an invite"].tap()
        XCTAssertTrue(app.secureTextFields["Invitation link"].waitForExistence(timeout: 10))
        attachScreenshot("07-invitation", from: app)
        app.terminate()

        let signup = try SignInLoopbackHost(personID: "sample-signup", signupMode: 1)
        defer { signup.close() }
        let signupApp = try await launchSignup(signup)
        defer { signupApp.terminate() }
        XCTAssertTrue(signupApp.buttons["hosted-sign-up"].waitForExistence(timeout: 15))
        attachScreenshot("08-signup-offered", from: signupApp)
        try openSignupBrowser(in: signupApp)
        attachScreenshot("09-signup-sheet", from: signupApp)
        signupApp.buttons["Cancel"].tap()
        signupApp.terminate()
        signupApp.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        signupApp.launch()
        let signupButton = signupApp.buttons["hosted-sign-up"]
        XCTAssertTrue(signupButton.waitForExistence(timeout: 15))
        for _ in 0..<6 where !signupButton.isHittable { signupApp.swipeUp() }
        XCTAssertTrue(signupButton.isHittable, "Signup stays reachable at the largest accessibility text size.")
        XCTAssertTrue(signupApp.staticTexts["New to Harklight?"].exists)
        attachScreenshot("10-signup-accessibility", from: signupApp)
    }

    func testCaptureSignInLandscapeKeyboard() async throws {
        guard ProcessInfo.processInfo.environment["HARKLIGHT_CAPTURE_SIGNIN"] == "1" else {
            throw XCTSkip("Run explicitly to capture landscape keyboard evidence.")
        }
        let host = try SignInLoopbackHost(personID: "sample-landscape", captureMethods: true)
        defer { host.close() }
        let app = try await launchSignup(host)
        defer { app.terminate() }
        await setSignInOrientation(.landscapeLeft, in: app)
        let email = app.textFields["sign-in-email"]
        XCTAssertTrue(email.waitForExistence(timeout: 10))
        email.tap()
        email.typeText("you@example.com")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        for _ in 0..<3 where app.buttons["Email me a code"].frame.maxY > keyboard.frame.minY {
            scrollSignInAboveKeyboard(in: app)
        }
        XCTAssertTrue(keyboard.exists)
        try await attachDeviceScreenshot("landscape-email-keyboard")
        let emailVisible = app.buttons["Email me a code"].frame.maxY <= keyboard.frame.minY
        await setSignInOrientation(.portrait, in: app)
        app.buttons["Email me a code"].tap()
        let code = app.secureTextFields["sign-in-code"]
        XCTAssertTrue(code.waitForExistence(timeout: 15))
        await setSignInOrientation(.landscapeLeft, in: app)
        code.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        for _ in 0..<3 where app.buttons["Sign in"].frame.maxY > keyboard.frame.minY {
            scrollSignInAboveKeyboard(in: app)
        }
        XCTAssertTrue(keyboard.exists)
        try await attachDeviceScreenshot("landscape-code-keyboard")
        let codeVisible = app.buttons["Sign in"].frame.maxY <= keyboard.frame.minY
        await setSignInOrientation(.portrait, in: app)
        code.typeText("00000000")
        app.buttons["Sign in"].tap()
        let error = app.staticTexts["That code didn’t work. Check the code or request a new one."]
        XCTAssertTrue(error.waitForExistence(timeout: 10))
        await setSignInOrientation(.landscapeLeft, in: app)
        code.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        for _ in 0..<3 where error.frame.maxY > keyboard.frame.minY {
            scrollSignInAboveKeyboard(in: app)
        }
        XCTAssertTrue(keyboard.exists, "The error can be read by scrolling while the keyboard stays open.")
        try await attachDeviceScreenshot("landscape-code-error-keyboard")
        let errorVisible = error.frame.maxY <= keyboard.frame.minY
        XCTAssertTrue(emailVisible, "Email submission remains above the landscape keyboard.")
        XCTAssertTrue(codeVisible, "Code submission remains above the landscape keyboard.")
        XCTAssertTrue(errorVisible, "The code error remains above the landscape keyboard.")
    }

    private func scrollSignInAboveKeyboard(in app: XCUIApplication) {
        let scroll = app.scrollViews.firstMatch.frame
        let keyboard = app.keyboards.firstMatch.frame
        // The accessibility scroll rectangle can include space covered by the keyboard.
        let visibleBottom = min(scroll.maxY, keyboard.minY)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: scroll.midX, dy: scroll.minY + (visibleBottom - scroll.minY) * 0.65))
        let end = origin.withOffset(CGVector(dx: scroll.midX, dy: scroll.minY + (visibleBottom - scroll.minY) * 0.2))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    private func setSignInOrientation(_ orientation: UIDeviceOrientation, in app: XCUIApplication) async {
        XCUIDevice.shared.orientation = orientation
        let landscape = orientation == .landscapeLeft || orientation == .landscapeRight
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let frame = app.windows.firstMatch.frame
            let keyboard = app.keyboards.firstMatch
            let rotated = landscape ? frame.width > frame.height : frame.height > frame.width
            return rotated && (!keyboard.exists || (keyboard.frame.maxY <= frame.height + 1 && keyboard.frame.width <= frame.width + 1))
        }, object: nil)
        let result = await XCTWaiter.fulfillment(of: [ready], timeout: 10)
        XCTAssertEqual(result, .completed, "Wait for the window and keyboard to finish rotating.")
    }

    private func attachDeviceScreenshot(_ name: String) async throws {
        // Allow the keyboard's final visual frame to be painted before the design capture.
        try await Task.sleep(for: .milliseconds(600))
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testRealSessionSignInAndColdRelaunchOpenInbox() async throws {
        let namespace = "Harklight.sign-in-ui." + UUID().uuidString
        let title = "Saved before cold launch"
        let host = try SignInLoopbackHost(personID: namespace, inboxTitle: title)
        defer { host.close() }
        let port = try await host.start()
        let app = signInWithCode(namespace: namespace, port: port)
        defer { app.terminate() }
        func assertSavedFYI() {
            let digest = app.buttons["inbox-fyi"]
            XCTAssertTrue(digest.waitForExistence(timeout: 20), "The synthetic Inbox baseline is visible.")
            digest.tap()
            let row = app.descendants(matching: .any)["fyi-row-saved-before-launch"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 15), "The digest contains the saved message.")
        }
        assertSavedFYI()
        XCTAssertTrue(host.completedSignIn, "The form must verify a code and redeem a real sign-in transaction.")
        let firstFeed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            host.feedCursors.contains("23")
        }, object: nil)
        let firstFeedResult = await XCTWaiter.fulfillment(of: [firstFeed], timeout: 15)
        XCTAssertEqual(firstFeedResult, .completed, "The first feed opens at the saved baseline.")
        XCTAssertEqual(host.inboxReads, 1)

        app.navigationBars["FYIs"].buttons["BackButton"].tap()
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 10))
        app.terminate()
        let firstFeedCount = host.feedCursors.count
        app.launch()
        revealSignedInInbox(in: app)
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 20), app.debugDescription)
        assertSavedFYI()
        let resumedFeed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            host.feedCursors.dropFirst(firstFeedCount).contains("23")
        }, object: nil)
        let resumedFeedResult = await XCTWaiter.fulfillment(of: [resumedFeed], timeout: 15)
        XCTAssertEqual(resumedFeedResult, .completed, "The relaunched app resumes at the persisted cursor.")
        XCTAssertEqual(host.inboxReads, 1, "A cold launch with a valid saved model needs no new baseline.")
        XCTAssertFalse(app.staticTexts["Sign in"].exists)
        XCTAssertFalse(app.staticTexts["Welcome to Harklight"].exists)
    }

    func testHostedSignupDisabledAndServerSignInHasNoSignup() async throws {
        let host = try SignInLoopbackHost(personID: UUID().uuidString)
        defer { host.close() }
        let app = try await launchSignup(host)
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Email me a code"].waitForExistence(timeout: 10))
        let seeded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in host.startedNativeSignIn }, object: nil)
        let seededResult = await XCTWaiter.fulfillment(of: [seeded], timeout: 10)
        XCTAssertEqual(seededResult, .completed)
        XCTAssertFalse(app.buttons["hosted-sign-up"].exists)
        app.buttons["Sign in to a Server"].tap()
        XCTAssertTrue(app.textFields["sign-in-server"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["hosted-sign-up"].exists)
    }

    func testHostedSignupWithoutCardOpensAccountAndPersists() async throws {
        try await signupJourney(card: false)
    }

    func testHostedSignupWithCardOpensAccountAndPersists() async throws {
        try await signupJourney(card: true)
    }

    func testHostedSignupCancelReturnsToSignIn() async throws {
        let host = try SignInLoopbackHost(personID: UUID().uuidString, signupMode: 1)
        defer { host.close() }
        let app = try await launchSignup(host)
        defer { app.terminate() }
        try openSignupBrowser(in: app)
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), app.debugDescription)
        cancel.tap()
        XCTAssertTrue(app.buttons["hosted-sign-up"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Email me a code"].exists)
        XCTAssertFalse(host.completedSignIn)
    }

    func testHostedSignupUsesFreshTransactionAfterProbeExpiresAndAfterCancel() async throws {
        let host = try SignInLoopbackHost(personID: UUID().uuidString, signupMode: 2)
        defer { host.close() }
        let app = try await launchSignup(host)
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["hosted-sign-up"].waitForExistence(timeout: 15))
        // Expire the appearance probe without waiting for the real pending window.
        host.expireSignupTransactions()
        try openSignupBrowser(in: app)
        XCTAssertTrue(app.webViews.links["Create account"].waitForExistence(timeout: 10), app.debugDescription)
        let firstTap = host.signupBrowserTransaction
        XCTAssertEqual(firstTap, "ui-sign-in-2")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["hosted-sign-up"].waitForExistence(timeout: 10))
        host.expireSignupTransactions()
        try openSignupBrowser(in: app)
        let create = app.webViews.links["Create account"]
        XCTAssertTrue(create.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(host.signupBrowserTransaction, "ui-sign-in-3")
        create.tap()
        let card = app.webViews.links["Save card and continue"]
        XCTAssertTrue(card.waitForExistence(timeout: 10), app.debugDescription)
        card.tap()
        saveAccountName(in: app)
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(host.completedSignIn, "The freshly minted browser transaction must also be used at exchange.")
    }

    private func launchSignup(_ host: SignInLoopbackHost) async throws -> XCUIApplication {
        let port = try await host.start()
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-real-sign-in", "--harklight-test-no-apns"]
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_NAMESPACE"] = "Harklight.signup-ui." + UUID().uuidString
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ORIGIN"] = "https://localhost:\(port)"
        app.launch()
        return app
    }

    private func openSignupBrowser(in app: XCUIApplication) throws {
        XCTAssertTrue(showSignupBrowser(in: app), app.debugDescription)
    }

    private func showSignupBrowser(in app: XCUIApplication) -> Bool {
        let signup = app.buttons["hosted-sign-up"]
        guard signup.waitForExistence(timeout: 15) else { return false }
        signup.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if springboard.buttons["Continue"].waitForExistence(timeout: 3) {
            springboard.buttons["Continue"].tap()
        }
        return app.webViews.firstMatch.waitForExistence(timeout: 15)
    }

    private func signupJourney(card: Bool) async throws {
        let host = try SignInLoopbackHost(personID: UUID().uuidString, signupMode: card ? 2 : 1)
        defer { host.close() }
        let app = try await launchSignup(host)
        defer { app.terminate() }
        try openSignupBrowser(in: app)
        let create = app.webViews.links["Create account"]
        XCTAssertTrue(create.waitForExistence(timeout: 10), app.debugDescription)
        create.tap()
        if card {
            let collect = app.webViews.links["Save card and continue"]
            XCTAssertTrue(collect.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertFalse(host.completedSignIn)
            collect.tap()
        }
        saveAccountName(in: app)
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(host.completedSignIn)
        XCTAssertTrue(host.requestedEmails.isEmpty, "Signup must not restart the native email sign-in form.")
        app.terminate()
        app.launch()
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 20), app.debugDescription)
    }

    func testHostedAccountSettingsOpensHostedDeletionInSafari() async throws {
        let host = try SignInLoopbackHost(personID: UUID().uuidString)
        defer { host.close() }
        let app = try await openAccountActions(host, asHosted: true)
        defer { app.terminate() }

        XCTAssertTrue(app.buttons["Delete"].firstMatch.exists, "Device-local deletion is a separate action.")
        let deleteHosted = app.descendants(matching: .any)["Delete Hosted Account"].firstMatch
        XCTAssertTrue(deleteHosted.waitForExistence(timeout: 5))
        attachScreenshot("Hosted account deletion action", from: app)
        deleteHosted.tap()

        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15))
        let requested = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !host.deletionTargets.isEmpty
        }, object: nil)
        let result = await XCTWaiter.fulfillment(of: [requested], timeout: 15)
        XCTAssertEqual(result, .completed)
        XCTAssertTrue(host.deletionTargets.allSatisfy { $0 == "/account/delete" },
                      "Safari must open the direct deletion page without account data in the URL.")
        app.activate()
        XCTAssertFalse(app.staticTexts["Delete account from this iPhone?"].exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Actions for ")).firstMatch.exists,
                      "Opening the Hosted page must keep the local account.")
    }

    func testStandaloneAccountSettingsKeepsOnlyDeviceLocalDeletion() async throws {
        let host = try SignInLoopbackHost(personID: UUID().uuidString)
        defer { host.close() }
        let app = try await openAccountActions(host, asHosted: false)
        defer { app.terminate() }

        XCTAssertTrue(app.buttons["Delete"].firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)["Delete Hosted Account"].exists)
    }

    private func openAccountActions(_ host: SignInLoopbackHost, asHosted: Bool) async throws -> XCUIApplication {
        let (app, accountName) = try await openSignedInSettings(host, asHosted: asHosted)
        let actions = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Actions for \(accountName)")).firstMatch
        XCTAssertTrue(actions.waitForExistence(timeout: 10))
        for _ in 0..<4 where !actions.isHittable { app.swipeUp() }
        actions.tap()
        return app
    }

    func testHostedSettingsConnectAnAgentOpensWebSetup() async throws {
        let host = try SignInLoopbackHost(personID: UUID().uuidString)
        defer { host.close() }
        let (app, _) = try await openSignedInSettings(host, asHosted: true)
        defer { app.terminate() }

        let setup = app.descendants(matching: .any)["settings-connect-agent"].firstMatch
        XCTAssertTrue(setup.waitForExistence(timeout: 10))
        for _ in 0..<4 where !setup.isHittable { app.swipeUp() }
        setup.tap()

        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15))
        let requested = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !host.agentSetupTargets.isEmpty
        }, object: nil)
        let result = await XCTWaiter.fulfillment(of: [requested], timeout: 15)
        XCTAssertEqual(result, .completed)
        XCTAssertTrue(host.agentSetupTargets.allSatisfy { $0 == "/account/agents" },
                      "Safari opens the setup page on the selected origin without account data in the URL.")

        app.activate()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    func testStandaloneSettingsConnectAnAgentKeepsNativeInstructions() async throws {
        let host = try SignInLoopbackHost(personID: UUID().uuidString)
        defer { host.close() }
        let (app, _) = try await openSignedInSettings(host, asHosted: false)
        defer { app.terminate() }

        let setup = app.buttons["settings-connect-agent"]
        XCTAssertTrue(setup.waitForExistence(timeout: 10))
        for _ in 0..<4 where !setup.isHittable { app.swipeUp() }
        setup.tap()

        let codex = app.buttons["Codex"]
        XCTAssertTrue(codex.waitForExistence(timeout: 10))
        codex.tap()
        XCTAssertTrue(app.staticTexts["Paste this into your agent."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(
            format: "label CONTAINS %@", "https://localhost:\(host.portForCapture)/agent-skills/SKILL.md"
        )).firstMatch.exists)

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(codex.waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    private func openSignedInSettings(_ host: SignInLoopbackHost, asHosted: Bool) async throws
        -> (XCUIApplication, String) {
        let port = try await host.start()
        let origin = "https://localhost:\(port)"
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-real-sign-in", "--harklight-test-no-apns"]
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_NAMESPACE"] = "Harklight.signed-in-settings-ui." + UUID().uuidString
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ORIGIN"] = origin
        if asHosted { app.launchEnvironment["HARKLIGHT_FIRST_AGENT_FIXTURE_ORIGIN"] = origin }
        app.launch()

        enterSignInCode(in: app)
        let accountName = saveAccountName(in: app)
        let settings = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "inbox-settings", "Settings")).firstMatch
        if !settings.waitForExistence(timeout: 4), UIDevice.current.userInterfaceIdiom == .pad {
            let sidebar = app.buttons["Show Sidebar"].firstMatch
            if sidebar.exists && sidebar.isHittable { sidebar.tap() }
            if !settings.waitForExistence(timeout: 5) {
                let more = app.descendants(matching: .any).matching(NSPredicate(
                    format: "identifier CONTAINS[c] %@ OR label IN %@",
                    "Overflow", ["More", "More Options"])).firstMatch
                if more.exists && more.isHittable {
                    more.tap()
                } else {
                    // The portrait iPad sidebar can render More without an accessibility identifier.
                    app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.213, dy: 0.046)).tap()
                }
            }
        }
        XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
        settings.tap()
        return (app, accountName)
    }

    func testNewEmailDoesNotResumeInterruptedSignIn() async throws {
        let host = try SignInLoopbackHost(personID: UUID().uuidString, interruptFirstRedemption: true)
        defer { host.close() }
        let app = try await launchWithInterruptedSignIn(host)
        defer { app.terminate() }

        let email = app.textFields["sign-in-email"]
        email.tap()
        email.typeText("second@example.invalid")
        app.buttons["Email me a code"].tap()
        let code = app.secureTextFields["sign-in-code"]
        XCTAssertTrue(code.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(host.requestedEmails, ["reader@example.invalid", "second@example.invalid"])
        XCTAssertFalse(host.completedSignIn, "The second address must authenticate before opening an account.")
        code.tap()
        code.typeText("12345678")
        app.buttons["Sign in"].tap()
        saveAccountName(in: app)
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(host.completedSignIn)
    }

    func testContinuePreviousSignInReusesSavedRedemption() async throws {
        let host = try SignInLoopbackHost(personID: UUID().uuidString, interruptFirstRedemption: true)
        defer { host.close() }
        let app = try await launchWithInterruptedSignIn(host)
        defer { app.terminate() }

        app.buttons["Continue previous sign-in"].tap()
        saveAccountName(in: app)
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(host.completedSignIn)
        XCTAssertEqual(host.requestedEmails, ["reader@example.invalid"])
        let keys = host.redemptionKeys
        XCTAssertEqual(keys.count, 2)
        XCTAssertEqual(keys.first, keys.last, "Continuation must redeem with the previously saved device proof.")
    }

    private func launchWithInterruptedSignIn(_ host: SignInLoopbackHost) async throws -> XCUIApplication {
        let port = try await host.start()
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-real-sign-in"]
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_NAMESPACE"] = "Harklight.interrupted-ui." + UUID().uuidString
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ORIGIN"] = "https://localhost:\(port)"
        app.launch()
        enterSignInCode(in: app)
        XCTAssertTrue(app.buttons["Try again"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(host.completedSignIn)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Continue previous sign-in"].waitForExistence(timeout: 10), app.debugDescription)
        return app
    }

    /// The existing browser coordinator supplies the local provider and exact callback.
    func testHostedCompanySignInAndColdRelaunchAgainstIsolatedStack() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["HARKLIGHT_HOSTED_FIXTURE_ORIGIN"],
              let attempt = environment["HARKLIGHT_E2E_SIGNUP_ATTEMPT"] else {
            throw XCTSkip("Requires the isolated Hosted company browser fixture and redirect coordinator.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-real-sign-in", "--harklight-test-no-apns",
                               "--harklight-test-signup-handoff"]
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_NAMESPACE"] = "Harklight.company-ui." + UUID().uuidString
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ORIGIN"] = origin
        app.launchEnvironment["HARKLIGHT_E2E_SIGNUP_ATTEMPT"] = attempt
        app.launch()
        defer { app.terminate() }
        let company = app.buttons["sign-in-company"]
        XCTAssertTrue(company.waitForExistence(timeout: 20), "The isolated Hosted service must advertise company sign-in.")
        company.tap()
        // Provider routing, callback transaction and intended principal are verified
        // by the existing external browser coordinator against the real stack.
        saveAccountName(in: app, timeout: 180)
        verifyHostedInbox(in: app, question: environment["HARKLIGHT_HOSTED_FIXTURE_QUESTION"])
        verifyHostedColdRelaunch(in: app)
        if testRun?.totalFailureCount == 0 {
            print("Hosted company handoff receipt: native-company-assertions")
        }
    }

    func testHostedEmailCodeAndColdRelaunchAgainstIsolatedStack() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["HARKLIGHT_HOSTED_FIXTURE_ORIGIN"],
              let emailAddress = environment["HARKLIGHT_HOSTED_FIXTURE_EMAIL"],
              let mailURL = environment["HARKLIGHT_HOSTED_FIXTURE_MAIL"].flatMap(URL.init(string:)) else {
            throw XCTSkip("Requires the isolated Hosted stack and synthetic mail sink.")
        }
        try await hostedJourney(origin: origin, emailAddress: emailAddress, mailURL: mailURL,
                                question: environment["HARKLIGHT_HOSTED_FIXTURE_QUESTION"])
    }

    func testPublicSignupAgainstIsolatedStack() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let mode = environment["HARKLIGHT_HOSTED_FIXTURE_MODE"] else {
            throw XCTSkip("Run with e2e/hosted-signup and an isolated Hosted stack.")
        }
        let origin = try XCTUnwrap(environment["HARKLIGHT_HOSTED_FIXTURE_ORIGIN"])
        let email = try XCTUnwrap(environment["HARKLIGHT_HOSTED_FIXTURE_EMAIL"])
        let mail = try XCTUnwrap(environment["HARKLIGHT_HOSTED_FIXTURE_MAIL"].flatMap(URL.init(string:)))
        try await hostedJourney(origin: origin, emailAddress: email, mailURL: mail, signup: mode)
    }

    func testHostedSignupHandoffCanaryReceivesMatchingRedirect() throws {
        try verifyHostedSignupHandoffCanary(outcome: "Signup handoff received")
    }

    func testHostedSignupHandoffCanaryRejectsMismatchedRedirect() throws {
        try verifyHostedSignupHandoffCanary(outcome: "Signup handoff rejected; still pending",
                                           cancelAfterObservation: true)
    }

    func testHostedSignupHandoffCanaryRejectsInvalidAttempt() throws {
        try verifyHostedSignupHandoffCanary(outcome: "Signup handoff unavailable", invalidAttempt: true)
    }

    private func verifyHostedSignupHandoffCanary(outcome: String, invalidAttempt: Bool = false,
                                                cancelAfterObservation: Bool = false) throws {
        guard let token = ProcessInfo.processInfo.environment["HARKLIGHT_E2E_SIGNUP_ATTEMPT"] else {
            throw XCTSkip("Requires the isolated signup handoff coordinator.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-signup-handoff-canary", "--harklight-test-no-apns"]
        app.launchEnvironment["HARKLIGHT_E2E_SIGNUP_ATTEMPT"] = invalidAttempt ? "invalid" : token
        app.launch()
        defer { app.terminate() }
        _ = try XCTUnwrap(app.staticTexts[outcome].waitForExistence(timeout: 30) ? true : nil,
                          "The isolated signup handoff must report the expected outcome.")
        if cancelAfterObservation {
            XCTAssertFalse(app.staticTexts["Signup handoff received"].exists)
            XCTAssertFalse(app.staticTexts["Signup handoff cancelled"].exists)
            app.buttons["Cancel signup handoff"].tap()
            XCTAssertTrue(app.staticTexts["Signup handoff cancelled"].waitForExistence(timeout: 5))
        }
    }

    // XCTest-only faults used by the isolated no-card qualification.
    private enum SignupKeyboardProbe: String {
        case initial, partial, freshFormUnavailable, freshFocusUnavailable, mismatch
        case codeFocusUnavailable, codePartial, codeUnreadable, codeMismatch

        var expectedCodeFailure: String? {
            switch self {
            case .codeFocusUnavailable: "focus-missing"
            case .codePartial: "prefix"
            case .codeUnreadable: "unreadable"
            case .codeMismatch: "other-mismatch"
            default: nil
            }
        }
    }

    private struct SignupKeyboardFailure: Error {
        let category: String
        let canRestart: Bool
    }

    private final class SignupEmailRecovery {
        let probe: SignupKeyboardProbe?
        let offer: XCUIElement
        var used = false
        var injected = false

        init(probe: SignupKeyboardProbe?, offer: XCUIElement) {
            self.probe = probe
            self.offer = offer
        }

        func dismissKeyboard(in app: XCUIApplication) throws {
            let keyboard = app.keyboards.firstMatch
            _ = try XCTUnwrap(keyboard.waitForExistence(timeout: 5) ? true : nil,
                             "Isolated probe could not establish the software keyboard before dismissal.")
            offer.tap()
            let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                   object: keyboard)
            _ = try XCTUnwrap(XCTWaiter.wait(for: [hidden], timeout: 5) == .completed ? true : nil,
                             "Isolated probe could not dismiss the software keyboard.")
        }
    }

    private let hostedSignupEmailLabel = "Email address for Harklight"

    private func hostedSignupEmailFields(in app: XCUIApplication) -> XCUIElementQuery {
        app.textFields.matching(NSPredicate(format: "label == %@", hostedSignupEmailLabel))
    }

    private func bindHostedSignupEmail(in app: XCUIApplication) throws -> XCUIElement {
        let fields = hostedSignupEmailFields(in: app)
        let present = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in fields.count > 0 }, object: nil)
        _ = XCTWaiter.wait(for: [present], timeout: 15)
        let matches = fields.allElementsBoundByAccessibilityElement
        guard matches.count <= 1 else {
            throw SignupKeyboardFailure(category: "ambiguous", canRestart: false)
        }
        guard let field = matches.first else {
            throw SignupKeyboardFailure(category: "missing", canRestart: false)
        }
        try requireHostedSignupEmail(field, in: app)
        return field
    }

    private func requireHostedSignupEmail(_ field: XCUIElement, in app: XCUIApplication,
                                          focused: Bool = false) throws {
        let count = hostedSignupEmailFields(in: app).count
        guard count <= 1 else {
            throw SignupKeyboardFailure(category: "ambiguous", canRestart: false)
        }
        // If the original accessibility-bound handle still resolves to the
        // exact label, uniqueness ties it to the active app-wide match.
        guard count == 1, field.exists, field.label == hostedSignupEmailLabel else {
            throw SignupKeyboardFailure(category: "target-changed", canRestart: false)
        }
        guard field.isHittable else {
            throw SignupKeyboardFailure(category: "not-hittable", canRestart: false)
        }
        guard !focused || field.hasFocus else {
            throw SignupKeyboardFailure(category: "focus-missing", canRestart: false)
        }
    }

    private func hostedJourney(origin: String, emailAddress: String, mailURL: URL,
                               signup: String? = nil, question: String? = nil) async throws {
        struct Mail: Decodable {
            let id: String
            let to: [String]
            let subject: String
            let text: String
        }
        func mailbox() async throws -> [Mail] {
            let (data, response) = try await URLSession.shared.data(from: mailURL.appending(path: "messages"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode([Mail].self, from: data)
        }
        let priorMail = Set(try await mailbox().map(\.id))
        func newCodeMail() async throws -> [Mail] {
            try await mailbox().filter {
                !priorMail.contains($0.id) && $0.to.contains(emailAddress)
                    && $0.subject == "Your Harklight sign-in code"
            }
        }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-real-sign-in", "--harklight-test-no-apns"]
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_NAMESPACE"] = "Harklight.hosted-ui." + UUID().uuidString
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ORIGIN"] = origin
        let handoffToken = ProcessInfo.processInfo.environment["HARKLIGHT_E2E_SIGNUP_ATTEMPT"]
        if signup != nil, let handoffToken {
            app.launchArguments.append("--harklight-test-signup-handoff")
            app.launchEnvironment["HARKLIGHT_E2E_SIGNUP_ATTEMPT"] = handoffToken
        }
        app.launch()
        defer { app.terminate() }

        if signup != nil, handoffToken != nil {
            let button = app.buttons["hosted-sign-up"]
            _ = try XCTUnwrap(button.waitForExistence(timeout: 15) && button.isHittable ? true : nil,
                              "The native signup action must be available.")
            button.tap()
            verifyHostedAccountPicker(in: app, timeout: 180)
            saveAccountName(in: app, timeout: 180)
            verifyHostedInbox(in: app, question: question)
            let deliveries = try await newCodeMail()
            XCTAssertEqual(deliveries.count, 1, "Signup must request exactly one email code.")
            verifyHostedColdRelaunch(in: app)
            if testRun?.totalFailureCount == 0 {
                print("Hosted signup handoff receipt: native-signup-assertions")
            }
            return
        }

        let codeField: XCUIElement
        let submit: XCUIElement
        let probe = signup == "no_card"
            ? ProcessInfo.processInfo.environment["HARKLIGHT_HOSTED_FIXTURE_KEYBOARD_PROBE"]
                .flatMap(SignupKeyboardProbe.init(rawValue:)) : nil
        if let signup {
            try openSignupBrowser(in: app)
            let web = app.webViews
            let offerText = signup == "card" ? "Free for 15 days. Add a card to start your trial."
                                             : "Free for 15 days. No card needed."
            let offer = web.staticTexts[offerText]
            let terms = web.switches.matching(
                NSPredicate(format: "label BEGINSWITH %@", "I accept the Personal Terms")).firstMatch
            func acceptTerms(capture: Bool) -> Bool {
                guard offer.waitForExistence(timeout: 20), terms.waitForExistence(timeout: 10) else { return false }
                if capture { attachScreenshot("Hosted release Terms before visible tap", from: app) }
                terms.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                if capture { attachScreenshot("Hosted release Terms after visible tap", from: app) }
                return terms.value as? String == "1" && web.buttons["Email me a code"].exists
            }
            _ = try XCTUnwrap(acceptTerms(capture: true) ? true : nil,
                              "The expected signup offer must accept the Personal Terms.")
            attachScreenshot("Hosted release offer", from: app)

            let recovery = SignupEmailRecovery(probe: probe, offer: offer)
            let expectedFailure = probe == .freshFormUnavailable || probe == .freshFocusUnavailable
                || probe == .mismatch
            var originalCategory: String?
            do {
                let email: XCUIElement
                do {
                    let initial = try bindHostedSignupEmail(in: app)
                    try enterHostedField(initial, text: emailAddress, stage: "email", in: app, recovery: recovery)
                    email = initial
                } catch let loss as SignupKeyboardFailure where loss.canRestart {
                    originalCategory = loss.category
                    recovery.used = true
                    print("Hosted auth recovery boundary: email pre-relaunch")
                    app.terminate()
                    app.launch()
                    let signIn = app.textFields["sign-in-email"]
                    let signupButton = app.buttons["hosted-sign-up"]
                    guard probe != .freshFormUnavailable,
                          signIn.waitForExistence(timeout: 15), signupButton.isHittable,
                          !web.firstMatch.exists,
                          showSignupBrowser(in: app), acceptTerms(capture: false) else {
                        throw SignupKeyboardFailure(category: "restart-unavailable", canRestart: false)
                    }
                    let fresh = try bindHostedSignupEmail(in: app)
                    try enterHostedField(fresh, text: emailAddress, stage: "email", in: app,
                                         recovery: recovery, freshForm: true)
                    email = fresh
                }
                try requireHostedSignupEmail(email, in: app, focused: true)
            } catch let failure as SignupKeyboardFailure {
                if expectedFailure {
                    switch probe {
                    case .freshFormUnavailable: XCTAssertEqual(failure.category, "restart-unavailable")
                    case .freshFocusUnavailable: XCTAssertEqual(failure.category, "focus-missing")
                    case .mismatch: XCTAssertEqual(failure.category, "other-mismatch")
                    default: XCTFail("Unexpected recovery probe.")
                    }
                    let deliveries = try await newCodeMail()
                    XCTAssertTrue(deliveries.isEmpty, "The rejected recovery must not request a code.")
                    return
                }
                if let originalCategory {
                    print("Hosted auth recovery: email original=\(originalCategory) restart=\(failure.category)")
                }
                try requireHostedField(false, stage: "email", category: originalCategory ?? failure.category)
            }
            _ = try XCTUnwrap(!expectedFailure ? true : nil, "An unsafe recovery must stop before Return.")
            if probe != nil { XCTAssertTrue(recovery.used && recovery.injected) }
            print("Hosted auth signup locator: verified")
            app.typeText("\n")
            codeField = web.textFields["Sign-in code"]
            XCTAssertTrue(codeField.waitForExistence(timeout: 20), "Hosted must show the signup code field.")
            submit = web.buttons["Sign in"]
            XCTAssertTrue(submit.waitForExistence(timeout: 15))
        } else {
            let email = app.textFields["sign-in-email"]
            XCTAssertTrue(email.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertFalse(app.textFields["Server"].exists)
            email.tap()
            email.typeText(emailAddress)
            app.buttons["Email me a code"].tap()
            codeField = app.secureTextFields["sign-in-code"]
            XCTAssertTrue(codeField.waitForExistence(timeout: 15), app.debugDescription)
            submit = app.buttons["Sign in"]
        }

        let deadline = ContinuousClock.now + .seconds(30)
        var code: String?
        repeat {
            let mail = try await newCodeMail().last
            code = mail?.text.split(whereSeparator: \.isNewline).first.map(String.init)
            if code == nil { try await Task.sleep(for: .milliseconds(400)) }
        } while code == nil && ContinuousClock.now < deadline
        let deliveredCode = try XCTUnwrap(code, "The fixture mail sink must receive the sign-in code.")
        let signupMail: [String]
        if signup != nil {
            signupMail = try await newCodeMail().map(\.id)
            _ = try XCTUnwrap(signupMail.count == 1 ? true : nil, "Signup must request exactly one email code.")
            do {
                try enterHostedField(codeField, text: deliveredCode, stage: "code", in: app, codeProbe: probe)
            } catch let failure as SignupKeyboardFailure {
                guard let expected = probe?.expectedCodeFailure else {
                    try requireHostedField(false, stage: "code", category: failure.category)
                    return
                }
                XCTAssertEqual(failure.category, expected)
                XCTAssertTrue(codeField.exists && submit.exists && !workspaceTab("Inbox", in: app).exists)
                app.terminate()
                let deliveries = try await newCodeMail().map(\.id)
                XCTAssertTrue(deliveries == signupMail, "Rejected code input must not request another code.")
                return
            }
            _ = try XCTUnwrap(probe?.expectedCodeFailure == nil ? true : nil,
                              "Unsafe code input must stop before Return.")
            app.typeText("\n")
        } else {
            signupMail = []
            codeField.tap()
            app.typeText(deliveredCode)
            submit.tap()
        }
        if signup == "card" {
            try completeTestCheckout(in: app, email: emailAddress)
        }
        verifyHostedAccountPicker(in: app)
        saveAccountName(in: app, timeout: signup == "no_card" ? 60 : 20)
        verifyHostedInbox(in: app, question: question)
        if signup != nil {
            let deliveries = try await newCodeMail().map(\.id)
            XCTAssertTrue(deliveries == signupMail, "Signup must request exactly one email code.")
        }
        attachScreenshot("Hosted release Inbox", from: app)
        verifyHostedColdRelaunch(in: app)
        if signup == nil, handoffToken != nil, testRun?.totalFailureCount == 0 {
            print("Hosted signup handoff receipt: native-returning-assertions")
        }
    }

    private func verifyHostedAccountPicker(in app: XCUIApplication, timeout: TimeInterval = 15) {
        if let account = ProcessInfo.processInfo.environment["HARKLIGHT_HOSTED_FIXTURE_ACCOUNT"] {
            let picker = app.buttons[account]
            XCTAssertTrue(picker.waitForExistence(timeout: timeout), app.debugDescription)
            picker.tap()
        }
    }

    private func verifyHostedInbox(in app: XCUIApplication, question: String?, timeout: TimeInterval = 25) {
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: timeout), app.debugDescription)
        if let question {
            let row = app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "request-row-", question)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 60), "The first agent question must reach the Inbox.")
        }
    }

    private func verifyHostedColdRelaunch(in app: XCUIApplication) {
        app.terminate()
        app.launch()
        revealSignedInInbox(in: app)
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 25), app.debugDescription)
        XCTAssertFalse(app.textFields["sign-in-email"].exists)
    }

    private func requireHostedField(_ condition: Bool, stage: String, category: String,
                                    file: StaticString = #filePath, line: UInt = #line) throws {
        _ = try XCTUnwrap(condition ? true : nil, "Hosted field [\(stage)] [\(category)]",
                          file: file, line: line)
    }

    private func enterHostedField(_ field: XCUIElement, text: String, stage: String, in app: XCUIApplication,
                                  recovery: SignupEmailRecovery? = nil, freshForm: Bool = false,
                                  codeProbe: SignupKeyboardProbe? = nil,
                                  file: StaticString = #filePath, line: UInt = #line) throws {
        func require(_ condition: Bool, _ category: String) throws {
            if recovery != nil && !condition {
                throw SignupKeyboardFailure(category: category, canRestart: false)
            }
            try requireHostedField(condition, stage: stage, category: category, file: file, line: line)
        }
        func requireKeyboard(_ available: Bool, duringEntry: Bool, partial: Bool = false) throws {
            guard !available else { return }
            let canRestart = recovery.map { partial && !$0.used } ?? false
            if recovery != nil, duringEntry {
                print(canRestart ? "Hosted auth recovery boundary: email eligibility=eligible"
                                 : "Hosted auth recovery boundary: email eligibility=ineligible")
            }
            // Record the focus reported at the failed keyboard query.
            let phase = duringEntry ? "mid-entry" : "initial"
            let focus = field.exists && field.hasFocus ? "reported" : "not-reported"
            let category = "keyboard-missing-\(phase)-focus-\(focus)"
            if recovery != nil {
                throw SignupKeyboardFailure(category: category, canRestart: canRestart)
            }
            try require(false, category)
        }
        func readText(_ observed: String?) throws -> String {
            if recovery != nil, observed == nil {
                throw SignupKeyboardFailure(category: "unreadable", canRestart: false)
            }
            return try XCTUnwrap(observed, "Hosted field [\(stage)] [unreadable]", file: file, line: line)
        }
        func mismatch(_ observed: String, expected: String) -> String {
            if observed.isEmpty { return "empty" }
            return expected.hasPrefix(observed) ? "prefix" : "other-mismatch"
        }

        try require(field.waitForExistence(timeout: 15), "missing")
        // A hit at the visible center avoids WebKit's sometimes offscreen activation point.
        try require(field.isHittable, "not-hittable")
        if recovery != nil { try requireHostedSignupEmail(field, in: app) }
        let center = field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.tap()
        let keyboard = app.keyboards.firstMatch
        let keyboardPresent = keyboard.waitForExistence(timeout: 5)
        // Exercise initial absence without removing the actual input focus.
        let injectedAbsence = !freshForm && recovery?.probe == .initial
        if injectedAbsence { recovery?.injected = true }
        let available = keyboardPresent && !injectedAbsence
        if stage == "code", !available {
            try enterCodeWithKeyboardAbsent(field, text: text, in: app, probe: codeProbe)
            return
        }
        if recovery == nil { try requireKeyboard(available, duringEntry: false) }
        if let recovery, recovery.probe == .mismatch {
            try requireHostedSignupEmail(field, in: app, focused: true)
            app.typeText("z")
            recovery.injected = true
        }
        markSignupObservation("initial_wait", stage: stage)
        // A new editing session, including a fresh signup form, resolves its own placeholder.
        let placeholder = field.placeholderValue
        func observedText() -> String? {
            guard let value = field.value as? String else { return nil }
            return value == placeholder ? "" : value
        }
        let readable = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in observedText() != nil },
                                                 object: nil)
        _ = XCTWaiter.wait(for: [readable], timeout: 5)
        markSignupObservation("initial_read", stage: stage)
        let initial = try readText(observedText())
        if let recovery, freshForm || !available {
            guard initial.isEmpty else {
                throw SignupKeyboardFailure(category: mismatch(initial, expected: text), canRestart: false)
            }
            guard field.isHittable else {
                throw SignupKeyboardFailure(category: "not-hittable", canRestart: false)
            }
            // This isolated fault simulates lost focus on the fresh form.
            guard field.hasFocus, !freshForm || recovery.probe != .freshFocusUnavailable else {
                throw SignupKeyboardFailure(category: "focus-missing", canRestart: false)
            }
            recovery.used = true
            let phase = freshForm ? "restart" : "initial"
            let presence = injectedAbsence ? "injected-absent" : (keyboardPresent ? "present" : "absent")
            try requireHostedSignupEmail(field, in: app, focused: true)
            print("Hosted auth recovery input: email phase=\(phase) keyboard=\(presence)")
            field.typeText(text)
            markSignupObservation("progressive_wait", stage: stage)
            let matched = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in observedText() == text },
                                                    object: nil)
            _ = XCTWaiter.wait(for: [matched], timeout: 5)
            markSignupObservation("progressive_verify", stage: stage)
            let observed = try readText(observedText())
            guard observed == text else {
                throw SignupKeyboardFailure(category: mismatch(observed, expected: text), canRestart: false)
            }
            return
        }
        if initial == text { return }
        if let recovery, !initial.isEmpty, recovery.probe == .mismatch {
            throw SignupKeyboardFailure(category: mismatch(initial, expected: text), canRestart: false)
        }
        try require(initial.isEmpty, mismatch(initial, expected: text))

        // Read back each part on the intended element before typing further. If
        // WebKit accepted a prefix, append the missing suffix once in the same
        // editing session. A second tap could move the insertion point.
        var expected = ""
        var remaining = text[...]
        while !remaining.isEmpty {
            let part = remaining.prefix(8)
            expected += part
            remaining = remaining.dropFirst(part.count)
            let target = expected
            for _ in 0..<2 {
                markSignupObservation("progressive_read", stage: stage)
                let observed = try readText(observedText())
                if observed == target { break }
                try require(target.hasPrefix(observed), "other-mismatch")
                if let recovery, !recovery.injected, !observed.isEmpty,
                   let probe = recovery.probe, probe != .initial, probe != .mismatch {
                    try recovery.dismissKeyboard(in: app)
                    recovery.injected = true
                }
                try requireKeyboard(keyboard.exists, duringEntry: true, partial: !observed.isEmpty)
                if recovery != nil { try requireHostedSignupEmail(field, in: app, focused: true) }
                app.typeText(String(target.dropFirst(observed.count)))
                markSignupObservation("progressive_wait", stage: stage)
                let updated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    observedText() == target
                }, object: nil)
                if XCTWaiter.wait(for: [updated], timeout: 2) == .completed { break }
            }
            markSignupObservation("progressive_verify", stage: stage)
            let observed = try readText(observedText())
            try require(observed == target, mismatch(observed, expected: target))
        }
    }

    private func enterCodeWithKeyboardAbsent(_ field: XCUIElement, text: String, in app: XCUIApplication,
                                             probe: SignupKeyboardProbe?) throws {
        let target = app.webViews.textFields.matching(identifier: "Sign-in code")
        guard target.count == 1, field.isHittable else {
            throw SignupKeyboardFailure(category: "not-hittable", canRestart: false)
        }
        guard field.hasFocus, probe != .codeFocusUnavailable else {
            throw SignupKeyboardFailure(category: "focus-missing", canRestart: false)
        }

        // This isolated probe seeds a one-character prefix without submitting it.
        if probe == .codePartial { field.typeText(String(text.prefix(1))) }
        markSignupObservation("initial_read", stage: "code")
        guard probe != .codeUnreadable, let initial = field.value as? String else {
            throw SignupKeyboardFailure(category: "unreadable", canRestart: false)
        }
        guard initial.isEmpty else {
            let category = text.hasPrefix(initial) ? "prefix" : "other-mismatch"
            throw SignupKeyboardFailure(category: category, canRestart: false)
        }

        print("Hosted auth recovery input: code keyboard=absent")
        // The fixed invalid-length payload lets the isolated probe test readback rejection.
        let mismatchingDigit = text.hasPrefix("1") ? "2" : "1"
        field.typeText(probe == .codeMismatch ? mismatchingDigit : text)
        markSignupObservation("progressive_wait", stage: "code")
        let matched = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            field.value as? String == text
        }, object: nil)
        _ = XCTWaiter.wait(for: [matched], timeout: 5)
        markSignupObservation("progressive_verify", stage: "code")
        guard target.count == 1, let observed = field.value as? String else {
            throw SignupKeyboardFailure(category: "unreadable", canRestart: false)
        }
        guard observed == text else {
            let category = observed.isEmpty ? "empty" : (text.hasPrefix(observed) ? "prefix" : "other-mismatch")
            throw SignupKeyboardFailure(category: category, canRestart: false)
        }
    }

    private func markSignupObservation(_ operation: String, stage: String) {
        guard stage == "email" || stage == "code" else { return }
        // XCTest can abort inside the query before reporting a field category.
        print("Hosted auth diagnostic: signup_\(stage) observation=\(operation)")
    }

    private func completeTestCheckout(in app: XCUIApplication, email: String) throws {
        let web = app.webViews
        let payment = web.buttons["Continue to payment"]
        XCTAssertTrue(payment.waitForExistence(timeout: 30))
        let consent = web.switches.matching(NSPredicate(
            format: "label CONTAINS %@", "I agree to the recurring charges")).firstMatch
        XCTAssertTrue(consent.waitForExistence(timeout: 10))
        XCTAssertEqual(consent.value as? String, "0")
        while payment.frame.maxY > web.firstMatch.frame.maxY {
            let before = payment.frame.midY
            app.swipeUp()
            if payment.frame.midY >= before { break }
        }
        // The browser sheet keeps scrolling after the swipe finishes. Wait
        // for the checkbox and its multiline label to settle before tapping.
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        attachScreenshot("Hosted release plan", from: app)
        let bounds = consent.frame
        // WebKit reports an invalid switch activation point. Use the associated label.
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: bounds.midX, dy: bounds.midY)).tap()
        attachScreenshot("Hosted release consent", from: app)
        XCTAssertEqual(consent.value as? String, "1")
        guard ProcessInfo.processInfo.environment["HARKLIGHT_HOSTED_FIXTURE_TEST_CHECKOUT"] == "1" else {
            return XCTFail("Stripe test Checkout is required for the card journey.")
        }
        payment.tap()

        // These are Stripe's hosted Checkout controls inside the sign-in sheet.
        let disclosure = web.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@", "$7/month on", "unless you cancel")).firstMatch
        XCTAssertTrue(disclosure.waitForExistence(timeout: 45))
        attachScreenshot("Hosted release Checkout", from: app)
        func fill(_ label: String, _ value: String, file: StaticString = #filePath, line: UInt = #line) throws {
            let input = web.descendants(matching: .any).matching(NSPredicate(
                format: "label BEGINSWITH[c] %@ AND elementType IN %@", label,
                [XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.secureTextField.rawValue]
            )).firstMatch
            _ = try XCTUnwrap(input.waitForExistence(timeout: 15) ? input : nil,
                              "Missing Checkout field: \(label)", file: file, line: line)
            input.tap()
            app.typeText(value)
        }
        try fill("Email", email)
        try fill("Business name", "Harklight Trial Test")
        try fill("Card number", "4242424242424242")
        try fill("Expiration", "1234")
        try fill("Security code", "123")
        try fill("Full name", "Harklight Trial Test")
        let country = web.buttons.matching(NSPredicate(
            format: "label BEGINSWITH[c] %@ OR identifier == %@", "Country or region", "Country or region"
        )).firstMatch
        try requireHostedField(country.waitForExistence(timeout: 15), stage: "checkout-country", category: "missing")
        let selectedUS = NSPredicate(format: "value == %@ OR label == %@ OR label == %@",
                                     "United States", "United States", "Country or region, United States")
        if !selectedUS.evaluate(with: country) {
            country.tap()
            let wheel = app.pickerWheels.firstMatch
            let option = app.descendants(matching: .any)["United States"].firstMatch
            let actionable = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                (wheel.exists && wheel.isHittable) || (option.exists && option.isHittable)
            }, object: nil)
            try requireHostedField(XCTWaiter.wait(for: [actionable], timeout: 10) == .completed,
                                   stage: "checkout-country", category: "not-hittable")
            if wheel.exists && wheel.isHittable {
                wheel.adjust(toPickerWheelValue: "United States")
                let done = app.keyboards.buttons["Done"].firstMatch
                if done.exists && done.isHittable { done.tap() }
            } else {
                option.tap()
            }
        }
        let countrySelected = XCTNSPredicateExpectation(predicate: selectedUS, object: country)
        try requireHostedField(XCTWaiter.wait(for: [countrySelected], timeout: 10) == .completed,
                               stage: "checkout-country", category: "other-mismatch")

        let address = web.textFields["Address"].firstMatch
        // Let XCTest scroll an offscreen field into view before using its visible center.
        if address.waitForExistence(timeout: 15), !address.isHittable { address.tap() }
        try enterHostedField(address, text: "354 Oyster Point Blvd", stage: "checkout-address", in: app)
        let city = web.textFields["City"].firstMatch
        let cityReady = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"),
                                                  object: city)
        try requireHostedField(XCTWaiter.wait(for: [cityReady], timeout: 15) == .completed,
                               stage: "checkout-city", category: "missing")
        try fill("City", "South San Francisco")
        web.buttons["State"].tap()
        app.descendants(matching: .any)["California"].firstMatch.tap()
        try fill("ZIP code", "94080")
        web.buttons.matching(NSPredicate(format: "label MATCHES[c] %@",
                                         "Start trial.*|Subscribe.*")).firstMatch.tap()
        XCTAssertTrue(app.textFields["account-name"].waitForExistence(timeout: 60),
                      "Checkout must return to the app with a signed-in account.")
    }

    func testAccountShowsUpdateFromMinimumAndVersionRefusal() async throws {
        let namespace = "Harklight.update-ui." + UUID().uuidString
        let host = try SignInLoopbackHost(personID: namespace, displayName: "Studio")
        defer { host.close() }
        let port = try await host.start()
        let otherHost = try SignInLoopbackHost(personID: namespace + ".other", displayName: "Home",
                                               deviceID: "ui-other-device", offersAccountChoice: true)
        defer { otherHost.close() }
        let otherPort = try await otherHost.start()
        let app = signInWithCode(namespace: namespace, port: port, addAccountPort: otherPort,
                                 additionalArguments: ["--harklight-test-no-apns"], accountName: "Studio")
        let discovery = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in host.advertisedAppBuild != nil }, object: nil)
        let discovered = await XCTWaiter.fulfillment(of: [discovery], timeout: 20)
        XCTAssertEqual(discovered, .completed)
        let installedBuild = try XCTUnwrap(host.advertisedAppBuild)
        XCTAssertGreaterThan(installedBuild, 0)

        let inboxSettings = app.buttons["inbox-settings"]
        XCTAssertTrue(inboxSettings.waitForExistence(timeout: 10), app.debugDescription)
        inboxSettings.tap()
        let addAccount = app.buttons["Sign in to another account"]
        XCTAssertTrue(addAccount.waitForExistence(timeout: 10), app.debugDescription)
        addAccount.tap()
        enterSignInCode(in: app)
        let homeChoice = app.buttons["Home account"]
        XCTAssertTrue(homeChoice.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Personal account"].exists)
        homeChoice.tap()
        let otherSignIn = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in otherHost.advertisedAppBuild == installedBuild }, object: nil)
        let signedIn = await XCTWaiter.fulfillment(of: [otherSignIn], timeout: 20)
        XCTAssertEqual(signedIn, .completed, app.debugDescription)
        saveAccountName(in: app, renameTo: "Home")
        app.terminate()
        app.launch()
        XCTAssertTrue(inboxSettings.waitForExistence(timeout: 20), app.debugDescription)

        host.setMinimum(installedBuild + 1, refuseRequests: false)
        inboxSettings.tap()
        let studioAccount = app.buttons["Studio"]
        XCTAssertTrue(studioAccount.waitForExistence(timeout: 10), app.debugDescription)
        studioAccount.tap()
        let title = app.staticTexts["account-app-update-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(title.label, "Update Harklight to keep using Studio")
        XCTAssertTrue(app.descendants(matching: .any)["update-harklight-link"].waitForExistence(timeout: 15))

        let updateSettings = app.buttons["account-app-update-settings"]
        XCTAssertTrue(updateSettings.exists)
        updateSettings.tap()
        let homeAccount = app.buttons["Home"]
        XCTAssertTrue(homeAccount.waitForExistence(timeout: 10), app.debugDescription)
        homeAccount.tap()
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(title.exists)
        inboxSettings.tap()
        XCTAssertTrue(studioAccount.waitForExistence(timeout: 10), app.debugDescription)
        studioAccount.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 20), app.debugDescription)

        // Model a limit raised after discovery: /me still has the old minimum
        // and the next sync request returns the typed HTTP 426.
        app.terminate()
        host.setMinimum(installedBuild + 1, advertiseOnMe: false)
        app.launch()
        let refusal = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in host.versionRefusals > 0 }, object: nil)
        let outcome = await XCTWaiter.fulfillment(of: [refusal], timeout: 20)
        XCTAssertEqual(outcome, .completed)
        XCTAssertTrue(title.waitForExistence(timeout: 20), app.debugDescription)

        app.terminate()
        host.setMinimum(nil)
        app.launch()
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(title.exists)
    }

    func testPullToRefreshDiscoversHigherMinimumWithoutVersionRefusal() async throws {
        let namespace = "Harklight.update-sync-ui." + UUID().uuidString
        let host = try SignInLoopbackHost(personID: namespace, displayName: "Studio")
        defer { host.close() }
        let port = try await host.start()
        let app = signInWithCode(namespace: namespace, port: port, accountName: "Studio")
        let liveFeed = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in host.openedFeeds > 0 }, object: nil)
        let connected = await XCTWaiter.fulfillment(of: [liveFeed], timeout: 20)
        XCTAssertEqual(connected, .completed, app.debugDescription)
        let installedBuild = try XCTUnwrap(host.advertisedAppBuild)
        let title = app.staticTexts["account-app-update-title"]
        XCTAssertFalse(title.exists)

        host.setMinimum(installedBuild + 1, refuseRequests: false)
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 5), app.debugDescription)
        let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 310)),
                    withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(title.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(title.label, "Update Harklight to keep using Studio")
        XCTAssertEqual(host.versionRefusals, 0)
    }

    /// Settings › Accounts shows how many messages wait in each other account,
    /// and nothing for the open account or an account with none waiting.
    func testAccountListShowsMessagesWaitingInOtherAccounts() async throws {
        let namespace = "Harklight.accounts-waiting-ui." + UUID().uuidString
        let studio = try SignInLoopbackHost(personID: namespace, displayName: "Studio", unseenCount: 3)
        defer { studio.close() }
        let port = try await studio.start()
        let home = try SignInLoopbackHost(personID: namespace + ".other", displayName: "Home",
                                          deviceID: "ui-other-device", unseenCount: 0)
        defer { home.close() }
        let otherPort = try await home.start()
        let app = signInWithCode(namespace: namespace, port: port, addAccountPort: otherPort,
                                 additionalArguments: ["--harklight-test-no-apns"], accountName: "Studio")
        defer { app.terminate() }

        signInJourneySettings(in: app).tap()
        let addAccount = app.buttons["Sign in to another account"]
        XCTAssertTrue(addAccount.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["3 waiting"].exists, "the open account shows no count")
        addAccount.tap()
        enterSignInCode(in: app)
        saveAccountName(in: app, renameTo: "Home")
        XCTAssertTrue(signInJourneySettings(in: app).waitForExistence(timeout: 20), app.debugDescription)

        signInJourneySettings(in: app).tap()
        let shown = app.staticTexts["3 waiting"].waitForExistence(timeout: 20)
        attachScreenshot("Accounts with messages waiting in the other account", from: app)
        XCTAssertTrue(shown, app.debugDescription)

        // Opening that account leaves only the other one, which has none waiting.
        app.buttons["Studio"].tap()
        XCTAssertTrue(signInJourneySettings(in: app).waitForExistence(timeout: 20), app.debugDescription)
        signInJourneySettings(in: app).tap()
        XCTAssertTrue(app.buttons["Home"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts.matching(identifier: "account-waiting-count").firstMatch
            .waitForExistence(timeout: 5), app.debugDescription)
    }

    func testEmailCodeAccountNameUsesTypedAddressWhenReplyOmitsEmail() async throws {
        let namespace = "Harklight.typed-email-name-ui." + UUID().uuidString
        let host = try SignInLoopbackHost(personID: namespace)
        defer { host.close() }
        let port = try await host.start()
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-real-sign-in", "--harklight-test-no-apns"]
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_NAMESPACE"] = namespace
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ORIGIN"] = "https://localhost:\(port)"
        app.launch()
        defer { app.terminate() }

        enterSignInCode(in: app, emailAddress: "jane.doe@gmail.com")
        saveAccountName(in: app, expecting: "jane.doe")
        XCTAssertTrue(signInJourneySettings(in: app).waitForExistence(timeout: 20), app.debugDescription)
    }

    /// Each added account opens with a name taken from its email; the person
    /// keeps or changes it, renames it in Settings › Accounts, and switches
    /// accounts by those names.
    func testAddedAccountsAreNamedFromEmailAndCanBeRenamed() async throws {
        let namespace = "Harklight.account-names-ui." + UUID().uuidString
        let personal = try SignInLoopbackHost(personID: namespace, displayName: "Jane Doe",
                                              email: "jane.doe@gmail.com")
        defer { personal.close() }
        let port = try await personal.start()
        let work = try SignInLoopbackHost(personID: namespace + ".work", displayName: "Jane Doe",
                                          email: "jane@acme.co.uk", deviceID: "ui-work-device")
        defer { work.close() }
        let workPort = try await work.start()
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-real-sign-in", "--harklight-test-no-apns"]
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_NAMESPACE"] = namespace
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ORIGIN"] = "https://localhost:\(port)"
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ADD_ORIGIN"] = "https://localhost:\(workPort)"
        app.launch()
        defer { app.terminate() }

        // A personal mail provider gives the mailbox name.
        enterSignInCode(in: app)
        saveAccountName(in: app, expecting: "jane.doe", screenshot: "Name field default from a personal email")
        XCTAssertTrue(signInJourneySettings(in: app).waitForExistence(timeout: 20), app.debugDescription)

        // Any other email gives the organisation from its domain.
        signInJourneySettings(in: app).tap()
        let addAccount = app.buttons["Sign in to another account"]
        XCTAssertTrue(addAccount.waitForExistence(timeout: 10), app.debugDescription)
        addAccount.tap()
        // The simulator's simulated hardware keyboard can leave stale popover geometry.
        // Finish editing before using primary controls in this add-account popover.
        let finishPopoverEditing = app.otherElements["PopoverDismissRegion"].firstMatch.exists
        enterSignInCode(in: app, finishEditingBeforeTap: finishPopoverEditing)
        saveAccountName(in: app, expecting: "Acme", screenshot: "Name field default from a work email")
        XCTAssertTrue(signInJourneySettings(in: app).waitForExistence(timeout: 20), app.debugDescription)

        signInJourneySettings(in: app).tap()
        let acme = app.buttons["Acme"]
        XCTAssertTrue(acme.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(acme.isSelected)
        let personalRow = app.buttons["jane.doe"]
        XCTAssertTrue(personalRow.exists, app.debugDescription)
        XCTAssertFalse(personalRow.isSelected)
        attachScreenshot("Accounts named from their emails", from: app)

        // Rename from Settings › Accounts.
        let actions = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Actions for Acme")).firstMatch
        XCTAssertTrue(actions.waitForExistence(timeout: 10), app.debugDescription)
        actions.tap()
        let rename = app.buttons["Rename"]
        XCTAssertTrue(rename.waitForExistence(timeout: 10), app.debugDescription)
        rename.tap()
        let field = app.textFields["account-name"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Rename account"].exists)
        XCTAssertEqual(field.value as? String, "Acme")
        replaceText(in: field, with: "Acme work")
        attachScreenshot("Rename account", from: app)
        if finishPopoverEditing {
            // Done saves the name through the existing field submission action.
            field.typeText("\n")
        } else {
            app.buttons["account-name-save"].tap()
        }
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), app.debugDescription)
        let renamed = app.buttons["Acme work"]
        XCTAssertTrue(renamed.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(renamed.isSelected)
        XCTAssertFalse(app.buttons["Acme"].exists)
        attachScreenshot("Renamed account in Settings", from: app)

        // The account list switches by name, and the names survive a relaunch.
        personalRow.tap()
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 20), app.debugDescription)
        app.terminate()
        app.launch()
        XCTAssertTrue(signInJourneySettings(in: app).waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(field.waitForExistence(timeout: 2), "a saved name is not asked again")
        signInJourneySettings(in: app).tap()
        XCTAssertTrue(personalRow.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(personalRow.isSelected)
        XCTAssertTrue(renamed.exists)
        XCTAssertFalse(renamed.isSelected)
        attachScreenshot("Account switcher after relaunch", from: app)

        // Signing out and back in as the same person keeps the chosen name.
        renamed.tap()
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 20), app.debugDescription)
        signInJourneySettings(in: app).tap()
        let signOut = app.buttons["Sign out…"]
        for _ in 0..<8 where !(signOut.exists && signOut.isHittable) { app.swipeUp() }
        XCTAssertTrue(signOut.exists, app.debugDescription)
        signOut.tap()
        let confirm = app.buttons["Sign out"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), app.debugDescription)
        confirm.tap()
        XCTAssertTrue(signInJourneySettings(in: app).waitForExistence(timeout: 20), app.debugDescription)
        signInJourneySettings(in: app).tap()
        XCTAssertTrue(personalRow.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(personalRow.isSelected, "signing out opens the remaining account")
        attachScreenshot("Signed out of the renamed account", from: app)
        let addAgain = app.buttons["Sign in to another account"]
        XCTAssertTrue(addAgain.waitForExistence(timeout: 10), app.debugDescription)
        addAgain.tap()
        enterSignInCode(in: app, finishEditingBeforeTap: finishPopoverEditing)
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(field.waitForExistence(timeout: 3), "signing back in keeps the name")
        signInJourneySettings(in: app).tap()
        let current = app.buttons.matching(NSPredicate(format: "label == %@ AND selected == true", "Acme work")).firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(personalRow.isSelected)
        XCTAssertFalse(app.buttons["Acme"].exists)
        attachScreenshot("Name kept after signing out and back in", from: app)

        // A signed-out account still listed by name keeps that name taken.
        let workActions = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Actions for Acme work")).firstMatch
        XCTAssertTrue(workActions.waitForExistence(timeout: 10), app.debugDescription)
        workActions.tap()
        XCTAssertTrue(rename.waitForExistence(timeout: 10), app.debugDescription)
        rename.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        replaceText(in: field, with: "ACME")
        if finishPopoverEditing {
            field.typeText("\n")
        } else {
            app.buttons["account-name-save"].tap()
        }
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), app.debugDescription)
        for _ in 0..<8 where !(signOut.exists && signOut.isHittable) { app.swipeUp() }
        signOut.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), app.debugDescription)
        confirm.tap()
        XCTAssertTrue(signInJourneySettings(in: app).waitForExistence(timeout: 20), app.debugDescription)

        let colleague = try SignInLoopbackHost(personID: namespace + ".colleague", displayName: "Jane Smith",
                                               email: "jane@acme.co.uk", deviceID: "ui-colleague-device")
        defer { colleague.close() }
        let colleaguePort = try await colleague.start()
        app.terminate()
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ADD_ORIGIN"] = "https://localhost:\(colleaguePort)"
        app.launch()
        XCTAssertTrue(signInJourneySettings(in: app).waitForExistence(timeout: 20), app.debugDescription)
        signInJourneySettings(in: app).tap()
        XCTAssertTrue(app.buttons["ACME"].waitForExistence(timeout: 10), "the signed-out account is still listed")
        XCTAssertTrue(addAgain.waitForExistence(timeout: 10), app.debugDescription)
        addAgain.tap()
        enterSignInCode(in: app, finishEditingBeforeTap: finishPopoverEditing)
        saveAccountName(in: app, expecting: "jane@acme.co.uk",
                        screenshot: "Name field default when the organisation name is taken")
    }

    func testUnreadableStoreAtLaunchKeepsSignedInPhoneOutOfSignInAndReconnects() async throws {
        let namespace = "Harklight.sign-in-ui." + UUID().uuidString
        let host = try SignInLoopbackHost(personID: namespace)
        defer { host.close() }
        let port = try await host.start()
        let app = signInWithCode(namespace: namespace, port: port)
        app.terminate()
        let feedsBeforeRelaunch = host.openedFeeds

        // This launch cannot read the account's local store at first, as on a
        // phone that is still locked.
        app.launchArguments.append("--harklight-test-unreadable-store-at-launch")
        app.launch()
        XCTAssertTrue(app.buttons["Retry"].waitForExistence(timeout: 8), app.debugDescription)
        // Nothing is tapped: the app opens the saved account by itself once
        // the store can be read, and never offers sign-in on the way.
        let inbox = workspaceTab("Inbox", in: app)
        let deadline = Date().addingTimeInterval(60)
        while !inbox.exists, Date() < deadline {
            XCTAssertFalse(app.textFields["sign-in-email"].exists, "A signed-in phone must not be offered sign-in.")
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertTrue(inbox.exists, app.debugDescription)
        XCTAssertFalse(app.textFields["sign-in-email"].exists)
        let reconnected = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in host.openedFeeds > feedsBeforeRelaunch }, object: nil)
        let outcome = await XCTWaiter.fulfillment(of: [reconnected], timeout: 30)
        XCTAssertEqual(outcome, .completed, "The reopened account must reconnect to its server.")
    }

    /// Completes email-code sign-in against the isolated loopback account.
    private func signInWithCode(namespace: String, port: UInt16, addAccountPort: UInt16? = nil,
                                additionalArguments: [String] = [], accountName: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-real-sign-in"] + additionalArguments
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_NAMESPACE"] = namespace
        app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ORIGIN"] = "https://localhost:\(port)"
        if let addAccountPort {
            app.launchEnvironment["HARKLIGHT_SIGN_IN_TEST_ADD_ORIGIN"] = "https://localhost:\(addAccountPort)"
        }
        app.launch()
        enterSignInCode(in: app)
        saveAccountName(in: app, renameTo: accountName)
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 20), app.debugDescription)
        return app
    }

    /// An added account opens with its name field; checks the default, optionally
    /// replaces it, and saves it. Returns the saved name.
    @discardableResult
    private func saveAccountName(in app: XCUIApplication, expecting expected: String? = nil,
                                 renameTo name: String? = nil, screenshot: String? = nil,
                                 timeout: TimeInterval = 20) -> String {
        let field = app.textFields["account-name"]
        XCTAssertTrue(field.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Name this account"].exists)
        let offered = field.value as? String ?? ""
        XCTAssertFalse(offered.isEmpty, "the name field starts with a default")
        if let expected { XCTAssertEqual(offered, expected) }
        if let screenshot { attachScreenshot(screenshot, from: app) }
        if let name { replaceText(in: field, with: name) }
        app.buttons["account-name-save"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), app.debugDescription)
        revealSignedInInbox(in: app)
        return name ?? offered
    }

    private func replaceText(in field: XCUIElement, with text: String) {
        field.tap()
        let previous = field.value as? String ?? ""
        if !previous.isEmpty {
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
        }
        field.typeText(text)
    }

    private func revealSignedInInbox(in app: XCUIApplication) {
        guard !workspaceTab("Inbox", in: app).waitForExistence(timeout: 2) else { return }
        let sidebar = app.buttons["Show Sidebar"].firstMatch
        if sidebar.waitForExistence(timeout: 5) { sidebar.tap() }
    }

    private func signInJourneySettings(in app: XCUIApplication) -> XCUIElement {
        let settings = app.buttons["inbox-settings"]
        if !settings.waitForExistence(timeout: 2) {
            // Regular-width account opening can leave the Inbox sidebar collapsed.
            let sidebar = app.buttons["Show Sidebar"].firstMatch
            if sidebar.exists { sidebar.tap() }
            if settings.waitForExistence(timeout: 2) { return settings }
            let overflow = app.buttons["OverflowBarButtonItem"]
            if overflow.waitForExistence(timeout: 10) { overflow.tap() }
            if app.buttons["Settings"].exists { return app.buttons["Settings"] }
        }
        return settings
    }

    private func enterSignInCode(in app: XCUIApplication, finishEditingBeforeTap: Bool = false,
                                 emailAddress: String = "reader@example.invalid") {
        let email = app.textFields["sign-in-email"]
        XCTAssertTrue(email.waitForExistence(timeout: 10), app.debugDescription)
        email.tap()
        email.typeText(emailAddress)
        if finishEditingBeforeTap { email.typeText("\n") }
        app.buttons["Email me a code"].tap()
        let code = app.secureTextFields["sign-in-code"]
        XCTAssertTrue(code.waitForExistence(timeout: 15), app.debugDescription)
        code.tap()
        code.typeText("12345678")
        if finishEditingBeforeTap { code.typeText("\n") }
        app.buttons["Sign in"].tap()
    }

    func testSignedOutFormStartsNeutral() async throws {
        let host = try SignInLoopbackHost(personID: "sample-neutral-sign-in")
        defer { host.close() }
        let app = try await launchSignup(host)
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Sign in"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["sign-in-email"].exists)
        XCTAssertTrue(app.buttons["Email me a code"].exists)
        XCTAssertTrue(app.buttons["Sign in with an invite"].exists)
        XCTAssertFalse(app.textFields["Server"].exists)
        XCTAssertFalse(app.buttons["Sign in with Apple"].exists)
        XCTAssertFalse(app.staticTexts["Last used"].exists)
        XCTAssertFalse(app.buttons["View saved messages"].exists)
        XCTAssertFalse(app.buttons["View unsent messages"].exists)
        XCTAssertFalse(app.buttons["Switch account"].exists)
        XCTAssertFalse(app.buttons["welcome-features"].exists)
        XCTAssertFalse(app.secureTextFields["Invitation link"].exists)
        XCTAssertFalse(app.secureTextFields["Password"].exists)
    }

    func testSharedPointDraftAndExactReceiptRemainAvailable() throws {
        let app = launchFreshApp()

        selectFacilitiesRequest(in: app)
        let note = app.textFields["request-input-note"]
        revealInCard(note, in: app)
        XCTAssertTrue(note.waitForExistence(timeout: 5), app.debugDescription)
        attachScreenshot("Sender scene note field", from: app)
        let body = app.textViews["request-message-body"]
        XCTAssertTrue(body.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(body.value as? String, "Select the location on the floor plan and add a note.")
        XCTAssertFalse(app.staticTexts["request-lifecycle-status"].exists,
                       "The card omits the extra Open status line from the design.")
        XCTAssertFalse(app.staticTexts["fixture:Facilities"].exists,
                       "Raw fixture identity stays in request details, not the task framing.")
        XCTAssertFalse(app.buttons["fixture-outcome-menu"].exists,
                        "Fixture outcomes are available only after an answer enters Pending.")

        let centerPoint = setFacilitiesPoint(in: app, x: 500, y: 500)
        openRequestDetails(in: app)
        XCTAssertTrue(app.staticTexts["Sender: fixture:Facilities"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Message: facilities-01"].exists)
        let originalContent = app.staticTexts["request-original-content-json"]
        XCTAssertTrue(originalContent.waitForExistence(timeout: 5))
        XCTAssertTrue(originalContent.label.contains("facilities-01"))
        attachScreenshot("Request history sheet", from: app)
        app.buttons["request-details-done"].tap()
        let retainedPoint = app.staticTexts["request-point-value-location"]
        revealInCard(retainedPoint, in: app)
        XCTAssertEqual(retainedPoint.label,
                       "Horizontal \(centerPoint.x), vertical \(centerPoint.y)",
                       "Inspecting request details must preserve the active point draft.")

        let submittedPoint = setFacilitiesPoint(in: app, x: 240, y: 500)
        note.tap()
        note.typeText("Near the east entrance")
        XCTAssertEqual(note.value as? String, "Near the east entrance",
                       "The editor must retain every character before the answer is submitted.")

        let finish = app.buttons["request-finish"]
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        XCTAssertTrue(finish.isEnabled, "A valid point and note should enable the shared answer action.")
        let listVisibleAlongsideDetail = listVisibleBesideDetail(in: app)
        finish.tap()
        let lifecycle = app.staticTexts["request-lifecycle-status"]
        let detail = app.scrollViews["message-card-scroll"]
        if listVisibleAlongsideDetail {
            XCTAssertTrue(detail.waitForExistence(timeout: 5),
                          "Submitting in two-pane presentation keeps the detail visible.")
        } else {
            XCTAssertTrue(detail.waitForNonExistence(timeout: 5),
                          "Submitting returns a single-pane detail to the list before confirmation.")
            XCTAssertTrue(workspaceTab("Inbox", in: app).isSelected, app.debugDescription)
            XCTAssertFalse(lifecycle.exists,
                           "The pending detail is no longer presented after returning to the list.")
            let replied = workspaceTab("Replied", in: app)
            replied.tap()
            let row = app.descendants(matching: .any)["request-row-facilities-01"]
            XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(row.label.contains("Pending"),
                          "The reply stays visibly pending rather than appearing accepted.")
            row.tap()
        }
        // The send itself shows the state: the check spins until the outcome
        // is simulated, with no Pending line under the answers.
        let sending = app.buttons["request-finish"]
        XCTAssertTrue(sending.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(sending.label, "Sending",
                       "A local submission keeps sending until its fixture outcome is explicitly simulated.")
        XCTAssertFalse(sending.isEnabled)
        XCTAssertFalse(lifecycle.exists, "No Pending status line under the answers.")
        XCTAssertTrue(app.buttons["fixture-outcome-menu"].waitForExistence(timeout: 5),
                      "The local outcome simulation appears on the ordinary pending fixture card.")
        assertExactFacilitiesReceipt(in: app, point: submittedPoint)
    }

    func testAnswerRemainsAvailableWhileRefreshIsRunning() throws {
        let app = launchFreshApp(additionalArguments: ["--harklight-test-refreshing"])
        let refreshing = app.descendants(matching: .any)["inbox-refreshing-badge"]
        XCTAssertTrue(refreshing.waitForExistence(timeout: 5), app.debugDescription)
        let brand = app.descendants(matching: .any)["inbox-brand"]
        XCTAssertTrue(brand.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(refreshing.frame.midY, brand.frame.midY, accuracy: 1,
                       "The refresh spinner stays in the title row.")
        XCTAssertGreaterThanOrEqual(refreshing.frame.minX, brand.frame.maxX)
        XCTAssertLessThan(refreshing.frame.minX - brand.frame.maxX, 16,
                          "The refresh spinner sits immediately to the right of the title.")
        attachScreenshot("Inbox badge while refreshing", from: app)

        selectFacilitiesRequest(in: app)
        _ = setFacilitiesPoint(in: app, x: 240, y: 500)

        let note = app.textFields["request-input-note"]
        revealInCard(note, in: app)
        note.tap()
        note.typeText("Near the east entrance")

        let finish = app.buttons["request-finish"]
        XCTAssertTrue(finish.isEnabled,
                      "A refresh must not dim or disable the visible answer action.")
        attachScreenshot("Answer available while inbox is refreshing", from: app)
        let listVisibleAlongsideDetail = listVisibleBesideDetail(in: app)
        finish.tap()

        let lifecycle = app.staticTexts["request-lifecycle-status"]
        let detail = app.scrollViews["message-card-scroll"]
        if listVisibleAlongsideDetail {
            XCTAssertTrue(detail.waitForExistence(timeout: 5), app.debugDescription)
            let sending = app.buttons["request-finish"]
            XCTAssertTrue(sending.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(sending.label, "Sending")
            XCTAssertFalse(lifecycle.exists, "No Pending status line under the answers.")
        } else {
            XCTAssertTrue(detail.waitForNonExistence(timeout: 5),
                          "The single-pane submit returns to the list even while refresh is running.")
            XCTAssertTrue(workspaceTab("Inbox", in: app).isSelected, app.debugDescription)
        }
        attachScreenshot("Answer submitted while inbox is refreshing", from: app)
    }

    func testStaleAnswerDialogShowsChangedMessage() throws {
        let app = launchFreshApp(additionalArguments: ["--harklight-test-stale-answer"])
        let alert = app.alerts["The message changed"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), app.debugDescription)
        let changedMessage = alert.staticTexts.containing(
            NSPredicate(format: "label CONTAINS %@", "Updated request:")).firstMatch
        XCTAssertTrue(changedMessage.waitForExistence(timeout: 5), app.debugDescription)
        let reviewMessage = alert.buttons["Review message"]
        XCTAssertTrue(reviewMessage.isHittable,
                      "The person can open the new version and answer again.")
        attachScreenshot("Stale answer shows updated message", from: app)
        reviewMessage.tap()

        XCTAssertTrue(app.buttons["request-finish"].waitForExistence(timeout: 5),
                      "Reviewing the changed message returns to its answer control.\n\(app.debugDescription)")
    }

    func testProfileFailureNamesTheFailingPartAndAccount() {
        let app = launchFreshApp(additionalArguments: ["--harklight-test-settings-diagnostics",
                                                       "--harklight-test-profile-failure"])
        XCTAssertTrue(app.staticTexts["Couldn't refresh account details"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Current account"].firstMatch.exists)
        XCTAssertTrue(app.buttons["Try again"].firstMatch.isHittable)
        XCTAssertFalse(app.staticTexts["Couldn't refresh"].exists)
    }

    func testRecoveredRefreshHidesBannerAndKeepsHistoryInSettings() {
        let app = launchFreshApp(additionalArguments: ["--harklight-test-settings-diagnostics",
                                                       "--harklight-test-recovered-refresh"])
        let settings = app.buttons["inbox-settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Couldn't refresh account details"].exists)
        settings.tap()
        let log = app.descendants(matching: .any)["error-log-open"].firstMatch
        for _ in 0..<6 where !log.isHittable { app.swipeUp() }
        XCTAssertTrue(log.isHittable, app.debugDescription)
        log.tap()
        let record = app.descendants(matching: .any)["error-log-record"].firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        record.tap()
        let details = app.staticTexts["error-log-details-text"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        XCTAssertTrue(details.label.contains("resolved_at:"))
        XCTAssertFalse(details.label.contains("resolved: no"))
        XCTAssertTrue(details.label.contains("operation: me"))
    }

    func testReconnectingLiveUpdatesIsPlainStatusWithNothingToTap() {
        let app = launchFreshApp(additionalArguments: ["--harklight-test-settings-diagnostics",
                                                       "--harklight-test-live-reconnecting"])
        let status = app.staticTexts["Reconnecting live updates…"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Live updates paused"].exists)
        XCTAssertFalse(app.buttons["Try again"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'live updates'")).firstMatch.exists)
        attachScreenshot("Reconnecting live updates", from: app)
    }

    func testPushForAnotherAccountDoesNotShowLiveUpdatesStatus() {
        let app = launchFreshApp(additionalArguments: ["--harklight-test-settings-diagnostics",
                                                       "--harklight-test-live-reconnecting",
                                                       "--harklight-test-push-mismatch-only"])
        let settings = app.buttons["inbox-settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Reconnecting live updates…"].exists)
        XCTAssertFalse(app.staticTexts["Live updates paused"].exists)

        // The push is kept in Settings diagnostics.
        settings.tap()
        let log = app.descendants(matching: .any)["error-log-open"].firstMatch
        for _ in 0..<6 where !log.isHittable { app.swipeUp() }
        XCTAssertTrue(log.isHittable, app.debugDescription)
        log.tap()
        let record = app.descendants(matching: .any)["error-log-record"].firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        record.tap()
        let details = app.staticTexts["error-log-details-text"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        XCTAssertTrue(details.label.contains("operation: push_wake"), details.label)
    }

    func testDiagnosticsDetailsAreAvailableOnlyThroughSettings() {
        let app = launchFreshApp(additionalArguments: ["--harklight-test-settings-diagnostics"])
        let status = app.staticTexts["Live updates paused"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Try again"].firstMatch.isHittable)
        XCTAssertFalse(app.buttons["inbox-warning-button"].exists)
        XCTAssertFalse(app.buttons["error-log-banner-sync"].exists)
        XCTAssertFalse(app.staticTexts["error-log-details-text"].exists)

        let settings = app.buttons["inbox-settings"].firstMatch
        XCTAssertTrue(settings.isHittable)
        XCTAssertEqual(settings.label, "Settings")
        settings.tap()
        let log = app.descendants(matching: .any)["error-log-open"].firstMatch
        for _ in 0..<6 where !log.isHittable { app.swipeUp() }
        XCTAssertTrue(log.isHittable, app.debugDescription)
        XCTAssertTrue(log.label.contains("Error log"))
        log.tap()
        XCTAssertTrue(app.navigationBars["Error log"].waitForExistence(timeout: 5))

        let record = app.descendants(matching: .any)["error-log-record"].firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        XCTAssertTrue(record.isHittable)
        record.tap()
        XCTAssertTrue(app.navigationBars["Error details"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["error-log-details-text"].label.contains("internal_error"))
        XCTAssertTrue(app.buttons["error-log-copy-details"].exists)
    }

    func testVisibleSettingsAndChatTapsOpenTheirPanelsWhileWarningsArePresent() throws {
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        defer {
            if UIDevice.current.userInterfaceIdiom == .pad {
                XCUIDevice.shared.orientation = .portrait
            }
        }

        let app = launchFreshApp(additionalArguments: ["--harklight-test-connection-warning"])
        let warning = app.staticTexts["inbox-warning-message"].firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["inbox-warning-button"].exists)
        attachScreenshot("toolbar-actions-with-connection-warning", from: app)
        attachHierarchy("toolbar-actions-with-connection-warning-hierarchy", from: app)

        let settings = app.buttons["inbox-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertGreaterThan(settings.frame.width, 0, "Settings has a visible toolbar frame.")
        tapVisibleScreenCenter(of: settings, in: app)
        let settingsTitle = app.navigationBars["Settings"]
        XCTAssertTrue(settingsTitle.waitForExistence(timeout: 5),
                      "One visible Settings tap opens its real panel while a warning remains available.")
        attachHierarchy("after-visible-settings-tap", from: app)
        attachScreenshot("settings-panel-from-visible-toolbar-tap", from: app)
        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5), app.debugDescription)
        tapVisibleScreenCenter(of: done, in: app)
        XCTAssertTrue(settingsTitle.waitForNonExistence(timeout: 5), app.debugDescription)

        _ = submitFacilitiesAnswer(in: app, x: 240, y: 610)
        applyFixtureOutcome("cleared", in: app)
        assertInboxWarningDoesNotCoverDetail(in: app)
        XCTAssertTrue(app.buttons["request-heading"].exists, app.debugDescription)

        let chat = app.buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertGreaterThan(chat.frame.width, 0, "Chat has a visible toolbar frame.")
        attachScreenshot("chat-toolbar-with-unresolved-answer-warning", from: app)
        attachHierarchy("chat-toolbar-with-unresolved-answer-warning-hierarchy", from: app)
        tapVisibleScreenCenter(of: chat, in: app)
        XCTAssertTrue(waitForChatPanel(in: app, timeout: 5),
                      "One visible Chat tap opens its existing sheet while a warning remains available.")
        attachHierarchy("after-visible-chat-tap", from: app)
        attachScreenshot("chat-panel-from-visible-toolbar-tap", from: app)
    }

    func testHorizontalSwipeKeepsUnavailableChatStatusAndCloseReturns() throws {
        let landscape = ProcessInfo.processInfo.environment["HARKLIGHT_CHAT_TEST_LANDSCAPE"] == "1"
        if landscape { XCUIDevice.shared.orientation = .landscapeLeft }
        let app = launchFreshApp(additionalArguments: ["--harklight-test-connection-warning"])
        if landscape {
            let search = workspaceSearchField(in: app)
            XCTAssertTrue(search.waitForExistence(timeout: 5), app.debugDescription)
            search.tap()
            search.typeText("Facilities\n")
            let row = app.descendants(matching: .any)["request-row-facilities-01"]
            XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
            row.tap()
        } else {
            selectFacilitiesRequest(in: app)
        }
        let requestHeading = app.buttons["request-heading"]
        XCTAssertTrue(requestHeading.waitForExistence(timeout: 5), app.debugDescription)
        let selectedRequestLabel = requestHeading.label

        let chat = app.buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        chat.tap()

        let unavailable = app.staticTexts["conversation-status-unavailable"]
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5), app.debugDescription)
        let unavailableDescription = app.staticTexts[
            "The server connection could not confirm whether a chat was opened."
        ]
        XCTAssertTrue(unavailableDescription.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.textViews["sample-chat-composer"].exists,
                       "Unavailable chat status does not invent a conversation composer.")

        let start = unavailableDescription.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        let end = unavailableDescription.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end,
                    withVelocity: .slow, thenHoldForDuration: 0.1)

        XCTAssertTrue(unavailable.exists, "A sideways swipe never closes Chat. \(app.debugDescription)")
        tapOutside(app.popovers.firstMatch, in: app)
        XCTAssertTrue(unavailable.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(requestHeading.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(requestHeading.label, selectedRequestLabel,
                       "Dismissing unavailable Chat returns to the same request detail.")
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(chat.isHittable,
                      "The message action remains available on the request detail after Chat closes.")
    }

    private func tapVisibleScreenCenter(of element: XCUIElement, in app: XCUIApplication,
                                        file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch
        XCTAssertTrue(window.exists, "The app window must be present.", file: file, line: line)
        let windowFrame = window.frame
        let visibleFrame = element.frame.intersection(windowFrame)
        XCTAssertGreaterThan(visibleFrame.width, 0, "The control must be on screen.",
                             file: file, line: line)
        XCTAssertGreaterThan(visibleFrame.height, 0, "The control must be on screen.",
                             file: file, line: line)
        let center = CGPoint(x: visibleFrame.midX, y: visibleFrame.midY)
        window.coordinate(withNormalizedOffset: CGVector(
            dx: (center.x - windowFrame.minX) / windowFrame.width,
            dy: (center.y - windowFrame.minY) / windowFrame.height)).tap()
    }

    private func waitForChatPanel(in app: XCUIApplication, timeout: TimeInterval) -> Bool {
        let panelAppears = expectation(for: NSPredicate { _, _ in
            app.textViews["sample-chat-composer"].exists
                || app.staticTexts["No chat"].exists
                || app.staticTexts["conversation-status-unavailable"].exists
        }, evaluatedWith: app)
        return XCTWaiter.wait(for: [panelAppears], timeout: timeout) == .completed
    }

    func testUntouchedRequestStartsInInbox() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture"]
        app.launch()

        let inboxTab = workspaceTab("Inbox", in: app)
        let repliedTab = workspaceTab("Replied", in: app)
        XCTAssertTrue(inboxTab.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(repliedTab.exists, app.debugDescription)
        XCTAssertTrue(inboxTab.isSelected)
        attachScreenshot("Inbox list", from: app)

        let facilities = app.descendants(matching: .any)["request-row-facilities-01"]
        XCTAssertTrue(facilities.waitForExistence(timeout: 5),
                      "An untouched request belongs in Inbox.\n\(app.debugDescription)")
        repliedTab.tap()
        attachScreenshot("Empty Replied list", from: app)
        XCTAssertFalse(facilities.waitForExistence(timeout: 2),
                       "An untouched request does not appear in Replied.")
    }
    func testAcceptedAnswerShowsKnownAnsweredSceneThroughSharedFixture() throws {
        let app = launchFreshApp()
        let submittedPoint = submitFacilitiesAnswer(in: app, x: 240, y: 610)

        applyFixtureOutcome("ownOperationAccepted", in: app)

        let detail = app.scrollViews["message-card-scroll"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5),
                      "The pending row is reopened to simulate its later server outcome.")
        // Measured while the detail is open: on iPad the list stays beside it.
        let listVisibleAlongsideDetail = listVisibleBesideDetail(in: app)
        XCTAssertTrue(app.descendants(matching: .any)["request-answered"].waitForExistence(timeout: 5),
                      "The reopened detail reflects the accepted answer.")
        XCTAssertTrue(app.descendants(matching: .any)["request-closing-scene"].waitForExistence(timeout: 5),
                      "The form's declared closing scene shows beneath the Answered card.\n\(app.debugDescription)")
        // Ghost, don't hide: the check stays visible but disabled once answered.
        let answeredFinish = app.buttons["request-finish"]
        XCTAssertTrue(answeredFinish.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(answeredFinish.isEnabled,
                       "A confirmed answer leaves the submit check visible but unavailable.")
        if !listVisibleAlongsideDetail {
            let back = workspaceBackButton(in: app)
            XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
            back.tap()
        }
        let inbox = workspaceTab("Inbox", in: app)
        XCTAssertTrue(inbox.waitForExistence(timeout: 5), app.debugDescription)
        if !inbox.isSelected { inbox.tap() }
        XCTAssertTrue(inbox.isSelected,
                      "The Inbox tab remains available after the later accepted result.")
        XCTAssertFalse(app.staticTexts["Submission unconfirmed · saved draft retained"].exists,
                       "A resolved send raises no unresolved-send warning.")
        attachScreenshot("Accepted answer removed from Inbox", from: app)

        workspaceTab("Replied", in: app).tap()
        let row = app.descendants(matching: .any)["request-row-facilities-01"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()

        let answeredCard = app.descendants(matching: .any)["request-answered"]
        XCTAssertTrue(answeredCard.waitForExistence(timeout: 5),
                      "An accepted answer replaces the selector with its Answered card.")
        XCTAssertEqual(answeredCard.value as? String, "Completed")
        XCTAssertFalse(app.staticTexts["request-lifecycle-status"].exists,
                       "The content area omits the redundant Answered status line.")
        XCTAssertFalse(app.staticTexts["request-receipt-evidence"].exists,
                       "Internal evidence wording stays out of the content area.")
        let answerText = app.staticTexts["request-account-answer"]
        XCTAssertTrue(answerText.waitForExistence(timeout: 5),
                      "The Answered card shows the accepted answer in formatted text.")
        XCTAssertEqual(answerText.label,
                       "Established submitted location\nHorizontal \(submittedPoint.x), vertical \(submittedPoint.y)\nNote\nNear the east entrance")

        assertExactFacilitiesReceipt(in: app, point: submittedPoint)
    }

    func testServerAnsweredAfterUnconfirmedSendMovesToRepliedWithoutClaimingAcceptance() throws {
        let app = launchFreshApp()
        let submittedPoint = submitFacilitiesAnswer(in: app, x: 240, y: 610)

        applyFixtureOutcome("answerOutcomeUnconfirmed", in: app)

        let answeredCard = app.descendants(matching: .any)["request-answered"]
        XCTAssertTrue(answeredCard.waitForExistence(timeout: 5),
                      "A server-answered request shows the full Answered confirmation card even when its accepted answer is unknown.")
        XCTAssertEqual(answeredCard.value as? String, "Completed")
        XCTAssertFalse(app.buttons["request-answered"].exists,
                       "Answered is presented in the detail card, not as an extra toolbar pill.")
        XCTAssertFalse(app.staticTexts["request-account-answer"].exists,
                       "The attempted local answer is not presented as the unknown accepted answer.")
        XCTAssertFalse(app.staticTexts["request-lifecycle-status"].exists,
                       "The content area omits the redundant Answered status line.")
        let deliveryDetails = app.buttons["request-unconfirmed-answer"]
        XCTAssertTrue(deliveryDetails.exists, "An unconfirmed send offers delivery details.")
        XCTAssertFalse(app.staticTexts["Submission unconfirmed · saved draft retained"].exists)
        deliveryDetails.tap()
        let deliveryAlert = app.alerts["Response delivery"]
        XCTAssertTrue(deliveryAlert.staticTexts["Submission unconfirmed · saved draft retained"].exists)
        deliveryAlert.buttons["Done"].tap()
        XCTAssertFalse(app.descendants(matching: .any)["Established submitted location"].exists,
                       "An unconfirmed closure must keep the neutral sender scene.")

        assertExactFacilitiesReceipt(in: app, point: submittedPoint)
        let back = workspaceBackButton(in: app)
        if back.exists { back.tap() }
        let inbox = workspaceTab("Inbox", in: app)
        let list = app.collectionViews.firstMatch
        let row = list.descendants(matching: .any)["request-row-facilities-01"]
        let unconfirmed = "Submission unconfirmed · saved draft retained"
        let answeredLocally = "Answered locally · nothing sent"
        XCTAssertTrue(inbox.waitForExistence(timeout: 5), app.debugDescription)
        if !inbox.isSelected { inbox.tap() }
        XCTAssertTrue(inbox.isSelected, app.debugDescription)
        XCTAssertFalse(row.waitForExistence(timeout: 2),
                       "A server-answered request no longer appears in Inbox.")
        XCTAssertFalse(list.staticTexts[unconfirmed].exists,
                       "A server-answered request is not shown as a failed response.")
        XCTAssertFalse(list.staticTexts[answeredLocally].exists,
                       "The list must not claim this device's answer was accepted.")
        attachScreenshot("Server-answered response removed from Inbox", from: app)

        workspaceTab("Replied", in: app).tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5),
                      "The server-answered request appears in Replied.")
        XCTAssertFalse(list.staticTexts[unconfirmed].exists)
        XCTAssertFalse(list.staticTexts[answeredLocally].exists)
        XCTAssertFalse(row.label.contains(unconfirmed))
        XCTAssertFalse(row.label.contains(answeredLocally))
        attachScreenshot("Server-answered response in Replied", from: app)
    }

    func testUnresolvedSendKeepsPlainLanguageWarningAvailableFromInbox() throws {
        let app = launchFreshApp()
        _ = submitFacilitiesAnswer(in: app, x: 240, y: 610)

        applyFixtureOutcome("cleared", in: app)

        let message = app.staticTexts["inbox-warning-message"]
        assertInboxWarningDoesNotCoverDetail(in: app)
        if !listVisibleBesideDetail(in: app) {
            let back = workspaceBackButton(in: app)
            XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
            back.tap()
        }
        let row = app.descendants(matching: .any)["request-row-facilities-01"]
        let inbox = workspaceTab("Inbox", in: app)
        if !inbox.isSelected { inbox.tap() }
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(row.label.contains("Submission unconfirmed · saved draft retained"),
                      "A failed or unresolved send is shown on its Inbox row.")
        XCTAssertTrue(message.firstMatch.waitForExistence(timeout: 5),
                      "The unresolved send status is visible in the Inbox.")
        XCTAssertTrue(app.staticTexts.containing(
            NSPredicate(format: "identifier == %@ AND label == %@",
                        "inbox-warning-message", "Submission unconfirmed · saved draft retained")).firstMatch.exists)
    }

    func testFailedResponseDialogShowsCopyForVisibleSummaryAndDetail() throws {
        let app = launchFreshApp(additionalArguments: ["--harklight-test-copy-dialog"])
        selectFacilitiesRequest(in: app)

        let warningButton = app.buttons["request-delivery-warning"]
        XCTAssertTrue(warningButton.waitForExistence(timeout: 5), app.debugDescription)
        warningButton.tap()

        let summary = app.staticTexts["failed-response-summary"]
        let detail = app.staticTexts["failed-response-detail"]
        let copyButton = app.buttons["failed-response-copy"]
        XCTAssertTrue(summary.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(detail.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(summary.label, "Your response was not delivered.")
        XCTAssertEqual(detail.label, "A generated response was rejected for this test.")
        XCTAssertTrue(copyButton.exists, "The warning dialog exposes Copy beside Retry.")
    }

    func testLongFailedResponseDetailScrollsBelowPinnedActions() {
        let app = launchFreshApp(additionalArguments: ["--harklight-test-long-failure-detail"])
        selectFacilitiesRequest(in: app)

        let warning = app.buttons["request-delivery-warning"]
        XCTAssertTrue(warning.waitForExistence(timeout: 5), app.debugDescription)
        warning.tap()

        let title = app.staticTexts["failed-response-title"]
        let copy = app.buttons["failed-response-copy"]
        let retry = app.buttons["failed-response-retry"]
        let scroll = app.scrollViews["failed-response-detail-scroll"]
        let detail = app.staticTexts["failed-response-detail"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(detail.exists)
        let initialOffset = detail.frame.minY - scroll.frame.minY

        for _ in 0..<3 {
            if detail.frame.minY - scroll.frame.minY < initialOffset - 20 { break }
            scroll.swipeUp()
        }

        XCTAssertLessThan(detail.frame.minY - scroll.frame.minY, initialOffset - 20)
        XCTAssertTrue(title.isHittable)
        XCTAssertTrue(copy.isHittable)
        XCTAssertTrue(retry.exists)
        XCTAssertLessThanOrEqual(title.frame.maxY, scroll.frame.minY)
        XCTAssertLessThanOrEqual(retry.frame.maxY, scroll.frame.minY)
    }

    func testNativeBackKeepsInboxListPositionForUntouchedRequest() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics"]
        app.launch()
        let list = app.collectionViews.firstMatch
        let facilities = app.descendants(matching: .any)["request-row-facilities-01"]
        let review = app.descendants(matching: .any)["request-row-review-01"]
        let others = [app.descendants(matching: .any)["request-row-unknown-01"], review]
        XCTAssertTrue(facilities.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(others.allSatisfy { $0.waitForExistence(timeout: 5) }, app.debugDescription)
        let examples = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'sample-'"))
        XCTAssertTrue(examples.firstMatch.waitForExistence(timeout: 10),
                      "Local examples make the list long enough to scroll.")
        let brand = app.descendants(matching: .any)["inbox-brand"]
        XCTAssertTrue(brand.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(others.contains { $0.frame.minY > facilities.frame.minY },
                      "The request starts above other open requests in the Inbox.")

        // Scroll part of a row so the position Back must keep is not the list's top.
        let top = ([facilities] + others).min { $0.frame.minY < $1.frame.minY }!
        // The list runs under the system header, which minimizes while scrolling and
        // returns after Back, so measure the row from the header's visible bottom edge.
        let navigationBar = app.navigationBars.firstMatch
        let visibleListAnchor: () -> CGFloat = {
            let visibleHeaderBottom = brand.exists && brand.isHittable
                ? navigationBar.frame.maxY
                : navigationBar.frame.minY
            return review.frame.minY - max(list.frame.minY, visibleHeaderBottom)
        }
        let unscrolledRowY = review.frame.minY - list.frame.minY
        let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -(top.frame.height * 0.5 + 20))),
                    withVelocity: .slow, thenHoldForDuration: 0.5)
        let scrolledAnchor = visibleListAnchor()
        XCTAssertLessThan(review.frame.minY - list.frame.minY, unscrolledRowY - 10,
                          "The tapped request must be scrolled within the list.")

        XCTAssertTrue(review.isHittable, app.debugDescription)
        review.tap()
        XCTAssertTrue(app.scrollViews["message-card-scroll"].waitForExistence(timeout: 5),
                      "The detail card, rather than the matching list row, confirms navigation.")
        attachScreenshot("Native detail back control", from: app)

        XCTAssertFalse(app.buttons["harklight-detail-back"].exists,
                       "Detail uses the native navigation back control.")
        revealInboxFromDetail(in: app)
        XCTAssertTrue(review.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(review.isHittable, "Back returns the tapped request to the visible list.")
        XCTAssertTrue(workspaceTab("Inbox", in: app).isSelected)
        XCTAssertTrue(review.exists, "The tapped untouched request remains in Inbox after native Back.")
        XCTAssertTrue(facilities.exists, "The other untouched request remains in Inbox after native Back.")
        attachScreenshot("Last viewed row in Inbox", from: app)
        XCTAssertEqual(visibleListAnchor(), scrolledAnchor, accuracy: 1,
                       "Returning without switching messages preserves the tapped row's visible position below the header.\n\(app.debugDescription)")
    }

    func testSplitViewAdaptationKeepsTheSelectedMessage() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchFreshApp()
        let facilities = app.descendants(matching: .any)["request-row-facilities-01"]
        XCTAssertTrue(facilities.waitForExistence(timeout: 10), app.debugDescription)
        facilities.tap()
        XCTAssertTrue(app.staticTexts["Facilities desk"].waitForExistence(timeout: 5))
        attachScreenshot("Selected detail in portrait before split adaptation", from: app)

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.staticTexts["Facilities desk"].waitForExistence(timeout: 5),
                      "Changing to the wide split view must keep the selected message.")
        attachScreenshot("Selected detail after landscape split adaptation", from: app)
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.staticTexts["Facilities desk"].waitForExistence(timeout: 5),
                      "Adapting back to compact layout must not count as leaving the message.")
        attachScreenshot("Selected detail after compact split adaptation", from: app)

        revealInboxFromDetail(in: app)
        XCTAssertTrue(facilities.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(facilities.isHittable, app.debugDescription)
    }

    func testNativeInteractiveBackReturnsToSearchableList() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
        app.launch()
        let facilities = app.descendants(matching: .any)["request-row-facilities-01"]
        XCTAssertTrue(facilities.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(facilities.label.contains("fixture:Facilities"),
                      "The Inbox displays the sender label verbatim. \(facilities.label)")
        let settings = app.buttons["inbox-settings"]
        XCTAssertTrue(settings.isHittable)
        attachScreenshot("Inbox list with collapsed controls", from: app)
        facilities.tap()
        XCTAssertTrue(app.staticTexts["Facilities desk"].waitForExistence(timeout: 5))
        attachScreenshot("Request detail", from: app)

        XCTAssertFalse(app.buttons["harklight-detail-back"].exists,
                       "Detail uses the native navigation back control.")
        let usesNativeBack = revealInboxFromDetail(in: app)
        XCTAssertTrue(facilities.waitForExistence(timeout: 5),
                      "Back must return to the same inbox list.")
        if usesNativeBack {
            facilities.tap()
            XCTAssertTrue(app.staticTexts["Facilities desk"].waitForExistence(timeout: 5))

            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.25))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.25))
            start.press(forDuration: 0.1, thenDragTo: end,
                        withVelocity: .slow, thenHoldForDuration: 0.3)
            let returnedToInbox = facilities.waitForExistence(timeout: 5)
            if !returnedToInbox { attachScreenshot("Detail after native edge swipe", from: app) }
            XCTAssertTrue(returnedToInbox, "An edge swipe from detail must return to the inbox list.\n\(app.debugDescription)")
        }
        XCTAssertTrue(facilities.isHittable, app.debugDescription)

        let field = workspaceSearchField(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5),
                      "The native list search should focus and show the keyboard.")
        // Native active search may collapse the title and trailing actions.
        attachScreenshot("Native list search with keyboard", from: app)

        field.typeText("preview could not\n")
        let notice = app.descendants(matching: .any)["sample-error-0"]
        XCTAssertTrue(notice.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(notice.label.contains("Collection assistant"), notice.label)
        attachScreenshot("Sample row in shared list renderer", from: app)
        notice.tap()
        let seenAction = app.buttons["request-seen-action"]
        XCTAssertTrue(seenAction.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(seenAction.isEnabled,
                      "The restored body Seen action performs the same response as the toolbar check.")
        XCTAssertEqual(app.buttons.matching(identifier: "request-seen-action").count, 1)
        XCTAssertFalse(app.buttons["Later"].exists,
                       "Request detail does not offer a Later action.")
        XCTAssertFalse(app.staticTexts["Not now"].exists)
        let finishSeen = app.buttons["request-finish-seen"]
        if !finishSeen.exists || !finishSeen.isEnabled {
            attachScreenshot("Seen toolbar before action", from: app)
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "Seen toolbar accessibility hierarchy"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        XCTAssertTrue(finishSeen.exists,
                      "The top check must be present.\n\(app.debugDescription)")
        XCTAssertTrue(finishSeen.isEnabled,
                      "The top check must perform the Seen action.\n\(app.debugDescription)")
        XCTAssertEqual(app.buttons.matching(identifier: "request-finish-seen").count, 1,
                       "Notice detail keeps one toolbar Seen control.")
        XCTAssertFalse(app.staticTexts["Seen available"].exists)
        attachScreenshot("Notice detail Seen available", from: app)
        let listVisibleAlongsideDetail = listVisibleBesideDetail(in: app)
        finishSeen.tap()
        guard listVisibleAlongsideDetail else {
            XCTAssertTrue(app.scrollViews["message-card-scroll"].waitForNonExistence(timeout: 5),
                          "In a single-pane presentation, confirmed Seen returns to the list.")
            return
        }
        // A seen item carries no mark: both Seen controls go away.
        XCTAssertTrue(finishSeen.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(seenAction.exists, "The Seen button goes away once Seen is confirmed.")
        XCTAssertFalse(app.descendants(matching: .any)["request-seen-confirmation"].exists,
                       "A seen item shows no Seen confirmation.")
        XCTAssertFalse(app.staticTexts["Seen selected locally · nothing sent"].exists)
        attachScreenshot("Notice detail after Seen", from: app)
    }

    func testTextChoiceCardMatchesReferenceCapture() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
        app.launch()
        let field = workspaceSearchField(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Which approach\n")
        let row = app.descendants(matching: .any)["sample-textChoice-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        let approach = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Plan the whole space")).firstMatch
        XCTAssertTrue(approach.waitForExistence(timeout: 5), app.debugDescription)
        approach.tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Selected"), object: approach)
        XCTAssertEqual(XCTWaiter().wait(for: [selected], timeout: 5), .completed)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        attachScreenshot("Text choice card with selected answer", from: app)
    }

    func testExplicitTierAndFriendlyDateReferenceCapture() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-tier-reference"]
        app.launch()
        let dueAndReason = app.descendants(matching: .any)["tier-reference-due-and-reason"]
        XCTAssertTrue(dueAndReason.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(dueAndReason.isHittable, "The row is visible with both metadata values.")
        XCTAssertTrue(dueAndReason.label.contains("Due"), dueAndReason.label)
        XCTAssertTrue(dueAndReason.label.contains("Waiting on the scheduled handoff"), dueAndReason.label)
        XCTAssertTrue(app.staticTexts["Top · 8 lines"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Middle · 4 lines"].exists)
        XCTAssertTrue(app.staticTexts["Low · 2 lines"].exists)
        attachScreenshot("Explicit top middle low cell tiers", from: app)
        app.scrollViews.firstMatch.swipeUp()
        XCTAssertTrue(app.staticTexts["Older date"].waitForExistence(timeout: 5))
        attachScreenshot("Friendly date cases in tier fixtures", from: app)
    }

    private func attachScreenshot(_ name: String, from app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func attachHierarchy(_ name: String, from app: XCUIApplication) {
        let attachment = XCTAttachment(string: app.debugDescription)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testAnsweredRequestMovesToRepliedAndKeepsInboxSelected() throws {
        let routeArguments = ["--harklight-test-notification-navigation",
                              "--harklight-test-notification-chat",
                              "--harklight-test-notification-item=facilities-01"]
        let app = launchFreshApp(diagnostics: true, additionalArguments: routeArguments)
        let facilities = app.descendants(matching: .any)["request-row-facilities-01"]
        XCTAssertTrue(facilities.waitForExistence(timeout: 10), app.debugDescription)
        _ = submitFacilitiesAnswer(in: app, x: 240, y: 610)
        applyFixtureOutcome("ownOperationAccepted", in: app)
        let detail = app.scrollViews["message-card-scroll"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5),
                      "The pending row is reopened to simulate its later accepted result.")
        XCTAssertTrue(app.descendants(matching: .any)["request-answered"].waitForExistence(timeout: 5),
                      app.debugDescription)
        // Ghost, don't hide: the check stays visible but disabled once answered.
        let answeredFinish = app.buttons["request-finish"]
        XCTAssertTrue(answeredFinish.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(answeredFinish.isEnabled,
                       "A confirmed answer leaves the submit check visible but unavailable.")

        let back = workspaceBackButton(in: app)
        if back.exists { back.tap() }
        let inbox = workspaceTab("Inbox", in: app)
        let replied = workspaceTab("Replied", in: app)
        XCTAssertTrue(inbox.waitForExistence(timeout: 5), app.debugDescription)
        if !inbox.isSelected { inbox.tap() }
        XCTAssertTrue(inbox.isSelected, app.debugDescription)
        XCTAssertFalse(facilities.waitForExistence(timeout: 2),
                       "An answered request leaves the Inbox list.")
        attachScreenshot("Answered request leaves Inbox selected", from: app)

        replied.tap()
        XCTAssertTrue(replied.isSelected, app.debugDescription)
        XCTAssertTrue(facilities.waitForExistence(timeout: 5),
                      "The answered request appears in Replied after the user switches tabs.\n\(app.debugDescription)")
        attachScreenshot("Answered request in Replied", from: app)

        facilities.tap()
        let answeredCard = app.descendants(matching: .any)["request-answered"]
        XCTAssertTrue(answeredCard.waitForExistence(timeout: 5),
                      "An accepted answer shows the selected Answered card in Replied.")
        attachScreenshot("Replied answered card", from: app)
        let chat = app.buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        chat.tap()
        let popover = app.popovers.firstMatch
        XCTAssertTrue(popover.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(popover.buttons["conversation-close"].exists)
        tapOutside(popover, in: app)
        XCTAssertTrue(popover.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(answeredCard.exists)

        let heading = app.buttons["request-heading"]
        let answeredHeading = heading.label
        workspaceBackButton(in: app).tap()
        let notification = app.buttons["harklight-test-notification"]
        let list = app.collectionViews.firstMatch
        for _ in 0..<4 where !notification.isHittable { list.swipeUp() }
        XCTAssertTrue(notification.isHittable, app.debugDescription)
        notification.tap()
        XCTAssertTrue(popover.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(answeredCard.exists)
        XCTAssertEqual(heading.label, answeredHeading)
        tapOutside(popover, in: app)
        XCTAssertTrue(popover.waitForNonExistence(timeout: 5), app.debugDescription)

        app.terminate()
        app.launchArguments = ["--attention-fixture", "--harklight-samples",
                               "--harklight-test-replay-accepted=facilities-01",
                               "--harklight-test-notification-at-launch"] + routeArguments
        app.launch()
        XCTAssertTrue(popover.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(answeredCard.exists)
        XCTAssertEqual(heading.label, answeredHeading)
        tapOutside(popover, in: app)
        XCTAssertTrue(popover.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    private func applyFixtureOutcome(_ scenario: String, in app: XCUIApplication) {
        var outcomeButton = app.buttons["fixture-outcome-menu"]
        if !outcomeButton.exists {
            let replied = workspaceTab("Replied", in: app)
            XCTAssertTrue(replied.waitForExistence(timeout: 5), app.debugDescription)
            if !replied.isSelected { replied.tap() }
            let row = app.descendants(matching: .any)["request-row-facilities-01"]
            XCTAssertTrue(row.waitForExistence(timeout: 5),
                          "The submitted pending request remains available in Replied for its outcome update.")
            row.tap()
            outcomeButton = app.buttons["fixture-outcome-menu"]
        }
        XCTAssertTrue(outcomeButton.waitForExistence(timeout: 5),
                      "The ordinary pending fixture card must expose its local outcome control.")
        revealInCard(outcomeButton, in: app)
        outcomeButton.tap()
        // The confirmation-dialog snapshot exposes this native action as both a
        // parent and its nested button node; interact with the first visible match.
        let outcome = app.buttons.matching(identifier: "fixture-outcome-" + scenario).firstMatch
        XCTAssertTrue(outcome.waitForExistence(timeout: 5))
        XCTAssertTrue(outcome.isEnabled && outcome.isHittable,
                      "Apply the local outcome through the ordinary card's native dialog.")
        outcome.tap()
    }

    private func assertExactFacilitiesReceipt(in app: XCUIApplication, point: PointValue) {
        openRequestDetails(in: app)
        let receipt = app.staticTexts["request-details-original-answer-json"]
        XCTAssertTrue(receipt.waitForExistence(timeout: 5))
        XCTAssertEqual(receipt.label,
                       "{\"point\":{\"x\":\(point.x),\"y\":\(point.y)},\"note\":\"Near the east entrance\",\"drawingRevision\":9007199254740993}",
                       "The terminal fixture outcome must preserve the exact originally submitted answer.")
        XCTAssertTrue(app.staticTexts["request-details-receipt-evidence"].exists,
                      "The technical receipt evidence remains available in request details.")
        attachScreenshot("Exact saved answer sheet", from: app)
        app.buttons["request-details-done"].tap()
    }

    private func assertInboxWarningDoesNotCoverDetail(in app: XCUIApplication,
                                                       file: StaticString = #filePath, line: UInt = #line) {
        let warnings = app.staticTexts.matching(identifier: "inbox-warning-message")
        if listVisibleBesideDetail(in: app) {
            let heading = app.buttons["request-heading"]
            XCTAssertTrue(heading.exists, "The request stays open beside the Inbox.",
                          file: file, line: line)
            let detailLeadingEdge = heading.frame.minX
            let warningInDetail = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                warnings.allElementsBoundByIndex.contains { warning in
                    let frame = warning.frame
                    return !frame.isEmpty && frame.maxX > detailLeadingEdge
                }
            }, object: nil)
            warningInDetail.isInverted = true
            XCTAssertEqual(XCTWaiter.wait(for: [warningInDetail], timeout: 1), .completed,
                           "Every warning must stay in the Inbox column beside the detail.",
                           file: file, line: line)
        } else {
            XCTAssertFalse(warnings.firstMatch.waitForExistence(timeout: 1),
                           "A detail-only screen must not show an Inbox warning over its toolbar.",
                           file: file, line: line)
        }
        XCTAssertFalse(app.buttons["inbox-warning-button"].exists, file: file, line: line)
    }

    private func openRequestDetails(in app: XCUIApplication) {
        let heading = app.buttons["request-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        let scroll = app.scrollViews["message-card-scroll"]
        func visibleTop() -> CGFloat {
            let detail = scroll.frame
            return app.navigationBars.allElementsBoundByIndex
                .map(\.frame)
                .filter { !$0.isEmpty && $0.minX < detail.midX && $0.maxX > detail.midX }
                .map(\.maxY).max() ?? detail.minY
        }
        for _ in 0..<8 {
            if heading.isHittable && heading.frame.minY >= visibleTop() { break }
            scroll.swipeDown()
        }
        XCTAssertTrue(heading.isHittable, "The message heading must open request history.")
        XCTAssertGreaterThanOrEqual(heading.frame.minY, visibleTop(),
                                    "The heading must be below the navigation bar before tapping it.")
        heading.tap()
        attachScreenshot("Request history interaction", from: app)
        XCTAssertTrue(app.buttons["request-details-done"].waitForExistence(timeout: 5),
                      "Request history must open off the detail card face.\n\(app.debugDescription)")
    }

    @discardableResult
    private func revealInboxFromDetail(in app: XCUIApplication) -> Bool {
        let back = workspaceBackButton(in: app)
        if UIDevice.current.userInterfaceIdiom != .pad || (back.exists && back.isHittable) {
            XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
            back.tap()
            return true
        }
        if !listVisibleBesideDetail(in: app) {
            let sidebar = app.buttons["Show Sidebar"]
            XCTAssertTrue(sidebar.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(sidebar.isHittable, app.debugDescription)
            sidebar.tap()
        }
        return false
    }

    private func selectFacilitiesRequest(in app: XCUIApplication) {
        let requestRow = app.descendants(matching: .any)["request-row-facilities-01"]
        showRequestsListIfNeeded(in: app)
        XCTAssertTrue(requestRow.waitForExistence(timeout: 5))
        requestRow.tap()
        XCTAssertTrue(app.staticTexts["Facilities desk"].waitForExistence(timeout: 5))
    }

    private func showRequestsListIfNeeded(in app: XCUIApplication) {
        let requestRow = app.descendants(matching: .any)["request-row-facilities-01"]
        guard !requestRow.isHittable else { return }

        let backButton = app.navigationBars.buttons.firstMatch
        if backButton.exists && backButton.isHittable {
            backButton.tap()
        } else {
            let sidebarButton = app.buttons["Show Sidebar"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 5),
                          "The selected request must provide a way back to the Requests list.")
            sidebarButton.tap()
        }
        XCTAssertTrue(requestRow.waitForExistence(timeout: 5),
                      "Returning from the selected request should reveal the Requests list.")
    }

    private func revealInCard(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        let scroll = app.scrollViews["message-card-scroll"]
        for _ in 0..<8 {
            if element.isHittable { return }
            // A central pan scrolls the card without hitting either system edge or indicator.
            let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
            let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast,
                        thenHoldForDuration: 0)
        }
        XCTAssertTrue(element.isHittable,
                      "The shared message card should make its existing control reachable.\n\(app.debugDescription)")
    }

    private func setFacilitiesPoint(in app: XCUIApplication, x: Int, y: Int) -> PointValue {
        let pointSurface = app.descendants(matching: .any)["request-point-location"]
        revealInCard(pointSurface, in: app)
        pointSurface.coordinate(withNormalizedOffset: CGVector(dx: CGFloat(x) / 1000,
                                                                dy: CGFloat(y) / 1000)).tap()
        let pointValue = app.staticTexts["request-point-value-location"]
        XCTAssertTrue(pointValue.waitForExistence(timeout: 5))
        let components = pointValue.label
            .replacingOccurrences(of: "Horizontal ", with: "")
            .replacingOccurrences(of: "vertical ", with: "")
            .split(separator: ",")
            .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard components.count == 2 else {
            XCTFail("The point control must expose its saved integer coordinates.")
            return PointValue(x: x, y: y)
        }
        let selected = PointValue(x: components[0], y: components[1])
        XCTAssertLessThanOrEqual(abs(selected.x - x), 1,
                                 "The selected point should remain within one normalized unit of the tap.")
        XCTAssertLessThanOrEqual(abs(selected.y - y), 1,
                                 "The selected point should remain within one normalized unit of the tap.")
        return selected
    }

    private func submitFacilitiesAnswer(in app: XCUIApplication, x: Int, y: Int) -> PointValue {
        selectFacilitiesRequest(in: app)
        return answerSelectedFacilitiesRequest(in: app, x: x, y: y)
    }

    private func answerSelectedFacilitiesRequest(in app: XCUIApplication, x: Int, y: Int) -> PointValue {
        let selectedPoint = setFacilitiesPoint(in: app, x: x, y: y)
        let note = app.textFields["request-input-note"]
        revealInCard(note, in: app)
        note.tap()
        note.typeText("Near the east entrance")
        let finish = app.buttons["request-finish"]
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        XCTAssertTrue(finish.isEnabled)
        let listVisibleAlongsideDetail = listVisibleBesideDetail(in: app)
        finish.tap()
        let status = app.staticTexts["request-lifecycle-status"]
        let detail = app.scrollViews["message-card-scroll"]
        if listVisibleAlongsideDetail {
            XCTAssertTrue(detail.waitForExistence(timeout: 5), app.debugDescription)
            // The check itself spins while the local answer is sending.
            XCTAssertTrue(finish.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(finish.label, "Sending",
                           "The local answer keeps sending until its fixture outcome is explicitly simulated.")
        } else {
            XCTAssertTrue(detail.waitForNonExistence(timeout: 5),
                          "A successful checkmark submission returns single-pane detail immediately.")
            XCTAssertTrue(workspaceTab("Inbox", in: app).isSelected, app.debugDescription)
        }
        XCTAssertFalse(status.exists, "No Pending status line under the answers.")
        return selectedPoint
    }

    private func launchFreshApp(diagnostics: Bool = false,
                                additionalArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture"]
        if diagnostics { app.launchArguments.append("--harklight-ui-diagnostics") }
        app.launchArguments.append(contentsOf: additionalArguments)
        app.launch()
        return app
    }

}

/// Synthetic HTTPS peer for the real sign-in form; it never seeds app state.
private final class SignInLoopbackHost: @unchecked Sendable {
    private let queue = DispatchQueue(label: "sign-in-ui-host")
    private let listener: NWListener
    var portForCapture: UInt16 { listener.port!.rawValue }
    private let personID: String
    private let displayName: String?
    private let email: String?
    private let deviceID: String
    private let captureMethods: Bool
    private let companyEnabled: Bool
    private let offersAccountChoice: Bool
    private let interruptFirstRedemption: Bool
    private let signupMode: Int?
    private var signupTransactionCount = 0
    private var expiredSignupThrough = 0
    private var browserTransaction: String?
    private var completedSignupTransaction: String?
    var signupBrowserTransaction: String? { lock.withLock { browserTransaction } }
    func expireSignupTransactions() {
        lock.withLock { expiredSignupThrough = signupTransactionCount }
    }
    private var nativeStarted = false
    var startedNativeSignIn: Bool { lock.withLock { nativeStarted } }
    private var connections: [NWConnection] = []
    private let lock = NSLock()
    private var verifiedCode = false
    private var redeemed = false
    private var emailRequests: [String] = []
    private var deletionRequests: [String] = []
    private var agentSetupRequests: [String] = []
    private var redemptionPublicKeys: [String] = []
    private var feeds = 0
    private let inboxTitle: String?
    private let unseenCount: Int?
    private var baselineRequests = 0
    private var companyLock: Bool?
    private var companyContact: [String: String]?
    func setCompanyContact(name: String? = nil, email: String? = nil) {
        lock.withLock {
            var fields: [String: String] = [:]
            if let name { fields["name"] = name }
            if let email { fields["email"] = email }
            companyContact = fields.isEmpty ? nil : fields
        }
    }
    private var accountPaused = false
    private var meUnavailable = false
    private var companyAccessReads = 0
    var companyAccessMeReads: Int { lock.withLock { companyAccessReads } }
    func setCompanyAccess(locked: Bool?, paused: Bool) {
        lock.withLock { companyLock = locked; accountPaused = paused }
    }
    func setMeUnavailable(_ unavailable: Bool) { lock.withLock { meUnavailable = unavailable } }
    private var recordedFeedCursors: [String] = []
    var inboxReads: Int { lock.withLock { baselineRequests } }
    var feedCursors: [String] { lock.withLock { recordedFeedCursors } }
    private var appBuild: Int?
    private var refusalCount = 0
    private var minimumBuild: Int?
    private var advertiseOnMe = true
    private var refuseRequests = true
    var advertisedAppBuild: Int? { lock.withLock { appBuild } }
    var versionRefusals: Int { lock.withLock { refusalCount } }

    func setMinimum(_ build: Int?, advertiseOnMe: Bool = true, refuseRequests: Bool = true) {
        lock.withLock {
            minimumBuild = build
            self.advertiseOnMe = advertiseOnMe
            self.refuseRequests = refuseRequests
            refusalCount = 0
        }
    }

    var completedSignIn: Bool { lock.withLock { verifiedCode && redeemed } }
    var requestedEmails: [String] { lock.withLock { emailRequests } }
    var deletionTargets: [String] { lock.withLock { deletionRequests } }
    var agentSetupTargets: [String] { lock.withLock { agentSetupRequests } }
    var redemptionKeys: [String] { lock.withLock { redemptionPublicKeys } }
    /// How many times a signed-in app has opened its live change feed.
    var openedFeeds: Int { lock.withLock { feeds } }

    init(personID: String, displayName: String? = nil, email: String? = nil, deviceID: String = "ui-device",
         offersAccountChoice: Bool = false, interruptFirstRedemption: Bool = false, signupMode: Int? = nil, captureMethods: Bool = false,
         companyEnabled: Bool = false, inboxTitle: String? = nil, unseenCount: Int? = nil) throws {
        self.inboxTitle = inboxTitle
        self.unseenCount = unseenCount
        self.captureMethods = captureMethods
        self.companyEnabled = companyEnabled
        self.signupMode = signupMode
        self.personID = personID
        self.displayName = displayName
        self.email = email
        self.deviceID = deviceID
        self.offersAccountChoice = offersAccountChoice
        self.interruptFirstRedemption = interruptFirstRedemption
        let bundle = Bundle(for: HarklightUITests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "guided-local-tls", withExtension: "p12"))
        var items: CFArray?
        let status = SecPKCS12Import(try Data(contentsOf: url) as CFData,
            [kSecImportExportPassphrase as String: "public-fixture-only"] as CFDictionary, &items)
        guard status == errSecSuccess,
              let first = (items as? [[String: Any]])?.first,
              let raw = first[kSecImportItemIdentity as String],
              let identity = sec_identity_create(raw as! SecIdentity) else {
            throw NSError(domain: "SignInLoopbackHost", code: Int(status))
        }
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
        listener = try NWListener(using: NWParameters(tls: tls, tcp: NWProtocolTCP.Options()))
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    guard let port = listener.port else {
                        continuation.resume(throwing: URLError(.cannotConnectToHost)); return
                    }
                    continuation.resume(returning: port.rawValue)
                case let .failed(error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }
                connections.append(connection)
                connection.start(queue: queue)
                receive(connection, buffer: Data())
            }
            listener.start(queue: queue)
        }
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            guard let self, error == nil, let data, !data.isEmpty else { connection.cancel(); return }
            let next = buffer + data
            if let boundary = next.range(of: Data("\r\n\r\n".utf8)),
               let header = String(data: next[..<boundary.lowerBound], encoding: .utf8) {
                let lines = header.components(separatedBy: "\r\n")
                let length = lines.first(where: { $0.lowercased().hasPrefix("content-length:") })
                    .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
                if next.count - boundary.upperBound >= length {
                    let path = lines[0].split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    let body = Data(next[boundary.upperBound...].prefix(length))
                    reply(connection, target: path, header: header, body: body)
                    return
                }
            }
            if done { connection.cancel() } else { receive(connection, buffer: next) }
        }
    }

    private func reply(_ connection: NWConnection, target: String, header: String, body: Data) {
        let components = URLComponents(string: "https://localhost" + target)
        let path = components?.path ?? target
        let transaction = components?.queryItems?.first { $0.name == "transaction" }?.value ?? ""

        let build = header.components(separatedBy: "\r\n")
            .first { $0.lowercased().hasPrefix("harklight-ios-app-build:") }
            .flatMap { Int($0.dropFirst("harklight-ios-app-build:".count).trimmingCharacters(in: .whitespaces)) }
        let minimum = lock.withLock {
            if path == "/v2/me" { appBuild = build }
            return minimumBuild
        }
        if let minimum, let build, build < minimum, path != "/v2/me", lock.withLock({ refuseRequests }) {
            lock.withLock { refusalCount += 1 }
            replyJSON(connection, status: "426 Upgrade Required", response: [
                "error": "app_update_required", "retryable": false, "min_ios_app_build": minimum,
                "request_id": "update-required-fixture"
            ])
            return
        }
        if path == "/v2/changes", header.lowercased().contains("text/event-stream") {
            lock.withLock {
                feeds += 1
                if let after = components?.queryItems?.first(where: { $0.name == "after" })?.value {
                    recordedFeedCursors.append(after)
                }
            }
            connection.send(content: Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: keep-alive\r\n\r\n".utf8),
                            completion: .contentProcessed { _ in })
            return
        }
        let fields = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        var response: [String: Any]
        switch path {
        case "/account/agents":
            lock.withLock { agentSetupRequests.append(target) }
            replyJSON(connection, status: "200 OK", response: ["page": "Hosted agent setup fixture"])
            return
        case "/account/delete":
            lock.withLock { deletionRequests.append(target) }
            replyJSON(connection, status: "200 OK", response: ["page": "Hosted account deletion fixture"])
            return
        case "/v2/auth/methods" where captureMethods:
            response = ["methods": ["email_code", "owner_code", "passkey"] + (companyEnabled ? ["company"] : [])]
        case "/v2/auth/transactions":
            let reference = lock.withLock {
                if signupMode != nil {
                    signupTransactionCount += 1
                    return "ui-sign-in-\(signupTransactionCount)"
                }
                return "ui-sign-in"
            }
            response = ["transaction": reference]
        case "/account/signup/", "/account/signup/card", "/account/signup/complete":
            let number = Int(transaction.replacingOccurrences(of: "ui-sign-in-", with: "")) ?? 0
            guard lock.withLock({ number > expiredSignupThrough && number <= signupTransactionCount }) else {
                replyJSON(connection, status: "410 Gone", response: ["error": "flow_expired"])
                return
            }
            if path == "/account/signup/" { lock.withLock { browserTransaction = transaction } }
            let content: String
            if path == "/account/signup/complete" {
                lock.withLock { verifiedCode = true; completedSignupTransaction = transaction }
                let reply = "HTTP/1.1 302 Found\r\nLocation: harklight://sign-in?transaction=\(transaction)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                return
            } else if path == "/account/signup/card" {
                content = "<h1>Trial with card</h1><a href='/account/signup/complete?transaction=\(transaction)'>Save card and continue</a>"
            } else {
                let next = signupMode == 2 ? "/account/signup/card" : "/account/signup/complete"
                content = "<h1>Create your Hosted account</h1><a href='\(next)?transaction=\(transaction)'>Create account</a>"
            }
            let html = Data(("<!doctype html><html><head><meta name='viewport' content='width=device-width'></head><body>" + content + "</body></html>").utf8)
            let reply = Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(html.count)\r\nConnection: close\r\n\r\n".utf8) + html
            connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
            return
        case "/account/sign-in/native/start":
            lock.withLock { nativeStarted = true }
            let signup: Any = signupMode == nil ? NSNull() : "https://localhost:\(listener.port!.rawValue)/account/signup/?return=app&transaction=\(transaction)"
            replyJSON(connection, status: "200 OK", response: ["csrf_token": "ui-csrf", "signup_url": signup],
                      extra: "Set-Cookie: sessionid=ui-session; Path=/account; Secure; HttpOnly\r\n")
            return
        case "/account/sign-in/native/request", "/account/sign-in/native/resend",
             "/account/sign-in/native/verify", "/account/sign-in/native/choose-account":
            guard header.lowercased().contains("cookie: sessionid=ui-session"),
                  header.lowercased().contains("x-csrftoken: ui-csrf") else {
                replyJSON(connection, status: "403 Forbidden", response: ["error": "flow_expired"])
                return
            }
            switch path {
            case "/account/sign-in/native/verify":
                guard fields["code"] as? String == "12345678" else {
                    replyJSON(connection, status: "400 Bad Request", response: ["error": "invalid_code"])
                    return
                }
                lock.withLock { verifiedCode = true }
                response = offersAccountChoice
                    ? ["status": "choose_account", "accounts": [
                        ["id": "personal", "label": "Personal account"], ["id": "home", "label": "Home account"]]]
                    : ["status": "complete", "transaction": "ui-sign-in"]
            case "/account/sign-in/native/choose-account":
                guard lock.withLock({ verifiedCode }), fields["account"] as? String == "home" else {
                    replyJSON(connection, status: "400 Bad Request", response: ["error": "invalid_account"])
                    return
                }
                response = ["status": "complete", "transaction": "ui-sign-in"]
            case "/account/sign-in/native/request":
                if let email = fields["email"] as? String {
                    lock.withLock {
                        emailRequests.append(email)
                        verifiedCode = false
                    }
                }
                response = ["status": "code_requested"]
            default:
                response = ["status": "code_requested"]
            }
        case "/v2/auth/sign-in":
            guard lock.withLock({ verifiedCode }),
                  fields["transaction"] as? String == lock.withLock({ completedSignupTransaction ?? "ui-sign-in" }),
                  let key = fields["public_key"] as? String else {
                replyJSON(connection, status: "401 Unauthorized", response: ["error": "unauthorized"])
                return
            }
            let shouldInterrupt = lock.withLock {
                redemptionPublicKeys.append(key)
                return interruptFirstRedemption && redemptionPublicKeys.count == 1
            }
            if shouldInterrupt {
                replyJSON(connection, status: "503 Service Unavailable", response: ["error": "server_unavailable"])
                return
            }
            lock.withLock { redeemed = true }
            response = ["person_id": personID, "device_id": deviceID, "duplicate": false,
                        "method": "email_code", "old_device": "unknown"]
            if let displayName { response["display_name"] = displayName }
            if let email { response["email"] = email }
        case "/v2/me":
            let account = lock.withLock { () -> [String: Any]? in
                companyAccessReads += 1
                guard !meUnavailable else { return nil }
                var value: [String: Any] = ["state": accountPaused ? "paused" : "active"]
                if let companyLock { value["company_locked"] = companyLock }
                if companyLock == true, let companyContact { value["company_sign_in_contact"] = companyContact }
                return value
            }
            guard let account else {
                replyJSON(connection, status: "503 Service Unavailable",
                          response: ["error": "server_unavailable", "retryable": true])
                return
            }
            response = ["account": account, "features": [:], "limits": [:],
                        "server": ["id": String(repeating: "a", count: 32)],
                        "principal": ["person_id": personID, "device_id": deviceID]]
            if lock.withLock({ advertiseOnMe }), let minimum {
                response["min_ios_app_build"] = minimum
            } else {
                response["min_ios_app_build"] = NSNull()
            }
        case "/v2/settings":
            response = ["rev": 1, "settings": ["rev": 1, "priority_levels": [],
                "push": ["state": "ready", "revision": 1, "environment": "sandbox",
                         "binding_id": "00000000-0000-0000-0000-000000000001"]]]
        case "/v2/inbox" where inboxTitle != nil:
            lock.withLock { baselineRequests += 1 }
            let item: [String: Any] = [
                "item_id": "saved-before-launch", "rev": 23, "sender": "Synthetic sender", "request_revision": 1,
                "message": ["title": inboxTitle ?? "", "body": "A stored message.", "message_type": "fyi"],
                "files": [], "seen": false, "chat": ["available": false, "started": false],
                "rank": ["key": "a", "score": 1, "section": "current"]
            ]
            response = ["rev": 23, "items": [item], "counts": ["unresolved": 1]]
        case "/v2/inbox" where unseenCount != nil:
            response = ["rev": 0, "items": [], "counts": ["unresolved": unseenCount ?? 0, "unseen": unseenCount ?? 0]]
        case "/v2/changes":
            response = ["rev": inboxTitle == nil ? 0 : 23, "changes": [], "more": false]
        default: response = ["rev": 0, "items": [], "counts": ["unresolved": 0]]
        }
        replyJSON(connection, status: "200 OK", response: response)
    }

    private func replyJSON(_ connection: NWConnection, status: String, response: [String: Any], extra: String = "") {
        let bytes = (try? JSONSerialization.data(withJSONObject: response)) ?? Data("{}".utf8)
        let reply = Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(bytes.count)\r\n\(extra)Connection: close\r\n\r\n".utf8) + bytes
        connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
    }

    func close() {
        queue.sync {
            listener.cancel()
            connections.forEach { $0.cancel() }
            connections.removeAll()
        }
    }
}
