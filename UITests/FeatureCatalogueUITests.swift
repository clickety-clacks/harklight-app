import XCTest

@MainActor
final class FeatureCatalogueUITests: XCTestCase {
    override func setUpWithError() throws {
        XCUIDevice.shared.orientation = .portrait
    }

    func testWelcomeCatalogueShowsEveryFeatureWithoutEnrollment() {
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let entry = app.buttons["welcome-features"]
        XCTAssertTrue(entry.waitForExistence(timeout: 10), app.debugDescription)
        entry.tap()
        assertCatalogue(app)
        XCTAssertFalse(app.buttons["Join"].exists)
    }

    func testSettingsCatalogueExplainsDefaultsForLocalExamples() {
        let app = XCUIApplication()
        app.launchArguments = ["--attention-fixture"]
        app.launch()
        let settings = app.buttons["inbox-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
        settings.tap()
        let entry = app.buttons["settings-features"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5), app.debugDescription)
        entry.tap()
        assertCatalogue(app)
    }

    private func assertCatalogue(_ app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars["Features"].waitForExistence(timeout: 5), app.debugDescription)
        let catalogue = app.collectionViews["feature-catalogue"]
        guard catalogue.waitForExistence(timeout: 5) else {
            XCTFail("The feature catalogue must be available before scrolling.\n\(app.debugDescription)")
            return
        }
        for name in ["progressMessages", "accountAwareNotifications", "priorityLevels"] {
            let title = catalogue.staticTexts["feature-\(name)-title"].firstMatch
            for _ in 0..<12 where !title.isHittable { catalogue.swipeUp(velocity: .slow) }
            XCTAssertTrue(title.exists, app.debugDescription)
            let description = catalogue.staticTexts["feature-\(name)-description"].firstMatch
            // A Form header can enter the accessibility tree before its next
            // row, especially at accessibility text sizes. Reveal the actual
            // description as well, rather than assuming the header reveals it.
            for _ in 0..<12 where !description.isHittable { catalogue.swipeUp(velocity: .slow) }
            XCTAssertTrue(description.isHittable, app.debugDescription)
            XCTAssertFalse(app.buttons["feature-\(name)-open"].exists)
        }
    }
}
