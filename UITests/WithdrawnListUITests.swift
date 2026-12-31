import XCTest

final class WithdrawnListUITests: XCTestCase {
    @MainActor func testSwipeAndBatchRemovalRestoreFromRecentlyDeleted() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection", "--multi-correspondence-fixture", "--withdrawn-fixture"]
        app.launch()
        let settings = app.tabBars.buttons["設定"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        settings.tap()

        let first = app.buttons["withdrawnRow-" + String(repeating: "1", count: 24)]
        let second = app.buttons["withdrawnRow-" + String(repeating: "2", count: 24)]
        let edit = app.buttons["withdrawnEdit"]
        let alert = app.alerts["是否確定移除所選字表？"]
        func open(_ button: XCUIElement, scrollDown: Bool = true) {
            for _ in 0..<8 {
                if button.exists && button.isHittable { break }
                // Keep the drag outside the nested language selector.
                let start = CGVector(dx: 0.96, dy: scrollDown ? 0.75 : 0.35)
                let end = CGVector(dx: 0.96, dy: scrollDown ? 0.35 : 0.75)
                app.coordinate(withNormalizedOffset: start).press(
                    forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: end))
            }
            button.tap()
        }
        func back(to title: String) {
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8))
        }
        func openWithdrawn() {
            open(app.buttons["withdrawnTables"])
            XCTAssertTrue(edit.waitForExistence(timeout: 8))
            XCTAssertFalse(app.buttons["withdrawnRow-" + String(repeating: "a", count: 24)].exists)
        }
        func confirm() {
            XCTAssertTrue(alert.waitForExistence(timeout: 5))
            alert.buttons["字表移除"].tap()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
            XCTAssertTrue(first.waitForNonExistence(timeout: 15))
        }
        func restoreAndReopen(_ names: [String]) {
            back(to: "字表下載")
            back(to: "設定")
            open(app.buttons["recentDeletionsSettings"])
            let saved = app.staticTexts[names.sorted().joined(separator: "、")]
            XCTAssertTrue(saved.waitForExistence(timeout: 10))
            app.buttons["還原"].firstMatch.tap()
            XCTAssertTrue(saved.waitForNonExistence(timeout: 15))
            back(to: "設定")
            open(app.buttons["字表下載"], scrollDown: false)
            openWithdrawn()
            XCTAssertTrue(first.waitForExistence(timeout: 8))
            XCTAssertTrue(second.exists)
        }

        open(app.buttons["字表下載"])
        openWithdrawn()
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        first.swipeLeft()
        let swipe = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "withdrawnSwipeRemove", "字表移除")).firstMatch
        XCTAssertTrue(swipe.waitForExistence(timeout: 5))
        swipe.tap()
        confirm()
        XCTAssertTrue(second.exists)
        // A swipe animation alone must not count as a successful removal.
        back(to: "字表下載")
        openWithdrawn()
        XCTAssertFalse(first.exists)
        XCTAssertTrue(second.exists)
        restoreAndReopen(["示例語言點乙"])

        edit.tap()
        let remove = app.buttons["withdrawnRemove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertFalse(remove.isEnabled)
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        let count = app.staticTexts["withdrawnCount"]
        XCTAssertEqual(count.label, "已選 1 份")
        app.buttons["withdrawnSelectAll"].tap()
        XCTAssertEqual(count.label, "已選 2 份")
        remove.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["取消"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertEqual(count.label, "已選 2 份")
        app.buttons["withdrawnClear"].tap()
        XCTAssertFalse(remove.isEnabled)
        app.buttons["withdrawnSelectAll"].tap()
        remove.tap()
        confirm()
        XCTAssertFalse(second.exists)
        XCTAssertFalse(remove.exists)
        back(to: "字表下載")
        openWithdrawn()
        XCTAssertFalse(first.exists)
        XCTAssertFalse(second.exists)
        XCTAssertFalse(edit.isEnabled)
        restoreAndReopen(["示例語言點乙", "示例語言點丙"])
    }
}
