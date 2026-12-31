import XCTest

final class HomophoneTableUITests: XCTestCase {
    @MainActor private func query(map: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--homophone-fixture", "-appearance", "dark",
                               "-uiLanguage", "hant", "-resultArrangement", "list", "-mapCharacterNotes", "按點查看"]
        app.launch()
        let tab = app.tabBars.buttons["地圖"]
        XCTAssertTrue(tab.waitForExistence(timeout: 30))
        if map { tab.tap() }
        let selection = app.buttons.matching(identifier: map ? "mapLanguageSelection" : "dictionaryLanguageSelection")
            .matching(NSPredicate(format: "label CONTAINS %@", "已選 1 個語言點")).firstMatch
        XCTAssertTrue(selection.waitForExistence(timeout: 15))
        let field = app.textFields["請輸入漢字或 Unicode 碼"]
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        field.tap()
        field.typeText("手")
        app.buttons["查詢"].tap()
        return app
    }

    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        Thread.sleep(forTimeInterval: 0.6)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private func verifyTable(_ app: XCUIApplication, target: Bool) {
        let index = app.descendants(matching: .any).matching(identifier: "phoneticIndex").firstMatch
        XCTAssertTrue(index.waitForExistence(timeout: 35))
        let word = app.textViews.matching(NSPredicate(format: "label CONTAINS %@", "嗽守手")).firstMatch
        if target {
            capture(app, "05-highlight")
            XCTAssertTrue(word.waitForExistence(timeout: 8))
            XCTAssertTrue(word.isHittable)
        } else {
            capture(app, "02-finals")
        }
        let initial = app.segmentedControls.buttons["按聲母排列"]
        initial.tap()
        XCTAssertTrue(initial.isSelected)
        XCTAssertTrue(index.waitForExistence(timeout: 10))
        capture(app, target ? "06-highlight-initials" : "03-initials")
        if target {
            XCTAssertTrue(word.waitForExistence(timeout: 8))
            XCTAssertTrue(word.isHittable)
        } else {
            let start = index.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.1))
            let end = index.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.7))
            start.press(forDuration: 0.35, thenDragTo: end)
            capture(app, "03-index")
        }
    }

    @MainActor func testOpenFromLanguagePointAndChangeOrder() {
        let app = query()
        let point = app.buttons.matching(identifier: "上海").firstMatch
        XCTAssertTrue(point.waitForExistence(timeout: 15))
        point.tap()
        let entry = app.descendants(matching: .any).matching(identifier: "openHomophoneTable").firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 12))
        for _ in 0..<8 {
            if entry.isHittable && entry.frame.midY < app.frame.height - 96 { break }
            app.swipeUp()
        }
        capture(app, "01-detail")
        entry.tap()
        verifyTable(app, target: false)
    }

    @MainActor func testDictionaryMenuAndHighlight() {
        let app = query()
        let menu = app.buttons.matching(identifier: "讀音選項").firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 18))
        menu.tap()
        capture(app, "04-dictionary-menu")
        app.buttons["在同音字表中顯示"].tap()
        verifyTable(app, target: true)
    }

    @MainActor func testMapMenuAndHighlight() {
        let app = query(map: true)
        let point = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "map-reading-")).firstMatch
        XCTAssertTrue(point.waitForExistence(timeout: 45))
        point.tap()
        let menu = app.buttons["mapReadingActions-0"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        capture(app, "07-map-detail")
        menu.tap()
        capture(app, "08-map-menu")
        app.buttons["在同音字表中顯示"].tap()
        XCTAssertTrue(app.segmentedControls.buttons["按韻母排列"].waitForExistence(timeout: 12))
        let index = app.descendants(matching: .any).matching(identifier: "phoneticIndex").firstMatch
        XCTAssertTrue(index.waitForExistence(timeout: 25))
        capture(app, "09-map-highlight")
    }
}
