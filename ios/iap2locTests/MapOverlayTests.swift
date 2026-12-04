import XCTest
import MapKit
import SwiftUI
@testable import iap2loc

@MainActor
final class MapOverlayTests: XCTestCase {
    func testDisclaimerEndUsesTheVisibleScrollAreaAndTrailingPadding() {
        XCTAssertFalse(DisclaimerReadingProgress.reachedEnd(contentHeight: 2000, offsetY: 0,
            viewportHeight: 700, bottomInset: 34), "opening the document is not reading its end")
        XCTAssertFalse(DisclaimerReadingProgress.reachedEnd(contentHeight: 2000, offsetY: 1300,
            viewportHeight: 700, bottomInset: 34), "the safe area must not count as visible text")
        XCTAssertTrue(DisclaimerReadingProgress.reachedEnd(contentHeight: 2000, offsetY: 1314,
            viewportHeight: 700, bottomInset: 34), "a fully visible end marker needs no extra bounce")
        XCTAssertTrue(DisclaimerReadingProgress.reachedEnd(contentHeight: 2000, offsetY: 1334,
            viewportHeight: 700, bottomInset: 34))
        XCTAssertFalse(DisclaimerReadingProgress.reachedEnd(contentHeight: 0, offsetY: 0,
            viewportHeight: 700, bottomInset: 0), "an unlaid-out document must not count as read")
        XCTAssertFalse(DisclaimerReadingProgress.reachedEnd(contentHeight: 2000, offsetY: 2000,
            viewportHeight: 0, bottomInset: 0))
    }

    func testFullPanelRequiresTwoSeparateDownwardPullsAfterReachingTop() {
        var state = PanelTopPullState()
        let down = CGPoint(x: 0, y: 100)
        XCTAssertFalse(state.finish(startedAtTop: false, endedAtTop: true, translation: down))
        XCTAssertFalse(state.finish(startedAtTop: true, endedAtTop: true, translation: down))
        XCTAssertTrue(state.finish(startedAtTop: true, endedAtTop: true, translation: down))
        XCTAssertFalse(state.armed)
        XCTAssertFalse(state.finish(startedAtTop: true, endedAtTop: true, translation: down))
        XCTAssertFalse(state.finish(startedAtTop: true, endedAtTop: false, translation: CGPoint(x: 0, y: -100)))
        XCTAssertFalse(state.finish(startedAtTop: true, endedAtTop: true, translation: down), "scrolling away disarms collapse")
        XCTAssertFalse(state.finish(startedAtTop: true, endedAtTop: true, translation: CGPoint(x: 100, y: 10)))
        XCTAssertFalse(state.armed, "horizontal control tracking must never collapse the panel")
    }

    func testNativeModePickerRemainsInteractiveAndReportsLockedAttempts() {
        var selection = TargetMode.point
        var feedback = 0
        let binding = Binding(get: { selection }, set: { selection = $0 })
        let options = [("单点", TargetMode.point), ("路径", .path)]
        let picker = NativeSegmentPicker(options: options, selection: binding, identifier: "test", locked: true, onLockedTap: { feedback += 1 })
        let coordinator = picker.makeCoordinator()
        let control = ModeSegmentedControl(items: ["单点", "路径"])
        XCTAssertTrue(control.isEnabled)
        control.selectedSegmentIndex = 1
        coordinator.changed(control)
        XCTAssertEqual(selection, .point)
        XCTAssertEqual(control.selectedSegmentIndex, 0)
        XCTAssertEqual(feedback, 1)
        coordinator.parent = NativeSegmentPicker(options: options, selection: binding, identifier: "test")
        control.selectedSegmentIndex = 1
        coordinator.changed(control)
        XCTAssertEqual(selection, .path)
    }

