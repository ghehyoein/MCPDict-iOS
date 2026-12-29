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
        XCTAssertFalse(app.buttons["隱藏"].exists)
        app.buttons["按點查看"].tap()
        assertLabel("su1")
        readings.firstMatch.tap()
        XCTAssertTrue(app.textViews["運送貨物的完整註釋"].waitForExistence(timeout: 10))
        app.navigationBars.buttons["完成"].tap()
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
        let reading = app.descendants(matching: .any).matching(identifier: "map-reading-" + String(repeating: "a", count: 24))
        let summary = "陰平 33 · 陽平 31 · 陰入 213 · 陽入 213"
        func waitForLabel(_ value: String) {
            let match = reading.matching(NSPredicate(format: "label == %@", value)).firstMatch
            XCTAssertTrue(match.waitForExistence(timeout: 45), value)
        }
        waitForLabel(summary)
        app.buttons["mapToneSettings"].tap()
        let done = app.buttons["toneSettingsDone"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        done.tap()
        XCTAssertFalse(app.segmentedControls.buttons["調線"].exists)
        app.segmentedControls.buttons["調類"].tap()
        waitForLabel("33")
        app.segmentedControls.buttons["格局"].tap()
        waitForLabel(summary)
        reading.firstMatch.tap()
        let add = app.buttons["addToToneComparison"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let compareYin = app.buttons["mapComparisonCategory-陰平"]
        XCTAssertTrue(compareYin.waitForExistence(timeout: 10))
        compareYin.tap()
        waitForLabel("33")
        app.buttons["mapComparisonClose"].tap()
        app.segmentedControls.buttons["格局"].tap()
        waitForLabel(summary)
        reading.firstMatch.tap()
        let tone = app.buttons["mapTone-7"]
        XCTAssertTrue(tone.waitForExistence(timeout: 6))
        tone.tap()
        waitForLabel("213")
        app.segmentedControls.buttons["格局"].tap()
        waitForLabel(summary)
        app.buttons["closeTonePatterns"].tap()
        let field = app.textFields["請輸入漢字或 Unicode 碼"]
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        field.typeText("输")
        app.buttons["查詢"].tap()
        waitForLabel("su1")
        for _ in 0..<2 {
            entry.tap()
            waitForLabel(summary)
            app.buttons["closeTonePatterns"].tap()
            waitForLabel("su1")
        }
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
        let picker = app.scrollViews["mapCharacterVariants"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        XCTAssertLessThan(picker.frame.height, 80)
        XCTAssertFalse(app.buttons["mapCharacterMenu"].exists)
        XCTAssertFalse(app.buttons["collapseMapSearch"].exists)
        XCTAssertTrue(field.isHittable)
        XCTAssertFalse(app.descendants(matching: .any)["mapPointStatus"].exists)
        XCTAssertTrue(app.buttons["characterRangeButton"].isHittable)
        let variant = app.buttons["mapCharacter-輸"]
        XCTAssertTrue(variant.waitForExistence(timeout: 8))
        XCTAssertTrue(variant.isHittable)
        variant.tap()
        let reading = app.descendants(matching: .any).matching(identifier: "map-reading-" + String(repeating: "a", count: 24))
        func check(_ label: String) {
            let match = reading.matching(NSPredicate(format: "label == %@", label)).firstMatch
            XCTAssertTrue(match.waitForExistence(timeout: 45), label)
        }
        check("su1")
        let count = app.descendants(matching: .any).matching(identifier: "mapResultCount").firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 8))
        XCTAssertEqual(count.label, "查詢到 1 個語言點的結果")
        XCTAssertTrue(field.isHittable)
        XCTAssertEqual(field.value as? String, "中输")
        app.buttons["mapTonePatterns"].tap()
        XCTAssertFalse(picker.exists)
        XCTAssertFalse(count.exists)
        app.segmentedControls.buttons["調類"].tap()
        let compare = app.buttons["mapCompareClasses"]
        XCTAssertTrue(compare.waitForExistence(timeout: 8))
        compare.tap()
        app.buttons["chooseMapCategory-陽平"].tap()
        check("31")
        app.buttons["closeTonePatterns"].tap()
        check("su1")
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        XCTAssertEqual(count.label, "查詢到 1 個語言點的結果")
        XCTAssertFalse(app.buttons["expandMapSearch"].exists)
        XCTAssertTrue(field.isHittable)
        XCTAssertTrue(app.buttons["mapLanguageSelection"].isHittable)
        XCTAssertEqual(field.value as? String, "中输")
        XCTAssertTrue(app.buttons["mapOptions"].exists)
    }
}
