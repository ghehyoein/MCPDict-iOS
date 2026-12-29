import XCTest

final class ToolsNavigationTests: XCTestCase {
    @MainActor func testGridKeepsAllToolsAndOpensLastTile() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        let tab = app.tabBars.buttons["工具"]
        XCTAssertTrue(tab.waitForExistence(timeout: 20))
        tab.tap()
        let first = app.buttons["猜方言"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertEqual(first.frame.midY, app.buttons["猜字"].frame.midY, accuracy: 2)
        for title in ["長文注音", "韻書總覽", "古今演化", "方言→中古", "多地對應", "單字音類", "字音比較", "語音分析"] {
            XCTAssertTrue(app.buttons[title].exists, title)
        }
        app.buttons["語音分析"].tap()
        XCTAssertTrue(app.navigationBars["語音分析"].waitForExistence(timeout: 10))
    }
    @MainActor func testArrangementAndBuiltInToolsBridge() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection", "--map-search-fixture"]
        app.launch()
        XCTAssertTrue(app.buttons["resultArrangementMenu"].waitForExistence(timeout: 15))
        app.buttons["resultArrangementMenu"].tap()
        app.buttons["呈橫向表格排列"].tap()
        app.textFields.firstMatch.tap()
        app.textFields.firstMatch.typeText("中")
        app.buttons["查詢"].tap()
        XCTAssertTrue(app.scrollViews["dictionary-result-table"].waitForExistence(timeout: 10))
        app.buttons["resultArrangementMenu"].tap()
        app.buttons["呈縱向表格排列"].tap()
        XCTAssertTrue(app.scrollViews["dictionary-result-table"].exists)
        for choice in ["按聲母排列", "按韻母排列", "按聲母排列"] {
            app.buttons["resultArrangementMenu"].tap()
            app.buttons[choice].tap()
            XCTAssertTrue(app.staticTexts["phoneticGroup"].firstMatch.waitForExistence(timeout: 10))
        }
        app.buttons["resultArrangementMenu"].tap()
        app.buttons["呈列排列"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "dictionary-reading-示例語言點").firstMatch.waitForExistence(timeout: 10))
        app.tabBars.buttons["工具"].tap()
        XCTAssertTrue(app.buttons["猜方言"].exists)
        XCTAssertTrue(app.buttons["猜字"].exists)
        app.buttons["字音比較"].tap()
        XCTAssertFalse(app.webViews.firstMatch.exists)
        let input = app.textFields["compareCharacters"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap(); input.typeText("中输")
        let compare = app.buttons["runNativeAnalysis"]
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "中")).firstMatch.waitForExistence(timeout: 10))
        compare.tap()
        XCTAssertTrue(app.buttons["nativeComparisonMap"].waitForExistence(timeout: 15))
        let language = app.buttons["comparisonLanguage-示例語言點"]
        for _ in 0..<5 {
            if language.exists && language.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(language.waitForExistence(timeout: 5)); language.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "解析日誌")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["將該語言加入自選語言"].exists)
        app.buttons["完成"].tap()
        let status = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "comparisonStatus-")).firstMatch
        for _ in 0..<5 {
            if status.exists && status.isHittable { break }
            app.swipeDown()
        }
        XCTAssertTrue(status.exists); status.tap()
        XCTAssertFalse(app.buttons["comparisonLanguage-示例語言點"].exists)
        status.tap()
        for _ in 0..<5 {
            if language.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(language.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "0.10.3-native-tools"
        shot.lifetime = .keepAlways
        add(shot)
    }
    @MainActor func testCharacterRangesPreserveInputAndSynchronizeMap() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection", "--map-search-fixture"]
        app.launch()
        XCTAssertTrue(app.buttons["resultArrangementMenu"].waitForExistence(timeout: 15))
        app.textFields.firstMatch.tap(); app.textFields.firstMatch.typeText("中输")
        app.buttons["查詢"].tap()
        let rangeButton = app.buttons["characterRangeButton"]
        XCTAssertTrue(rangeButton.waitForExistence(timeout: 10))
        rangeButton.tap()
        XCTAssertTrue(app.buttons["character-range-GY"].waitForExistence(timeout: 5))
        app.buttons["character-range-GY"].tap()
        app.buttons["完成"].tap()
        XCTAssertEqual(app.textFields.firstMatch.value as? String, "中输")
        rangeButton.tap()
        XCTAssertTrue(app.buttons["character-range-GY"].isSelected)
        app.buttons["完成"].tap()
        app.tabBars.buttons["地圖"].tap()
        let mapInput = app.textFields.firstMatch
        XCTAssertTrue(mapInput.waitForExistence(timeout: 10))
        mapInput.tap(); mapInput.typeText("中输")
        app.buttons["查詢"].tap()
        XCTAssertTrue(app.buttons["characterRangeButton"].waitForExistence(timeout: 10))
        app.buttons["characterRangeButton"].tap()
        XCTAssertTrue(app.buttons["character-range-GY"].isSelected)
        app.buttons["character-range-all"].tap()
        app.buttons["完成"].tap()
        XCTAssertEqual(mapInput.value as? String, "中输")
        app.tabBars.buttons["字典"].tap()
        app.buttons["characterRangeButton"].tap()
        XCTAssertTrue(app.buttons["character-range-all"].isSelected)
        app.buttons["完成"].tap()
    }

}

