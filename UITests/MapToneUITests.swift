import XCTest

extension XCUIApplication {
    @MainActor func selectMapPage(_ page: String, file: StaticString = #filePath, line: UInt = #line) {
        let menu = buttons["mapPageMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 8), file: file, line: line)
        menu.tap()
        let option = buttons[page]
        XCTAssertTrue(option.waitForExistence(timeout: 5), page, file: file, line: line)
        option.tap()
        let selected = buttons.matching(identifier: "mapPageMenu")
            .matching(NSPredicate(format: "label CONTAINS %@", page)).firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 8), page, file: file, line: line)
        XCTAssertTrue(navigationBars["語言地圖"].waitForExistence(timeout: 5), file: file, line: line)
    }
}

final class MapToneUITests: XCTestCase {
    @MainActor func testPageMenuSwitchesDirectlyBetweenWordsAndPatterns() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection", "--word-fixture", "--map-tone-fixture"]
        app.launch()
        let tab = app.tabBars.buttons["地圖"]
        XCTAssertTrue(tab.waitForExistence(timeout: 20))
        tab.tap()
        let menu = app.buttons["mapPageMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        XCTAssertTrue(menu.label.contains("字表"))
        XCTAssertLessThan(menu.frame.midX, app.frame.midX)
        XCTAssertFalse(app.buttons["mapTonePatterns"].exists)
        XCTAssertFalse(app.buttons["wordModeButton"].exists)
        app.segmentedControls.buttons["發音"].tap()
        app.selectMapPage("詞表")
        XCTAssertTrue(app.buttons["wordSearch"].waitForExistence(timeout: 10))
        app.selectMapPage("聲調格局")
        XCTAssertTrue(app.buttons["mapToneSettings"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["wordSearch"].exists)
        app.selectMapPage("詞表")
        XCTAssertTrue(app.buttons["wordSearch"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["mapSettings"].isHittable)
        XCTAssertFalse(app.buttons["mapToneSettings"].exists)
        app.selectMapPage("字表")
        XCTAssertTrue(app.segmentedControls.buttons["發音"].isSelected)
    }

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
        XCTAssertTrue(app.navigationBars["語言地圖"].exists)
        XCTAssertFalse(speaker.exists)
        app.buttons["mapCategory-陽平"].tap()
        assertLabel("31")
        app.buttons["returnFromToneMap"].tap()
        assertLabel("su1")
        XCTAssertEqual(field.value as? String, "输")
        func changeNotes(from previous: String, to next: String) {
            let notes = app.buttons["mapNotes"]
            XCTAssertFalse(notes.exists)
            let settings = app.buttons["mapSettings"]
            XCTAssertTrue(settings.waitForExistence(timeout: 8))
            settings.tap()
            XCTAssertTrue(notes.waitForExistence(timeout: 8))
            XCTAssertTrue(notes.label.contains(previous) || (notes.value as? String)?.contains(previous) == true)
            notes.tap()
            let option = app.buttons[next]
            XCTAssertTrue(option.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["隱藏"].exists)
            option.tap()
            let done = app.buttons["mapSettingsDone"]
            done.tap()
            XCTAssertTrue(done.waitForNonExistence(timeout: 8))
            XCTAssertEqual(field.value as? String, "输")
        }
        changeNotes(from: "按點查看", to: "始終顯示")
        assertLabel("su1  運送貨物的完整註釋")
        changeNotes(from: "始終顯示", to: "按點查看")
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
        app.selectMapPage("聲調格局")
        let reading = app.descendants(matching: .any).matching(identifier: "map-reading-" + String(repeating: "a", count: 24))
        let summary = "陰平 33 · 陽平 31 · 陰入 213 · 陽入 213"
        func waitForLabel(_ value: String) {
            let match = reading.matching(NSPredicate(format: "label == %@", value)).firstMatch
            XCTAssertTrue(match.waitForExistence(timeout: 45), value)
        }
        waitForLabel(summary)
        XCTAssertFalse(app.buttons["mapSettings"].exists)
        app.buttons["mapToneSettings"].tap()
        let done = app.buttons["toneSettingsDone"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["mapNotes"].exists)
        XCTAssertFalse(app.switches["mapShowUnmatchedToggle"].exists)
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
        app.selectMapPage("字表")
        XCTAssertTrue(app.buttons["mapSettings"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["mapToneSettings"].exists)
        let field = app.textFields["請輸入漢字或 Unicode 碼"]
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        field.typeText("输")
        app.buttons["查詢"].tap()
        waitForLabel("su1")
        for _ in 0..<2 {
            app.selectMapPage("聲調格局")
            waitForLabel(summary)
            app.selectMapPage("字表")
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
        app.selectMapPage("聲調格局")
        XCTAssertFalse(picker.exists)
        XCTAssertFalse(count.exists)
        app.segmentedControls.buttons["調類"].tap()
        let compare = app.buttons["mapCompareClasses"]
        XCTAssertTrue(compare.waitForExistence(timeout: 8))
        compare.tap()
        app.buttons["chooseMapCategory-陽平"].tap()
        check("31")
        app.selectMapPage("字表")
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
