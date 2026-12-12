import SwiftUI
import MapKit

/// Read UIKit's current layout at touch time, rather than a previous SwiftUI preference pass.
@MainActor final class MapTouchRegions: ObservableObject {
    private let views = NSHashTable<UIView>.weakObjects()
    func register(_ view: UIView) { views.add(view) }
    func contains(_ point: CGPoint, in window: UIWindow) -> Bool {
        views.allObjects.contains { view in
            view.window === window && !view.isHidden && view.alpha > 0 &&
                view.convert(view.bounds, to: window).contains(point)
        }
    }
}

struct MapTouchRegion: UIViewRepresentable {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let regions: MapTouchRegions
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        regions.register(view)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

/// MKMapView wrapped for SwiftUI: tap to pick, long-press to delete a route vertex, and a polyline
/// for path mode. The newer SwiftUI Map API cannot report arbitrary taps on iOS 16.
enum ConsoleMapStyle: String, CaseIterable, Identifiable {
    case standard, satellite, hybrid
    var id: Self { self }
    var title: String { switch self { case .standard: return L10n.text("标准"); case .satellite: return L10n.text("卫星"); case .hybrid: return L10n.text("混合") } }
    var configuration: MKMapConfiguration {
        switch self {
        case .standard: return MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        case .satellite: return MKImageryMapConfiguration()
        case .hybrid: return MKHybridMapConfiguration()
        }
    }
}

struct MapPicker: UIViewRepresentable {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @Environment(\.colorScheme) private var colorScheme
    var target: CLLocationCoordinate2D
    var route: [CLLocationCoordinate2D]
    var mode: TargetMode
    var style: ConsoleMapStyle = .standard
    var drawing = false
    /// False after the user clears the target: keep the camera, hide the pin.
    var showsTarget = true
    var showsSystemLocation = false
    /// nil 表示关闭偏移；0 表示开关开启但半径为零。范围圈与上报精度无关。
    var offsetRadiusMeters: Double? = nil
    var onMapLocationChange: ((MapLocationObservation?) -> Void)? = nil
    /// Increment to ask the map to centre on the target again.
    var cameraCenter: CLLocationCoordinate2D? = nil
    var recenterToken: Int
    /// SwiftUI glass surfaces render above the map. Never treat their touches as map selection.
    var allowsSelection = true
    var selectionBounds: CGRect?
    var excludedRegions: [CGRect] = []
    var isPointObscured: ((CGPoint, UIWindow) -> Bool)? = nil
    var onCloseRoute: (() -> Bool)? = nil
    var onDrawRoute: (([CLLocationCoordinate2D]) -> Void)? = nil
    var onTap: (CLLocationCoordinate2D) -> Void
    var onLongPress: (CLLocationCoordinate2D) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.showsCompass = false
        map.pointOfInterestFilter = .excludingAll
        map.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        map.preferredConfiguration = style.configuration
        context.coordinator.drawnStyle = style
        map.tintColor = .systemBlue
        map.accessibilityIdentifier = "console.map"

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.numberOfTapsRequired = 1
        tap.delegate = context.coordinator
        tap.cancelsTouchesInView = false
        map.addGestureRecognizer(tap)
        context.coordinator.tapRecognizer = tap

        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        press.minimumPressDuration = 0.5
        press.delegate = context.coordinator
        map.addGestureRecognizer(press)
        context.coordinator.pressRecognizer = press
        let draw = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDrawing(_:)))
        draw.minimumNumberOfTouches = 1
        draw.maximumNumberOfTouches = 1
        draw.delegate = context.coordinator
        draw.isEnabled = false
        map.addGestureRecognizer(draw)
        context.coordinator.drawRecognizer = draw

        context.coordinator.mapView = map
        context.coordinator.updateInteraction(on: map)
        context.coordinator.lastRecenterToken = recenterToken
        map.setRegion(MKCoordinateRegion(center: target, latitudinalMeters: 4000, longitudinalMeters: 4000), animated: false)
        return map
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        context.coordinator.parent = self
        mapView.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        if context.coordinator.drawnStyle != style {
            mapView.preferredConfiguration = style.configuration
            context.coordinator.drawnStyle = style
        }
        context.coordinator.updateInteraction(on: mapView)
        mapView.showsUserLocation = showsSystemLocation

        if context.coordinator.lastRecenterToken != recenterToken {
            context.coordinator.lastRecenterToken = recenterToken
            context.coordinator.recenter(on: mapView, target: target, cameraCenter: cameraCenter,
                                         animated: !UIAccessibility.isReduceMotionEnabled)
        }

        context.coordinator.rebuild(on: mapView, target: target, route: route, mode: mode,
                                    showsTarget: showsTarget, offsetRadiusMeters: offsetRadiusMeters)
        context.coordinator.updateUserLocationVisibility(on: mapView)
    }

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var parent: MapPicker
        weak var mapView: MKMapView?
        var lastRecenterToken = 0
        var drawnStyle: ConsoleMapStyle?
        private var drawnRoute: [CLLocationCoordinate2D] = []
        private var drawnTarget: CLLocationCoordinate2D?
        private var drawnMode: TargetMode = .point
        private var drawnShowsTarget = true
        private var drawnOffsetRadius: Double?
        private var observationPending = false
        weak var tapRecognizer: UITapGestureRecognizer?
        weak var pressRecognizer: UILongPressGestureRecognizer?
        weak var drawRecognizer: UIPanGestureRecognizer?
        private var stroke: [CLLocationCoordinate2D] = []
        private var lastStrokePoint: CGPoint?
        private var strokeOverlay: MKPolyline?

        init(_ parent: MapPicker) {
            self.parent = parent
        }

        func recenter(on mapView: MKMapView, target: CLLocationCoordinate2D,
                      cameraCenter: CLLocationCoordinate2D?, animated: Bool) {
            if let cameraCenter {
                mapView.setCenter(cameraCenter, animated: animated)
            } else {
                mapView.setRegion(MKCoordinateRegion(center: target, latitudinalMeters: 4000,
                                                     longitudinalMeters: 4000), animated: animated)
            }
        }

        func canSelect(at point: CGPoint) -> Bool {
            guard parent.allowsSelection else { return false }
            let window = mapView?.window
            let currentBounds: CGRect? = if let mapView, let window {
                mapView.convert(mapView.bounds, to: window)
            } else { nil }
            let bounds = parent.selectionBounds ?? currentBounds
            guard bounds?.contains(point) == true,
                  !parent.excludedRegions.contains(where: { $0.contains(point) }) else { return false }
            return window.map { !(parent.isPointObscured?(point, $0) ?? false) } ?? true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if gestureRecognizer === drawRecognizer {
                guard let window = mapView?.window else { return false }
                return canSelect(at: touch.location(in: window))
            }
            if let mapView, parent.mode == .path, parent.route.count >= 3 {
                let start = mapView.convert(parent.target, toPointTo: mapView)
                let touchPoint = touch.location(in: mapView)
                if hypot(touchPoint.x - start.x, touchPoint.y - start.y) <= 18 {
                    guard let window = mapView.window else { return false }
                    return canSelect(at: touch.location(in: window))
                }
            }
            var hitView = touch.view
            while let view = hitView {
                // A user-location view can include a large accuracy area. Only its dot is
                // excluded below; the surrounding map must remain available for point picking.
                if let annotation = view as? MKAnnotationView, annotation.annotation is TargetAnnotation {
                    guard let window = mapView?.window else { return false }
                    return canSelect(at: touch.location(in: window))
                }
                hitView = view.superview
            }
            if let mapView, let view = mapView.view(for: mapView.userLocation), !view.isHidden {
                let location = touch.location(in: mapView)
                let centre = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: mapView)
                if hypot(location.x - centre.x, location.y - centre.y) <= 16 { return false }
            }
            guard let window = mapView?.window else { return false }
            return canSelect(at: touch.location(in: window))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === tapRecognizer || other === tapRecognizer else { return false }
            let native = gestureRecognizer === tapRecognizer ? other : gestureRecognizer
            return (native as? UITapGestureRecognizer)?.numberOfTapsRequired == 1
        }

        /// Keep MapKit alive during modal/mode changes; only our editing gestures are gated.
        func updateInteraction(on mapView: MKMapView) {
            mapView.isUserInteractionEnabled = true
            let drawing = parent.drawing && parent.mode == .path
            tapRecognizer?.isEnabled = parent.allowsSelection && !drawing
            pressRecognizer?.isEnabled = parent.allowsSelection && !drawing && parent.mode == .path
            drawRecognizer?.isEnabled = parent.allowsSelection && drawing
            mapView.isScrollEnabled = !drawing
            mapView.isZoomEnabled = !drawing
            if !drawing { clearStroke(on: mapView) }
        }

        @objc func handleDrawing(_ recognizer: UIPanGestureRecognizer) {
            guard let mapView, let window = mapView.window else { return }
            switch recognizer.state {
            case .began:
                guard canSelect(at: recognizer.location(in: window)) else { return }
                clearStroke(on: mapView)
                appendStroke(at: recognizer.location(in: mapView), on: mapView, force: true)
            case .changed:
                guard !stroke.isEmpty, canSelect(at: recognizer.location(in: window)) else { return }
                appendStroke(at: recognizer.location(in: mapView), on: mapView, force: false)
            case .ended:
                if !stroke.isEmpty, canSelect(at: recognizer.location(in: window)) {
                    appendStroke(at: recognizer.location(in: mapView), on: mapView, force: true)
                }
                let points = stroke
                clearStroke(on: mapView)
                if points.count >= 2 { parent.onDrawRoute?(points) }
            case .cancelled, .failed: clearStroke(on: mapView)
            default: break
            }
        }

        private func appendStroke(at point: CGPoint, on mapView: MKMapView, force: Bool) {
            guard stroke.count + parent.route.count < LocationTarget.maxRoutePoints else { return }
            if let last = lastStrokePoint, !force && hypot(last.x - point.x, last.y - point.y) < 4 { return }
            let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
            guard CLLocationCoordinate2DIsValid(coordinate) else { return }
            stroke.append(coordinate)
            lastStrokePoint = point
            if let strokeOverlay { mapView.removeOverlay(strokeOverlay) }
            let points = parent.route + stroke
            let line = MKPolyline(coordinates: points, count: points.count)
            strokeOverlay = line
            mapView.addOverlay(line)
        }

        private func clearStroke(on mapView: MKMapView) {
            if let strokeOverlay { mapView.removeOverlay(strokeOverlay) }
            strokeOverlay = nil
            stroke = []
            lastStrokePoint = nil
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard let mapView, let window = mapView.window, recognizer.state == .ended,
                  canSelect(at: recognizer.location(in: window)) else { return }
            let point = recognizer.location(in: mapView)
            if parent.mode == .path, parent.route.count >= 3 {
                let start = mapView.convert(parent.target, toPointTo: mapView)
                if hypot(point.x - start.x, point.y - start.y) <= 18, parent.onCloseRoute?() == true { return }
            }
            parent.onTap(mapView.convert(point, toCoordinateFrom: mapView))
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard let mapView, let window = mapView.window, recognizer.state == .began,
                  canSelect(at: recognizer.location(in: window)) else { return }
            let point = recognizer.location(in: mapView)
            parent.onLongPress(mapView.convert(point, toCoordinateFrom: mapView))
        }

        func rebuild(on mapView: MKMapView, target: CLLocationCoordinate2D,
                     route: [CLLocationCoordinate2D], mode: TargetMode, showsTarget: Bool,
                     offsetRadiusMeters: Double? = nil) {
            let targetMoved = drawnTarget == nil ||
                abs((drawnTarget?.latitude ?? 0) - target.latitude) > 1e-9 ||
                abs((drawnTarget?.longitude ?? 0) - target.longitude) > 1e-9
            let routeChanged = route.count != drawnRoute.count || mode != drawnMode ||
                zip(route, drawnRoute).contains { abs($0.latitude - $1.latitude) > 1e-9 || abs($0.longitude - $1.longitude) > 1e-9 }
            let visibilityChanged = showsTarget != drawnShowsTarget
            let offsetChanged = offsetRadiusMeters != drawnOffsetRadius

            guard targetMoved || routeChanged || visibilityChanged || offsetChanged else { return }

            if targetMoved {
                for pin in mapView.annotations.compactMap({ $0 as? TargetAnnotation }) { pin.coordinate = target }
            }
            if routeChanged || visibilityChanged {
                mapView.removeOverlays(mapView.overlays.filter { $0 is MKPolyline })
            }
            if (routeChanged || visibilityChanged) && showsTarget && mode == .path && route.count >= 2 {
                let polyline = MKPolyline(coordinates: route, count: route.count)
                mapView.addOverlay(polyline)
            }

            // 范围圈固定在原始选点，不跟随随机发送坐标，也不绑定定位精度。
            drawOffsetCircle(on: mapView, center: target,
                               radius: showsTarget && mode == .point ? offsetRadiusMeters : nil)

            drawnTarget = target
            drawnRoute = route
            drawnMode = mode
            drawnShowsTarget = showsTarget
            drawnOffsetRadius = offsetRadiusMeters
            updateTargetMarker(on: mapView)
            updateOverlap(on: mapView)
        }

        /// 范围小于原生圆点的屏幕尺寸时恢复选点；不放大真实地理范围。
        private func updateTargetMarker(on mapView: MKMapView) {
            guard let target = drawnTarget else { return }
            var visible = drawnShowsTarget
            if drawnMode == .point, let radius = drawnOffsetRadius, radius.isFinite, radius > 0 {
                let circle = MKCircle(center: target, radius: radius)
                let size = mapView.convert(MKCoordinateRegion(circle.boundingMapRect), toRectTo: mapView).size
                visible = visible && min(abs(size.width), abs(size.height)) < TargetAnnotationView.diameter
            }
            let pins = mapView.annotations.filter { $0 is TargetAnnotation }
            pins.forEach { ($0 as? TargetAnnotation)?.title = drawnMode == .path ? L10n.text("路径起点") : L10n.text("目标") }
            if visible && pins.isEmpty {
                let pin = TargetAnnotation()
                pin.coordinate = target
                pin.title = drawnMode == .path ? L10n.text("路径起点") : L10n.text("目标")
                mapView.addAnnotation(pin)
            } else if !visible && !pins.isEmpty {
                mapView.removeAnnotations(pins)
            }
            updateMapAccessibility(on: mapView)
        }

        /// VoiceOver reports the configuration actually applied to the native map.
        private func updateMapAccessibility(on mapView: MKMapView) {
            let description: String
            if !drawnShowsTarget {
                description = L10n.text("未选择目标")
            } else if drawnMode == .point, let radius = drawnOffsetRadius {
                description = L10n.text("\(mapView.annotations.contains { $0 is TargetAnnotation } ? L10n.text("目标标记") : L10n.text("随机偏移范围"))，偏移半径 \(String(format: "%.1f", radius)) 米")
            } else {
                description = drawnMode == .path ? L10n.text("路径，\(drawnRoute.count) 个路径点") : L10n.text("目标标记")
            }
            let style: String
            if mapView.preferredConfiguration is MKHybridMapConfiguration { style = L10n.text("混合") }
            else if mapView.preferredConfiguration is MKImageryMapConfiguration { style = L10n.text("卫星") }
            else { style = L10n.text("标准") }
            let value = "\(style)，\(description)"
            if mapView.accessibilityValue != value { mapView.accessibilityValue = value }
        }

        /// 以米为单位的真实地理范围，随地图缩放；半径为零时不绘制虚假的最小圈。
        private func drawOffsetCircle(on mapView: MKMapView, center: CLLocationCoordinate2D, radius: Double?) {
            let old = mapView.overlays.compactMap { $0 as? OffsetCircle }.first
            guard let radius, radius.isFinite, radius > 0, CLLocationCoordinate2DIsValid(center) else {
                if let old { mapView.removeOverlay(old) }
                return
            }
            if let old, abs(old.coordinate.latitude - center.latitude) < 1e-9,
               abs(old.coordinate.longitude - center.longitude) < 1e-9 {
                let previousBounds = old.boundingMapRect
                old.update(center: center, radius: radius)
                if let renderer = mapView.renderer(for: old) as? MKOverlayPathRenderer {
                    renderer.invalidatePath()
                    renderer.setNeedsDisplay(previousBounds.union(old.boundingMapRect))
                }
            } else {
                if let old { mapView.removeOverlay(old) }
                mapView.addOverlay(OffsetCircle(center: center, radius: radius), level: .aboveRoads)
            }
        }

        func updateUserLocationVisibility(on mapView: MKMapView) {
            let fix = mapView.userLocation.location.flatMap { ReportedLocation($0) }
            mapView.view(for: mapView.userLocation)?.isHidden = !mapView.showsUserLocation || fix?.isVisible(at: Date()) != true
            updateOverlap(on: mapView)
            updateMapAccessibility(on: mapView)
        }

        func mapView(_ mapView: MKMapView, didUpdate userLocation: MKUserLocation) {
            updateUserLocationVisibility(on: mapView)
            publishMapObservation(on: mapView)
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            if view.annotation is MKUserLocation, let annotation = view.annotation {
                mapView.deselectAnnotation(annotation, animated: false)
            }
        }

        func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
            if views.contains(where: { $0.annotation is MKUserLocation }) {
                publishMapObservation(on: mapView)
            }
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            updateTargetMarker(on: mapView)
            updateOverlap(on: mapView)
            publishMapObservation(on: mapView)
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            updateTargetMarker(on: mapView)
        }

        private func publishMapObservation(on mapView: MKMapView) {
            guard parent.onMapLocationChange != nil, !observationPending else { return }
            observationPending = true
            // Sample after MapKit has placed its native annotation view. Never move that view.
            DispatchQueue.main.async { [weak self, weak mapView] in
                guard let self else { return }
                self.observationPending = false
                guard let mapView else { return }
                var markerCoordinate: CLLocationCoordinate2D?
                if let view = mapView.view(for: mapView.userLocation),
                   let container = view.superview, !view.isHidden, !view.bounds.isEmpty {
                    let anchor = mapView.convert(view.center, from: container)
                    if anchor.x.isFinite && anchor.y.isFinite {
                        markerCoordinate = mapView.convert(anchor, toCoordinateFrom: mapView)
                    }
                }
                self.parent.onMapLocationChange?(MapLocationObservation(
                    location: mapView.userLocation.location, markerCoordinate: markerCoordinate))
            }
        }

        private func updateOverlap(on mapView: MKMapView) {
            for target in mapView.annotations.compactMap({ $0 as? TargetAnnotation }) {
                guard let view = mapView.view(for: target) as? TargetAnnotationView else { continue }
                let targetPoint = mapView.convert(target.coordinate, toPointTo: mapView)
                let fix = mapView.userLocation.location.flatMap { ReportedLocation($0) }
                let overlaps = mapView.showsUserLocation && fix?.isVisible(at: Date()) == true && fix.map {
                    let reportedPoint = mapView.convert($0.coordinate, toPointTo: mapView)
                    return hypot(reportedPoint.x - targetPoint.x, reportedPoint.y - targetPoint.y) < 22
                } == true
                view.showsReportedCentre = overlaps
            }
        }


        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let circle = overlay as? OffsetCircle {
                let renderer = OffsetCircleRenderer(overlay: circle)
                renderer.fillColor = UIColor(AppTheme.cyan).withAlphaComponent(0.12)
                renderer.strokeColor = UIColor(AppTheme.cyan).withAlphaComponent(0.45)
                renderer.lineWidth = 1
                return renderer
            }
            if let polyline = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: polyline)
                renderer.strokeColor = UIColor(AppTheme.cyan)
                renderer.lineWidth = 5
                renderer.lineJoin = .round
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation {
                let identifier = "system-user-location"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? MKUserLocationView
                    ?? MKUserLocationView(annotation: annotation, reuseIdentifier: identifier)
                view.annotation = annotation
                view.tintColor = .systemBlue
                view.displayPriority = .required
                view.zPriority = .max
                view.canShowCallout = false
                view.isEnabled = false
                view.accessibilityIdentifier = "console.reported.marker"
                view.accessibilityLabel = L10n.text("系统定位")
                let fix = (annotation as? MKUserLocation)?.location.flatMap { ReportedLocation($0) }
                view.isHidden = !mapView.showsUserLocation || fix?.isVisible(at: Date()) != true
                return view
            }
            let identifier = "target"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? TargetAnnotationView
                ?? TargetAnnotationView(annotation: annotation, reuseIdentifier: identifier)
            view.annotation = annotation
            view.canShowCallout = false
            view.displayPriority = .required
            view.accessibilityLabel = annotation.title ?? L10n.text("目标位置")
            view.accessibilityIdentifier = "console.target.marker"
            DispatchQueue.main.async { [weak self, weak mapView] in
                if let mapView { self?.updateOverlap(on: mapView) }
            }
            return view
        }
    }
}

