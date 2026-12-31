import SwiftUI
import MapKit
import ObjectiveC

enum MapReadingAppearance {
    static let background = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.30, alpha: 0.92)
            : AppTheme.surface.resolvedColor(with: traits).withAlphaComponent(0.94)
    }
}

struct NativeDialectMap: UIViewRepresentable {
    let points: [DialectPoint]
    let fit: Int
    var revision: UUID? = nil
    var fontSize: Double = 16
    var readingSize: Double = 16
    var mapStyle: String = "standard"
    var showingPatterns = false
    var fitMatches = false
    var centerChanged: (TableLocation) -> Void = { _ in }
    var inspect: ((String) -> Void)? = nil
    let choose: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(choose: choose) }
    func makeUIView(context: Context) -> MKMapView {
        let map = CachedAccessibilityMapView()
        map.installTouchObserver()
        map.delegate = context.coordinator
        map.pointOfInterestFilter = .excludingAll
        map.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 34, longitude: 108), span: MKCoordinateSpan(latitudeDelta: 38, longitudeDelta: 48)), animated: false)
        return map
    }
    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.setPatternSession(showingPatterns, on: map)
        context.coordinator.fitMatches = fitMatches
        context.coordinator.choose = choose
        context.coordinator.inspect = inspect
        context.coordinator.centerChanged = centerChanged
        let type = (BaseMapStyle(rawValue: mapStyle) ?? .standard).type
        if map.mapType != type { map.mapType = type }
        context.coordinator.update(map, points: points, fit: fit, fontSize: fontSize, readingSize: readingSize, revision: revision)
    }
    final class PointAnnotation: NSObject, MKAnnotation {
        var point: DialectPoint
        // MapKit can reassign a dequeued view to another annotation.
        weak var label: LabelAnnotationView?
        var needsRefresh = false
        @MainActor var boundLabel: LabelAnnotationView? {
            guard let label, (label.annotation as? PointAnnotation) === self else { return nil }
            return label
        }
        var coordinate: CLLocationCoordinate2D { .init(latitude: point.latitude, longitude: point.longitude) }
        var title: String? { point.name }
        var subtitle: String? { point.reading }
        init(_ point: DialectPoint) { self.point = point }
    }
    @MainActor final class Coordinator: NSObject, MKMapViewDelegate {
        var points = [DialectPoint]()
        private var revision: UUID?
        var fit = 0
        var fontSize = 16.0
        var readingSize = 16.0
        var centerChanged: (TableLocation) -> Void = { _ in }
        var inspect: ((String) -> Void)?
        var choose: (String) -> Void
        private let layouts = MapLayoutCache()
        private var pending: Task<Void, Never>?
        private var pendingKey: LayoutRequest?
        private var requestedFit = 0
        var fitMatches = false
        private var savedCamera: MKMapCamera?
        private var gridScale = MapToneScale.full
        private var scalesGrids = false
        private var annotations = [String: PointAnnotation]()
        private var insertionTask: Task<Void, Never>?
        private var refreshTask: Task<Void, Never>?
        var refreshingLabels: Bool { refreshTask != nil }

        func setPatternSession(_ enabled: Bool, on map: MKMapView) {
            if enabled, savedCamera == nil {
                savedCamera = map.camera.copy() as? MKMapCamera
            } else if !enabled, let camera = savedCamera {
                savedCamera = nil
                map.setCamera(camera, animated: false)
            }
        }

        private func scaleForGrids(_ map: MKMapView) -> MapToneScale {
            guard scalesGrids, map.bounds.width > 0 else { return .full }
            let meters = map.visibleMapRect.width * MKMetersPerMapPointAtLatitude(map.centerCoordinate.latitude)
            return gridScale.adjusted(metersPerPoint: meters / Double(map.bounds.width), points: points.count)
        }

        // During a batched update a visible label can still belong to the
        // previous layer, even when the new point has the same identifier.
        private func canActivate(_ view: LabelAnnotationView?, id: String) -> Bool {
            guard pending == nil, let view, let item = annotations[id], !item.needsRefresh else { return false }
            return item.boundLabel === view
        }

        private func configure(_ view: LabelAnnotationView, point: DialectPoint) {
            view.dense = points.count > 1000
            view.layoutCache = view.dense ? layouts : nil
            // Keep all labels, but prevent a name-only point covering a match.
            let z: MKAnnotationViewZPriority = point.tonePattern == nil && !point.reading.isEmpty ? .max : .defaultUnselected
            if view.zPriority != z { view.zPriority = z }
            let id = point.id
            view.configure(point, fontSize: readingSize, labelSize: fontSize, standard: renderedGlyph,
                           compact: gridScale == .compact, overview: gridScale == .overview) { [weak self, weak view] in
                guard let self, self.canActivate(view, id: id) else { return }
                self.choose(id)
            }
        }
        // Spread changes to label content and bounds across run-loop turns.
        // Dirty flags survive a zoom while entering or leaving the pattern view.
        private func refresh(_ map: MKMapView, rescale: Bool = false) {
            refreshTask?.cancel()
            refreshTask = nil
            let rect = map.visibleMapRect
            var visible = [PointAnnotation](), nearby = [PointAnnotation]()
            for annotation in annotations.values {
                if rescale && annotation.point.tonePattern != nil { annotation.needsRefresh = true }
                guard annotation.needsRefresh, let label = annotation.boundLabel else { continue }
                if label.readingView != nil {
                    refreshLabel(annotation)
                } else if rect.contains(MKMapPoint(annotation.coordinate)) {
                    visible.append(annotation)
                } else {
                    nearby.append(annotation)
                }
            }
            visible.append(contentsOf: nearby)
            if visible.count <= 48 || map.window == nil {
                for item in visible { refreshLabel(item) }
                return
            }
            refreshTask = Task { @MainActor [weak self] in
                var deadline = CACurrentMediaTime() + 0.004
                for item in visible {
                    guard !Task.isCancelled, self != nil else { return }
                    self?.refreshLabel(item)
                    if CACurrentMediaTime() >= deadline {
                        try? await Task.sleep(nanoseconds: 4_000_000)
                        deadline = CACurrentMediaTime() + 0.004
                    }
                }
                if !Task.isCancelled { self?.refreshTask = nil }
            }
        }
        private func refreshLabel(_ item: PointAnnotation) {
            guard item.needsRefresh, let view = item.boundLabel else { return }
            item.needsRefresh = false
            configure(view, point: item.point)
        }
        private var renderedGlyph = GlyphStandard.current
        private struct LayoutRequest: Equatable {
            let revision: UUID
            let size, labelSize: Double
            let glyph: GlyphStandard
        }
        var preparingLayouts: Bool { pending != nil || insertionTask != nil }
        #if DEBUG
        private(set) var lastApplySeconds = 0.0
        #endif
        private weak var attachedMap: MKMapView?
        private let deferred = NSHashTable<LabelAnnotationView>.weakObjects()
        private var restoredArea = MKMapRect.null
        private let editors = NSHashTable<LabelAnnotationView>.weakObjects()
        init(choose: @escaping (String) -> Void) {
            self.choose = choose
            super.init()
            NotificationCenter.default.addObserver(self, selector: #selector(releaseOffscreenBuffers(_:)),
                name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        }
        deinit {
            pending?.cancel()
            insertionTask?.cancel()
            refreshTask?.cancel()
            NotificationCenter.default.removeObserver(self)
        }
        @objc private func releaseOffscreenBuffers(_ notification: Notification) {
            guard let map = attachedMap else { return }
            layouts.clear()
            deferred.removeAllObjects()
            let nearby = drawingRect(map)
            restoredArea = nearby
            for point in annotations.values {
                guard let view = point.boundLabel else { continue }
                let visible = nearby.contains(MKMapPoint(point.coordinate))
                view.setDrawingActive(visible)
                if !visible { deferred.add(view) }
            }
        }
        // Keep a generous border for labels whose anchor is outside the screen.
        // Reclaim pixels only on memory pressure: discarding them after every
        // zoom saves memory but forces large synchronous redraws on the next zoom.
        private func drawingRect(_ map: MKMapView, margin: Double = 300) -> MKMapRect {
            let rect = map.visibleMapRect
            return rect.insetBy(dx: -rect.width * margin / max(1, Double(map.bounds.width)),
                                dy: -rect.height * margin / max(1, Double(map.bounds.height)))
        }
        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            // Only a memory warning can defer a label. Reuse the already
            // restored border instead of walking every offscreen view on
            // each pinch frame. Keep enough overlap for a 268 × 180 reading.
            guard deferred.count > 0, !restoredArea.contains(drawingRect(mapView, margin: 180)) else { return }
            let area = drawingRect(mapView)
            restoredArea = area
            for view in deferred.allObjects {
                guard let point = view.annotation as? PointAnnotation else { deferred.remove(view); continue }
                if area.contains(MKMapPoint(point.coordinate)) {
                    view.setDrawingActive(true)
                    deferred.remove(view)
                }
            }
        }
        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            mapViewDidChangeVisibleRegion(mapView)
            let next = scaleForGrids(mapView)
            if next != gridScale && pending == nil {
                gridScale = next
                refresh(mapView, rescale: true)
            }
            (mapView as? CachedAccessibilityMapView)?.invalidateAccessibilitySnapshot()
            // A pan ends with thousands of annotations but normally no
            // editors. Avoid thousands of MapKit view lookups on every zoom.
            for view in editors.allObjects {
                view.releaseInactiveTextView()
                if view.readingView == nil { editors.remove(view) }
            }
            let center = TableLocation(longitude: mapView.centerCoordinate.longitude, latitude: mapView.centerCoordinate.latitude)
            DispatchQueue.main.async { [weak self] in self?.centerChanged(center) }
        }
        func update(_ map: MKMapView, points: [DialectPoint], fit: Int, fontSize: Double = 16, readingSize: Double = 16, revision: UUID? = nil) {
            attachedMap = map
            requestedFit = fit
            let glyph = GlyphStandard.current
            let key = revision.map { LayoutRequest(revision: $0, size: readingSize, labelSize: fontSize, glyph: glyph) }
            if let key, key == pendingKey { return }
            let interrupted = pending != nil
            pending?.cancel()
            pending = nil
            pendingKey = nil
            let fontChanged = self.fontSize != fontSize || self.readingSize != readingSize || renderedGlyph != glyph
            let contentChanged = revision.map { $0 != self.revision } ?? (self.points != points)
            if let key, points.count > 1000, map.window != nil, (contentChanged || fontChanged),
               points.contains(where: { $0.tonePattern == nil && !$0.reading.isEmpty }) {
                refreshTask?.cancel()
                refreshTask = nil
                let cache = layouts
                pendingKey = key
                pending = Task { @MainActor [weak self, weak map] in
                    await cache.prepare(points, size: readingSize, labelSize: fontSize, glyph: glyph)
                    guard !Task.isCancelled, let self, let map, self.pendingKey == key else { return }
                    self.pendingKey = nil; self.pending = nil
                    self.apply(map, points: points, revision: revision, fontSize: fontSize, readingSize: readingSize,
                               glyph: glyph, changed: true, fontChanged: fontChanged)
                }
                return
            }
            apply(map, points: points, revision: revision, fontSize: fontSize, readingSize: readingSize,
                  glyph: glyph, changed: contentChanged || fontChanged || interrupted, fontChanged: fontChanged)
        }
        // MapKit binds and draws the new views on the main run loop, often
        // after addAnnotations has returned. Leave time for a display cycle
        // between batches. Only registered items enter the live index so an
        // interrupted insertion cannot strand points on the following update.
        private func insert(_ added: [PointAnnotation], on map: MKMapView) {
            guard !added.isEmpty else { return }
            guard added.count > 512, map.window != nil else {
                for item in added { annotations[item.point.id] = item }
                map.addAnnotations(added)
                return
            }
            let rect = map.visibleMapRect
            var visible = [PointAnnotation](), other = [PointAnnotation]()
            for item in added {
                if rect.contains(MKMapPoint(item.coordinate)) { visible.append(item) }
                else { other.append(item) }
            }
            let ordered = visible + other
            insertionTask = Task { @MainActor [weak self, weak map] in
                let batchSize = 96
                for start in stride(from: 0, to: ordered.count, by: batchSize) {
                    if start != 0 { try? await Task.sleep(nanoseconds: 18_000_000) }
                    guard !Task.isCancelled, let self else { return }
                    guard let map else { self.insertionTask = nil; return }
                    let batch = Array(ordered[start...].prefix(batchSize))
                    for item in batch { self.annotations[item.point.id] = item }
                    map.addAnnotations(batch)
                    (map as? CachedAccessibilityMapView)?.invalidateAccessibilitySnapshot()
                }
                if !Task.isCancelled { self?.insertionTask = nil }
            }
        }

        private func apply(_ map: MKMapView, points: [DialectPoint], revision: UUID?, fontSize: Double,
                           readingSize: Double, glyph: GlyphStandard, changed: Bool, fontChanged: Bool) {
            #if DEBUG
            let start = CACurrentMediaTime()
            defer { lastApplySeconds = CACurrentMediaTime() - start }
            #endif
            if changed {
                insertionTask?.cancel()
                insertionTask = nil
                renderedGlyph = glyph
                if points.count <= 1000 { layouts.clear() }
                self.fontSize = fontSize; self.readingSize = readingSize
                // Resizing thousands of attached views makes MapKit repeatedly
                // recompute overlapping bounds. Bind dense layer changes in
                // batches, configuring each label before it goes on the map.
                let switchLayer = self.points.count > 512 &&
                    self.points.first?.tonePattern?.mode != points.first?.tonePattern?.mode
                if switchLayer {
                    refreshTask?.cancel()
                    refreshTask = nil
                    deferred.removeAllObjects()
                    editors.removeAllObjects()
                }
                let densityChanged = (self.points.count > 1000) != (points.count > 1000)
                self.points = points; self.revision = revision
                scalesGrids = points.contains { $0.tonePattern?.options.autoScale == true }
                let nextScale = scaleForGrids(map)
                let gridSizeChanged = nextScale != gridScale
                gridScale = nextScale
                // Index references, not copies of every point with its tone data.
                var nextIndex = [String: PointAnnotation]()
                nextIndex.reserveCapacity(points.count)
                var added = [PointAnnotation]()
                for point in points {
                    if !switchLayer, let item = annotations[point.id], item.point.latitude == point.latitude,
                       item.point.longitude == point.longitude {
                        let differs = item.point != point
                        if differs { item.point = point }
                        if differs || fontChanged || densityChanged || gridSizeChanged { item.needsRefresh = true }
                        nextIndex[point.id] = item
                    } else {
                        added.append(PointAnnotation(point))
                    }
                }
                let removed = annotations.values.filter { nextIndex[$0.point.id] !== $0 }
                annotations = nextIndex
                if !removed.isEmpty { map.removeAnnotations(removed) }
                insert(added, on: map)
                refresh(map)
                (map as? CachedAccessibilityMapView)?.invalidateAccessibilitySnapshot()
            }
            if self.fit != requestedFit {
                self.fit = requestedFit
                if let rect = Self.automaticMapRect(points: points, viewport: map.bounds.size, fitMatches: fitMatches) {
                    map.setVisibleMapRect(rect, animated: true)
                }
            }
        }
        // Limit automatic fitting only; user gestures can still zoom in freely.
        // Match the device viewport so its north-to-south extent is at least ~500 km.
        static func automaticMapRect(points: [DialectPoint], viewport: CGSize, fitMatches: Bool = false) -> MKMapRect? {
            guard !points.isEmpty else { return nil }
            // Search zoom still follows the matches. With no matches, or when
            // using the explicit overview action, fit every visible location.
            let matchesOnly = fitMatches && points.contains { !$0.reading.isEmpty }
            var minX = Double.infinity, minY = Double.infinity
            var maxX = -Double.infinity, maxY = -Double.infinity
            for point in points where !matchesOnly || !point.reading.isEmpty {
                let location = MKMapPoint(CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude))
                minX = min(minX, location.x); maxX = max(maxX, location.x)
                minY = min(minY, location.y); maxY = max(maxY, location.y)
            }
            let center = MKMapPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
            let aspect = max(1, viewport.width) / max(1, viewport.height)
            let minimumHeight = 500_000 * MKMapPointsPerMeterAtLatitude(center.coordinate.latitude)
            // Leave breathing room around spread-out results, without adding it to
            // the minimum scale for a single point or a dense cluster.
            let height = max(minimumHeight, (maxY - minY) * 1.25, (maxX - minX) * 1.25 / aspect)
            let width = height * aspect
            return MKMapRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        }
        func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
            (mapView as? CachedAccessibilityMapView)?.invalidateAccessibilitySnapshot()
        }
        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            (mapView as? CachedAccessibilityMapView)?.invalidateAccessibilitySnapshot()
        }
        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let point = annotation as? PointAnnotation else { return nil }
            let view = (mapView.dequeueReusableAnnotationView(withIdentifier: "dialect-label") as? LabelAnnotationView) ?? LabelAnnotationView(annotation: annotation, reuseIdentifier: "dialect-label")
            view.annotation = annotation
            view.mapTouches = (mapView as? CachedAccessibilityMapView)?.mapTouches
            point.label = view
            point.needsRefresh = false
            // Never declutter a tone grid or category by hiding its language point.
            view.clusteringIdentifier = nil
            if view.displayPriority != .required { view.displayPriority = .required }
            view.centerOffset = .zero
            view.canShowCallout = false
            deferred.remove(view)
            view.setDrawingActive(true)
            let id = point.point.id
            view.inspect = { [weak self, weak view] name in
                guard let self, self.canActivate(view, id: id) else { return }
                self.inspect?(name)
            }
            view.beganEditing = { [weak self] editor in self?.editors.add(editor) }
            configure(view, point: point.point)
            return view
        }

    }
}