extension ToolsNavigationTests {
    @MainActor func testDictionaryReverseLookupReturnsCandidatesAndOpensOne() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        app.tabBars.buttons["工具"].tap()
        let lookup = app.buttons["dictionaryInputLookup"]
        XCTAssertTrue(lookup.waitForExistence(timeout: 15))
        lookup.tap()
        let input = app.textFields["lookupInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        let menu = app.buttons["lookupBooks"]
        let range = app.buttons["characterRangeButton"]
        XCTAssertTrue(range.exists)
        menu.tap()
        let variants = app.buttons["異體字"]
        XCTAssertTrue(variants.waitForExistence(timeout: 5))
        variants.tap()
        XCTAssertTrue(range.waitForNonExistence(timeout: 5))
        menu.tap()
        let books = app.buttons["全部辭典"]
        XCTAssertTrue(books.waitForExistence(timeout: 5))
        books.tap()
        XCTAssertTrue(range.waitForExistence(timeout: 5))
        input.tap()
        XCTAssertEqual(input.placeholderValue, "請輸入漢字")
        input.typeText("天地")
        app.buttons["lookupSubmit"].tap()
        let candidate = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "lookupCandidate-")).firstMatch
        XCTAssertTrue(candidate.waitForExistence(timeout: 20))
        let character = String(candidate.identifier.dropFirst("lookupCandidate-".count))
        candidate.tap()
        XCTAssertTrue(app.buttons["lookupOpen"].waitForExistence(timeout: 5))
        app.buttons["lookupOpen"].tap()
        let field = app.textFields["請輸入漢字或 Unicode 碼"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, character)
    }
}

