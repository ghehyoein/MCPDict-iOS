import XCTest

final class WithdrawnListUITests: XCTestCase {
    @MainActor func testSelectWithdrawnRowsAndCancelBatchRemoval() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection", "--multi-correspondence-fixture", "--withdrawn-fixture"]
        app.launch()
        let settings = app.tabBars.buttons["設定"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        settings.tap()
        app.buttons["字表下載"].tap()
        let link = app.buttons["withdrawnTables"]
        for _ in 0..<4 {
            if link.exists && link.isHittable { break }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.75)).press(
                forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.35)))
        }
        link.tap()
        let edit = app.buttons["withdrawnEdit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["withdrawnRow-" + String(repeating: "a", count: 24)].exists)
        edit.tap()
        let remove = app.buttons["withdrawnRemove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertFalse(remove.isEnabled)
        let first = app.buttons["withdrawnRow-" + String(repeating: "1", count: 24)]
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        let count = app.staticTexts["withdrawnCount"]
        XCTAssertEqual(count.label, "已選 1 份")
        app.buttons["withdrawnSelectAll"].tap()
        XCTAssertEqual(count.label, "已選 2 份")
        remove.tap()
        let alert = app.alerts["是否確定移除所選字表？"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["取消"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertEqual(count.label, "已選 2 份")
        app.buttons["withdrawnClear"].tap()
        XCTAssertFalse(remove.isEnabled)
        edit.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
        XCTAssertTrue(first.exists)
    }
}
