import XCTest

/// A regular-width phone (Pro Max in landscape) stands in for an unfolded Duo,
/// which simulators cannot unfold. The debug switch applies the same compact
/// override the app uses in unfolded portrait.
@MainActor
final class CompactSplitOverrideUITests: XCTestCase {
    func testRegularPhoneUsesSideBySideWithoutOverride() throws {
        let app = launch(override: false)
        guard app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height else {
            throw XCTSkip("Needs landscape on a regular-width phone.")
        }
        attach(app, "regular-phone-no-override")
        print("COMPACT_SPLIT no-override presentation=\(presentation(app))")
        XCTAssertNotEqual(presentation(app), "presentation=compact", "Without the override a regular phone stays split.")
    }

    func testCompactOverrideCollapsesAndShowsRoundSearch() throws {
        let app = launch(override: true)
        guard app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height else {
            throw XCTSkip("Needs landscape on a regular-width phone.")
        }
        let deadline = Date().addingTimeInterval(10)
        while presentation(app) != "presentation=compact" && Date() < deadline { usleep(200_000) }
        attach(app, "regular-phone-compact-override")
        print("COMPACT_SPLIT override presentation=\(presentation(app))")
        XCTAssertEqual(presentation(app), "presentation=compact")
        let searches = app.buttons.matching(NSPredicate(format: "label == %@", "Search")).allElementsBoundByIndex.filter(\.isHittable)
        for s in searches { print("COMPACT_SPLIT search frame=\(s.frame)") }
        XCTAssertEqual(searches.count, 1, app.debugDescription)
        guard let search = searches.first else { return }
        XCTAssertEqual(search.frame.width, search.frame.height, accuracy: 2, "Search is a round button.")
        XCTAssertFalse(app.searchFields.allElementsBoundByIndex.contains(where: \.isHittable))
        search.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        attach(app, "regular-phone-compact-override-search")
    }

    private func launch(override: Bool) -> XCUIApplication {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics"]
            + (override ? ["--harklight-test-compact-split"] : [])
        app.launch()
        sleep(2)
        return app
    }

    private func presentation(_ app: XCUIApplication) -> String {
        let probe = app.descendants(matching: .any)["inbox-split-presentation"].firstMatch
        return probe.exists ? (probe.value as? String ?? "none") : "missing"
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