extension ToolsNavigationTests {
    @MainActor func testDenseDictionaryRemainsInteractive() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection", "--dense-map-fixture", "--dense-dictionary-fixture"]
        app.launch()
        let input = app.textFields["請輸入漢字或 Unicode 碼"]
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        input.tap()
        input.typeText("中")
        app.buttons["查詢"].tap()
        let first = app.descendants(matching: .any).matching(identifier: "dictionary-reading-點0").firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        app.buttons["resultArrangementMenu"].tap()
        app.buttons["按聲母排列"].tap()
        XCTAssertTrue(app.staticTexts["phoneticGroup"].firstMatch.waitForExistence(timeout: 15))
        let rail = app.descendants(matching: .any).matching(identifier: "phoneticIndex").firstMatch
        XCTAssertFalse(rail.exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == %@", "播放模擬發音")).firstMatch.exists)
        app.swipeUp()
        XCTAssertTrue(rail.waitForExistence(timeout: 5))
        let top = rail.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.32))
        let bottom = rail.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.68))
        print("Initial index at \(rail.frame)")
        bottom.tap()
        let last = app.textViews["末組定位"]
        XCTAssertTrue(last.waitForExistence(timeout: 8))
        bottom.press(forDuration: 0.5, thenDragTo: top)
        XCTAssertTrue(last.waitForNonExistence(timeout: 8))
        app.buttons["resultArrangementMenu"].tap()
        app.buttons["按韻母排列"].tap()
        if !rail.waitForExistence(timeout: 3) { app.swipeUp() }
        XCTAssertTrue(rail.waitForExistence(timeout: 8))
        print("Final index at \(rail.frame)")
        top.press(forDuration: 0.5, thenDragTo: bottom)
        let arrived = last.waitForExistence(timeout: 8)
        if !arrived { print(String(app.debugDescription.prefix(5500))) }
        XCTAssertTrue(arrived)
        top.tap()
        XCTAssertTrue(last.waitForNonExistence(timeout: 8))
        app.swipeDown()
        XCTAssertTrue(rail.waitForNonExistence(timeout: 5))
        app.buttons["resultArrangementMenu"].tap()
        app.buttons["呈列排列"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        if !app.segmentedControls.buttons["發音"].isHittable { app.swipeDown() }
        app.segmentedControls.buttons["發音"].tap()
        XCTAssertTrue(app.textFields["請輸入讀音"].waitForExistence(timeout: 5))
    }

    @MainActor func testWordUnionSelectorAndSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection", "--word-fixture"]
        app.launch()
        XCTAssertTrue(app.buttons["wordModeButton"].waitForExistence(timeout: 15))
        app.buttons["wordModeButton"].tap()
        XCTAssertTrue(app.buttons["wordSearch"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["月光"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts.matching(identifier: "日頭").count, 1)
        XCTAssertFalse(app.staticTexts["落雨"].exists)
        app.buttons.matching(identifier: "wordPoint-示例語言點").firstMatch.tap()
        let count = app.textViews["wordEntryCount"]
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertEqual(count.label, "詞條數：2")
        app.buttons["completeWordList"].tap()
        XCTAssertTrue(app.textViews["月光"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textViews["落雨"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["完成"].tap()
        app.buttons["wordSearch"].tap()
        XCTAssertTrue(app.buttons["check-示例語言點"].waitForExistence(timeout: 5))
        app.buttons["finishLanguages"].tap()
        app.tabBars.buttons["設定"].tap()
        XCTAssertTrue(app.buttons["詞表下載"].waitForExistence(timeout: 5))
        app.buttons["詞表下載"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "網上詞表 1 份 · 本地詞表 1 份")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["check-示例語言點"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "check-示例語言點").count, 1)
        let check = app.buttons["check-示例語言點"]
        if check.value as? String != "checked" { check.tap() }
        let remove = app.buttons["removeWords"]
        remove.tap()
        let confirm = app.alerts["是否確定移除所選詞表？"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["取消"].tap()
        XCTAssertTrue(remove.isEnabled)
        remove.tap()
        confirm.buttons["詞表移除"].tap()
        XCTAssertTrue(app.textViews["wordTableCounts"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textViews["wordTableCounts"].label, "網上詞表 1 份 · 本地詞表 0 份")
    }

    @MainActor func testWordModeOnBothTabs() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        for tab in ["字典", "地圖"] {
            XCTAssertTrue(app.tabBars.buttons[tab].waitForExistence(timeout: 15))
            app.tabBars.buttons[tab].tap()
            let words = app.buttons["wordModeButton"]
            if tab == "地圖" {
                app.selectMapPage("詞表")
            } else {
                XCTAssertTrue(words.waitForExistence(timeout: 5))
                words.tap()
            }
            XCTAssertTrue(app.textFields["請輸入詞語、讀音、拼音或解釋"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["詞表下載"].exists)
            if tab == "地圖" { app.selectMapPage("字表") } else { words.tap() }
            XCTAssertTrue(app.textFields["請輸入漢字或 Unicode 碼"].waitForExistence(timeout: 5))
        }
    }
}

extension ToolsNavigationTests {
    @MainActor func testReverseLookupSurvivesSwitchingRimeBooks() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["工具"].waitForExistence(timeout: 20))
        app.tabBars.buttons["工具"].tap()
        app.buttons["韻書總覽"].tap()
        let field = app.textFields["rimeInput"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("東")
        XCTAssertFalse(app.buttons["rimeLookup"].exists)
        XCTAssertTrue(app.buttons["finishLiveLookup"].waitForExistence(timeout: 10))
        app.buttons["finishLiveLookup"].tap()
        let compare = app.buttons["rimeCompare"]
        XCTAssertTrue(compare.waitForExistence(timeout: 12))
        app.buttons["rimeSidebar-1"].tap()
        XCTAssertTrue(app.buttons["rimeEntry-1-0-0"].waitForExistence(timeout: 5))
        app.buttons["rimeRecenter"].tap()
        XCTAssertTrue(app.buttons["rimeEntry-0-0-0"].waitForExistence(timeout: 5))
        compare.tap()
        XCTAssertTrue(app.switches.firstMatch.waitForExistence(timeout: 5))
        app.buttons["完成"].tap()
        XCTAssertTrue(app.staticTexts["歷史音"].exists)
        let overview = XCTAttachment(screenshot: app.screenshot())
        overview.name = "rime-history"
        overview.lifetime = .keepAlways
        add(overview)
        app.buttons["rimeBook"].tap()
        XCTAssertFalse(app.buttons["切韻正心"].exists)
        XCTAssertTrue(app.buttons["荆音韻彙（宜興）"].exists)
        XCTAssertTrue(app.buttons["蘇州評彈音韻"].exists)
        app.buttons["分韻撮要（廣州）"].tap()
        XCTAssertTrue(app.staticTexts["地方韻書"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["rimeHeading"].waitForExistence(timeout: 8))
        XCTAssertEqual(field.value as? String, "東")
        app.buttons["rimeBook"].tap()
        XCTAssertTrue(app.buttons["王力"].waitForExistence(timeout: 6))
        app.buttons["王力"].tap()
        XCTAssertTrue(app.buttons["rimeHeading"].waitForExistence(timeout: 8))
        XCTAssertEqual(field.value as? String, "東")
        XCTAssertTrue(app.buttons["rimeHeading"].label.contains("東") || (app.buttons["rimeHeading"].value as? String) == "東")
    }
}

extension ToolsNavigationTests {
    @MainActor func testRimeReadingsFollowDictionaryFormats() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        let tools = app.tabBars.buttons["工具"]
        XCTAssertTrue(tools.waitForExistence(timeout: 20))
        tools.tap()
        app.buttons["韻書總覽"].tap()
        let input = app.textFields["rimeInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("東")
        XCTAssertTrue(app.buttons["finishLiveLookup"].waitForExistence(timeout: 10))
        input.typeText("\n")
        func reading(_ text: String) -> XCUIElement {
            app.textViews.matching(identifier: "rimeReading")
                .matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        }
        XCTAssertTrue(reading("toung").waitForExistence(timeout: 12))
        XCTAssertFalse(reading("tuwng").exists)
        let speaker = app.buttons.matching(identifier: "ipaPlay")
            .matching(NSPredicate(format: "value == %@", "tuŋ")).firstMatch
        XCTAssertTrue(speaker.waitForExistence(timeout: 8))

        // Keep the live reverse lookup open while changing the shared format.
        app.tabBars.buttons["設定"].tap()
        app.buttons["讀音格式"].tap()
        let formats = app.buttons["readingFormat-mc_display"]
        XCTAssertTrue(formats.waitForExistence(timeout: 8))
        formats.tap()
        let baxter = app.switches.matching(identifier: "readingFormat-mc_display-1").firstMatch
        XCTAssertTrue(baxter.waitForExistence(timeout: 8))
        XCTAssertEqual(baxter.value as? String, "0")
        let width = baxter.frame.width
        baxter.coordinate(withNormalizedOffset: CGVector(dx: width > 100 ? 1 - 37 / width : 0.5, dy: 0.5)).press(forDuration: 0.2)
        XCTAssertEqual(baxter.value as? String, "1")
        app.navigationBars.buttons["完成"].tap()
        tools.tap()
        XCTAssertTrue(reading("tuwng").waitForExistence(timeout: 10))
        XCTAssertTrue(reading("toung").exists)
        XCTAssertEqual(input.value as? String, "東")

        app.buttons["finishLiveLookup"].tap()
        let first = app.buttons["rimeEntry-0-0-0"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        XCTAssertTrue(speaker.waitForExistence(timeout: 8))
        speaker.tap()
        let head = app.staticTexts["rimeHead"]
        XCTAssertFalse(head.exists)
        first.tap()
        XCTAssertTrue(head.waitForExistence(timeout: 8))
        XCTAssertEqual(head.label, "東")
        XCTAssertTrue(speaker.waitForExistence(timeout: 8))
        let transcription = reading("tuwng")
        XCTAssertTrue(transcription.waitForExistence(timeout: 8))
        XCTAssertTrue(reading("toung").exists)
        transcription.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 14, dy: 0)).press(forDuration: 1.2)
        let copy = app.descendants(matching: .any).matching(NSPredicate(
            format: "label IN %@", ["Copy", "拷貝", "拷贝", "複製", "复制", "コピー"])).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 6))
    }

    @MainActor func testRimeColumnsAndAdjacentEntries() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["工具"].waitForExistence(timeout: 20))
        app.tabBars.buttons["工具"].tap()
        app.buttons["韻書總覽"].tap()
        let first = app.buttons["rimeEntry-0-0-0"]
        XCTAssertTrue(first.waitForExistence(timeout: 12))
        let sidebar = app.buttons["rimeSidebar-1"]
        sidebar.tap()
        XCTAssertTrue(app.buttons["rimeEntry-1-0-0"].waitForExistence(timeout: 5))
        app.buttons["rimeSidebar-0"].tap()
        app.buttons["rimeInitial"].tap()
        app.buttons["端"].firstMatch.tap()
        let second = app.buttons["rimeEntry-0-1-0"]
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        let columns = XCTAttachment(screenshot: app.screenshot())
        columns.name = "rime-filter"
        columns.lifetime = .keepAlways
        add(columns)
        second.tap()
        let head = app.staticTexts["rimeHead"]
        XCTAssertTrue(head.waitForExistence(timeout: 5))
        XCTAssertEqual(head.label, "董")
        let detail = XCTAttachment(screenshot: app.screenshot())
        detail.name = "rime-detail"
        detail.lifetime = .keepAlways
        add(detail)
        app.buttons["rimeNext"].tap()
        XCTAssertEqual(head.label, "涷")
        app.buttons["rimePrev"].tap()
        XCTAssertEqual(head.label, "董")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        app.buttons["rimeBook"].tap()
        app.buttons["集韻"].firstMatch.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        first.tap()
        XCTAssertTrue(app.staticTexts["都籠切"].waitForExistence(timeout: 6))
    }
}

