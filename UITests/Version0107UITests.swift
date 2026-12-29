import XCTest

final class Version0107UITests: XCTestCase {
    @MainActor private func assertEmptyHistory(_ app: XCUIApplication, namespace: String, input: XCUIElement) {
        // Prove that the field is actually being edited. An unfocused field
        // would hide stale entries and make a negative assertion meaningless.
        XCTAssertTrue(app.buttons["clearInput"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "history-" + namespace + "-")).firstMatch.exists)
        XCTAssertFalse(app.buttons["clearHistory-" + namespace].exists)
        XCTAssertFalse(app.descendants(matching: .any)["historyDismiss-" + namespace].exists)
        XCTAssertTrue(input.isHittable)
    }

    @MainActor private func verifyClearHistory(_ app: XCUIApplication, namespace: String,
                                               input: XCUIElement, row: XCUIElement,
                                               removed: XCUIElement? = nil) {
        let clear = app.buttons["clearHistory-" + namespace]
        let alert = app.alerts["是否確定刪除所有歷史記錄"]
        let entered = input.value as? String
        for action in ["取消", "刪除"] {
            input.tap()
            // The second pass also verifies that cancelling preserved the row.
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            if let removed { XCTAssertFalse(removed.exists) }
            XCTAssertTrue(clear.isHittable)
            clear.tap()
            XCTAssertTrue(alert.waitForExistence(timeout: 5))
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            alert.buttons[action].tap()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
            XCTAssertTrue(clear.waitForNonExistence(timeout: 5))
            XCTAssertFalse(row.exists)
            XCTAssertEqual(input.value as? String, entered)
        }
        input.tap()
        assertEmptyHistory(app, namespace: namespace, input: input)
        XCTAssertEqual(input.value as? String, entered)

        // Relaunch without --reset-selection so the app reads its saved history.
        app.terminate()
        app.launchArguments = ["--ui-fixture"]
        app.launch()
        if namespace == "map" {
            let map = app.tabBars.buttons["地圖"]
            XCTAssertTrue(map.waitForExistence(timeout: 15))
            map.tap()
        }
        let fresh = app.textFields["請輸入漢字或 Unicode 碼"]
        XCTAssertTrue(fresh.waitForExistence(timeout: 15))
        fresh.tap()
        fresh.typeText("新")
        assertEmptyHistory(app, namespace: namespace, input: fresh)
    }

    @MainActor func testQueryHistorySelectionAndClear() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        let input = app.textFields["請輸入漢字或 Unicode 碼"]
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        input.tap(); input.typeText("中")
        assertEmptyHistory(app, namespace: "dictionary", input: input)
        app.buttons["查詢"].tap()
        input.tap()
        let history = app.buttons["history-dictionary-中"]
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        app.buttons["clearInput"].tap()
        input.typeText("好")
        app.buttons["查詢"].tap()
        let selector = app.buttons["dictionaryLanguageSelection"]
        let originalGap = selector.frame.minY - input.frame.maxY
        input.tap()
        XCTAssertTrue(app.buttons["history-dictionary-好"].waitForExistence(timeout: 5))
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        XCTAssertEqual(selector.frame.minY - input.frame.maxY, originalGap, accuracy: 2)
        XCTAssertTrue(history.isHittable)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "dictionary-floating-history"; shot.lifetime = .keepAlways; add(shot)
        history.tap()
        XCTAssertTrue(history.waitForNonExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, "中")
        verifyClearHistory(app, namespace: "dictionary", input: input, row: history)
    }
    @MainActor func testMapHistoryFloatsAndDismissesWithoutMovingSelector() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]; app.launch()
        XCTAssertTrue(app.tabBars.buttons["地圖"].waitForExistence(timeout: 15))
        app.tabBars.buttons["地圖"].tap()
        let input = app.textFields["請輸入漢字或 Unicode 碼"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap(); input.typeText("中")
        assertEmptyHistory(app, namespace: "map", input: input)
        app.buttons["查詢"].tap()
        input.tap()
        let retained = app.buttons["history-map-中"]
        XCTAssertTrue(retained.waitForExistence(timeout: 5))
        app.buttons["clearInput"].tap()
        input.typeText("好")
        app.buttons["查詢"].tap()
        let selector = app.buttons["mapLanguageSelection"]
        let gap = selector.frame.minY - input.frame.maxY
        input.tap()
        let history = app.buttons["history-map-好"]
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        XCTAssertEqual(selector.frame.minY - input.frame.maxY, gap, accuracy: 2)
        XCTAssertFalse(app.buttons["history-dictionary-中"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "map-floating-history"; shot.lifetime = .keepAlways; add(shot)
        // A tap above the dropdown dismisses it without operating the control underneath.
        app.segmentedControls.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(history.waitForNonExistence(timeout: 5))
        input.tap(); XCTAssertTrue(history.waitForExistence(timeout: 5)); history.tap()
        XCTAssertEqual(input.value as? String, "好")
        XCTAssertTrue(history.waitForNonExistence(timeout: 5))
        input.tap(); XCTAssertTrue(history.waitForExistence(timeout: 5))
        let cell = app.cells.containing(.button, identifier: "history-map-好").firstMatch
        let rowFrame = cell.frame
        cell.swipeLeft()
        // Native List can complete a full swipe immediately, or reveal its action.
        if !history.waitForNonExistence(timeout: 1) {
            // UICollectionView exposes its swipe action beside the cell, not inside it.
            let action = app.buttons.matching(NSPredicate(format: "label IN %@", ["刪除", "删除", "Delete"]))
                .allElementsBoundByIndex.first {
                    $0.identifier != "clearHistory-map" && $0.isHittable && abs($0.frame.midY - rowFrame.midY) < rowFrame.height / 2
                }
            XCTAssertNotNil(action, app.debugDescription)
            action?.tap()
        }
        XCTAssertTrue(history.waitForNonExistence(timeout: 5))
        XCTAssertTrue(retained.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, "好")
        app.segmentedControls.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(retained.waitForNonExistence(timeout: 5))
        verifyClearHistory(app, namespace: "map", input: input, row: retained, removed: history)
    }
    @MainActor func testReadingMarkerHelpInDictionaryAndMap() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        XCTAssertTrue(app.buttons["readingMarkerHelp"].waitForExistence(timeout: 15))
        app.buttons["readingMarkerHelp"].tap()
        XCTAssertTrue(app.alerts.staticTexts["-為白讀標記，=為文讀標記，?為待考標記，*為俗字標記"].waitForExistence(timeout: 5))
        app.alerts.buttons["好"].tap()
        app.tabBars.buttons["地圖"].tap()
        app.buttons["readingMarkerHelp"].tap()
        XCTAssertTrue(app.alerts.staticTexts["-為白讀標記，=為文讀標記，?為待考標記，*為俗字標記"].waitForExistence(timeout: 5))
        app.alerts.buttons["好"].tap()
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "0.10.7-map-search-controls"; shot.lifetime = .keepAlways; add(shot)
    }
    @MainActor func testNotebookWholeRowAndMap() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection", "--notebook-list-fixture"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["生字本"].waitForExistence(timeout: 15))
        app.tabBars.buttons["生字本"].tap()
        app.buttons["編輯"].tap()
        let row = app.buttons["selectNotebookRow-好"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4)).tap()
        XCTAssertTrue(app.textViews["已選 1"].waitForExistence(timeout: 5))
        app.buttons["notebookMap"].tap()
        XCTAssertTrue(app.maps.firstMatch.waitForExistence(timeout: 10))
    }
    @MainActor func testSchemeWholeRowAndUnsavedColor() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["生字本"].waitForExistence(timeout: 15))
        app.tabBars.buttons["生字本"].tap(); app.buttons["自選分區"].tap()
        app.buttons["編輯"].tap()
        app.buttons["selectSchemeRow-默認方案"].tap()
        XCTAssertTrue(app.staticTexts["已選 1"].waitForExistence(timeout: 5))
        app.buttons["完成"].tap(); app.buttons["schemeEditor-默認方案"].tap()
        let hex = app.textFields["customSchemeHex"]
        XCTAssertTrue(hex.waitForExistence(timeout: 5))
        let original = hex.value as? String ?? ""
        hex.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap(); hex.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: original.count) + "#123ABC")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["schemeEditor-默認方案"].tap()
        XCTAssertEqual(hex.value as? String, original)
        hex.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap(); hex.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: original.count) + "#123ABC")
        XCTAssertEqual(hex.value as? String, "#123ABC")
        app.buttons["saveCustomSchemeColor"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["schemeEditor-默認方案"].tap()
        XCTAssertEqual(hex.value as? String, "#123ABC")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "0.10.7-scheme-color"; shot.lifetime = .keepAlways; add(shot)
    }
}