// MapKit rebuilds its native accessibility array for every element-at-index
// request. With thousands of labels, one traversal repeats that full scan
// thousands of times. Reuse the exact native elements until the map changes.
final class CachedAccessibilityMapView: MKMapView {
    fileprivate let mapTouches = MapTouchObserver(target: nil, action: nil)
    func installTouchObserver() {
        mapTouches.cancelsTouchesInView = false
        mapTouches.delaysTouchesBegan = false
        mapTouches.delaysTouchesEnded = false
        addGestureRecognizer(mapTouches)
    }

    private var accessibilitySnapshot: [Any]?
    private var accessibilityIndices = [ObjectIdentifier: Int]()
    private var hasAccessibilitySnapshot = false
    private func prepareAccessibilitySnapshot() {
        guard !hasAccessibilitySnapshot else { return }
        // Transparent native containers also recompute their full child array
        // for each indexed access. Preserve their actual accessible controls.
        var flattened = [Any]()
        var seen = Set<ObjectIdentifier>()
        func append(_ element: Any) {
            if let view = element as? UIView {
                guard view !== self, seen.insert(ObjectIdentifier(view)).inserted else { return }
                if !view.isAccessibilityElement, let children = view.accessibilityElements, !children.isEmpty {
                    for child in children { append(child) }
                    return
                }
            }
            flattened.append(element)
        }
        if let elements = super.accessibilityElements {
            for element in elements { append(element) }
            accessibilitySnapshot = flattened
        } else { accessibilitySnapshot = nil }
        accessibilityIndices.removeAll(keepingCapacity: true)
        for (index, element) in flattened.enumerated() {
            if let object = element as? NSObject {
                let key = ObjectIdentifier(object)
                if accessibilityIndices[key] == nil { accessibilityIndices[key] = index }
            }
        }
        hasAccessibilitySnapshot = true
    }
    override var accessibilityElements: [Any]? {
        get { prepareAccessibilitySnapshot(); return accessibilitySnapshot }
        set { super.accessibilityElements = newValue; invalidateAccessibilitySnapshot() }
    }
    // NSObject's default indexed accessor fetches and reconnects the entire
    // array on every index. These public container methods keep each access O(1).
    override func accessibilityElementCount() -> Int {
        prepareAccessibilitySnapshot()
        return accessibilitySnapshot?.count ?? 0
    }
    override func accessibilityElement(at index: Int) -> Any? {
        prepareAccessibilitySnapshot()
        guard let elements = accessibilitySnapshot, elements.indices.contains(index) else { return nil }
        return elements[index]
    }
    override func index(ofAccessibilityElement element: Any) -> Int {
        prepareAccessibilitySnapshot()
        guard let object = element as? NSObject else { return NSNotFound }
        return accessibilityIndices[ObjectIdentifier(object)] ?? NSNotFound
    }
    func invalidateAccessibilitySnapshot() {
        guard hasAccessibilitySnapshot else { return }
        hasAccessibilitySnapshot = false
        accessibilitySnapshot = nil
        accessibilityIndices.removeAll(keepingCapacity: true)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        invalidateAccessibilitySnapshot()
    }
}

