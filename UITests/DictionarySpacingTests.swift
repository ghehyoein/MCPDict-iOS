import XCTest

final class DictionarySpacingTests: XCTestCase {
    @MainActor func testSearchControlsStayTogether() {
        let app = XCUIApplication()
        app.launchArguments = ["-uiLanguage", "hans", "-appearance", "dark",
                               "-tableGuidance.initialized", "YES", "-tableGuidance.welcomed", "YES",
                               "-dictionaryCompact", "NO"]
        app.launch()
        let field = app.textFields["请输入汉字或 Unicode 码"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        let languages = app.buttons["dictionaryLanguageSelection"]
        let modes = app.segmentedControls.firstMatch
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 45))
        let empty = XCTAttachment(screenshot: app.screenshot())
        empty.name = "dictionary-empty"
        empty.lifetime = .keepAlways
        add(empty)

        // The bordered field is 34 pt at default size, with an 8 pt gap on either side.
        let span = languages.frame.minY - modes.frame.maxY
        XCTAssertLessThanOrEqual(span, 56)
        XCTAssertGreaterThanOrEqual(field.frame.minY, modes.frame.maxY)
        XCTAssertLessThanOrEqual(field.frame.maxY, languages.frame.minY)
        field.tap()
        field.typeText("中")
        app.buttons["查询"].tap()
        XCTAssertTrue(app.textViews["dictionaryHeadword"].waitForExistence(timeout: 15))
        XCTAssertEqual(languages.frame.minY - modes.frame.maxY, span, accuracy: 2)
        let result = XCTAttachment(screenshot: app.screenshot())
        result.name = "dictionary-result"
        result.lifetime = .keepAlways
        add(result)
    }
}
