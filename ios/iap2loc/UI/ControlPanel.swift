import SwiftUI
import UIKit

enum ConsolePanelSize: Int, CaseIterable {
    case minimum, half, full
    var title: String { switch self { case .minimum: return L10n.text("最小"); case .half: return L10n.text("半屏"); case .full: return L10n.text("全屏") } }
}

/// Three content-aware snap points, with a fixed primary action and mode selector.
struct ControlPanel: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @ObservedObject var model: AppModel
    @Binding var size: ConsolePanelSize
    var fullHeight: CGFloat
    @Binding var offsetEnabled: Bool
    var onConfig: () -> Void
    var onRoute: () -> Void
    var onImportGPX: () -> Void
    var onFavorite: () -> Void
    var onClear: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var collapsedHeight: CGFloat = 210
    @State private var detailsHeight: CGFloat = 800
    @State private var overviewHeight: CGFloat = 110
    @State private var dragStartHeight: CGFloat?
    @State private var dragOffset: CGFloat = 0
    @State private var previousRadius = 50.0
    @State private var topPullState = PanelTopPullState()

    private var maximumHeight: CGFloat { min(fullHeight, max(collapsedHeight, collapsedHeight + detailsHeight + 36)) }
    private var middleHeight: CGFloat {
        min(maximumHeight, max(collapsedHeight, collapsedHeight + overviewHeight + 12))
    }
    private func height(for size: ConsolePanelSize) -> CGFloat {
        switch size { case .minimum: return min(collapsedHeight, fullHeight); case .half: return middleHeight; case .full: return maximumHeight }
    }
    private var interactiveHeight: CGFloat {
        min(maximumHeight, max(min(collapsedHeight, fullHeight), (dragStartHeight ?? height(for: size)) - dragOffset))
    }
    private var showsDetails: Bool { size != .minimum || dragStartHeight != nil }
    private var showsFullDetails: Bool { size == .full || (dragStartHeight != nil && interactiveHeight > middleHeight + 8) }
    private var compactLayout: Bool { typeSize.isAccessibilitySize || verticalSizeClass == .compact }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: AppTheme.panelRadius, style: .continuous) }

    var body: some View {
        panelContent
            .contentShape(shape)
            .liquidGlass(in: shape).floatingShadow()
            .accessibilityElement(children: .contain).accessibilityIdentifier("console.panel")
            .overlay(alignment: .top) { handle }
            .onPreferenceChange(PanelMeasurements.self) { measurements in
                if let value = measurements[.summary], value > 0, abs(collapsedHeight - value - 40) > 0.5 { collapsedHeight = value + 40 }
                if let value = measurements[.details], value > 0, abs(detailsHeight - value) > 0.5 { detailsHeight = value }
                if let value = measurements[.overview], value > 0, abs(overviewHeight - value) > 0.5 { overviewHeight = value }
            }
            .onChange(of: size) { _ in topPullState = PanelTopPullState() }
    }

    private var measuredDetails: some View {
        details.background(GeometryReader { geometry in
            Color.clear.preference(key: PanelMeasurements.self, value: [.details: geometry.size.height])
        })
    }

    @ViewBuilder private var panelContent: some View {
        if compactLayout && showsDetails {
            VStack(spacing: 12) {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 12) {
                        targetRow
                        if showsFullDetails { measuredDetails } else { halfOverview }
                    }
                        .padding(.horizontal, 16).padding(.top, 28).padding(.bottom, 16)
                        .background(PanelScrollObserver(enabled: showsFullDetails, onPull: finishTopPull))
                }
                .accessibilityIdentifier("console.panel.details")
                VStack(spacing: 8) { primaryAction; modePicker }
                    .padding(.horizontal, 16).padding(.bottom, 12)
            }
            .frame(height: interactiveHeight)
        } else {
            VStack(spacing: 12) {
                VStack(spacing: 8) { targetRow; primaryAction; modePicker }
                    .fixedSize(horizontal: false, vertical: true)
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: PanelMeasurements.self, value: [.summary: geometry.size.height])
                    })
                if showsDetails {
                    if showsFullDetails {
                        ScrollView(showsIndicators: false) {
                            measuredDetails.padding(.horizontal, 8).padding(.bottom, 24)
                                .background(PanelScrollObserver(enabled: true, onPull: finishTopPull))
                        }
                        .padding(.horizontal, -8).accessibilityIdentifier("console.panel.details")
                    } else { halfOverview }
                }
            }
            .padding(.horizontal, 16).padding(.top, 28).padding(.bottom, 12)
            .frame(height: size != .minimum || dragStartHeight != nil ? interactiveHeight : nil, alignment: .top)
            .clipped()
        }
    }

    private func finishTopPull(_ beganAtTop: Bool, _ translation: CGPoint) {
        guard size == .full else { return }
        if topPullState.finish(startedAtTop: beganAtTop, endedAtTop: beganAtTop, translation: translation) {
            setSize(.half)
        }
    }

    private var handle: some View {
        let drag = DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                var transaction = Transaction(); transaction.animation = nil
                withTransaction(transaction) {
                    if dragStartHeight == nil { dragStartHeight = height(for: size) }
                    dragOffset = value.translation.height
                }
            }
            .onEnded { value in
                let projected = (dragStartHeight ?? height(for: size)) - value.predictedEndTranslation.height
                let destination = ConsolePanelSize.allCases.min { abs(height(for: $0) - projected) < abs(height(for: $1) - projected) } ?? .half
                withAnimation(reduceMotion ? nil : .interactiveSpring(response: 0.38, dampingFraction: 0.86)) {
                    size = destination; dragStartHeight = nil; dragOffset = 0
                }
            }
        return Capsule().fill(AppTheme.secondary.opacity(0.5)).frame(width: 36, height: 4)
            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
            .gesture(drag.exclusively(before: TapGesture().onEnded { setSize(size == .minimum ? .half : .minimum) }))
            .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton)
            .accessibilityAction { setSize(size == .minimum ? .half : .minimum) }
            .accessibilityAction(named: Text(L10n.text("展开到全屏"))) { setSize(.full) }
            .accessibilityAction(named: Text(L10n.text("展开到半屏"))) { setSize(.half) }
            .accessibilityLabel(size == .minimum ? L10n.text("展开控制面板") : L10n.text("收起控制面板"))
            .accessibilityValue(size.title).accessibilityIdentifier("console.panel.toggle")
    }
    private func setSize(_ value: ConsolePanelSize) {
        withAnimation(reduceMotion ? nil : .interactiveSpring(response: 0.38, dampingFraction: 0.86)) { size = value }
    }

    // MARK: - Target

    private var targetRow: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle()
                    .fill(AppTheme.accent.opacity(model.targetSelected ? 0.14 : 0.06))
                    .frame(width: 40, height: 40)
                Image(systemName: model.draft.mode == .path
                      ? "point.topleft.down.curvedto.point.bottomright.up"
                      : "mappin.and.ellipse")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(model.targetSelected ? AppTheme.accent : AppTheme.secondary)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(targetTitle)
                    .accessibilityIdentifier("console.target.title")
                    .font(.headline)
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                Text(targetDetail)
                    .accessibilityIdentifier("console.target.coordinates")
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(AppTheme.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
            }

            Spacer(minLength: 4)

            if model.targetSelected && !typeSize.isAccessibilitySize {
                Button(action: onFavorite) {
                    Image(systemName: model.currentFavorite == nil ? "heart" : "heart.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(model.currentFavorite == nil ? AppTheme.secondary : AppTheme.error)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.currentFavorite == nil ? (model.draft.mode == .path ? L10n.text("收藏整条轨迹") : L10n.text("收藏当前坐标")) : L10n.text("已收藏，再点一次取消收藏"))
                .accessibilityValue(model.currentFavorite == nil ? L10n.text("未收藏") : L10n.text("已收藏"))
                .accessibilityIdentifier("console.favorite")
                .buttonHint(model.currentFavorite == nil ? (model.draft.mode == .path ? L10n.text("收藏整条轨迹") : L10n.text("收藏当前坐标")) : L10n.text("再点一次取消收藏")) { model.showToast($0) }

                Button(action: onClear) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(AppTheme.secondary.opacity(0.8))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("清除目标位置"))
                .accessibilityIdentifier("console.target.clear")
                .disabled(model.routeEditingLocked)
                .buttonHint(L10n.text("清除当前目标")) { model.showToast($0) }
            }
        }
    }

    private var targetTitle: String {
        guard model.targetSelected else { return L10n.text("未选择位置") }
        if let name = model.targetName, !name.isEmpty { return name }
        return model.draft.mode == .path ? L10n.text("路径目标") : L10n.text("已选择位置")
    }

    private var targetDetail: String {
        guard model.targetSelected else { return L10n.text("轻点地图或搜索地点") }
        let point = model.draft.mode == .path
            ? (model.route.first?.point ?? GeoPoint(model.target.latitude, model.target.longitude))
            : GeoPoint(model.target.latitude, model.target.longitude)
        return String(format: "%.5f, %.5f", point.latitude, point.longitude)
    }

    // MARK: - Primary action

    @ViewBuilder private var primaryAction: some View {
        if model.draft.mode == .path {
            // Use the same two-line label footprint before and after starting a route.
            primaryActionContent.labelStyle(ConsoleActionLabelStyle(titleHeight: 44))
        } else {
            primaryActionContent
        }
    }

    @ViewBuilder private var primaryActionContent: some View {
        switch model.locationState {
        case .preparing:
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    ProgressView().tint(AppTheme.accent)
                    Text(L10n.text("正在启动定位…")).font(.subheadline.weight(.semibold))
                }
                Button(L10n.text("取消启动"), role: .cancel) { model.stopLocation() }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("console.cancel")
            }
            .accessibilityElement(children: .contain)

        case .stopping:
            HStack(spacing: 10) {
                ProgressView()
                    .tint(AppTheme.text)
                Text(L10n.text("正在停止…"))
                    .font(.headline)
                    .foregroundStyle(AppTheme.text)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(AppTheme.accent.opacity(0.16), in: Capsule())
            .accessibilityIdentifier("console.busy")

        case .running:
            if model.draft.mode == .path {
                HStack(spacing: 10) {
                    Button { model.togglePathMovement() } label: {
                        Label(model.pathMovementPaused ? L10n.text("继续移动") : L10n.text("暂停移动"),
                              systemImage: model.pathMovementPaused ? "play.fill" : "pause.fill")
                            .font(.headline).foregroundStyle(AppTheme.onAccent)
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .locationActionStyle()
                    .accessibilityIdentifier("console.path.pause")
                    .buttonHint(L10n.text("仅暂停路径前进，定位连接保持运行")) { model.showToast($0) }
                    stopButton
                }
            } else { stopButton }

        case .idle, .failed:
            Button {
                if case .failed = model.locationState {
                    model.retryAccessory()
                } else {
                    model.startLocation()
                }
            } label: {
                Label(model.locationState.isFailed ? L10n.text("重新连接") : L10n.text("启动定位"), systemImage: "play.fill")
                    .font(.headline)
                    .foregroundStyle(canStartLocation ? AppTheme.onAccent : AppTheme.secondary)
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .locationActionStyle(enabled: canStartLocation)
            .disabled(!canStartLocation)
            .accessibilityIdentifier("console.start")
            .buttonHint(L10n.text("启动定位，路径在系统采信后开始前进")) { model.showToast($0) }
        }
    }

    private var canStartLocation: Bool {
        model.targetSelected && (model.draft.mode != .path || model.route.count >= 2)
    }

    private var stopButton: some View {
        Button { model.stopLocation() } label: {
            Label(L10n.text("停止定位"), systemImage: "stop.fill")
                .font(.headline).foregroundStyle(AppTheme.onAccent)
                .frame(maxWidth: .infinity, minHeight: 32)
        }
        .locationActionStyle(destructive: true)
        .accessibilityIdentifier("console.stop")
        .buttonHint(L10n.text("停止定位并结束配件会话")) { model.showToast($0) }
    }

    // MARK: - Expanded details

    private var details: some View {
        VStack(spacing: 12) {
            if model.draft.mode == .point {
                pointDetails
            } else {
                pathDetails
            }
            HStack(spacing: 8) {
                Button(action: onConfig) {
                    Label(L10n.text("定位参数"), systemImage: "slider.horizontal.3")
                }
                .buttonStyle(QuietActionStyle(horizontalPadding: 8))
                .accessibilityIdentifier("console.config")
                .buttonHint(L10n.text("编辑完整定位参数")) { model.showToast($0) }

                if model.draft.mode == .path {
                    Button(action: onImportGPX) { Label(L10n.text("导入 GPX"), systemImage: "square.and.arrow.down") }
                        .buttonStyle(QuietActionStyle(horizontalPadding: 8))
                        .accessibilityIdentifier("console.gpx")
                        .disabled(model.routeEditingLocked)
                        .buttonHint(L10n.text("导入 GPX 路径文件")) { model.showToast($0) }
                    Button(action: onRoute) {
                        Label(L10n.text("编辑路径"), systemImage: "point.topleft.down.curvedto.point.bottomright.up")
                    }
                    .buttonStyle(QuietActionStyle(horizontalPadding: 8))
                    .accessibilityIdentifier("console.route")
                    .disabled(model.routeEditingLocked)
                    .buttonHint(L10n.text("查看和编辑路径点")) { model.showToast($0) }
                }
            }
            .labelStyle(ConsoleActionLabelStyle())
            if typeSize.isAccessibilitySize && model.targetSelected {
                Button(action: onFavorite) { Label(model.currentFavorite == nil ? (model.draft.mode == .path ? L10n.text("收藏整条轨迹") : L10n.text("收藏当前坐标")) : L10n.text("已收藏"), systemImage: model.currentFavorite == nil ? "heart" : "heart.fill") }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("console.favorite")
            }
        }
    }

    private var modePicker: some View {
        NativeSegmentPicker(options: [(L10n.text("单点"), TargetMode.point), (L10n.text("路径"), .path)],
                            selection: Binding(get: { model.draft.mode }, set: { model.setMode($0) }),
                            identifier: "console.mode", locked: model.modeSwitchLocked,
                            onLockedTap: { model.showToast(L10n.text("请停止定位再更改模式")) })
            .frame(maxWidth: .infinity).frame(height: 34).padding(3)
    }

    @ViewBuilder private var halfOverview: some View {
        Group {
            if model.draft.mode == .point { pointOverview } else { pathOverview }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 18).onEnded { value in
            if size == .half && value.translation.height < -35 && abs(value.translation.height) > abs(value.translation.width) {
                setSize(.full)
            }
        })
    }

    private var pointOverview: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                metric(L10n.text("海拔"), model.targetSelected ? model.altitudeDisplay : "—", id: "console.metric.altitude")
                metric(L10n.text("精度"), model.targetSelected ? model.accuracyDisplay : "—", id: "console.metric.accuracy")
            }
            LocationQuickControls(model: model, previousRadius: $previousRadius, offsetEnabled: $offsetEnabled,
                                  showsOffset: true, showsParameters: false, showsOffsetSeparator: false)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { geometry in
            Color.clear.preference(key: PanelMeasurements.self, value: [.overview: geometry.size.height])
        })
        .accessibilityElement(children: .contain).accessibilityIdentifier("console.point.overview")
    }

    private var pointDetails: some View {
        VStack(spacing: 18) {
            pointOverview
            Divider().overlay(AppTheme.separator).accessibilityIdentifier("console.details.separator")
            LocationQuickControls(model: model, previousRadius: $previousRadius, offsetEnabled: $offsetEnabled,
                                  showsOffset: false)
        }
    }

    private var pathOverview: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                metric(L10n.text("路径点"), "\(model.route.count)", id: "console.metric.points")
                metric(L10n.text("总长"), model.target.routeLengthMeters.distanceText, id: "console.metric.length")
                metric(L10n.text("到达时间"), model.pathArrivalText, id: "console.metric.arrival")
            }
            PathProgressControls(model: model)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { geometry in
            Color.clear.preference(key: PanelMeasurements.self, value: [.overview: geometry.size.height])
        })
        .accessibilityElement(children: .contain).accessibilityIdentifier("console.path.overview")
    }

    private var pathDetails: some View {
        VStack(spacing: 18) {
            pathOverview
            Divider().overlay(AppTheme.separator).accessibilityIdentifier("console.details.separator")
            PathQuickControls(model: model, previousRadius: $previousRadius, offsetEnabled: $offsetEnabled)
        }
    }

    private func metric(_ title: String, _ value: String, id: String = "") -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption2).foregroundStyle(AppTheme.secondary)
            Text(value)
                .font(.system(.subheadline, design: .monospaced).weight(.medium))
                .foregroundStyle(AppTheme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id.isEmpty ? "console.metric.\(title)" : id)
    }
}

