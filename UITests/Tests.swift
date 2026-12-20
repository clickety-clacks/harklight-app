import XCTest

@MainActor final class ProtoTests: XCTestCase {
    var app: XCUIApplication!
    var log = ""
    func testA() { run("A") }
    func testB() { run("B") }
    func testC() { run("C") }
    func testD() { run("D") }

    private func run(_ v: String) {
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        for o in pad ? [UIDeviceOrientation.landscapeLeft, .portrait] : [.portrait] {
            XCUIDevice.shared.orientation = o
            app = XCUIApplication(); app.launchArguments = ["--variant=\(v)"]; app.launch()
            let tag = v + (o == .portrait ? "-portrait-" : "-landscape-")
            snap(tag + "0-launch")
            for (i, id) in ["U2", "T3", "U4", "T5"].enumerated() {
                showInbox(tag + "\(i + 1)a-inbox-for-" + id)
                let row = app.descendants(matching: .any)["row-" + id].firstMatch
                guard row.waitForExistence(timeout: 3), row.isHittable else { note(tag + "row \(id) NOT HITTABLE"); snap(tag + "\(i + 1)-fail"); continue }
                row.tap()
                snap(tag + "\(i + 1)b-opened-" + id)
                if id == "T3" {
                    let other = app.descendants(matching: .any)["thread-Thread 3-1"].firstMatch
                    if !other.isHittable, !pad { back(tag + "compact-back-to-thread") }
                    if other.isHittable { other.tap(); snap(tag + "2c-thread-message-tapped") } else { note(tag + "thread row not hittable") }
                }
            }
        }
        let a = XCTAttachment(string: log); a.name = "log-\(v)"; a.lifetime = .keepAlways; add(a)
        print("PROTO-LOG\n" + log)
    }
    private func back(_ name: String) {
        app.navigationBars.buttons.allElementsBoundByIndex.first { $0.isHittable }?.tap(); snap(name)
    }
    private func showInbox(_ name: String) {
        var n = 0
        while !app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'row-U'")).allElementsBoundByIndex.contains(where: \.isHittable), n < 3 {
            n += 1
            let buttons = app.navigationBars.buttons.allElementsBoundByIndex.filter(\.isHittable)
            note(name + " buttons: " + buttons.map { "\($0.label)/\($0.identifier)" }.joined(separator: ", "))
            (buttons.first { $0.label.contains("Sidebar") } ?? buttons.first)?.tap()
            snap(name + "-\(n)")
        }
    }
    private func note(_ s: String) { log += s + "\n" }
    private func snap(_ name: String) {
        Thread.sleep(forTimeInterval: 1.2)
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
        let d = app.staticTexts["detail"].firstMatch
        note(name + " | " + (app.staticTexts["state"].exists ? app.staticTexts["state"].label : "?") + " | detail=\(d.exists ? "\(d.label) \(d.frame)" : "-") bars=\(app.navigationBars.allElementsBoundByIndex.map { "\($0.identifier)\($0.frame)" })")
    }
}