extension ToolsNavigationTests {
    @MainActor func testRimeLookupScrollsBothColumnsOffscreen() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["工具"].waitForExistence(timeout: 20))
        app.tabBars.buttons["工具"].tap()
        app.buttons["韻書總覽"].tap()
        let field = app.textFields["rimeInput"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("法")
        XCTAssertFalse(app.buttons["rimeLookup"].exists)
        XCTAssertTrue(app.buttons["finishLiveLookup"].waitForExistence(timeout: 10))
        app.buttons["finishLiveLookup"].tap()
        let sidebar = app.buttons["rimeSidebar-15"]
        let target = app.buttons["rimeEntry-15-4-1"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 8))
        XCTAssertTrue(target.waitForExistence(timeout: 8))
        XCTAssertTrue(sidebar.isHittable)
        XCTAssertTrue(target.isHittable)
        let columns = XCTAttachment(screenshot: app.screenshot())
        columns.name = "rime-locate"
        columns.lifetime = .keepAlways
        add(columns)
        target.tap()
        XCTAssertTrue(app.staticTexts["rimeHead"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["rimeHead"].label, "法")
    }
}

extension ToolsNavigationTests {
    @MainActor func testBatchRimeLookupAndFiltering() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["工具"].waitForExistence(timeout: 20))
        app.tabBars.buttons["工具"].tap()
        app.buttons["韻書總覽"].tap()
        let field = app.textFields["rimeInput"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("東董")
        let done = app.buttons["finishLiveLookup"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        field.typeText("\n")
        let dong = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "多動切")).firstMatch
        XCTAssertTrue(dong.waitForExistence(timeout: 4))
        if !dong.isHittable { app.swipeUp() }
        dong.tap()
        let entry = app.buttons["rimeEntry-0-1-0"]
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        entry.tap()
        let head = app.staticTexts["rimeHead"]
        XCTAssertTrue(head.waitForExistence(timeout: 5))
        XCTAssertEqual(head.label, "董")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["rimeMatches"].waitForExistence(timeout: 5))
        XCTAssertFalse(done.exists)
        XCTAssertTrue(entry.exists)
        app.buttons["rimeOptions"].tap()
        let open = app.buttons["rimeFilter-呼-開"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        app.buttons["applyRimeOptions"].tap()
        app.buttons["rimeMatches"].tap()
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertFalse(dong.exists)
        done.tap()
    }
}

