import SwiftUI

/// 快捷区编辑同一份已应用草稿；完整参数页仍可启用随机海拔和随机精度。
struct LocationQuickControls: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @ObservedObject var model: AppModel
    @Binding var previousRadius: Double
    @Binding var offsetEnabled: Bool
    var showsOffset = true
    var showsParameters = true
    var showsOffsetSeparator = true
    private var radius: Double { max(0, Double(model.draft.jitter) ?? 0) }

    var body: some View {
        VStack(spacing: 18) {
            if showsOffset {
                offset
                if showsOffsetSeparator { Divider().overlay(AppTheme.separator) }
            }
            if showsParameters {
                parameter(L10n.text("海拔"), key: \.altitude, random: model.draft.jitterAltitude,
                          result: model.target.resolvedAltitude, id: "altitude")
                parameter(L10n.text("精度"), key: \.accuracy, random: model.draft.jitterAccuracy,
                          result: model.target.resolvedAccuracy, id: "accuracy")
            }
        }
        .padding(.vertical, 6)
        .onAppear { rememberRadius(radius) }
        .onChange(of: radius) { rememberRadius($0) }
    }

    private func parameter(_ title: String, key: WritableKeyPath<TargetDraft, String>,
                           random: Bool, result: Double?, id: String) -> some View {
        let automatic = id == "accuracy" && model.accuracyIsAutomatic
        let displayed = random ? result.map { String(format: "%.1f m", $0) } ?? "—"
            : automatic ? L10n.text("自动") : String(format: "%.1f m", Double(model.draft[keyPath: key]) ?? 0)
        let value = HStack(spacing: 2) {
            adjustmentButton(L10n.text("减少\(title)"), symbol: "minus", id: "\(id).decrease", enabled: !random) {
                model.adjustQuickValue(key, increase: false)
            }
            Text(displayed).font(QuickControlType.value).foregroundStyle(AppTheme.text)
                .lineLimit(1).minimumScaleFactor(0.65).frame(minWidth: 72).offset(x: 8)
                .accessibilityIdentifier("console.quick.\(id).value")
            adjustmentButton(L10n.text("增加\(title)"), symbol: "plus", id: "\(id).increase", enabled: !random) {
                model.adjustQuickValue(key, increase: true)
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("console.quick.\(id)")
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text(title).font(QuickControlType.label).foregroundStyle(AppTheme.text)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                value
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(QuickControlType.label).foregroundStyle(AppTheme.text)
                value
            }
        }
    }

    private var offset: some View {
        VStack(spacing: 8) {
            AlignedSwitch(L10n.text("随机偏移"), identifier: "console.quick.randomOffset", isOn: Binding(get: { offsetEnabled }, set: {
                offsetEnabled = $0
                model.setQuickParameter(\.jitter, value: $0 ? previousRadius : 0)
            }))
            .font(.subheadline.weight(.semibold))
            if offsetEnabled {
                HStack {
                    Text(L10n.text("偏移半径")).font(.subheadline).foregroundStyle(AppTheme.secondary)
                    Spacer(minLength: 4)
                    Text(String(format: "%.1f m", radius))
                        .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                        .accessibilityIdentifier("console.quick.jitter.value")
                }
                HStack(spacing: 4) {
                    adjustmentButton(L10n.text("减小偏移半径"), symbol: "minus", id: "jitter.decrease", alignment: .leading) {
                        setRadius(radius - 5)
                    }
                    Slider(value: Binding(get: { min(50, radius) }, set: { setRadius($0) }),
                           in: 0...50, step: 1)
                        .tint(AppTheme.accent).accessibilityLabel(L10n.text("偏移半径"))
                        .accessibilityValue(String(format: "%.1f m", radius))
                        .accessibilityHint(L10n.text("快捷调整范围为 0 到 50 米"))
                        .accessibilityIdentifier("console.quick.jitter")
                    adjustmentButton(L10n.text("增大偏移半径"), symbol: "plus", id: "jitter.increase") {
                        setRadius(radius + 5)
                    }
                }
            }
        }
    }

    private func rememberRadius(_ value: Double) {
        guard offsetEnabled else { return }
        previousRadius = min(50, max(0, value))
    }

    private func setRadius(_ value: Double) {
        offsetEnabled = true
        previousRadius = min(50, max(0, value))
        model.setQuickParameter(\.jitter, value: previousRadius)
    }

    private func adjustmentButton(_ label: String, symbol: String, id: String, enabled: Bool = true,
                                  alignment: Alignment = .trailing,
                                  action: @escaping () -> Void) -> some View {
        HintButton(hint: label, showHint: { model.showToast($0) }, action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppTheme.text)
                .frame(width: 28, height: 28)
                .background(AppTheme.secondary.opacity(0.10), in: Circle())
                .frame(width: 44, height: 44, alignment: alignment).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label)
        .accessibilityIdentifier("console.quick.\(id)")
        .disabled(!enabled).opacity(enabled ? 1 : 0.32)
    }
}

/// Separate the native switch from its label so its intrinsic trailing edge aligns with other controls.
struct AlignedSwitch: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let title: String
    @Binding var isOn: Bool
    let identifier: String
    init(_ title: String, identifier: String, isOn: Binding<Bool>) {
        self.title = title; self.identifier = identifier; _isOn = isOn
    }
    var body: some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch)
                .tint(AppTheme.accent).fixedSize().frame(minHeight: 44)
                .accessibilityIdentifier(identifier)
        }
        .accessibilityElement(children: .contain)
    }
}

enum QuickControlType {
    static let label = Font.subheadline.weight(.semibold)
    static let value = Font.system(.subheadline, design: .monospaced).weight(.semibold)
}