    func testNativeSegmentsPreserveTrackingPreviewAcrossUnchangedModelRefreshes() {
        var selection = true
        let picker = NativeSegmentPicker(options: [("循环", true), ("停止", false)],
            selection: Binding(get: { selection }, set: { selection = $0 }), identifier: "test")
        let coordinator = picker.makeCoordinator()
        let control = ModeSegmentedControl(items: ["循环", "停止"])
        coordinator.synchronizeSelection(on: control)
        XCTAssertEqual(control.selectedSegmentIndex, 0)
        control.selectedSegmentIndex = 1 // UIKit is previewing the drag; no valueChanged yet.
        coordinator.synchronizeSelection(on: control)
        XCTAssertEqual(control.selectedSegmentIndex, 1, "a location refresh must not reset the thumb")
        coordinator.changed(control)
        coordinator.synchronizeSelection(on: control)
        XCTAssertFalse(selection)
        XCTAssertEqual(control.selectedSegmentIndex, 1)
        selection = true // An actual external edit must still update the native control.
        coordinator.synchronizeSelection(on: control)
        XCTAssertEqual(control.selectedSegmentIndex, 0)
    }

    func testDisclaimerIncludesTheEntireBundledBilingualDocument() throws {
        let text = try XCTUnwrap(DisclaimerDocument.text)
        XCTAssertTrue(text.contains("## 1. 软件性质"))
        XCTAssertTrue(text.contains("## 1. Nature of the Software"))
        XCTAssertTrue(text.contains("**Developer:** D1ngtalk"))
        XCTAssertFalse(text.contains("[Developer Name]"))
        XCTAssertTrue(text.contains("## 9. 联系方式"))
        XCTAssertTrue(text.contains("## 9. Contact Information"))
        XCTAssertTrue(text.contains("End of Disclaimer / 声明结束"))
    }