extension ToolsNavigationTests {
    @MainActor func testCustomRimeSortPriority() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["工具"].waitForExistence(timeout: 20))
        app.tabBars.buttons["工具"].tap()
        app.buttons["韻書總覽"].tap()
        let options = app.buttons["rimeSortMenu"]
        XCTAssertTrue(options.waitForExistence(timeout: 12))
        options.tap()
        let openness = app.buttons["rimeSort-呼"]
        let tone = app.buttons["rimeSort-聲調"]
        let division = app.buttons["rimeSort-等"]
        XCTAssertTrue(openness.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["rimeSort-重紐"].exists)
        openness.tap()
        tone.tap()
        division.tap()
        app.buttons["applyRimeOptions"].tap()
        options.tap()
        XCTAssertTrue(openness.waitForExistence(timeout: 5))
        XCTAssertLessThan(openness.frame.midY, tone.frame.midY)
        XCTAssertLessThan(tone.frame.midY, division.frame.midY)
        openness.tap()
        app.buttons["applyRimeOptions"].tap()
        options.tap()
        XCTAssertTrue(tone.waitForExistence(timeout: 5))
        XCTAssertLessThan(tone.frame.midY, division.frame.midY)
        XCTAssertLessThan(division.frame.midY, openness.frame.midY)
        app.buttons["rimeOriginalOrder"].tap()
        app.buttons["applyRimeOptions"].tap()
        XCTAssertTrue(app.buttons["rimeEntry-0-0-0"].waitForExistence(timeout: 5))
    }
}

