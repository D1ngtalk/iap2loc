import SwiftUI

struct PathQuickControls: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @ObservedObject var model: AppModel
    @Binding var previousRadius: Double
    @Binding var offsetEnabled: Bool
    @State private var jitterEnabled = false
    @State private var previousJitter = 5.0
    private var jitter: Double { min(20, max(0, Double(model.draft.speedJitterKmh) ?? 0)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            NativeSegmentPicker(options: [(L10n.text("路径循环"), true), (L10n.text("到终点停止"), false)],
                selection: Binding(get: { model.draft.pathLoop }, set: { model.setQuickFlag(\.pathLoop, value: $0) }),
                identifier: "console.path.loop")
                .frame(height: 34)
            if model.target.pathTimed {
                Text(L10n.text("按 GPX 时间戳回放；改用设定速度后可调整速度与抖动。"))
                    .font(.caption).foregroundStyle(AppTheme.secondary)
                HintButton(hint: L10n.text("改用滑动条设定速度"), showHint: { model.showToast($0) }) {
                    model.useConstantRouteSpeed()
                } label: {
                    Text(L10n.text("改用设定速度"))
                }
                .buttonStyle(.bordered).tint(AppTheme.accent)
                .disabled(model.routeEditingLocked)
            } else {
                NativeSegmentPicker(options: PathSpeedProfile.allCases.map { ($0.title, $0) },
                    selection: Binding(get: { model.pathSpeedProfile }, set: { model.choosePathSpeedProfile($0) }),
                    identifier: "console.path.speedMode")
                    .frame(height: 34)
                RouteSpeedSlider(model: model)
                AlignedSwitch(L10n.text("抖动"), identifier: "console.path.jitter.toggle", isOn: Binding(get: { jitterEnabled }, set: {
                    jitterEnabled = $0
                    model.setQuickParameter(\.speedJitterKmh, value: $0 ? previousJitter : 0)
                })).font(QuickControlType.label)
                if jitterEnabled {
                    HStack {
                        Text(L10n.text("速度抖动")).font(QuickControlType.label)
                        Spacer()
                        Text(String(format: "±%.0f km/h", jitter)).font(QuickControlType.value)
                    }
                    Slider(value: Binding(get: { jitter }, set: {
                        previousJitter = $0
                        model.setQuickParameter(\.speedJitterKmh, value: $0)
                    }), in: 0...20, step: 1)
                        .tint(AppTheme.accent).accessibilityLabel(L10n.text("速度抖动幅度"))
                        .accessibilityIdentifier("console.path.jitter")
                }
            }
            AlignedSwitch(L10n.text("拟真模式"), identifier: "console.path.realism", isOn: Binding(
                get: { model.draft.pathRealism }, set: { model.setQuickFlag(\.pathRealism, value: $0) }))
                .font(QuickControlType.label)
            LocationQuickControls(model: model, previousRadius: $previousRadius,
                                  offsetEnabled: $offsetEnabled, showsOffset: false)

        }
        .onAppear {
            jitterEnabled = jitter > 0
            if jitter > 0 { previousJitter = jitter }
        }
    }
}

struct PathProgressControls: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @ObservedObject var model: AppModel
    private var progress: Double {
        guard model.target.routeLengthMeters > 0 else { return 0 }
        return min(1, max(0, model.target.pathTravelledMeters / model.target.routeLengthMeters))
    }
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(L10n.text("路径进度")).font(QuickControlType.label)
                Spacer()
                Text(String(format: "%.0f%% / %@", progress * 100, model.target.pathTravelledMeters.distanceText))
                    .font(QuickControlType.value)
                    .accessibilityIdentifier("console.path.progress.value")
            }
            Slider(value: Binding(get: { progress }, set: { model.seekRouteProgress($0) }), in: 0...1,
                   onEditingChanged: { editing in
                       if editing { model.beginRouteSeek() } else { model.endRouteSeek() }
                   })
                .tint(AppTheme.accent).accessibilityLabel(L10n.text("路径进度"))
                .accessibilityIdentifier("console.path.progress")
                .disabled(model.target.routeLengthMeters <= 0)
        }
        .onDisappear { model.endRouteSeek() }
    }
}

struct RouteSpeedSlider: View {
    @ObservedObject var model: AppModel
    private var range: ClosedRange<Double> { model.pathSpeedProfile.range }
    private var speed: Double { min(range.upperBound, max(range.lowerBound, Double(model.draft.pathSpeedKmh) ?? 5)) }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(L10n.text("设定速度")).font(QuickControlType.label)
                Spacer()
                Text(String(format: "%.0f km/h", speed)).font(QuickControlType.value)
                    .accessibilityIdentifier("console.path.speed.value")
            }
            Slider(value: Binding(get: { speed }, set: { model.setQuickParameter(\.pathSpeedKmh, value: $0) }),
                   in: range, step: 1)
                .tint(AppTheme.accent).accessibilityLabel(L10n.text("设定速度"))
                .accessibilityIdentifier("console.path.speed")
            HStack {
                Text(String(format: "%.0f km/h", range.lowerBound))
                Spacer()
                Text(String(format: "%.0f km/h", range.upperBound))
            }.font(.caption).foregroundStyle(AppTheme.secondary)
        }
    }
}
