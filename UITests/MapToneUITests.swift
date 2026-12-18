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
        let reading = app.descendants(matching: .any).matching(identifier: "map-reading-" + String(repeating: "a", count: 24)).firstMatch
        func assertLabel(_ value: String) {
            let predicate = NSPredicate(format: "exists == true AND label == %@", value)
            let expectation = XCTNSPredicateExpectation(predicate: predicate, object: reading)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 10), .completed)
        }
        assertLabel("su1")
        reading.tap()
        let first = app.buttons["mapTone-1"]
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        XCTAssertTrue(first.isSelected)
        XCTAssertTrue(app.textViews["運送貨物的完整註釋"].exists)
        app.buttons["mapTone-7"].tap()
        assertLabel("213")
        app.buttons["mapCategory-陽平"].tap()
        assertLabel("31")
        app.buttons["returnFromToneMap"].tap()
        assertLabel("su1")
        XCTAssertEqual(field.value as? String, "输")
        app.buttons["mapNotes"].tap()
        app.buttons["始終顯示"].tap()
        assertLabel("su1  運送貨物的完整註釋")
        app.buttons["mapNotes"].tap()
        app.buttons["按點查看"].tap()
        assertLabel("su1")
    }
}
