import XCTest

/// IOS-03: chat on a message in the app, with a picture from the agent and the
/// delivery status of what the person sent (areas: chat, files).
@MainActor
final class IOS03ChatTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// A picture in this repository; the driver runs the Agent from the repository root.
    private let picture = ".github/review-assets/accessibility-after-393.png"

    func testChatWithAPictureAndDeliveryStatus() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("ios03-bot")
        let request = try agent.send("request", title: "IOS-03 chat", extra: ["--reply"])

        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "IOS-03 \(driver.run)")
        let app = phone.app

        // The person writes in the message's chat.
        try phone.open(titled: request.title)
        phone.tapScrolling(app.buttons["Chat"].firstMatch)
        let composer = app.textViews["sample-chat-composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 15), "the chat has a composer")
        composer.tap()
        let personText = "From the phone \(driver.run)"
        composer.typeText(personText)
        phone.tapScrolling(app.buttons["sample-chat-send"].firstMatch)

        // Until an agent takes it, the app says so.
        let waiting = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", "Not delivered yet")).firstMatch
        XCTAssertTrue(waiting.waitForExistence(timeout: E2EApp.timeout), "the sent chat shows Not delivered yet")

        // The agent reads it and records that it took it; the app shows it as delivered.
        var entryID: String?
        try eventually("the agent reads the person's chat") {
            let stdout = try agent.run(["message-entries", "--item-id", request.itemID]).stdout
            entryID = Self.entryID(in: stdout, text: personText)
            return entryID != nil
        }
        try agent.run(["receipt", "--item-id", request.itemID, "--entry-id", try XCTUnwrap(entryID)])
        let status = app.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH %@", "Delivered")).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: E2EApp.timeout), "the sent chat shows Delivered")
        phone.attachScreen("chat-delivered")

        // The agent answers with a picture; it arrives in the open chat.
        let agentText = "Here is the screen \(driver.run)"
        _ = try agent.run(["reply", "--item-id", request.itemID, "--body", agentText, "--file", picture])
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        let words = history.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", agentText))
            .firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: E2EApp.timeout), "the agent's chat arrives")
        let file = history.buttons.matching(NSPredicate(format: "label CONTAINS %@", "accessibility-after-393.png"))
            .firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: E2EApp.timeout), "the agent's picture is shown with its name")
        phone.attachScreen("chat-picture")
    }

    func testUnsentPromptSurvivesMessageRevision() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("chat-draft")
        let request = try agent.send("request", title: "Chat draft", extra: ["--reply"])
        let device = E2EApp()
        device.launch()
        defer { device.app.terminate() }
        try device.join(driver: driver, invitation: try driver.invitation(), deviceName: "Chat draft \(driver.run)")
        try device.open(titled: request.title)
        let app = device.app
        device.tapScrolling(app.buttons["Chat"].firstMatch)
        let composer = app.textViews["sample-chat-composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 15), app.debugDescription)
        let send = app.buttons["sample-chat-send"].firstMatch

        func revise(from revision: Int, body: String) throws {
            try agent.run(["revise", "--item-id", request.itemID, "--base-revision", String(revision),
                           "--title", request.title, "--body", body, "--reply"])
            let updated = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", body)).firstMatch
            XCTAssertTrue(updated.waitForExistence(timeout: E2EApp.timeout),
                          "The message body must update while Chat is open.\n\(app.debugDescription)")
            XCTAssertTrue(composer.exists, app.debugDescription)
        }

        func entries(with text: String) throws -> [[String: Any]] {
            let response = try agent.run(["message-entries", "--item-id", request.itemID])
            let entries = try XCTUnwrap(response.json?["entries"] as? [[String: Any]])
            return entries.filter { $0["text"] as? String == text }
        }

        let prompt = "Keep this exact prompt, please."
        composer.tap()
        composer.typeText(prompt)
        XCTAssertEqual(composer.value as? String, prompt)
        try revise(from: 1, body: "Updated body while the prompt is unsent")
        XCTAssertEqual(composer.value as? String, prompt,
                       "The same message's revision must preserve the exact unsent prompt.")
        XCTAssertTrue(try entries(with: prompt).isEmpty, "The update must not send the draft.")

        device.tapScrolling(send)
        try eventually("the agent receives the exact prompt once") { try entries(with: prompt).count == 1 }
        let sent = try XCTUnwrap(entries(with: prompt).first?["entry_id"] as? String)
        try agent.run(["receipt", "--item-id", request.itemID, "--entry-id", sent])
        let delivered = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Delivered")).firstMatch
        XCTAssertTrue(delivered.waitForExistence(timeout: E2EApp.timeout), app.debugDescription)
        XCTAssertEqual(try entries(with: prompt).count, 1)
        XCTAssertEqual(composer.value as? String, "Write a message…")

        let discarded = "Clear these unsent words"
        composer.tap()
        composer.typeText(discarded)
        XCTAssertEqual(composer.value as? String, discarded)
        composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: discarded.count))
        XCTAssertEqual(composer.value as? String, "Write a message…")
        try revise(from: 2, body: "Updated body after clearing the next prompt")
        XCTAssertEqual(composer.value as? String, "Write a message…", "A cleared prompt must stay cleared.")
        XCTAssertTrue(try entries(with: discarded).isEmpty)
        XCTAssertEqual(try entries(with: prompt).count, 1)
    }

    /// The entry id of the person's chat with this text, from `message-entries`.
    private static func entryID(in stdout: String, text: String) -> String? {
        for line in stdout.split(separator: "\n").reversed() {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let entries = object["entries"] as? [[String: Any]] else { continue }
            return entries.first { $0["text"] as? String == text }?["entry_id"] as? String
        }
        return nil
    }
}