/// Center the whole icon-and-title group in its content area, with the icon on the left.
private struct ConsoleActionLabelStyle: LabelStyle {
    @ScaledMetric(relativeTo: .body) private var iconHeight: CGFloat = 18
    @ScaledMetric(relativeTo: .footnote) private var titleHeight: CGFloat = 36

    init(titleHeight: CGFloat = 36) {
        _titleHeight = ScaledMetric(wrappedValue: titleHeight, relativeTo: .footnote)
    }

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 6) {
            configuration.icon
                .font(.body)
                .frame(width: iconHeight, height: iconHeight)
                .accessibilityHidden(true)
            configuration.title
                .multilineTextAlignment(.leading)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: titleHeight, alignment: .center)
        .padding(.vertical, 4)
    }
}

private extension LocationRunState {
    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}

private enum PanelMeasurement: Hashable { case summary, details, overview }

private struct PanelMeasurements: PreferenceKey {
    static let defaultValue: [PanelMeasurement: CGFloat] = [:]
    static func reduce(value: inout [PanelMeasurement: CGFloat], nextValue: () -> [PanelMeasurement: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

/// Both pulls must start at the top. Returning from deeper content does not count as a pull.
struct PanelTopPullState {
    private(set) var armed = false
    mutating func finish(startedAtTop: Bool, endedAtTop: Bool, translation: CGPoint) -> Bool {
        guard startedAtTop, endedAtTop, translation.y > 45,
              translation.y > abs(translation.x) * 1.4 else { armed = false; return false }
        if armed { armed = false; return true }
        armed = true
        return false
    }
}

/// Observe the existing scroll pan; adding a competing SwiftUI drag can interrupt the native
/// Liquid Glass tracking on segmented controls, switches and sliders inside the scroll view.
private struct PanelScrollObserver: UIViewRepresentable {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    var enabled: Bool
    var onPull: (Bool, CGPoint) -> Void
    func makeUIView(context: Context) -> PullObserverView { PullObserverView(frame: .zero) }
    func updateUIView(_ view: PullObserverView, context: Context) {
        view.enabled = enabled
        view.onPull = onPull
    }

    final class PullObserverView: UIView {
        var enabled = true
        var onPull: ((Bool, CGPoint) -> Void)?
        private weak var scroll: UIScrollView?
        private var touchObserver: PanelPullTouchObserver?
        private var beganAtTop = false
        override init(frame: CGRect) { super.init(frame: frame); isUserInteractionEnabled = false }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                scroll?.panGestureRecognizer.removeTarget(self, action: #selector(panned(_:)))
                if let touchObserver { scroll?.removeGestureRecognizer(touchObserver) }
                touchObserver = nil
                scroll = nil
            } else { attach() }
        }
        override func layoutSubviews() { super.layoutSubviews(); attach() }
        private func attach() {
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor {
                if let candidate = view as? UIScrollView {
                    guard scroll !== candidate else { return }
                    scroll?.panGestureRecognizer.removeTarget(self, action: #selector(panned(_:)))
                    if let touchObserver { scroll?.removeGestureRecognizer(touchObserver) }
                    scroll = candidate
                    let observer = PanelPullTouchObserver()
                    observer.onTouchBegan = { [weak self, weak candidate] in
                        guard let candidate else { return }
                        self?.beganAtTop = candidate.contentOffset.y <= -candidate.adjustedContentInset.top + 2
                    }
                    candidate.addGestureRecognizer(observer)
                    touchObserver = observer
                    candidate.panGestureRecognizer.addTarget(self, action: #selector(panned(_:)))
                    return
                }
                ancestor = view.superview
            }
        }
        @objc private func panned(_ pan: UIPanGestureRecognizer) {
            guard enabled else { return }
            switch pan.state {
            case .ended:
                onPull?(beganAtTop, pan.translation(in: scroll))
            case .cancelled, .failed: onPull?(false, .zero)
            default: break
            }
        }
    }
}

/// Sample the scroll offset at finger-down, before UIKit recognizes or rubber-bands a pan.
/// This recognizer never recognizes and cannot delay or prevent native control tracking.
private final class PanelPullTouchObserver: UIGestureRecognizer {
    var onTouchBegan: (() -> Void)?
    private var sampled = false
    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if !sampled { sampled = true; onTouchBegan?() }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func reset() { super.reset(); sampled = false }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

/// Keep the system segmented-control tracking and glass thumb, without disabling locked taps.
struct NativeSegmentPicker<Value: Equatable>: UIViewRepresentable {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let options: [(title: String, value: Value)]
    @Binding var selection: Value
    let identifier: String
    var locked = false
    var onLockedTap: () -> Void = {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> ModeSegmentedControl {
        let control = ModeSegmentedControl(items: options.map { $0.title })
        control.accessibilityIdentifier = identifier
        control.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        return control
    }
    func updateUIView(_ control: ModeSegmentedControl, context: Context) {
        context.coordinator.parent = self
        for index in options.indices where control.titleForSegment(at: index) != options[index].title {
            control.setTitle(options[index].title, forSegmentAt: index)
        }
        // The system owns the thumb while tracking. Periodic location publications must not
        // reset its in-flight selection before touch-up delivers valueChanged.
        context.coordinator.synchronizeSelection(on: control)
        control.locked = locked
        control.onLockedTap = onLockedTap
        for (state, color) in [(UIControl.State.normal, AppTheme.text), (.selected, AppTheme.accent)] {
            let color = UIColor(color).resolvedColor(with: control.traitCollection)
            let font = UIFont.preferredFont(forTextStyle: .subheadline)
            let existing = control.titleTextAttributes(for: state)
            if existing?[.foregroundColor] as? UIColor != color || existing?[.font] as? UIFont != font {
                control.setTitleTextAttributes([.foregroundColor: color, .font: font], for: state)
            }
        }
    }
    final class Coordinator: NSObject {
        var parent: NativeSegmentPicker
        var lastSelection: Value?
        init(_ parent: NativeSegmentPicker) { self.parent = parent }
        func synchronizeSelection(on control: ModeSegmentedControl) {
            guard lastSelection != parent.selection else { return }
            control.selectedSegmentIndex = parent.options.firstIndex { $0.value == parent.selection } ?? 0
            lastSelection = parent.selection
        }
        @objc func changed(_ control: ModeSegmentedControl) {
            if parent.locked {
                control.selectedSegmentIndex = parent.options.firstIndex { $0.value == parent.selection } ?? 0
                parent.onLockedTap()
            } else if parent.options.indices.contains(control.selectedSegmentIndex) {
                parent.selection = parent.options[control.selectedSegmentIndex].value
            }
        }
    }
}

final class ModeSegmentedControl: UISegmentedControl {
    var locked = false
    var onLockedTap: (() -> Void)?
    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        if locked { onLockedTap?(); return false }
        return super.beginTracking(touch, with: event)
    }
}