extension ToolsNavigationTests {
    @MainActor func testRimeToneBarFiltersWithinOneFamily() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["工具"].waitForExistence(timeout: 20))
        app.tabBars.buttons["工具"].tap()
        app.buttons["韻書總覽"].tap()
        for book in ["集韻", "平水韻"] {
            let picker = app.buttons["rimeBook"]
            XCTAssertTrue(picker.waitForExistence(timeout: 10))
            picker.tap()
            app.buttons[book].firstMatch.tap()
            let upper = app.buttons["rimeTone-上董"]
            XCTAssertTrue(upper.waitForExistence(timeout: 12))
            upper.tap()
            XCTAssertTrue(app.buttons["rimeEntry-0-1-0"].waitForExistence(timeout: 6))
            XCTAssertFalse(app.buttons["rimeEntry-0-0-0"].exists)
            let heading = app.buttons["rimeHeading"]
            XCTAssertTrue(heading.label.contains("東") || (heading.value as? String) == "東")
            app.buttons["rimeTone-平東"].tap()
            XCTAssertTrue(app.buttons["rimeEntry-0-0-0"].waitForExistence(timeout: 6))
            app.buttons["rimeSidebar-1"].tap()
            XCTAssertTrue(app.buttons["rimeTone-平冬"].waitForExistence(timeout: 6))
            if book == "集韻" { app.buttons["rimeTone-去宋"].tap() }
        }
        app.buttons["rimeBook"].tap()
        app.buttons["集韻"].firstMatch.tap()
        let restored = app.buttons["rimeTone-去宋"]
        XCTAssertTrue(restored.waitForExistence(timeout: 10))
        XCTAssertTrue(restored.isSelected)
        XCTAssertFalse(app.buttons["rimeSortMenu"].exists)
        app.buttons["rimeOptions"].tap()
        XCTAssertTrue(app.buttons["rimeOriginalOrder"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["rimeFilter-聲調-平"].exists)
        app.buttons["applyRimeOptions"].tap()
    }
}

extension ToolsNavigationTests {
    @MainActor func testLiveRimeNotesWithoutSubmitting() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["工具"].waitForExistence(timeout: 20))
        app.tabBars.buttons["工具"].tap()
        app.buttons["韻書總覽"].tap()
        let field = app.textFields["rimeInput"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("鶇")
        let matches = app.descendants(matching: .any)
        let note = matches.matching(NSPredicate(format: "label BEGINSWITH %@", "鶇鵍鳥名")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 12))
        field.typeText("董")
        let dong = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "多動切")).firstMatch
        XCTAssertTrue(dong.waitForExistence(timeout: 6))
        XCTAssertTrue(note.exists)
        XCTAssertFalse(app.buttons["closeRimeMatches"].exists)
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertTrue(dong.waitForNonExistence(timeout: 5))
        XCTAssertTrue(note.exists)
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertTrue(app.buttons["rimeHeading"].waitForExistence(timeout: 5))
        XCTAssertFalse(note.exists)
    }
}