// Idle annotations use tightly sized drawing layers. Native controls exist only for an
// actual interaction; every point and the complete selectable reading remain.
// Keep the name and reading backing stores tightly sized. A single bitmap for
// their union wastes transparent pixels at every point in a dense map.
private final class MapLabelCanvas: UIControl {
    var grid: MapToneGrid?
    var text = NSAttributedString(string: "")
    var measuredSize = CGSize.zero
    var colors = [UIColor]()
    var contour = [Int]()
    // Dense maps use at most 2x backing pixels for idle labels. Geometry,
    // selectable text and the interactive UIKit controls stay at native scale.
    var dense = false {
        didSet { if dense != oldValue { updateScale() } }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateScale()
    }
    private func updateScale() {
        guard let scale = window?.screen.scale else { return }
        let target = dense ? min(2, scale) : scale
        if contentScaleFactor != target { contentScaleFactor = target; setNeedsDisplay() }
    }
    private let centered: Bool
    private let radius: CGFloat
    private let inset: CGFloat
    init(centered: Bool, radius: CGFloat, inset: CGFloat) {
        self.centered = centered; self.radius = radius; self.inset = inset
        super.init(frame: .zero)
        backgroundColor = .clear; isOpaque = false; contentMode = .redraw
        isUserInteractionEnabled = false; accessibilityElementsHidden = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: MapLabelCanvas, _: UITraitCollection) in view.setNeedsDisplay() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        UIBezierPath(roundedRect: bounds, cornerRadius: radius).addClip()
        if let grid {
            UIColor.secondarySystemBackground.withAlphaComponent(0.97).setFill()
            context.fill(bounds)
            grid.draw(in: context, bounds: bounds)
            context.restoreGState()
            return
        }
        (colors.first ?? .clear).setFill(); context.fill(bounds)
        if colors.count > 1, let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors.map(\.cgColor) as CFArray, locations: nil) {
            context.drawLinearGradient(gradient, start: CGPoint(x: bounds.minX, y: bounds.midY), end: CGPoint(x: bounds.maxX, y: bounds.midY), options: [])
        }
        if centered {
            text.draw(at: CGPoint(x: bounds.midX - measuredSize.width / 2, y: bounds.midY - measuredSize.height / 2))
        } else {
            var area = bounds.insetBy(dx: inset, dy: inset)
            if !contour.isEmpty {
                let width = min(42, area.height * 1.65)
                let rect = CGRect(x: area.minX + 1, y: area.minY + 1, width: width, height: max(1, area.height - 2))
                context.setStrokeColor(AppAccent.uiColor.cgColor)
                context.setLineWidth(1.65)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.addPath(MapTone.path(contour, in: rect))
                context.strokePath()
                area.origin.x += width + 7
                area.size.width -= width + 7
            }
            text.draw(with: area, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }
        context.restoreGState()
    }
}

