import SwiftUI
import MapKit
import UniformTypeIdentifiers

/// Map-first console: the map is the page, the status capsule and search float above it, and every
/// action lives in the bottom control panel. No brand banner, no accessory registration controls.
struct ConsoleView: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @EnvironmentObject private var model: AppModel
    @Binding var tab: Int

    @State private var showSearch = false
    @State private var showConnection = false
    @State private var showConfig = false
    @State private var showRoute = false
    @State private var showGPX = false
    @State private var drawing = false
    @State private var mapStyle: ConsoleMapStyle = .standard
    @State private var showMapStyles = false
    @State private var showFavoritePrompt = false
    @State private var favoriteName = ""
    @State private var panelSize: ConsolePanelSize = .minimum
    @State private var landscapePanelVisible = false
    // 前端开关独立于后端半径，允许开启状态下将半径调为 0。
    @State private var randomOffsetChoice: Bool?
    @State private var mapViewport: CGRect?
    @State private var mapChromeRegions: [MapChromeRegion: CGRect] = [:]
    @StateObject private var mapTouchRegions = MapTouchRegions()
    @State private var deviceTapDetector = DoubleTapDetector()
    @State private var landscapeDragGate = ButtonHintGateBox()
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            map
                .ignoresSafeArea()
            if showMapStyles {
                Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                    .onTapGesture { showMapStyles = false }
                    .accessibilityLabel(L10n.text("关闭地图样式菜单"))
            }

            GeometryReader { geometry in
              Group {
                if verticalSizeClass == .compact {
                    VStack(spacing: 8) {
                        header
                        ZStack(alignment: .trailing) {
                            if !landscapePanelVisible || panelSize != .full {
                                HStack { Spacer(minLength: 0); mapButtons(horizontal: false) }
                                    .padding(.trailing, landscapePanelVisible ? min(360, geometry.size.width * 0.47) + 58 : 52)
                                    .frame(maxHeight: .infinity, alignment: .bottom)
                            }
                            if landscapePanelVisible {
                                HStack(spacing: 4) {
                                    landscapeHandle
                                    panel(fullHeight: geometry.size.height - headerHeight - 16)
                                        .frame(width: min(360, geometry.size.width * 0.47))
                                }
                                .frame(maxHeight: .infinity, alignment: .top)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                            } else { landscapeHandle }
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                } else {
                    ZStack(alignment: .bottom) {
                        VStack { header; Spacer(minLength: 0) }
                        VStack(spacing: 10) {
                            if panelSize != .full {
                                HStack { Spacer(minLength: 0); mapButtons(horizontal: geometry.size.height < 650) }
                                    .zIndex(10)
                            }
                            panel(fullHeight: max(180, geometry.size.height - headerHeight - 22))
                        }
                        .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                }
              }
              .onAppear { mapViewport = geometry.frame(in: .global) }
              .onChange(of: geometry.frame(in: .global)) { mapViewport = $0 }
              .overlay(alignment: .topLeading) {
                  if showMapStyles, mapChromeRegions[.mapStyle] != nil {
                      MapStyleOptions(selection: mapStyle) { style in
                          mapStyle = style
                          showMapStyles = false
                          model.showToast(L10n.text("已切换为\(style.title)地图"))
                      }
                      .frame(width: 220).fixedSize(horizontal: false, vertical: true)
                      .mapChromeRegion(.mapMenu, touches: mapTouchRegions)
                      .position(x: menuRect.midX - geometry.frame(in: .global).minX,
                                y: menuRect.midY - geometry.frame(in: .global).minY)
                  }
              }
            }
        }
        .background(AppTheme.background)
        .onPreferenceChange(MapChromePreference.self) { mapChromeRegions = $0 }
        .onChange(of: model.target.jitterMeters) { radius in
            if radius > 0 { randomOffsetChoice = true }
        }
        .sheet(isPresented: $model.showActivitySpeed) {
            VStack {
                if model.target.pathTimed {
                    Text(L10n.text("按 GPX 时间戳回放；改用设定速度后可调整速度与抖动。"))
                } else {
                    RouteSpeedSlider(model: model)
                }
            }
            .padding(24).presentationDetents([.medium]).presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSearch) {
            PlaceSearchSheet(model: model)
        }
        .sheet(isPresented: $showConnection) {
            ConnectionSheet(model: model, tab: $tab)
        }
        .sheet(isPresented: $showConfig) {
            TargetConfigSheet(model: model)
        }
        .sheet(isPresented: $showRoute) {
            RouteSheet(model: model)
        }
        .fileImporter(isPresented: $showGPX, allowedContentTypes: [.xml, UTType(filenameExtension: "gpx") ?? .xml]) { result in
            switch result {
            case let .success(url): model.importGPX(url); model.recenterOnTarget()
            case let .failure(error): model.showToast(error.localizedDescription)
            }
        }
        .alert(model.draft.mode == .path ? L10n.text("收藏当前轨迹") : L10n.text("收藏当前坐标"), isPresented: $showFavoritePrompt) {
            TextField(L10n.text("名称"), text: $favoriteName)
            Button(L10n.text("取消"), role: .cancel) {}
            Button(L10n.text("保存")) {
                model.addFavorite(name: favoriteName)
                favoriteName = ""
            }
        } message: {
            Text(model.draft.mode == .path ? L10n.text("保存全部 \(model.route.count) 个路径点及回放设置") : displayedTarget.coordinateText)
        }
        .onChange(of: model.draft.mode) { mode in
            drawing = false
            guard mode == .path else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.26)) { panelSize = .half }
        }
        .onChange(of: panelSize) { if $0 == .full { showMapStyles = false } }
        .onChange(of: showSearch) { if $0 { showMapStyles = false } }
        .onChange(of: showConnection) { if $0 { showMapStyles = false } }
        .onChange(of: showConfig) { if $0 { showMapStyles = false } }
        .onChange(of: model.routeEditingLocked) { locked in if locked { drawing = false } }
        .onChange(of: verticalSizeClass) { value in if value == .compact { landscapePanelVisible = false } }
    }

    private var headerHeight: CGFloat { mapChromeRegions[.header]?.height ?? 98 }

    private func panel(fullHeight: CGFloat) -> some View {
        ControlPanel(model: model, size: $panelSize, fullHeight: fullHeight,
                     offsetEnabled: offsetEnabled,
                     onConfig: { showConfig = true }, onRoute: { showRoute = true },
                     onImportGPX: { showGPX = true },
                     onFavorite: {
                         if model.currentFavorite != nil { model.requestFavoriteRemoval() }
                         else { favoriteName = ""; showFavoritePrompt = true }
                     }, onClear: { model.clearTarget() })
            .mapChromeRegion(.panel, touches: mapTouchRegions)
    }

    private var landscapeHandle: some View {
        Button {
            if landscapeDragGate.gate.consumeTap() {
                setLandscapePanel(!landscapePanelVisible)
            }
        } label: {
            Image(systemName: landscapePanelVisible ? "chevron.right" : "chevron.left")
                .font(.footnote.bold()).foregroundStyle(AppTheme.text)
                .frame(width: 24, height: 88).contentShape(Capsule())
                .liquidGlass(in: Capsule(), interactive: true)
                .frame(width: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(DragGesture(minimumDistance: 20)
            .onChanged { value in
                if abs(value.translation.width) > abs(value.translation.height) {
                    _ = landscapeDragGate.gate.fireHint()
                }
            }
            .onEnded { value in
                let gate = landscapeDragGate
                defer {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        gate.gate.endTouch()
                    }
                }
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                if value.translation.width < -25 { setLandscapePanel(true) }
                else if value.translation.width > 25 { setLandscapePanel(false) }
            })
        .accessibilityLabel(landscapePanelVisible ? L10n.text("隐藏控制台") : L10n.text("显示控制台"))
        .accessibilityHint(L10n.text("从右侧向左滑呼出控制台，向右滑收起"))
        .accessibilityIdentifier("console.panel.drawer")
        .mapChromeRegion(.drawer, touches: mapTouchRegions)
    }

    private func setLandscapePanel(_ visible: Bool) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            landscapePanelVisible = visible
            if visible && panelSize == .minimum { panelSize = .half }
        }
    }

    // MARK: - Map

    private var offsetEnabled: Binding<Bool> {
        Binding(get: { randomOffsetChoice ?? (model.target.jitterMeters > 0) },
                set: { randomOffsetChoice = $0 })
    }

    /// 地图保持原始选点；随机后的 resolved 坐标仅用于发送和生效诊断。
    private var displayedTarget: GeoPoint {
        if model.draft.mode == .path, let first = model.route.first { return first.point }
        return GeoPoint(model.target.latitude, model.target.longitude)
    }

    private var map: some View {
        MapPicker(
            target: model.mapDatum.map(displayedTarget),
            route: model.targetSelected && model.draft.mode == .path ? model.mapRouteCoordinates : [],
            mode: model.draft.mode,
            style: mapStyle,
            drawing: drawing && !model.routeEditingLocked,
            showsTarget: model.targetSelected,
            showsSystemLocation: model.reporter.isAuthorized && model.reportedLocation != nil,
            offsetRadiusMeters: model.draft.mode == .point && offsetEnabled.wrappedValue ? model.target.jitterMeters : nil,
            onMapLocationChange: { model.recordMapLocation($0) },
            cameraCenter: model.mapCameraCenter,
            recenterToken: model.mapRecenterToken,
            allowsSelection: !model.routeEditingLocked && !(showSearch || showConnection || showConfig || showRoute || showGPX || showMapStyles || showFavoritePrompt),
            isPointObscured: { point, window in mapTouchRegions.contains(point, in: window) },
            onCloseRoute: { model.closeRoute() },
            onDrawRoute: { model.addDrawnRoute($0) },
            onTap: { coordinate in
                if model.draft.mode == .path {
                    model.addRoutePoint(fromMap: coordinate.latitude, longitude: coordinate.longitude)
                } else {
                    model.setPoint(fromMap: coordinate.latitude, longitude: coordinate.longitude)
                }
            },
            onLongPress: { coordinate in
                guard model.draft.mode == .path, !model.route.isEmpty else { return }
                let tapped = model.mapDatum.wgs(fromMap: coordinate)
                var nearest = 0
                var nearestDistance = Double.greatestFiniteMagnitude
                for (index, vertex) in model.route.enumerated() {
                    let distance = Geo.distance(vertex.point, tapped)
                    if distance < nearestDistance {
                        nearestDistance = distance
                        nearest = index
                    }
                }
                if nearestDistance < 500 {
                    model.removeRoutePoint(at: nearest)
                    model.showToast(L10n.text("已删除第 \(nearest + 1) 个路径点"))
                }
            }
        )
    }

    // MARK: - Header

    private var header: some View {
        GlassGroup {
            VStack(spacing: 10) {
                searchBar
                HStack(spacing: 8) {
                    statusCapsule
                    Spacer(minLength: 8)
                    if model.draft.mode == .path {
                        Group {
                        circleButton(drawing ? "checkmark" : "pencil.tip", label: drawing ? L10n.text("结束手绘") : L10n.text("手绘路径"), identifier: "console.route.draw") {
                            guard !model.routeEditingLocked else { model.showToast(L10n.text("请停止定位后再修改路径")); return }
                            drawing.toggle()
                            if drawing { panelSize = .minimum; model.showToast(L10n.text("拖动地图绘制路径，再次点击手绘按钮退出")) }
                        }
                        circleButton("arrow.uturn.backward", label: L10n.text("撤销上一次路径操作"), identifier: "console.route.undo") { model.undoRoutePoint() }
                            .accessibilityValue(L10n.text("\(model.routeUndoCount) 步可撤销"))

                        circleButton("point.topleft.down.curvedto.point.bottomright.up", label: model.fittingRoute ? L10n.text("正在贴合路网") : L10n.text("贴合路网"), identifier: "console.route.fit") { model.fitRouteToRoads() }
                            .disabled(model.fittingRoute)
                        circleButton("trash", label: L10n.text("清除路径"), identifier: "console.route.clear") { model.clearRoute() }
                        }

                    }
                }
            }
        }
        .mapChromeRegion(.header, touches: mapTouchRegions)
    }

    private var canRefresh: Bool { model.locationStatus == .ineffective && model.hasRunningSession }

    @ViewBuilder private var statusCapsule: some View {
        if canRefresh {
            LongPressButton(minimumDuration: 0.5, action: { showConnection = true }, onLongPress: { startRefresh() }) {
                statusLabel
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("未生效 · 长按刷新"))
            .accessibilityIdentifier("console.status")
            .accessibilityAction(named: Text(L10n.text("刷新定位"))) { startRefresh() }
        } else {
            HintButton(hint: L10n.text("查看定位状态、连接与诊断"), showHint: { model.showToast($0) }) {
                showConnection = true
            } label: {
                statusLabel
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("console.status")
            .accessibilityLabel(L10n.text("定位状态：\(model.locationStatus.title)"))
        }
    }

    private func startRefresh() {
        guard canRefresh else { return }
        if model.locationRefresh.state.phase.isActive { showConnection = true; return }
        Task { await model.locationRefresh.start() }
    }

    private var statusLabel: some View {
        HStack(spacing: 7) {
            Image(systemName: model.locationStatus.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(statusColor)
            Text(canRefresh ? L10n.text("未生效 · 长按刷新") : model.locationStatus.title)
                .allowsTightening(true)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(AppTheme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.60)
            if model.locationState == .preparing || model.locationState == .stopping {
                ProgressView()
                    .controlSize(.mini)
                    .tint(AppTheme.text)
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(AppTheme.secondary)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 7)
        .frame(minHeight: 44)
        .contentShape(Capsule())
        .liquidGlass(in: Capsule(), interactive: true)
    }

    private var statusColor: Color {
        switch model.locationStatus {
        case .effective: return AppTheme.success
        case .ineffective: return AppTheme.warning
        case .unauthenticated: return AppTheme.error
        case .stopped: return AppTheme.secondary
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            HintButton(hint: L10n.text("搜索地点、输入坐标或选择收藏"), showHint: { model.showToast($0) }) {
                showSearch = true
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AppTheme.secondary)
                    Text(L10n.text("搜索地点或输入经纬度"))
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 15)
                .padding(.vertical, 12)
                .frame(minHeight: 44)
                .contentShape(Capsule())
                .liquidGlass(in: Capsule(), interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("console.search")
            .accessibilityLabel(L10n.text("搜索地点或输入经纬度"))

            if model.targetSelected {
                circleButton("xmark", label: L10n.text("清除目标位置"), identifier: "console.search.clear") {
                    model.clearTarget()
                }.disabled(model.routeEditingLocked)
            }
        }
    }

    private func circleButton(_ symbol: String, label: String, identifier: String,
                              action: @escaping () -> Void) -> some View {
        HintButton(hint: label, showHint: { model.showToast($0) }, action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(AppTheme.text)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .liquidGlass(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Map controls

    private func mapButtons(horizontal: Bool) -> some View {
        GlassGroup {
            if horizontal {
                HStack(spacing: 10) { mapStyleButton; targetButton; deviceButton }
            } else {
                VStack(spacing: 10) { mapStyleButton; targetButton; deviceButton }
            }
        }
        .mapChromeRegion(.mapControls, touches: mapTouchRegions)
    }

    private var mapStyleButton: some View {
        circleButton("map", label: L10n.text("地图样式：\(mapStyle.title)"), identifier: "console.mapStyle") { showMapStyles.toggle() }
            .mapChromeRegion(.mapStyle, touches: mapTouchRegions, tracksFrame: showMapStyles)
    }

    private var menuRect: CGRect {
        guard let button = mapChromeRegions[.mapStyle], let viewport = mapViewport else { return .zero }
        let menuHeight = mapChromeRegions[.mapMenu]?.height ?? 168
        let left = button.minX - 230
        let x = left >= viewport.minX + 12 ? left : min(viewport.maxX - 232, button.maxX + 10)
        let top = (mapChromeRegions[.header]?.maxY ?? viewport.minY) + 8
        let y = max(top, min(button.midY - menuHeight / 2, viewport.maxY - menuHeight - 8))
        return CGRect(x: x, y: y, width: 220, height: menuHeight)
    }

    private var targetButton: some View {
        circleButton("scope", label: L10n.text("回到目标位置"), identifier: "console.recenter") { model.recenterOnTarget() }
    }

    private var deviceButton: some View {
        LongPressButton(action: {
            if deviceTapDetector.registerTap(at: ProcessInfo.processInfo.systemUptime) {
                model.useDeviceLocation()
            } else {
                model.recenterOnDeviceLocation()
            }
        }, onLongPress: {
            deviceTapDetector.reset()
            model.showToast(L10n.text("轻点回中，双击使用当前位置"))
        }) {
            Image(systemName: "location.fill")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(AppTheme.accent)
                .frame(width: 44, height: 44).contentShape(Circle())
                .liquidGlass(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("回到系统定位")).accessibilityHint(L10n.text("轻点回中，双击使用当前位置"))
        .accessibilityAction(named: Text(L10n.text("使用当前位置"))) { model.useDeviceLocation() }
        .accessibilityIdentifier("console.device")
    }
}

private enum MapChromeRegion: Hashable { case header, panel, mapControls, drawer, mapStyle, mapMenu }

private struct MapChromePreference: PreferenceKey {
    static let defaultValue: [MapChromeRegion: CGRect] = [:]
    static func reduce(value: inout [MapChromeRegion: CGRect], nextValue: () -> [MapChromeRegion: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private extension View {
    func mapChromeRegion(_ region: MapChromeRegion, touches: MapTouchRegions, tracksFrame: Bool = true) -> some View {
        background(GeometryReader { geometry in
            // Moving panels use live UIKit bounds for hit testing. Publishing their frame on
            // every drag would invalidate the entire console (including MapKit) every frame.
            if tracksFrame && (region == .header || region == .mapStyle || region == .mapMenu) {
                MapTouchRegion(regions: touches)
                    .preference(key: MapChromePreference.self, value: [region: geometry.frame(in: .global)])
                    .allowsHitTesting(false)
            } else {
                MapTouchRegion(regions: touches).allowsHitTesting(false)
            }
        })
    }
}

extension GeoPoint {
    var coordinateText: String { String(format: "%.6f, %.6f", latitude, longitude) }
}
