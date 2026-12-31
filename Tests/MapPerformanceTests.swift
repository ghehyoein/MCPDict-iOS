import XCTest
import MapKit
@testable import MCPDictIOS

final class MapPerformanceTests: XCTestCase {
    @MainActor func testDenseTitlesFollowNameAndSizeOnReuse() throws {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let coordinator = NativeDialectMap.Coordinator { _ in }
        let original = DialectPoint(id: "one", name: "廣州", longitude: 113, latitude: 23, color: "#008080", reading: "a1")
        coordinator.points = Array(repeating: original, count: 1001)
        let item = NativeDialectMap.PointAnnotation(original)
        let view = try XCTUnwrap(coordinator.mapView(map, viewFor: item) as? LabelAnnotationView)
        let other = DialectPoint(id: "two", name: "𰻞甲", longitude: 109, latitude: 34, color: "#222222", reading: "a1")
        for (point, size) in [(other, 16.0), (original, 16.0), (original, 24.0), (other, 16.0)] {
            view.prepareForReuse()
            view.configure(point, fontSize: 16, labelSize: size) {}
            let title = try XCTUnwrap(view.nameButton.attributedTitle(for: .normal))
            XCTAssertEqual(title.string, point.name)
            let font = try XCTUnwrap(title.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
            XCTAssertEqual(font.pointSize, CGFloat(size))
            XCTAssertEqual(view.nameButton.frame.width, title.size().width + 12, accuracy: 0.1)
            XCTAssertNil(view.readingView)
        }
    }

    @MainActor func testDenseSearchToPatternAndQuickReturnWithoutZoom() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        let map = CachedAccessibilityMapView(frame: window.bounds)
        controller.view.addSubview(map)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let coordinator = NativeDialectMap.Coordinator { _ in }
        let search = (0..<128).map { i in
            DialectPoint(id: String(i), name: "點\(i)", longitude: 115, latitude: 29,
                         color: "#008080", reading: "tsɥ5  原註", opensReading: true)
        }
        coordinator.update(map, points: search, fit: 0, revision: UUID())
        // Keep the actual views alive independently of MapKit's collision decisions.
        let annotations = map.annotations.compactMap { $0 as? NativeDialectMap.PointAnnotation }
        let views = try annotations.map { item in
            try XCTUnwrap(coordinator.mapView(map, viewFor: item) as? LabelAnnotationView)
        }
        XCTAssertEqual(views.count, search.count)
        let editor = try XCTUnwrap(views.first)
        XCTAssertEqual(editor.readingText.text, "tsɥ5  原註")
        let pattern = MapTonePattern([MapTone(id: "1", name: "陰平", pitch: "55")])
        let grids = search.map { item in
            var point = item
            point.reading = ""
            point.tonePattern = pattern
            return point
        }
        coordinator.update(map, points: grids, fit: 0, revision: UUID())
        XCTAssertNil(editor.readingView)
        XCTAssertTrue(coordinator.refreshingLabels)
        coordinator.update(map, points: search, fit: 0, revision: UUID())
        coordinator.update(map, points: grids, fit: 0, revision: UUID())
        try await waitForRefresh(coordinator)
        XCTAssertEqual(map.annotations.count, search.count)
        XCTAssertTrue(views.allSatisfy { $0.displayPriority == .required && $0.readingView == nil })
        XCTAssertTrue(views.allSatisfy { ($0.accessibilityElements?.first as? UIAccessibilityElement)?.accessibilityLabel == "陰平 55" })
        coordinator.update(map, points: search, fit: 0, revision: UUID())
        try await waitForRefresh(coordinator)
        XCTAssertTrue(views.allSatisfy { $0.displayPriority == .required })
        XCTAssertEqual(editor.readingText.text, "tsɥ5  原註")
        XCTAssertTrue(annotations.allSatisfy { $0.point.tonePattern == nil && $0.point.reading == "tsɥ5  原註" })
    }

    @MainActor func testDenseToneLayersKeepEveryAnnotationEvenWhenMissingPitch() throws {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let coordinator = NativeDialectMap.Coordinator { _ in }
        // Cross the old layer replacement threshold with coincident coordinates.
        let points = (0..<513).map { i in
            DialectPoint(id: String(i), name: "點\(i)", longitude: 115, latitude: 29,
                         color: "#008080", reading: "")
        }
        coordinator.update(map, points: points, fit: 0, revision: UUID())
        let initial = map.annotations.compactMap { $0 as? NativeDialectMap.PointAnnotation }
        XCTAssertEqual(initial.count, points.count)
        let sample = try XCTUnwrap(initial.first)
        let bound = try XCTUnwrap(coordinator.mapView(map, viewFor: sample) as? LabelAnnotationView)
        for mode in MapToneMode.allCases {
            var pattern = MapTonePattern([])
            pattern.mode = mode
            let layer = points.map { value in
                var point = value
                point.tonePattern = pattern
                point.reading = "—"
                return point
            }
            coordinator.update(map, points: layer, fit: 0, revision: UUID())
            let current = map.annotations.compactMap { $0 as? NativeDialectMap.PointAnnotation }
            XCTAssertEqual(Set(current.map(ObjectIdentifier.init)), Set(initial.map(ObjectIdentifier.init)))
            XCTAssertTrue(initial.allSatisfy { $0.point.tonePattern?.mode == mode })
            XCTAssertTrue(sample.boundLabel === bound)
            XCTAssertEqual(bound.displayPriority, .required)
            XCTAssertNil(bound.clusteringIdentifier)
            let fresh = try XCTUnwrap(coordinator.mapView(map, viewFor: initial[1]) as? LabelAnnotationView)
            XCTAssertEqual(fresh.displayPriority, .required)
            XCTAssertNil(fresh.clusteringIdentifier)
        }
    }