private final class MapLabelElement: UIAccessibilityElement {
    var activate: (() -> Bool)?
    override func accessibilityActivate() -> Bool { activate?() ?? false }
}

// Immutable after construction. Only the attributed text and its measurements
// are shared, never a UITextView, its selection or a MapKit annotation view.
private final class MapReadingLayout {
    let full, preview: NSAttributedString
    let rect: CGRect
    let point: DialectPoint
    let fontSize: Double
    let standard: GlyphStandard

    func matches(_ other: DialectPoint, size: Double, glyph: GlyphStandard) -> Bool {
        fontSize == size && standard == glyph && point.reading == other.reading &&
            point.toneParts == other.toneParts && point.noteParts == other.noteParts
    }

    init(_ point: DialectPoint, fontSize: Double, standard: GlyphStandard) {
        self.point = point
        self.fontSize = fontSize
        self.standard = standard
        let text = NSMutableAttributedString(string: "")
        let font = GlyphStandard.font(UIFont.systemFont(ofSize: fontSize), standard: standard)
        let parts = point.toneParts ?? [.init(id: 0, base: point.reading, pitch: "", tone: "", stacked: false)]
        for (offset, part) in parts.enumerated() {
            let color = point.noteParts?.contains(offset) == true ? AppTheme.secondaryText : AppTheme.text
            text.append(NSAttributedString(string: part.base, attributes: [.font: font, .foregroundColor: color]))
            if part.stacked {
                let tiny = GlyphStandard.font(UIFont.systemFont(ofSize: fontSize * 0.55), standard: standard)
                let attrs: [NSAttributedString.Key: Any] = [.font: tiny, .foregroundColor: AppTheme.text]
                let width = max((part.pitch as NSString).size(withAttributes: attrs).width, (part.tone as NSString).size(withAttributes: attrs).width) + 2
                let attachment = NSTextAttachment()
                attachment.image = UIGraphicsImageRenderer(size: CGSize(width: width, height: fontSize * 1.35)).image { _ in
                    (part.pitch as NSString).draw(at: .zero, withAttributes: attrs)
                    (part.tone as NSString).draw(at: CGPoint(x: 0, y: fontSize * 0.65), withAttributes: attrs)
                }
                attachment.bounds = CGRect(x: 0, y: -fontSize * 0.25, width: width, height: fontSize * 1.35)
                text.append(NSAttributedString(attachment: attachment))
            } else { text.append(NSAttributedString(string: part.pitch + part.tone, attributes: [.font: font, .foregroundColor: AppTheme.text])) }
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        GlyphStandard.apply(to: text, standard: standard)
        full = text
        let range = (text.string as NSString).rangeOfComposedCharacterSequences(for: NSRange(location: 0, length: min(text.length, 1024)))
        let sample = range.length == text.length ? text : text.attributedSubstring(from: range)
        preview = sample
        rect = sample.boundingRect(with: CGSize(width: 260, height: CGFloat.greatestFiniteMagnitude),
                                   options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }
}

// MapKit reuses a view for many points during a zoom. The name belongs
// to the point's text, size and glyph standard, independent of its reading.
private final class MapNameLayout {
    let text: NSAttributedString
    let size: CGSize

    static func key(_ name: String, size: Double, glyph: GlyphStandard) -> String {
        name + "|" + String(size) + "|" + glyph.rawValue
    }

    init(_ name: String, size: Double, glyph: GlyphStandard) {
        let title = GlyphStandard.attributed(name, font: .systemFont(ofSize: size), standard: glyph)
        title.addAttribute(.foregroundColor, value: UIColor.white, range: NSRange(location: 0, length: title.length))
        self.text = title
        self.size = title.size()
    }
}

private final class MapLayoutCache: @unchecked Sendable {
    private let names = NSCache<NSString, MapNameLayout>()
    private let values = NSCache<NSString, MapReadingLayout>()
    init() {
        names.countLimit = 4000
        names.totalCostLimit = 4 * 1024 * 1024
        values.countLimit = 4000
        values.totalCostLimit = 16 * 1024 * 1024
    }

    func clear() { values.removeAllObjects(); names.removeAllObjects() }

    func nameLayout(_ name: String, key: String, size: Double, glyph: GlyphStandard) -> MapNameLayout {
        if let hit = names.object(forKey: key as NSString) { return hit }
        let layout = MapNameLayout(name, size: size, glyph: glyph)
        names.setObject(layout, forKey: key as NSString, cost: 512 + layout.text.length * 48)
        return layout
    }

    func layout(_ point: DialectPoint, size: Double, glyph: GlyphStandard) -> MapReadingLayout {
        let key = (point.comparisonPitch.map { "pitch:" + $0 } ?? point.id) as NSString
        if let hit = values.object(forKey: key), hit.matches(point, size: size, glyph: glyph) { return hit }
        let result = MapReadingLayout(point, fontSize: size, standard: glyph)
        let cost = 512 + result.full.length * 24 + (point.toneParts?.count ?? 0) * 160
        values.setObject(result, forKey: key, cost: cost)
        return result
    }

    func prepare(_ points: [DialectPoint], size: Double, labelSize: Double, glyph: GlyphStandard) async {
        // Use bounded workers even when the user selects the complete catalog.
        await withTaskGroup(of: Void.self) { group in
            let workers = min(2, ProcessInfo.processInfo.activeProcessorCount)
            for start in 0..<workers {
                group.addTask {
                    for i in stride(from: start, to: points.count, by: workers) {
                        guard !Task.isCancelled else { return }
                        let point = points[i]
                        autoreleasepool {
                            if point.tonePattern?.options.showNames != false {
                                let key = MapNameLayout.key(point.name, size: labelSize, glyph: glyph)
                                _ = self.nameLayout(point.name, key: key, size: labelSize, glyph: glyph)
                            }
                            // Stacked tones draw image attachments on the main thread.
                            guard point.tonePattern == nil, !point.reading.isEmpty, point.toneParts?.contains(where: { $0.stacked }) != true else { return }
                            _ = self.layout(point, size: size, glyph: glyph)
                        }
                    }
                }
            }
        }
    }
}

// A pinch can begin on two different annotations. Each local tap recognizer
// then sees just one finger. Observe the whole map without competing with
// MapKit and retain the decision until the next independent touch sequence.
struct MapTouchSequence {
    private var fingers = 0
    private(set) var suppressTap = false

    mutating func begin(_ count: Int) {
        if fingers == 0 { suppressTap = false }
        fingers += count
        if fingers > 1 { suppressTap = true }
    }
    mutating func end(_ count: Int) -> Bool {
        fingers = max(0, fingers - count)
        return fingers == 0
    }
    mutating func cancel() {
        fingers = 0
        suppressTap = true
    }
}

private final class MapTouchObserver: UIGestureRecognizer {
    private var sequence = MapTouchSequence()
    var suppressTap: Bool { sequence.suppressTap }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        sequence.begin(touches.count)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {}
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if sequence.end(touches.count) { state = .failed }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        sequence.cancel()
        state = .failed
    }
}

private final class MapReadingTap: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
}

