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
        // Exercise the dense layer change with coincident coordinates.
        let points = (0..<513).map { i in
            DialectPoint(id: String(i), name: "點\(i)", longitude: 115, latitude: 29,
                         color: "#008080", reading: "")
        }
        coordinator.update(map, points: points, fit: 0, revision: UUID())
        let initial = map.annotations.compactMap { $0 as? NativeDialectMap.PointAnnotation }
        XCTAssertEqual(initial.count, points.count)
        let expectedIDs = Set(points.map(\.id))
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
            XCTAssertEqual(current.count, points.count)
            XCTAssertEqual(Set(current.map { $0.point.id }), expectedIDs)
            XCTAssertTrue(current.allSatisfy { $0.point.tonePattern?.mode == mode })
            let first = try XCTUnwrap(current.first)
            let label = try XCTUnwrap(coordinator.mapView(map, viewFor: first) as? LabelAnnotationView)
            XCTAssertEqual(label.displayPriority, .required)
            XCTAssertNil(label.clusteringIdentifier)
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
        var choices = [String]()
        let coordinator = NativeDialectMap.Coordinator { choices.append($0) }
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
        label.nameButton.sendActions(for: .touchUpInside)
        XCTAssertTrue(taps.isEmpty)
        XCTAssertTrue(choices.isEmpty)
        first.needsRefresh = false
        label.inspect?(hit.name)
        label.nameButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(taps, [hit.name])
        XCTAssertEqual(choices, [hit.id])

        // Keep the old view alive while the same ID moves to a new annotation.
        let moved = DialectPoint(id: hit.id, name: hit.name, longitude: 114, latitude: 29,
                                 color: hit.color, reading: "a2", opensReading: true)
        coordinator.update(map, points: [moved], fit: 0)
        label.inspect?(hit.name)
        label.nameButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(taps, [hit.name])
        XCTAssertEqual(choices, [hit.id])
    }

    @MainActor func testPanRestoresDeferredToneGridAfterMemoryWarning() throws {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let coordinator = NativeDialectMap.Coordinator { _ in }
        func pan(_ longitude: Double) {
            map.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 28, longitude: longitude),
                                             span: MKCoordinateSpan(latitudeDelta: 1, longitudeDelta: 1)), animated: false)
            coordinator.mapViewDidChangeVisibleRegion(map)
        }
        pan(105)
        let point = DialectPoint(id: "grid", name: "甲", longitude: 120, latitude: 28,
                                 color: "#008080", reading: "—", tonePattern: MapTonePattern([]))
        coordinator.update(map, points: [point], fit: 0)
        let item = try XCTUnwrap(map.annotations.first as? NativeDialectMap.PointAnnotation)
        let label = try XCTUnwrap(coordinator.mapView(map, viewFor: item) as? LabelAnnotationView)
        let canvases = label.subviews.filter { $0 is UIControl && !$0.isHidden }
        XCTAssertFalse(canvases.isEmpty)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        pan(105.01)
        XCTAssertTrue(canvases.allSatisfy { $0.isHidden })
        pan(120)
        XCTAssertTrue(canvases.allSatisfy { !$0.isHidden })
        XCTAssertEqual(label.displayPriority, .required)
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