    @MainActor private func waitForRefresh(_ coordinator: NativeDialectMap.Coordinator) async throws {
        let end = Date().addingTimeInterval(12)
        while coordinator.refreshingLabels && Date() < end {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(coordinator.refreshingLabels)
    }

    @MainActor func testPartialInsertionSurvivesReplacementAndDoesNotReviveOldPoints() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        let map = CachedAccessibilityMapView(frame: window.bounds)
        controller.view.addSubview(map)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let coordinator = NativeDialectMap.Coordinator { _ in }
        let initial = (0..<768).map { i in
            DialectPoint(id: String(i), name: "點\(i)", longitude: 113, latitude: 23, color: "#008080", reading: "")
        }
        coordinator.update(map, points: initial, fit: 0, revision: UUID())
        let end = Date().addingTimeInterval(10)
        while map.annotations.isEmpty && Date() < end { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertGreaterThan(map.annotations.count, 0)
        XCTAssertLessThan(map.annotations.count, initial.count)
        let next = Array(initial.dropFirst(32))
        let key = UUID()
        coordinator.update(map, points: next, fit: 0, revision: key)
        coordinator.update(map, points: next, fit: 0, revision: key)
        while coordinator.preparingLayouts && Date() < end { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(coordinator.preparingLayouts)
        let items = map.annotations.compactMap { $0 as? NativeDialectMap.PointAnnotation }
        XCTAssertEqual(items.count, next.count)
        XCTAssertEqual(Set(items.map { $0.point.id }), Set(next.map(\.id)))
    }

    @MainActor func testSameLocationKeepsMatchedReadingAboveNameAndRejectsStaleTap() throws {
        let map = MKMapView()
        let coordinator = NativeDialectMap.Coordinator { _ in }
        var taps = [String]()
        coordinator.inspect = { taps.append($0) }
        let hit = DialectPoint(id: "1", name: "甲", longitude: 113, latitude: 28, color: "#008080",
                               reading: "a1", opensReading: true)
        let miss = DialectPoint(id: "2", name: "乙", longitude: 113, latitude: 28, color: "#008080", reading: "")
        coordinator.update(map, points: [miss, hit], fit: 0)
        let items = map.annotations.compactMap { $0 as? NativeDialectMap.PointAnnotation }
        let first = try XCTUnwrap(items.first { $0.point.id == hit.id })
        let second = try XCTUnwrap(items.first { $0.point.id == miss.id })
        let label = try XCTUnwrap(coordinator.mapView(map, viewFor: first) as? LabelAnnotationView)
        let other = try XCTUnwrap(coordinator.mapView(map, viewFor: second) as? LabelAnnotationView)
        XCTAssertEqual(label.zPriority, .max)
        XCTAssertEqual(other.zPriority, .defaultUnselected)
        first.needsRefresh = true
        label.inspect?(hit.name)
        XCTAssertTrue(taps.isEmpty)
        first.needsRefresh = false
        label.inspect?(hit.name)
        XCTAssertEqual(taps, [hit.name])
    }

    @MainActor func testReassignedLabelIgnoresOldAnnotationAndCoordinateChange() throws {
        let map = MKMapView()
        let coordinator = NativeDialectMap.Coordinator { _ in }
        let original = DialectPoint(id: "1", name: "甲", longitude: 113, latitude: 28, color: "#008080", reading: "a1")
        coordinator.update(map, points: [original], fit: 0)
        let item = try XCTUnwrap(map.annotations.first as? NativeDialectMap.PointAnnotation)
        let view = try XCTUnwrap(coordinator.mapView(map, viewFor: item) as? LabelAnnotationView)
        let replacement = DialectPoint(id: "2", name: "乙", longitude: 114, latitude: 29, color: "#AABBCC", reading: "b2")
        let other = NativeDialectMap.PointAnnotation(replacement)
        view.prepareForReuse()
        view.annotation = other
        view.configure(replacement, fontSize: 16) {}
        var updated = original
        updated.reading = "a3"
        coordinator.update(map, points: [updated], fit: 0)
        XCTAssertEqual(item.point.reading, "a3")
        XCTAssertEqual(view.readingText.text, "b2")
        let moved = DialectPoint(id: "1", name: "甲", longitude: 115, latitude: 29, color: "#008080", reading: "a4")
        coordinator.update(map, points: [moved], fit: 0)
        XCTAssertEqual(map.annotations.count, 1)
        XCTAssertEqual((map.annotations.first as? NativeDialectMap.PointAnnotation)?.point, moved)
    }
}
