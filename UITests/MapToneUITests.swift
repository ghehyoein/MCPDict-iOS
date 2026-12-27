import XCTest

final class MapToneUITests: XCTestCase {
    @MainActor func testNotesToneSheetCompareAndReturn() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection", "--map-search-fixture", "--map-tone-fixture"]
        app.launch()
        let map = app.tabBars.buttons["地圖"]
        XCTAssertTrue(map.waitForExistence(timeout: 20))
        map.tap()
        let field = app.textFields["請輸入漢字或 Unicode 碼"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("输")
        app.buttons["查詢"].tap()
        let readings = app.descendants(matching: .any).matching(identifier: "map-reading-" + String(repeating: "a", count: 24))
        // The annotation can replace its accessibility element with a selectable
        // text view. Resolve the current label together with the point ID.
        func assertLabel(_ value: String, line: UInt = #line) {
            let current = readings.matching(NSPredicate(format: "label == %@", value)).firstMatch
            XCTAssertTrue(current.waitForExistence(timeout: 45), value, line: line)
        }
        assertLabel("su1")
        let speaker = app.buttons["ipaPlay"]
        XCTAssertFalse(speaker.exists)
        readings.firstMatch.tap()
        let first = app.buttons["mapTone-1"]
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        XCTAssertTrue(first.isSelected)
        XCTAssertTrue(speaker.isHittable)
        XCTAssertEqual(speaker.value as? String, "su1")
        speaker.tap()
        XCTAssertTrue(first.isSelected)
        XCTAssertTrue(app.textViews["運送貨物的完整註釋"].exists)
        app.buttons["mapTone-7"].tap()
        assertLabel("213")
        XCTAssertFalse(speaker.exists)
        app.buttons["mapCategory-陽平"].tap()
        assertLabel("31")
        app.buttons["returnFromToneMap"].tap()
        assertLabel("su1")
        XCTAssertEqual(field.value as? String, "输")
        app.buttons["mapNotes"].tap()
        app.buttons["始終顯示"].tap()
        assertLabel("su1  運送貨物的完整註釋")
        app.buttons["mapNotes"].tap()
        app.buttons["隱藏"].tap()
        assertLabel("su1")
        readings.firstMatch.tap()
        XCTAssertTrue(app.textViews["運送貨物的完整註釋"].waitForExistence(timeout: 10))
        app.navigationBars.buttons["完成"].tap()
        assertLabel("su1")
        app.buttons["mapNotes"].tap()
        app.buttons["按點查看"].tap()
        assertLabel("su1")
    }

    @MainActor func testPatternsWithoutQueryAndReturnToSearch() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection", "--map-search-fixture", "--map-tone-fixture"]
        app.launch()
        let map = app.tabBars.buttons["地圖"]
        XCTAssertTrue(map.waitForExistence(timeout: 20))
        map.tap()
        let entry = app.buttons["mapTonePatterns"]
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        entry.tap()
        let reading = app.descendants(matching: .any).matching(identifier: "map-reading-" + String(repeating: "a", count: 24)).firstMatch
        let summary = "陰平 33 · 陽平 31 · 陰入 213 · 陽入 213"
        func waitForLabel(_ value: String) {
            let predicate = NSPredicate(format: "exists == true AND label == %@", value)
            let expectation = XCTNSPredicateExpectation(predicate: predicate, object: reading)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 10), .completed)
        }
        waitForLabel(summary)
        for title in ["調值", "調線", "兩者"] { app.segmentedControls.buttons[title].tap() }
        reading.tap()
        let tone = app.buttons["mapTone-7"]
        XCTAssertTrue(tone.waitForExistence(timeout: 6))
        tone.tap()
        waitForLabel("213")
        app.buttons["returnFromToneMap"].tap()
        waitForLabel(summary)
        app.buttons["closeTonePatterns"].tap()
        let field = app.textFields["請輸入漢字或 Unicode 碼"]
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        field.typeText("输")
        app.buttons["查詢"].tap()
        waitForLabel("su1")
        entry.tap()
        waitForLabel(summary)
        app.buttons["closeTonePatterns"].tap()
        waitForLabel("su1")
        XCTAssertEqual(field.value as? String, "输")
    }
}

extension MapToneUITests {
    @MainActor func testSearchStaysVisibleAfterCharacterSelectionAndToneComparison() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection", "--map-search-fixture", "--map-tone-fixture"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["地圖"].waitForExistence(timeout: 20))
        app.tabBars.buttons["地圖"].tap()
        let field = app.textFields["請輸入漢字或 Unicode 碼"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("中输")
        app.buttons["查詢"].tap()
        let picker = app.buttons["mapCharacterMenu"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["collapseMapSearch"].exists)
        XCTAssertTrue(field.isHittable)
        XCTAssertTrue(app.buttons["characterRangeButton"].isHittable)
        picker.tap()
        app.buttons["輸"].tap()
        let reading = app.descendants(matching: .any).matching(identifier: "map-reading-" + String(repeating: "a", count: 24)).firstMatch
        func check(_ label: String) {
            let predicate = NSPredicate(format: "exists == true AND label == %@", label)
            let wait = XCTNSPredicateExpectation(predicate: predicate, object: reading)
            XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 10), .completed)
        }
        check("su1")
        XCTAssertTrue(field.isHittable)
        XCTAssertEqual(field.value as? String, "中输")
        app.buttons["mapTonePatterns"].tap()
        let compare = app.buttons["mapCompareClasses"]
        XCTAssertTrue(compare.waitForExistence(timeout: 8))
        compare.tap()
        app.buttons["chooseMapCategory-陽平"].tap()
        check("31")
        app.buttons["returnFromToneMap"].tap()
        app.buttons["closeTonePatterns"].tap()
        check("su1")
        XCTAssertFalse(app.buttons["expandMapSearch"].exists)
        XCTAssertTrue(field.isHittable)
        XCTAssertTrue(app.buttons["mapLanguageSelection"].isHittable)
        XCTAssertEqual(field.value as? String, "中输")
        XCTAssertTrue(app.buttons["mapOptions"].exists)
    }
}
