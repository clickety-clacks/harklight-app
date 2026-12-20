import XCTest

/// Throwaway: counts sends from further up that end on an empty screen.
@MainActor
final class ScrollLabTests: XCTestCase {
    func testVariantA() throws { try run("a") }
    func testVariantD() throws { try run("d") }
    func testVariantE() throws { try run("e") }

    private func run(_ variant: String) throws {
        continueAfterFailure = true
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("lab")
        let request = try agent.send("request", title: "Garden plan", body: "Which beds first?", extra: ["--reply", "--display-name", "Atlas"])
        let long = (1...14).map { "Paragraph \($0). The north bed gets sun until four, and the south bed drains better after rain, so either one can take the beans." }.joined(separator: "\n\n")
        for i in 0..<16 { try agent.run(["reply", "--item-id", request.itemID, "--body", i % 4 == 3 ? "Update \(i): the bed is ready." : long]) }
        let phone = E2EApp()
        phone.app.launchEnvironment["HARKLIGHT_SCROLL_VARIANT"] = variant
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "Lab \(driver.run)")
        let app = phone.app
        var bad = 0, sends = 0
        for launch in 0..<8 {
            if launch > 0 { app.terminate(); app.launch() }
            try phone.open(titled: request.title)
            let composer = app.textViews["sample-chat-composer"].firstMatch
            if !composer.waitForExistence(timeout: 2) { phone.tapScrolling(app.buttons["Chat"].firstMatch) }
            XCTAssertTrue(composer.waitForExistence(timeout: 15))
            let history = app.scrollViews["conversation-history-scroll"].firstMatch
            let field = app.descendants(matching: .any)["sample-chat-input-surface"].firstMatch
            let cards = app.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH %@", "conversation-card-"))
            let toEnd = app.buttons["Scroll to bottom"].firstMatch
            for round in 0..<6 {
                let text = "Bed \(launch)-\(round)."
                composer.tap(); composer.typeText(text)
                for _ in 0...(round % 3 == 2 ? 2 : 0) { history.swipeDown(velocity: .fast) }
                guard toEnd.waitForExistence(timeout: 5) else { print("LAB \(variant) \(text) not-up"); continue }
                app.buttons["sample-chat-send"].firstMatch.tap()
                Thread.sleep(forTimeInterval: 2)
                let card = cards.containing(NSPredicate(format: "label == %@", text)).firstMatch
                let gap = card.exists ? Int(field.frame.minY - card.frame.maxY) : 9999
                sends += 1
                if !(0..<90).contains(gap) { bad += 1; phone.attachScreen("BAD \(variant) \(text) \(gap)"); history.swipeDown() }
                print("LAB \(variant) \(text) gap=\(gap)")
                if round % 2 == 1 { for _ in 0..<2 { try agent.run(["reply", "--item-id", request.itemID, "--body", long]) }; Thread.sleep(forTimeInterval: 3) }
                if toEnd.exists { toEnd.tap(); Thread.sleep(forTimeInterval: 1) }
            }
        }
        print("LAB \(variant) TOTAL bad=\(bad) sends=\(sends)")
        XCTAssertEqual(bad, 0)
    }
}
