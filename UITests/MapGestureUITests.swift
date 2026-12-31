import XCTest

final class MapGestureUITests: XCTestCase {
    @MainActor func testPinchOnReadingZoomsAndSingleTapStillOpensDetails() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "--reset-selection", "--map-gesture-fixture", "--long-results-fixture",
                               "-mapCharacterNotes", "始終顯示", "-mapShowUnmatched", "YES"]
        app.launch()
        let tab = app.tabBars.buttons["地圖"]
        XCTAssertTrue(tab.waitForExistence(timeout: 20))
        tab.tap()
        let field = app.textFields["請輸入漢字或 Unicode 碼"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("中")
        app.buttons["查詢"].tap()

        // The idle accessibility element can become a selectable text view on first touch.
        let elements = app.descendants(matching: .any)
        let reading = elements.matching(identifier: "map-reading-" + String(repeating: "a", count: 24)).firstMatch
        let neighbor = elements.matching(identifier: "map-name-" + String(repeating: "b", count: 24)).firstMatch
        let details = app.buttons["mapReadingRow-0"]
        XCTAssertTrue(reading.waitForExistence(timeout: 20))
        XCTAssertTrue(neighbor.waitForExistence(timeout: 10))
        let viewport = app.maps.firstMatch.frame

        // Only the reading matches. Wait for the animated search fit to center it,
        // then measure two stable positions so a pan cannot satisfy the zoom check.
        func settledDistance() -> CGFloat {
            let deadline = Date().addingTimeInterval(10)
            var stable: (first: CGFloat, second: CGFloat, since: Date)?
            repeat {
                if reading.exists && neighbor.exists {
                    let first = reading.frame, second = neighbor.frame
                    let distance = second.midY - first.midY
                    if viewport.contains(first), viewport.contains(second), distance > viewport.height * 0.1 {
                        if let last = stable, abs(first.midY - last.first) < 2, abs(second.midY - last.second) < 2 {
                            if Date().timeIntervalSince(last.since) >= 0.5 { return distance }
                        } else {
                            stable = (first.midY, second.midY, Date())
                        }
                    } else { stable = nil }
                } else { stable = nil }
                Thread.sleep(forTimeInterval: 0.15)
            } while Date() < deadline
            XCTFail("Both annotations must settle inside the map")
            return 0
        }

        let before = settledDistance()
        XCTAssertGreaterThan(reading.frame.width, 160)
        XCTAssertGreaterThan(reading.frame.height, 100)
        reading.pinch(withScale: 1.45, velocity: 0.9)
        XCTAssertFalse(details.waitForExistence(timeout: 1))
        XCTAssertGreaterThan(settledDistance(), before * 1.1)
        XCTAssertFalse(details.exists)
        reading.tap()
        XCTAssertTrue(details.waitForExistence(timeout: 10))
    }
}
