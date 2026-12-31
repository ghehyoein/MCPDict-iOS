import XCTest

final class SearchPresentationUITests: XCTestCase {
    @MainActor func testArrangementOnlyOffersLayoutsAndIgnoresRetiredSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection", "--map-search-fixture",
                               "-dictionaryCompact", "YES", "-mergeNoteResults", "YES"]
        app.launch()
        let menu = app.buttons["resultArrangementMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["dictionaryLanguageSelection"].exists)
        menu.tap()
        XCTAssertTrue(app.buttons["呈列排列"].waitForExistence(timeout: 5))
        for title in ["呈橫向表格排列", "呈縱向表格排列", "按聲母排列", "按韻母排列"] {
            XCTAssertTrue(app.buttons[title].exists, title)
        }
        for title in ["清空本次查詢", "精簡查詢介面", "註釋結果合併顯示"] {
            XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch.exists, title)
        }
        app.buttons["呈列排列"].tap()
        app.segmentedControls.buttons["註釋"].tap()
        let input = app.textFields["請輸入註釋"]
        input.tap()
        input.typeText("運送貨物的完整註釋")
        app.buttons["查詢"].tap()
        XCTAssertTrue(app.scrollViews["noteInputVariants"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["輸"].waitForExistence(timeout: 8))
        app.buttons["輸"].tap()
        let head = app.textViews["dictionaryHeadword"]
        XCTAssertTrue(head.waitForExistence(timeout: 5))
        XCTAssertEqual(head.label, "輸")
        XCTAssertEqual(input.value as? String, "運送貨物的完整註釋")
    }

    @MainActor func testClearInMapAndLookup() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        let map = app.tabBars.buttons["地圖"]
        XCTAssertTrue(map.waitForExistence(timeout: 15))
        map.tap()
        let input = app.textFields["請輸入漢字或 Unicode 碼"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("中")
        let clear = app.buttons["clearInput"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, input.placeholderValue)
        input.typeText("好")
        app.buttons["查詢"].tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 5))
        input.tap()
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        app.buttons["查詢"].tap()
        app.tabBars.buttons["工具"].tap()
        app.buttons["dictionaryInputLookup"].tap()
        let lookup = app.textFields["lookupInput"]
        XCTAssertTrue(lookup.waitForExistence(timeout: 10))
        lookup.tap()
        lookup.typeText("天地")
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 5))
        XCTAssertEqual(lookup.value as? String, lookup.placeholderValue)
        lookup.typeText("天")
        XCTAssertEqual(lookup.value as? String, "天")
    }

    @MainActor func testClearAndConfirmWithoutRemoval() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        let field = app.textFields["請輸入漢字或 Unicode 碼"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText("U+4E2D")
        let clear = field.buttons.firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        XCTAssertEqual(field.value as? String, field.placeholderValue)
        field.typeText("U+4E2D")
        app.buttons["查詢"].tap()
        XCTAssertTrue(app.buttons["中"].firstMatch.waitForExistence(timeout: 8))
        app.tabBars.buttons["設定"].tap()
        app.buttons["字表下載"].tap()
        app.buttons["selectAllLanguages"].tap()
        app.buttons["removeTables"].tap()
        let alert = app.alerts["是否確定移除所選字表？"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["取消"].tap()
        XCTAssertTrue(app.buttons["removeTables"].isEnabled)
    }

    @MainActor func testNotebookPlaybackAndLongTextExclusion() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection", "--notebook-list-fixture"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["生字本"].waitForExistence(timeout: 15))
        app.tabBars.buttons["生字本"].tap()
        let speaker = app.buttons.matching(NSPredicate(format: "label == %@", "播放模擬發音")).firstMatch
        XCTAssertTrue(speaker.waitForExistence(timeout: 10))
        app.segmentedControls.buttons["發音"].tap()
        let choices = app.scrollViews["notebookChoiceBar"]
        XCTAssertTrue(choices.buttons["hæ3"].waitForExistence(timeout: 5))
        XCTAssertFalse(choices.buttons["ipaPlay"].exists)
        XCTAssertTrue(speaker.exists)
        app.tabBars.buttons["工具"].tap()
        app.buttons["長文注音"].tap()
        let input = app.textViews["longTextInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("中")
        app.buttons["longTextLanguage"].tap()
        let language = app.buttons["check-示例語言點"]
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        language.tap()
        app.buttons["finishLanguages"].tap()
        app.buttons["annotateLongText"].tap()
        let character = app.buttons["annotatedCharacter-0"]
        XCTAssertTrue(character.waitForExistence(timeout: 10))
        XCTAssertFalse(speaker.exists)
        character.tap()
        XCTAssertTrue(app.navigationBars["中"].waitForExistence(timeout: 5))
        XCTAssertFalse(speaker.exists)
    }

    @MainActor func testBothTableOrientationsAndIndex() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--grid-fixture", "--reset-selection"]
        app.launch()
        let input = app.textFields["請輸入漢字或 Unicode 碼"]
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        input.tap()
        input.typeText("中文")
        app.buttons["查詢"].tap()
        for title in ["呈橫向表格排列", "呈縱向表格排列", "按聲母排列", "按韻母排列"] {
            app.buttons["resultArrangementMenu"].tap()
            app.buttons[title].tap()
            if title.hasPrefix("呈") {
                let note = app.textViews[String(repeating: "廣韻長註", count: 12)]
                XCTAssertTrue(note.waitForExistence(timeout: 8))
                XCTAssertGreaterThan(note.frame.height, 50)
                for key in title == "呈橫向表格排列" ? ["甲文", "丙文"] : ["乙中"] {
                    let adjacent = app.textViews[key]
                    XCTAssertTrue(adjacent.exists)
                    XCTAssertFalse(note.frame.intersects(adjacent.frame))
                }
            } else {
                let heading = app.staticTexts["phoneticGroup"].firstMatch
                XCTAssertTrue(heading.waitForExistence(timeout: 8))
                let play = app.buttons.matching(NSPredicate(format: "label == %@", "播放模擬發音"))
                XCTAssertTrue(play.firstMatch.waitForExistence(timeout: 5))
                XCTAssertFalse(play.matching(NSPredicate(format: "value == %@", heading.label)).firstMatch.exists)
            }
        }
        app.tabBars.buttons["設定"].tap()
        let preview = app.sliders["mapReadingSlider"]
        if !preview.waitForExistence(timeout: 3) { app.swipeUp() }
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["ipaPlay"].exists)
    }
}
