import XCTest

/// Throwaway: where a long agent message comes to rest.
@MainActor
final class ArrivalRestTests: XCTestCase {
    private static func paragraphs(_ count: Int, _ name: String) -> String {
        (1...count).map { "\(name), part \($0). The north bed gets sun until four, and the south bed drains better after rain." }
            .joined(separator: "\n\n")
    }

    func testRest() throws {
        continueAfterFailure = true
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("rest")
        let request = try agent.send("request", title: "Garden plan", body: "Which beds first?", extra: ["--reply", "--display-name", "Atlas"])
        let item = request.itemID
        func reply(_ body: String) throws { try agent.run(["reply", "--item-id", item, "--body", body]) }
        for i in 0..<8 { try reply(Self.paragraphs(6, "Note \(i)")) }
        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "Rest \(driver.run)")
        let app = phone.app
        try phone.open(titled: request.title)
        let composer = app.textViews["sample-chat-composer"].firstMatch
        if !composer.waitForExistence(timeout: 2) { phone.tapScrolling(app.buttons["Chat"].firstMatch) }
        XCTAssertTrue(composer.waitForExistence(timeout: 15))
        Thread.sleep(forTimeInterval: 2)
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        let cards = app.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH %@", "conversation-card-"))
        func measure(_ name: String, _ words: String) {
            for wait in [1.5, 2.5] {
                Thread.sleep(forTimeInterval: wait)
                let all = cards.containing(NSPredicate(format: "label CONTAINS %@", words))
                let h = history.frame
                let frames = all.allElementsBoundByIndex.map(\.frame)
                let f = frames.last ?? .null
                print("MEASURE \(name) found=\(frames.count) topBelowChatTop=\(Int(f.minY - h.minY)) bottomBelowChatBottom=\(Int(f.maxY - h.maxY)) height=\(Int(f.height)) chat=\(Int(h.height))")
            }
            phone.attachScreen(name)
        }
        func toEnd() {
            let arrow = app.buttons["Scroll to bottom"].firstMatch
            if arrow.exists { arrow.tap(); Thread.sleep(forTimeInterval: 1.5) }
        }
        // 1. Reading at the end, keyboard down.
        try reply(Self.paragraphs(30, "Tall one")); measure("keyboard-down", "Tall one, part"); toEnd()
        // 2. A moment after the person's own message, keyboard up.
        composer.tap(); composer.typeText("What about the south bed"); app.buttons["sample-chat-send"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 4)
        try reply(Self.paragraphs(30, "Tall two")); measure("after-own-send", "Tall two, part"); toEnd()
        // 3. Right after the person's own message.
        composer.tap(); composer.typeText("And the herbs"); app.buttons["sample-chat-send"].firstMatch.tap()
        try reply(Self.paragraphs(30, "Tall three")); measure("right-after-send", "Tall three, part"); toEnd()
        // 4. One that fits.
        try reply("Short answer."); measure("short", "Short answer.")
    }
}