final class LabelAnnotationView: MKAnnotationView {
    fileprivate weak var mapTouches: MapTouchObserver?
    var inspect: ((String) -> Void)?
    private var readingName: String?
    private var contour = [Int]()
    private var previousPitch: String?
    private var previousNotes: Set<Int>?
    private weak var readingTap: MapReadingTap?

    fileprivate weak var layoutCache: MapLayoutCache?
    var beganEditing: ((LabelAnnotationView) -> Void)?
    var dense = false {
        didSet { nameCanvas.dense = dense; readingCanvas?.dense = dense }
    }
    private let nameCanvas = MapLabelCanvas(centered: true, radius: 5, inset: 0)
    private var readingCanvas: MapLabelCanvas?
    private var grid: MapToneGrid?
    @objc private func openPattern() {
        if mapTouches?.suppressTap != true, let readingName, grid != nil { inspect?(readingName) }
    }
    private var drawingActive = true
    private var button: UIButton?
    private var nameText = NSAttributedString(string: "")
    private var nameSize = CGSize.zero
    private var nameFrame = CGRect.zero
    private var colors = [UIColor]()
    private var buttonGradient: CAGradientLayer?
    private(set) var readingView: UITextView?
    private var renderedReading = NSAttributedString(string: "")
    private var previewText = NSAttributedString(string: "")
    private var readingFrame = CGRect.zero
    private var readingNeedsScroll = false
    private var lastReadingInteraction: CFTimeInterval = 0
    private var choose: (() -> Void)?
    private var previousReading: String?
    private var previousParts: [ToneDisplay.Part]?
    private var previousFontSize: Double?
    private var previousGlyph = ""
    private var cachedReadingRect = CGRect.zero
    private var glyphLabelKey = ""
    private var previousColor: String?
    private lazy var nameElement: MapLabelElement = {
        let element = MapLabelElement(accessibilityContainer: self)
        element.accessibilityTraits = .button
        element.activate = { [weak self] in self?.choose?(); return true }
        return element
    }()
    private lazy var readingElement: MapLabelElement = {
        let element = MapLabelElement(accessibilityContainer: self)
        element.accessibilityTraits = .staticText
        element.activate = { [weak self] in
            guard let self else { return false }
            if let readingName { inspect?(readingName); return true }
            return readingText.becomeFirstResponder()
        }
        return element
    }()
    var nameButton: UIButton {
        if let button { return button }
        let value = UIButton(type: .system)
        value.titleLabel?.adjustsFontForContentSizeCategory = false
        value.setAttributedTitle(nameText, for: .normal)
        value.frame = nameFrame; value.backgroundColor = colors.first
        value.layer.cornerRadius = 5; value.clipsToBounds = true
        let gradient = CAGradientLayer()
        gradient.colors = colors.map(\.cgColor); gradient.isHidden = colors.count <= 1
        gradient.startPoint = CGPoint(x: 0, y: 0.5); gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.frame = value.bounds; value.layer.insertSublayer(gradient, at: 0)
        buttonGradient = gradient
        value.addTarget(self, action: #selector(openDetails), for: .touchUpInside)
        value.accessibilityLabel = nameElement.accessibilityLabel
        value.accessibilityIdentifier = nameElement.accessibilityIdentifier
        addSubview(value); button = value; nameCanvas.isHidden = true; updateAccessibility()
        return value
    }
    @objc private func openReading() {
        guard mapTouches?.suppressTap != true, let name = readingName, readingView?.selectedRange.length == 0 else { return }
        inspect?(name)
    }
    private func updateReadingTap(_ text: UITextView) {
        if readingName == nil {
            if let readingTap { text.removeGestureRecognizer(readingTap); self.readingTap = nil }
        } else if readingTap == nil {
            let tap = MapReadingTap(target: self, action: #selector(openReading))
            tap.cancelsTouchesInView = false
            tap.delegate = tap
            text.addGestureRecognizer(tap)
            readingTap = tap
        }
    }
    var readingText: UITextView {
        if let readingView { return readingView }
        let text = UITextView()
        text.adjustsFontForContentSizeCategory = false
        text.isEditable = false; text.isSelectable = true
        // A long annotation still scrolls with one finger. Two belong to the map.
        text.panGestureRecognizer.maximumNumberOfTouches = 1
        text.textContainerInset = UIEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        text.textContainer.lineFragmentPadding = 0
        text.textContainer.maximumNumberOfLines = 0
        text.textContainer.lineBreakMode = .byCharWrapping
        text.textColor = AppTheme.text; text.backgroundColor = MapReadingAppearance.background
        text.layer.cornerRadius = 4
        text.attributedText = renderedReading
        text.frame = readingFrame; text.isScrollEnabled = readingNeedsScroll
        text.accessibilityIdentifier = readingElement.accessibilityIdentifier
        text.accessibilityLabel = readingElement.accessibilityLabel
        updateReadingTap(text)
        addSubview(text); readingView = text; readingCanvas?.isHidden = true
        beganEditing?(self)
        if window != nil { MapTextGestureGate.install(above: self) }
        updateAccessibility()
        return text
    }
    private func updateAccessibility() {
        let name: Any = button.map { $0 as Any } ?? nameElement
        let reading: Any = readingView.map { $0 as Any } ?? readingElement
        if nameFrame.isEmpty { accessibilityElements = [reading] }
        else { accessibilityElements = readingFrame.isEmpty ? [name] : [reading, name] }
        var parent = superview
        while let view = parent {
            if let map = view as? CachedAccessibilityMapView { map.invalidateAccessibilitySnapshot(); break }
            parent = view.superview
        }
    }
    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        traitOverrides.preferredContentSizeCategory = .large
        backgroundColor = .clear; isOpaque = false
        isUserInteractionEnabled = true; isAccessibilityElement = false
        addSubview(nameCanvas)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func setDrawingActive(_ active: Bool) {
        guard drawingActive != active else { return }
        drawingActive = active
        nameCanvas.isHidden = !active || button != nil
        readingCanvas?.isHidden = !active || readingView != nil
        if active {
            nameCanvas.setNeedsDisplay(); readingCanvas?.setNeedsDisplay()
        } else {
            // Reconstructible pixels only. Keep all annotations, complete text,
            // accessibility and an active native text selection intact.
            nameCanvas.layer.contents = nil; readingCanvas?.layer.contents = nil
        }
    }
    private func updateCanvases(redrawName: Bool, redrawReading: Bool) {
        nameCanvas.measuredSize = nameSize
        nameCanvas.text = nameText; nameCanvas.colors = colors; nameCanvas.frame = nameFrame
        nameCanvas.isHidden = !drawingActive || button != nil
        if readingFrame.isEmpty {
            readingCanvas?.removeFromSuperview(); readingCanvas = nil
        } else {
            if readingCanvas == nil {
                let canvas = MapLabelCanvas(centered: false, radius: 4, inset: 4)
                canvas.dense = dense
                canvas.colors = [MapReadingAppearance.background]
                canvas.addTarget(self, action: #selector(openPattern), for: .touchUpInside)
                insertSubview(canvas, at: 0); readingCanvas = canvas
            }
            readingCanvas?.grid = grid
            readingCanvas?.isUserInteractionEnabled = grid != nil
            readingCanvas?.contour = contour
            readingCanvas?.text = previewText; readingCanvas?.frame = readingFrame
            readingCanvas?.isHidden = !drawingActive || readingView != nil
        }
        if redrawName { nameCanvas.setNeedsDisplay() }
        if redrawReading { readingCanvas?.setNeedsDisplay() }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil && readingView != nil { MapTextGestureGate.install(above: self) }
    }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01, isUserInteractionEnabled else { return nil }
        let selecting = readingView?.isFirstResponder == true
        guard bounds.contains(point) || selecting else { return nil }
        if !readingFrame.isEmpty, readingFrame.contains(point) || selecting {
            if grid != nil { return readingCanvas }
            lastReadingInteraction = CACurrentMediaTime()
            let text = readingText
            if let hit = text.hitTest(convert(point, to: text), with: event) { return hit }
        }
        guard !nameFrame.isEmpty, nameFrame.contains(point) else { return nil }
        let name = nameButton
        return name.hitTest(convert(point, to: name), with: event)
    }
    @objc private func openDetails() {
        if mapTouches?.suppressTap != true { choose?() }
    }
    func releaseInactiveTextView() {
        guard let text = readingView, !text.isFirstResponder, text.selectedRange.length == 0, text.contentOffset == .zero,
              CACurrentMediaTime() - lastReadingInteraction > 2,
              !(text.gestureRecognizers ?? []).contains(where: { $0.state == .began || $0.state == .changed }) else { return }
        readingTap = nil
        text.removeFromSuperview(); readingView = nil; readingCanvas?.isHidden = !drawingActive; updateAccessibility()
    }
    override func prepareForReuse() {
        super.prepareForReuse()
        readingTap = nil; readingName = nil
        // Idle canvases already expose their own accessibility elements.
        guard readingView != nil || button != nil else { return }
        readingView?.resignFirstResponder(); readingView?.removeFromSuperview(); readingView = nil
        button?.removeFromSuperview(); button = nil; buttonGradient = nil
        nameCanvas.isHidden = !drawingActive; readingCanvas?.isHidden = !drawingActive; updateAccessibility()
    }
    func configure(_ point: DialectPoint, fontSize: Double, labelSize: Double = 16,
                   standard: GlyphStandard = .current, compact: Bool = false, overview: Bool = false, choose: @escaping () -> Void) {
        self.choose = choose
        let glyph = standard.rawValue
        let showName = point.tonePattern?.options.showNames ?? true
        let titleText = showName ? point.name : ""
        let labelKey = MapNameLayout.key(titleText, size: labelSize, glyph: standard)
        let scale: MapToneScale = overview ? .overview : (compact ? .compact : .full)
        let redrawName = glyphLabelKey != labelKey || previousColor != point.color
        var redrawReading = grid?.pattern != point.tonePattern || (grid != nil && grid?.scale != scale)
        if redrawReading {
            grid = point.tonePattern.map { MapToneGrid(pattern: $0, scale: scale) }
        }
        nameElement.accessibilityLabel = point.name
        nameElement.accessibilityIdentifier = "map-name-" + point.id
        if glyphLabelKey != labelKey {
            glyphLabelKey = labelKey
            let title = layoutCache?.nameLayout(titleText, key: labelKey, size: labelSize, glyph: standard)
                ?? MapNameLayout(titleText, size: labelSize, glyph: standard)
            nameSize = title.size
            nameText = title.text; button?.setAttributedTitle(title.text, for: .normal)
        }
        button?.accessibilityLabel = point.name; button?.accessibilityIdentifier = nameElement.accessibilityIdentifier
        if previousColor != point.color {
            previousColor = point.color
            colors = TableColors.hexes(point.color).map { TableColors.uiColor($0) }
            if colors.isEmpty { colors = [TableColors.uiColor("#008080")] }
            button?.backgroundColor = colors.first
            buttonGradient?.colors = colors.map(\.cgColor); buttonGradient?.isHidden = colors.count <= 1
        }
        readingName = point.opensReading == true ? point.name : nil
        readingElement.accessibilityTraits = readingName == nil ? .staticText : .button
        let textChanged = previousPitch != point.comparisonPitch || previousNotes != point.noteParts || previousReading != point.reading || previousParts != point.toneParts || previousFontSize != fontSize || previousGlyph != glyph
        previousNotes = point.noteParts
        previousPitch = point.comparisonPitch
        contour = point.comparisonPitch.map(MapTone.levels) ?? []
        if grid != nil || point.reading.isEmpty {
            readingTap = nil
            if previousReading != nil || readingView != nil {
                redrawReading = true
                previousReading = nil; previousParts = nil
                readingView?.resignFirstResponder()
                readingView?.removeFromSuperview(); readingView = nil
                renderedReading = NSAttributedString(string: ""); previewText = renderedReading
                cachedReadingRect = .zero
            }
        } else if textChanged {
            let layout = layoutCache?.layout(point, size: fontSize, glyph: standard)
                ?? MapReadingLayout(point, fontSize: fontSize, standard: standard)
            let contentChanged = previousReading != point.reading
            let text = layout.full
            renderedReading = text
            previewText = layout.preview
            cachedReadingRect = layout.rect
            if let readingView {
                let selection = readingView.selectedRange
                readingView.attributedText = text
                if !contentChanged && NSMaxRange(selection) <= text.length { readingView.selectedRange = selection }
                if contentChanged { readingView.setContentOffset(.zero, animated: false) }
            }
            previousReading = point.reading; previousParts = point.toneParts; previousFontSize = fontSize; previousGlyph = glyph
            redrawReading = true
        }
        if let readingView { updateReadingTap(readingView) }
        let readingLabel = point.tonePattern?.mode == .category ? point.reading : (point.tonePattern?.summary ?? point.reading)
        let label = readingLabel.isEmpty ? "—" : readingLabel
        readingElement.accessibilityLabel = showName ? label : point.name + " · " + label
        readingElement.accessibilityIdentifier = "map-reading-" + point.id
        readingView?.accessibilityLabel = point.reading; readingView?.accessibilityIdentifier = readingElement.accessibilityIdentifier
        let nameWidth = showName ? nameSize.width + 12 : 0
        let nameHeight = showName ? max(nameSize.height, CGFloat(labelSize) * 1.4) : 0
        let graphWidth: CGFloat = contour.isEmpty ? 0 : min(42, ceil(cachedReadingRect.height) * 1.65) + 7
        let readingWidth = grid?.size.width ?? (point.reading.isEmpty ? 0 : min(268, ceil(cachedReadingRect.width) + 8 + graphWidth))
        let readingHeight = grid?.size.height ?? (point.reading.isEmpty ? 0 : min(180, ceil(cachedReadingRect.height) + 8))
        let size = CGSize(width: max(nameWidth, readingWidth), height: nameHeight + readingHeight)
        if bounds.size != size { bounds = CGRect(origin: .zero, size: size) }
        nameFrame = CGRect(x: (size.width - nameWidth) / 2, y: 0, width: nameWidth, height: nameHeight)
        readingFrame = readingHeight == 0 ? .zero : CGRect(x: (size.width - readingWidth) / 2, y: nameHeight, width: readingWidth, height: readingHeight)
        readingNeedsScroll = renderedReading.length > previewText.length || ceil(cachedReadingRect.height) + 8 > readingHeight
        button?.frame = nameFrame; buttonGradient?.frame = button?.bounds ?? .zero
        readingView?.frame = readingFrame; readingView?.isScrollEnabled = readingNeedsScroll
        nameElement.accessibilityFrameInContainerSpace = nameFrame
        readingElement.accessibilityFrameInContainerSpace = readingFrame
        if collisionMode != .rectangle { collisionMode = .rectangle }
        updateAccessibility()
        updateCanvases(redrawName: redrawName, redrawReading: redrawReading)
    }
}

/// Only protect native text selection from competing single-finger presses.
/// Pinch, rotation and other map gestures must receive the very first finger,
/// even when it lands on the text of a reading.
private final class MapTextGestureGate: NSObject, UIGestureRecognizerDelegate {
    private static var associationKey: UInt8 = 0
    private weak var original: UIGestureRecognizerDelegate?
    init(original: UIGestureRecognizerDelegate?) { self.original = original }
    static func install(above view: UIView) {
        var parent = view.superview
        while let ancestor = parent {
            for gesture in ancestor.gestureRecognizers ?? [] where !(gesture.delegate is MapTextGestureGate) {
                guard (gesture as? UITapGestureRecognizer)?.numberOfTouchesRequired == 1
                        || (gesture as? UILongPressGestureRecognizer)?.numberOfTouchesRequired == 1 else { continue }
                let gate = MapTextGestureGate(original: gesture.delegate)
                objc_setAssociatedObject(gesture, &associationKey, gate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                gesture.delegate = gate
            }
            if ancestor is MKMapView { break }
            parent = ancestor.superview
        }
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var ancestor = touch.view
        while let view = ancestor {
            if view is UITextView, view.superview is LabelAnnotationView { return false }
            ancestor = view.superview
        }
        return original?.gestureRecognizer?(gestureRecognizer, shouldReceive: touch) ?? true
    }
    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }
    override func forwardingTarget(for selector: Selector!) -> Any? {
        if original?.responds(to: selector) == true { return original }
        return super.forwardingTarget(for: selector)
    }
}