/// The centre of the reticle is the exact map coordinate; no continuous animation.
final class TargetAnnotation: MKPointAnnotation {}

/// 与路径折线区分的随机偏移范围。
final class OffsetCircle: NSObject, MKOverlay {
    private var circle: MKCircle
    var coordinate: CLLocationCoordinate2D { circle.coordinate }
    var boundingMapRect: MKMapRect { circle.boundingMapRect }
    var radius: CLLocationDistance { circle.radius }
    init(center: CLLocationCoordinate2D, radius: CLLocationDistance) {
        circle = MKCircle(center: center, radius: radius)
        super.init()
    }
    func update(center: CLLocationCoordinate2D, radius: CLLocationDistance) {
        circle = MKCircle(center: center, radius: radius)
    }
}

private final class OffsetCircleRenderer: MKOverlayPathRenderer {
    override func createPath() {
        path = CGPath(ellipseIn: rect(for: overlay.boundingMapRect), transform: nil)
    }
}

/// 与系统蓝点接近的目标标记；可辨识的随机范围圈替代中心点。
private final class TargetAnnotationView: MKAnnotationView {
    static let diameter: CGFloat = 22
    private let core = UIView()
    private let dot = UIView()
    var showsReportedCentre = false {
        didSet {
            core.backgroundColor = showsReportedCentre ? .clear : UIColor(AppTheme.accent)
            core.layer.borderColor = (showsReportedCentre ? UIColor(AppTheme.accent) : .white).cgColor
            dot.isHidden = showsReportedCentre
        }
    }
    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        let size = Self.diameter
        frame = CGRect(x: 0, y: 0, width: size, height: size)
        isAccessibilityElement = true

        let coreSize = size
        core.frame = CGRect(x: (size - coreSize) / 2, y: (size - coreSize) / 2, width: coreSize, height: coreSize)
        core.backgroundColor = UIColor(AppTheme.accent)
        core.layer.cornerRadius = coreSize / 2
        core.layer.borderColor = UIColor.white.cgColor
        core.layer.borderWidth = 2.5
        core.isUserInteractionEnabled = false
        addSubview(core)

        dot.frame = CGRect(x: (size - 4) / 2, y: (size - 4) / 2, width: 4, height: 4)
        dot.backgroundColor = .white
        dot.layer.cornerRadius = 2
        dot.isUserInteractionEnabled = false
        addSubview(dot)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

extension CLLocationCoordinate2D {
    var isValid: Bool { CLLocationCoordinate2DIsValid(self) }
}
