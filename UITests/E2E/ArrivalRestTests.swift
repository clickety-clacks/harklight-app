import XCTest

/// Throwaway: the two failing journeys, many times, without stopping.
@MainActor
final class ArrivalRestTests: XCTestCase {
    func testRest() throws {
        continueAfterFailure = true
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("lab")
        func paragraphs(_ n: Int, _ name: String) -> String { (1...n).map { "\(name), part \($0). The north bed gets sun until four, and the south bed drains better after rain." }.joined(separator: "\n\n") }
        let long = (1...14).map { "Paragraph \($0). The north bed gets sun until four, and the south bed drains better after rain, so either one can take the beans." }.joined(separator: "\n\n")
        let phone = E2EApp(extraArguments: ["--harklight-ui-diagnostics"])
        let app = phone.app
        for pass in 0..<8 {
            let tall = pass % 2 == 0
            let name = "Garden plan \(pass)x"
            let request = try agent.send("request", title: name, body: "Which beds first?", extra: ["--reply", "--display-name", "Atlas"])
            for i in 0..<(tall ? 8 : 16) { try agent.run(["reply", "--item-id", request.itemID, "--body", tall ? paragraphs(6, "Note \(i)") : (i % 4 == 3 ? "Update \(i): the bed is ready." : long)]) }
            if pass == 0 {
                phone.launch()
                try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "Lab \(driver.run)")
            } else { app.terminate(); app.launch() }
            do { try phone.open(titled: request.title) } catch { print("LAB pass \(pass) no-open \(error)"); continue }
            let composer = app.textViews["sample-chat-composer"].firstMatch
            if !composer.waitForExistence(timeout: 2) { phone.tapScrolling(app.buttons["Chat"].firstMatch) }
            guard composer.waitForExistence(timeout: 15) else { print("LAB pass \(pass) no-chat"); continue }
            Thread.sleep(forTimeInterval: 2)
            let history = app.scrollViews["conversation-history-scroll"].firstMatch
            let field = app.descendants(matching: .any)["sample-chat-input-surface"].firstMatch
            let cards = app.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH %@", "conversation-card-"))
            let toEnd = app.buttons["Scroll to bottom"].firstMatch
            var bad = 0
            for round in 0..<12 {
                let text = "Bed \(pass)-\(round)."
                if tall {
                    try agent.run(["reply", "--item-id", request.itemID, "--body", paragraphs(40, "Plan \(round)")])
                    let top = cards.containing(NSPredicate(format: "label CONTAINS %@", "Plan \(round), part 1.")).firstMatch
                    if !top.waitForExistence(timeout: 12) { print("LAB \(text) reply-top-missing at=\(Date().timeIntervalSince1970)") }
                    Thread.sleep(forTimeInterval: 1)
                }
                composer.tap(); composer.typeText(text)
                if !tall { for _ in 0...(round % 3 == 2 ? 2 : 0) { history.swipeDown(velocity: .fast) } }
                if !toEnd.waitForExistence(timeout: 3) { print("LAB \(text) no-arrow") }
                app.buttons["sample-chat-send"].firstMatch.tap()
                var gap = 9999
                let until = Date().addingTimeInterval(5)
                while !(0..<90).contains(gap), Date() < until {
                    let card = cards.containing(NSPredicate(format: "label == %@", text)).firstMatch
                    gap = card.exists ? Int(field.frame.minY - card.frame.maxY) : 9999
                }
                let m = app.descendants(matching: .any)["chat-send-morph-diagnostics"].firstMatch.label
                print("LAB \(text) morph \(m)")
                print("LAB \(text) \(tall ? "tall" : "up") gap=\(gap) at=\(Date().timeIntervalSince1970)")
                // The last two seconds of positions, and whether it stays there.
                Thread.sleep(forTimeInterval: 2)
                let later = cards.containing(NSPredicate(format: "label == %@", text)).firstMatch
                let laterGap = later.exists ? Int(field.frame.minY - later.frame.maxY) : 9999
                print("LAB \(text) later=\(laterGap)")
                if !(0..<90).contains(gap) || !(0..<90).contains(laterGap) {
                    let lines = ((try? String(contentsOfFile: "/tmp/harklight-lab-gh.log", encoding: .utf8)) ?? "no log").split(separator: "\n")
                    let from = lines.lastIndex { $0.contains(" send ") } ?? max(0, lines.count - 60)
                    for line in lines[from...].prefix(90) { print("GEO \(text) \(line)") }
                }
                if !(0..<90).contains(gap) { bad += 1; history.swipeDown(); Thread.sleep(forTimeInterval: 1); if toEnd.exists { toEnd.tap(); Thread.sleep(forTimeInterval: 1) } }
                if !tall {
                    for _ in 0..<2 { try agent.run(["reply", "--item-id", request.itemID, "--body", long]) }
                    Thread.sleep(forTimeInterval: 1.5)
                    if toEnd.exists { toEnd.tap(); Thread.sleep(forTimeInterval: 1) }
                } else { Thread.sleep(forTimeInterval: 1) }
            }
            print("LAB TOTAL pass=\(pass) bad=\(bad)")
        }
    }
}