    func testPickingUsesLiveBoundsOnFirstLayoutAndAfterPanelCollapse() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        let map = MKMapView(frame: window.bounds)
        window.addSubview(map)
        let regions = MapTouchRegions()
        let panel = UIView(frame: CGRect(x: 12, y: 180, width: 366, height: 580))
        window.addSubview(panel)
        regions.register(panel)
        let picker = MapPicker(target: .init(latitude: 31, longitude: 121), route: [], mode: .point,
            recenterToken: 0, isPointObscured: { regions.contains($0, in: $1) },
            onTap: { _ in }, onLongPress: { _ in })
        let coordinator = picker.makeCoordinator()
        coordinator.mapView = map
        // No mode switch or SwiftUI geometry preference is required to pick on first launch.
        XCTAssertTrue(coordinator.canSelect(at: CGPoint(x: 100, y: 140)))
        XCTAssertFalse(coordinator.canSelect(at: CGPoint(x: 100, y: 350)))
        // The same representable/coordinator immediately sees the collapsed panel's real frame.
        panel.frame = CGRect(x: 12, y: 580, width: 366, height: 180)
        coordinator.parent.offsetRadiusMeters = 50
        coordinator.updateInteraction(on: map)
        XCTAssertTrue(coordinator.canSelect(at: CGPoint(x: 100, y: 350)))
        XCTAssertFalse(coordinator.canSelect(at: CGPoint(x: 100, y: 650)))
        coordinator.parent.offsetRadiusMeters = 0
        XCTAssertTrue(coordinator.canSelect(at: CGPoint(x: 100, y: 350)))
        panel.removeFromSuperview()
        XCTAssertTrue(coordinator.canSelect(at: CGPoint(x: 100, y: 650)))
        coordinator.parent.allowsSelection = false
        XCTAssertFalse(coordinator.canSelect(at: CGPoint(x: 100, y: 350)))
        XCTAssertFalse(coordinator.canSelect(at: CGPoint(x: -1, y: 350)))
    }

    private func polylines(_ map: MKMapView) -> [MKPolyline] {
        map.overlays.compactMap { $0 as? MKPolyline }
    }

    private func offsetCircles(_ map: MKMapView) -> [OffsetCircle] {
        map.overlays.compactMap { $0 as? OffsetCircle }
    }

    func testRouteDisappearsInPointModeAndReappearsFromRetainedData() {
        let point = CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737)
        let route = [point, CLLocationCoordinate2D(latitude: 31.2314, longitude: 121.4757)]
        let picker = MapPicker(target: point, route: route, mode: .path, recenterToken: 0, onTap: { _ in }, onLongPress: { _ in })
        let coordinator = picker.makeCoordinator()
        let map = MKMapView()
        for _ in 0..<5 {
            coordinator.rebuild(on: map, target: point, route: route, mode: .path, showsTarget: true)
            XCTAssertEqual(polylines(map).count, 1)
            coordinator.rebuild(on: map, target: point, route: route, mode: .point, showsTarget: true)
            XCTAssertTrue(polylines(map).isEmpty)
            XCTAssertEqual(map.annotations.filter { $0 is TargetAnnotation }.count, 1)
        }
        coordinator.rebuild(on: map, target: point, route: [point], mode: .path, showsTarget: true)
        XCTAssertTrue(polylines(map).isEmpty)
    }

    /// 偏移范围以米为单位，随相机缩放，而不是定位精度或固定屏幕大小。
    func testOffsetCircleUsesTheConfiguredRadiusAndIsReplaced() {
        let point = CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737)
        let picker = MapPicker(target: point, route: [], mode: .point, recenterToken: 0, onTap: { _ in }, onLongPress: { _ in })
        let coordinator = picker.makeCoordinator()
        let map = MKMapView()

        coordinator.rebuild(on: map, target: point, route: [], mode: .point, showsTarget: true, offsetRadiusMeters: 12)
        let first = offsetCircles(map)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first.first?.radius ?? 0, 12, accuracy: 0.001)
        XCTAssertEqual(first.first?.coordinate.latitude ?? 0, point.latitude, accuracy: 1e-9)

        // A new configured offset radius must resize the single ring, not stack a second one.
        coordinator.rebuild(on: map, target: point, route: [], mode: .point, showsTarget: true, offsetRadiusMeters: 40)
        XCTAssertEqual(offsetCircles(map).map(\.radius), [40])
        XCTAssertTrue(first[0] === offsetCircles(map)[0], "radius edits must reuse the geographic overlay")

        // Geographic bounds stay the same across camera zooms; their screen projection changes.
        let ring = offsetCircles(map)[0]
        map.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        map.setRegion(MKCoordinateRegion(center: point, latitudinalMeters: 1000, longitudinalMeters: 1000), animated: false)
        coordinator.mapView(map, regionDidChangeAnimated: false)
        let near = map.convert(MKCoordinateRegion(ring.boundingMapRect), toRectTo: map).width
        XCTAssertFalse(map.annotations.contains { $0 is TargetAnnotation })
        XCTAssertTrue(map.accessibilityValue?.contains("随机偏移范围") == true)
        map.setRegion(MKCoordinateRegion(center: point, latitudinalMeters: 10000, longitudinalMeters: 10000), animated: false)
        coordinator.mapViewDidChangeVisibleRegion(map)
        let far = map.convert(MKCoordinateRegion(ring.boundingMapRect), toRectTo: map).width
        XCTAssertEqual(map.annotations.filter { $0 is TargetAnnotation }.count, 1)
        XCTAssertTrue(map.accessibilityValue?.contains("目标标记") == true)
        coordinator.mapView(map, regionDidChangeAnimated: false)
        XCTAssertEqual(map.annotations.filter { $0 is TargetAnnotation }.count, 1, "camera callbacks must not stack markers")
        map.setRegion(MKCoordinateRegion(center: point, latitudinalMeters: 500, longitudinalMeters: 500), animated: false)
        coordinator.mapViewDidChangeVisibleRegion(map)
        XCTAssertFalse(map.annotations.contains { $0 is TargetAnnotation }, "zooming back in restores ring-only rendering")
        XCTAssertGreaterThan(near, far * 3)
        XCTAssertEqual(ring.radius, 40, accuracy: 0.001)

        // A disabled offset removes the ring instead of leaving the previous radius behind.
        coordinator.rebuild(on: map, target: point, route: [], mode: .point, showsTarget: true, offsetRadiusMeters: nil)
        XCTAssertTrue(offsetCircles(map).isEmpty)
        XCTAssertEqual(map.annotations.filter { $0 is TargetAnnotation }.count, 1)

        // 开关开启且半径为零：没有虚假的最小圈，恢复选点以免目标不可见。
        coordinator.rebuild(on: map, target: point, route: [], mode: .point, showsTarget: true, offsetRadiusMeters: 0)
        XCTAssertTrue(offsetCircles(map).isEmpty)
        XCTAssertEqual(map.annotations.filter { $0 is TargetAnnotation }.count, 1)

        // A cleared target must not keep a ring around a position that is no longer streamed.
        coordinator.rebuild(on: map, target: point, route: [], mode: .point, showsTarget: true, offsetRadiusMeters: 8)
        XCTAssertEqual(offsetCircles(map).count, 1)
        coordinator.rebuild(on: map, target: point, route: [], mode: .point, showsTarget: false, offsetRadiusMeters: 8)
        XCTAssertTrue(offsetCircles(map).isEmpty)
    }

    func testRadiusChangesPreserveTargetAnnotationIdentity() {
        let point = CLLocationCoordinate2D(latitude: 31, longitude: 121)
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        map.setRegion(MKCoordinateRegion(center: point, latitudinalMeters: 10000, longitudinalMeters: 10000), animated: false)
        let picker = MapPicker(target: point, route: [], mode: .point, recenterToken: 0, onTap: { _ in }, onLongPress: { _ in })
        let coordinator = picker.makeCoordinator()
        coordinator.rebuild(on: map, target: point, route: [], mode: .point, showsTarget: true, offsetRadiusMeters: 1)
        let marker = map.annotations.first { $0 is TargetAnnotation }
        for radius in [5.0, 10, 20, 50] {
            coordinator.rebuild(on: map, target: point, route: [], mode: .point, showsTarget: true, offsetRadiusMeters: radius)
            XCTAssertTrue(marker === map.annotations.first { $0 is TargetAnnotation })
        }
    }

    func testTargetMarkerUsesANativeDotSizedFootprint() throws {
        let point = CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737)
        let picker = MapPicker(target: point, route: [], mode: .point, recenterToken: 0,
                               onTap: { _ in }, onLongPress: { _ in })
        let coordinator = picker.makeCoordinator()
        let map = MKMapView()
        let pin = TargetAnnotation()
        pin.coordinate = point
        let view = try XCTUnwrap(coordinator.mapView(map, viewFor: pin))
        XCTAssertEqual(view.bounds.width, 22)
        XCTAssertEqual(view.bounds.height, 22)
    }

    func testSystemLocationUsesTheNativeViewWithoutFabricatingAFix() throws {
        let point = CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737)
        let picker = MapPicker(target: point, route: [], mode: .point, recenterToken: 0, onTap: { _ in }, onLongPress: { _ in })
        let coordinator = picker.makeCoordinator()
        let map = MKMapView()
        let view = try XCTUnwrap(coordinator.mapView(map, viewFor: map.userLocation))
        XCTAssertTrue(view is MKUserLocationView)
        XCTAssertFalse(view.canShowCallout)
        XCTAssertFalse(view.isEnabled, "tapping a system dot must not open the avatar")
        XCTAssertEqual(view.accessibilityIdentifier, "console.reported.marker")
        XCTAssertTrue(view.isHidden, "no native fix means no invented user marker")
        XCTAssertNil(map.userLocation.location)
        XCTAssertEqual(map.userTrackingMode, .none, "showing a system dot must not force camera tracking")
    }
    func testMapDiagnosticsKeepNativeFixSeparateFromItsRenderedPosition() throws {
        let now = Date()
        let coordinate = CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737)
        let location = CLLocation(coordinate: coordinate, altitude: 0, horizontalAccuracy: 5,
                                  verticalAccuracy: 5, timestamp: now)
        let marker = CLLocationCoordinate2D(latitude: 31.2274, longitude: 121.4787)
        let sample = try XCTUnwrap(MapLocationObservation(location: location, markerCoordinate: marker, now: now))
        XCTAssertEqual(sample.fix.latitude, coordinate.latitude)
        XCTAssertEqual(sample.fix.longitude, coordinate.longitude)
        XCTAssertEqual(sample.fix.timestamp, now)
        XCTAssertEqual(sample.markerPoint, GeoPoint(marker.latitude, marker.longitude))
        XCTAssertEqual(Geo.distance(GeoPoint(coordinate.latitude, coordinate.longitude), sample.fix.point), 0)
        XCTAssertGreaterThan(Geo.distance(sample.fix.point, try XCTUnwrap(sample.markerPoint)), 400)
    }

    func testMapDiagnosticsNeverInventAnUnavailableLocation() throws {
        XCTAssertNil(MapLocationObservation(location: nil, markerCoordinate: nil))
        let location = CLLocation(latitude: 31.2304, longitude: 121.4737)
        let sample = try XCTUnwrap(MapLocationObservation(location: location,
            markerCoordinate: CLLocationCoordinate2D(latitude: 1000, longitude: 1000)))
        XCTAssertNil(sample.markerPoint)
        XCTAssertEqual(sample.fix.latitude, 31.2304)
    }

    func testEditorGesturesRecoverAfterModesModalsAndDrawing() {
        let point = CLLocationCoordinate2D(latitude: 31, longitude: 121)
        let picker = MapPicker(target: point, route: [], mode: .point, recenterToken: 0,
                               selectionBounds: CGRect(x: 0, y: 0, width: 390, height: 600), onTap: { _ in }, onLongPress: { _ in })
        let coordinator = picker.makeCoordinator()
        let map = MKMapView()
        let tap = UITapGestureRecognizer()
        let press = UILongPressGestureRecognizer()
        let draw = UIPanGestureRecognizer()
        map.addGestureRecognizer(tap); map.addGestureRecognizer(press); map.addGestureRecognizer(draw)
        coordinator.tapRecognizer = tap; coordinator.pressRecognizer = press; coordinator.drawRecognizer = draw
        for _ in 0..<4 {
            coordinator.parent.mode = .path
            coordinator.parent.drawing = true
            coordinator.updateInteraction(on: map)
            XCTAssertFalse(map.isScrollEnabled)
            XCTAssertFalse(tap.isEnabled)
            XCTAssertTrue(draw.isEnabled)
            coordinator.parent.mode = .point
            coordinator.updateInteraction(on: map)
            XCTAssertTrue(tap.isEnabled)
            XCTAssertFalse(draw.isEnabled)
            XCTAssertTrue(map.isScrollEnabled)
            coordinator.parent.allowsSelection = false
            coordinator.updateInteraction(on: map)
            XCTAssertFalse(tap.isEnabled)
            XCTAssertTrue(map.isUserInteractionEnabled)
            coordinator.parent.allowsSelection = true
            coordinator.parent.drawing = false
            coordinator.updateInteraction(on: map)
            XCTAssertTrue(tap.isEnabled)
            XCTAssertTrue(coordinator.canSelect(at: CGPoint(x: 100, y: 200)))
        }
    }

    func testCameraRecenterPreservesTargetAndZoom() throws {
        let target = CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737)
        let system = CLLocationCoordinate2D(latitude: 31.24, longitude: 121.49)
        let picker = MapPicker(target: target, route: [], mode: .point, recenterToken: 0,
                               onTap: { _ in }, onLongPress: { _ in })
        let coordinator = picker.makeCoordinator()
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        coordinator.rebuild(on: map, target: target, route: [], mode: .point, showsTarget: true)
        map.setRegion(MKCoordinateRegion(center: target, latitudinalMeters: 2000, longitudinalMeters: 2000), animated: false)
        let span = map.region.span.longitudeDelta
        coordinator.recenter(on: map, target: target, cameraCenter: system, animated: false)
        XCTAssertEqual(map.centerCoordinate.latitude, system.latitude, accuracy: 1e-5)
        XCTAssertEqual(map.centerCoordinate.longitude, system.longitude, accuracy: 1e-5)
        XCTAssertEqual(map.region.span.longitudeDelta, span, accuracy: 1e-5)
        let pin = try XCTUnwrap(map.annotations.first { $0 is TargetAnnotation })
        XCTAssertEqual(pin.coordinate.latitude, target.latitude)
        XCTAssertEqual(pin.coordinate.longitude, target.longitude)
    }

}
