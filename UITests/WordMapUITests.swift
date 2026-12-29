import XCTest

final class WordMapUITests: XCTestCase {
    @MainActor private func launchWords(inMap: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection", "--word-fixture"]
        app.launch()
        if inMap {
            let tab = app.tabBars.buttons["地圖"]
            XCTAssertTrue(tab.waitForExistence(timeout: 20))
            tab.tap()
            app.selectMapPage("詞表")
        } else {
            let words = app.buttons["wordModeButton"]
            XCTAssertTrue(words.waitForExistence(timeout: 20))
            words.tap()
        }
        XCTAssertTrue(app.buttons["wordSearch"].waitForExistence(timeout: 10))
        return app
    }

    @MainActor private func checkToolbar(_ app: XCUIApplication) {
        for id in ["mapSettings", "mapOptions", "mapOverview"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 8), id)
            XCTAssertTrue(button.isHittable, id)
        }
        XCTAssertFalse(app.buttons["mapToneSettings"].exists)
    }

    @MainActor func testWordMapVisibilityPreservesQuery() {
        let app = launchWords(inMap: true)
        let name = app.descendants(matching: .any).matching(identifier: "map-name-示例語言點").firstMatch
        let reading = app.descendants(matching: .any).matching(identifier: "map-reading-示例語言點").firstMatch
        XCTAssertTrue(reading.waitForExistence(timeout: 20))
        checkToolbar(app)
        let field = app.textFields["請輸入詞語、讀音、拼音或解釋"]
        field.tap()
        field.typeText("雪")
        app.buttons["查詢"].tap()
        XCTAssertTrue(reading.waitForNonExistence(timeout: 10))
        XCTAssertTrue(name.waitForExistence(timeout: 10))

        func changeVisibility(from before: String, to after: String) {
            let settings = app.buttons["mapSettings"]
            XCTAssertTrue(settings.isHittable)
            settings.tap()
            let toggle = app.switches.matching(identifier: "mapShowUnmatchedToggle").firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 8))
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(
                format: "label == %@", "顯示未查詢到結果的語言點")).firstMatch.exists)
            XCTAssertEqual(toggle.value as? String, before)
            let width = toggle.frame.width
            let x = width > 100 ? 1 - 37 / width : 0.5
            toggle.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).press(forDuration: 0.2)
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", after), object: toggle)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
            let done = app.buttons["mapSettingsDone"]
            done.tap()
            XCTAssertTrue(done.waitForNonExistence(timeout: 8))
            XCTAssertEqual(field.value as? String, "雪")
        }

        changeVisibility(from: "1", to: "0")
        let empty = app.staticTexts["沒有結果"]
        XCTAssertTrue(empty.waitForExistence(timeout: 10))
        XCTAssertTrue(name.waitForNonExistence(timeout: 8))
        // Settings must remain accessible even when no points are visible.
        changeVisibility(from: "0", to: "1")
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        XCTAssertFalse(reading.exists)
        app.buttons["mapOverview"].tap()
        XCTAssertEqual(field.value as? String, "雪")
        XCTAssertTrue(name.waitForExistence(timeout: 8))
    }

    @MainActor func testWordMapCountOpensOnlyMatchingWordsAndNotesRemainSelectable() {
        let app = launchWords(inMap: true)
        let field = app.textFields["請輸入詞語、讀音、拼音或解釋"]
        field.tap()
        field.typeText("日頭")
        app.buttons["查詢"].tap()
        let readings = app.descendants(matching: .any).matching(identifier: "map-reading-示例語言點")
        let count = readings.matching(NSPredicate(format: "label == %@", "1")).firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 20))
        count.tap()
        XCTAssertTrue(app.textViews["太陽"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.textViews["月亮"].exists)
        app.navigationBars.buttons["完成"].tap()
        XCTAssertTrue(app.textViews["太陽"].waitForNonExistence(timeout: 8))
        app.buttons["mapSettings"].tap()
        app.buttons["mapNotes"].tap()
        app.buttons["始終顯示"].tap()
        app.buttons["mapSettingsDone"].tap()
        let expanded = readings.matching(NSPredicate(format: "label CONTAINS %@", "日頭  太陽")).firstMatch
        XCTAssertTrue(expanded.waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, "日頭")
        app.selectMapPage("字表")
        app.buttons["mapSettings"].tap()
        let notes = app.buttons["mapNotes"]
        XCTAssertTrue(notes.waitForExistence(timeout: 8))
        XCTAssertTrue(notes.label.contains("始終顯示") || (notes.value as? String)?.contains("始終顯示") == true)
        app.buttons["恢復默認"].tap()
        app.buttons["mapSettingsDone"].tap()
    }

    @MainActor func testWordEntryMapToolbarAndPointDetail() {
        let app = launchWords(inMap: false)
        XCTAssertTrue(app.staticTexts["日頭"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["mapSettings"].exists)
        app.buttons.matching(NSPredicate(format: "label == %@", "查看地圖")).firstMatch.tap()
        let reading = app.descendants(matching: .any).matching(identifier: "map-reading-示例語言點").firstMatch
        XCTAssertTrue(reading.waitForExistence(timeout: 20))
        XCTAssertEqual(reading.label, "1")
        checkToolbar(app)
        let name = app.descendants(matching: .any).matching(identifier: "map-name-示例語言點").firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap()
        let count = app.textViews["wordEntryCount"]
        XCTAssertTrue(count.waitForExistence(timeout: 8))
        XCTAssertEqual(count.label, "詞條數：2")
        app.navigationBars.buttons["完成"].tap()
        XCTAssertTrue(count.waitForNonExistence(timeout: 8))
        app.buttons["mapOptions"].tap()
        XCTAssertTrue(app.buttons["更新目錄"].waitForExistence(timeout: 8))
        let external = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "在地圖 App 中開啟"))
        XCTAssertTrue(external.firstMatch.exists)
    }
}
