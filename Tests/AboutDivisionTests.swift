import XCTest
import WebKit
@testable import MCPDictIOS

final class AboutDivisionTests: XCTestCase {
    @MainActor func testGuideFollowsReadmeByTwoLinesAndKeepsWorkingLinks() async throws {
        for (size, dark) in [(17.0, false), (24.0, true)] {
            let config = WKWebViewConfiguration()
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 375, height: 710), configuration: config)
            let html = AboutContent.document(fontSize: size, dark: dark)
            XCTAssertNotNil(view.loadHTMLString(html, baseURL: nil))
            // isLoading can still describe the initial blank page while WebKit
            // starts its content process. Wait for the actual bundled document.
            let deadline = Date().addingTimeInterval(45)
            while true {
                try Task.checkCancellation()
                let ready = try await view.evaluateJavaScript("""
                    document.readyState === 'complete' && !!document.getElementById('division-top')
                    """)
                if ready as? Bool == true { break }
                guard Date() < deadline else { return XCTFail("About document did not finish loading") }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            let value = try await view.evaluateJavaScript("""
            (() => {
                const root = document.querySelector('.upstream + .division');
                const title = root.querySelector('h1');
                const gap = title.getBoundingClientRect().top - root.previousElementSibling.getBoundingClientRect().bottom;
                const local = [...root.querySelectorAll('a[href^="#"]')];
                return {
                    lines: gap / parseFloat(getComputedStyle(root).lineHeight),
                    rows: root.querySelectorAll('tbody tr').length,
                    references: root.querySelectorAll('a[href^="https://"]').length,
                    valid: local.length > 0 && local.every(link => root.contains(document.getElementById(link.hash.slice(1))))
                };
            })()
            """)
            let result = try XCTUnwrap(value as? [String: Any])
            XCTAssertEqual(try XCTUnwrap(result["lines"] as? Double), 2, accuracy: 0.05)
            XCTAssertGreaterThan(try XCTUnwrap(result["rows"] as? Int), 0)
            XCTAssertGreaterThan(try XCTUnwrap(result["references"] as? Int), 0)
            XCTAssertEqual(result["valid"] as? Bool, true)
        }
    }
}
