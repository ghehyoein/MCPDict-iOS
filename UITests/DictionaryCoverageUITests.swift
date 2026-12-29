import XCTest

final class DictionaryCoverageUITests: XCTestCase {
    @MainActor func testLanguageMenuFloatsWithoutMovingResults() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        let field = app.textFields["請輸入漢字或 Unicode 碼"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText("中")
        app.buttons["查詢"].tap()
        let count = app.descendants(matching: .any).matching(identifier: "dictionaryResultCount").firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 10))
        let selector = app.buttons["dictionaryLanguageSelection"]
        let done = app.buttons["finishLanguages"]
        let y = count.frame.midY
        let buttonY = selector.frame.midY
        selector.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 8))
        XCTAssertEqual(count.frame.midY, y, accuracy: 1)
        XCTAssertEqual(selector.frame.midY, buttonY, accuracy: 1)
        app.buttons["clearLanguages"].tap()
        XCTAssertTrue(selector.label.contains("已選 0"))
        app.buttons["selectAllLanguages"].tap()
        XCTAssertFalse(selector.label.contains("已選 0"))
        selector.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertEqual(count.frame.midY, y, accuracy: 1)
        XCTAssertEqual(field.value as? String, "中")
        selector.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertTrue(count.waitForExistence(timeout: 10))
    }

    @MainActor func testMissesFollowSelectedGlyphAndOpenDetails() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        let field = app.textFields["請輸入漢字或 Unicode 碼"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        let status = app.descendants(matching: .any).matching(identifier: "dictionaryResultCount")
        XCTAssertFalse(status.firstMatch.exists)
        field.tap()
        field.typeText("中关")
        app.buttons["查詢"].tap()
        let one = status.matching(NSPredicate(format: "label == %@", "查詢到 1 個語言點的結果")).firstMatch
        XCTAssertTrue(one.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(one.frame.midY, app.buttons["dictionaryLanguageSelection"].frame.midY)
        let point = app.buttons["dictionary-missing-示例語言點"]
        XCTAssertFalse(point.exists)
        app.buttons["关"].tap()
        let zero = status.matching(NSPredicate(format: "label == %@", "查詢到 0 個語言點的結果")).firstMatch
        XCTAssertTrue(zero.waitForExistence(timeout: 8))
        XCTAssertEqual(field.value as? String, "中关")
        for _ in 0..<4 {
            if point.exists && point.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(point.waitForExistence(timeout: 5))
        point.tap()
        XCTAssertTrue(app.navigationBars.buttons["完成"].waitForExistence(timeout: 5))
    }
}
