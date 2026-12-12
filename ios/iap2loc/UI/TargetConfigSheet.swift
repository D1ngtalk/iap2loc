import SwiftUI
import UIKit
import Combine

/// Everything that used to be spread over the long console page: coordinates, motion, NMEA quality,
/// jitter and the reporting interval. Grouped as a native form so it reads like Settings, not like a
/// second control panel.
struct TargetConfigSheet: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: TargetDraft
    @State private var invalidCoordinates = false
    @State private var editingLocked: Bool

    @MainActor init(model: AppModel) {
        self.model = model
        _draft = State(initialValue: model.draft)
        _editingLocked = State(initialValue: model.routeEditingLocked)
    }

    var body: some View {
        NavigationStack {
            Form {
                if invalidCoordinates {
                    Section {
                        Text(L10n.text("请输入有效坐标：纬度 −90～90，经度 −180～180。"))
                            .foregroundStyle(AppTheme.error)
                            .accessibilityIdentifier("config.validation")
                    }
                }
                Section {
                    field(L10n.text("纬度"), text: $draft.latitude, keyboard: .numbersAndPunctuation).disabled(editingLocked)
                    field(L10n.text("经度"), text: $draft.longitude, keyboard: .numbersAndPunctuation).disabled(editingLocked)
                    field(L10n.text("海拔 m"), text: $draft.altitude, keyboard: .numbersAndPunctuation,
                          prompt: L10n.text("留空 = 0"))
                    field(L10n.text("精度 m"), text: $draft.accuracy, keyboard: .numbersAndPunctuation,
                          prompt: L10n.text("留空 = 按 HDOP"))
                } header: {
                    Text(L10n.text("坐标"))
                } footer: {
                    Text(L10n.text("按 WGS-84 输入。地图点选与搜索结果会自动换算；收藏与手动输入保持 WGS-84。"))
                }

                Section(L10n.text("运动")) {
                    field(L10n.text("速度 m/s"), text: $draft.speed, keyboard: .numbersAndPunctuation,
                          prompt: L10n.text("留空 = 0"))
                    field(L10n.text("航向 °"), text: $draft.bearing, keyboard: .numbersAndPunctuation,
                          prompt: L10n.text("留空 = 不填"))
                }

                Section {
                    field(L10n.text("半径 m"), text: $draft.jitter, keyboard: .numberPad, prompt: "0")
                    Toggle(L10n.text("随机精度"), isOn: $draft.jitterAccuracy)
                        .accessibilityIdentifier("config.random.accuracy")
                    if draft.jitterAccuracy {
                        field(L10n.text("精度最小"), text: $draft.accuracyMin, keyboard: .numbersAndPunctuation)
                        field(L10n.text("精度最大"), text: $draft.accuracyMax, keyboard: .numbersAndPunctuation)
                    }
                    Toggle(L10n.text("随机高度"), isOn: $draft.jitterAltitude)
                        .accessibilityIdentifier("config.random.altitude")
                    if draft.jitterAltitude {
                        field(L10n.text("高度最小"), text: $draft.altitudeMin, keyboard: .numbersAndPunctuation)
                        field(L10n.text("高度最大"), text: $draft.altitudeMax, keyboard: .numbersAndPunctuation)
                    }
                } header: {
                    Text(L10n.text("随机偏移"))
                } footer: {
                    Text(L10n.text("随机偏移只影响发送位置，地图选点保持不变。半径为 0 时不产生偏移。"))
                }

                Section {
                    Picker(L10n.text("定位质量"), selection: $draft.quality) {
                        ForEach(0..<9, id: \.self) { quality in
                            Text("\(quality)").tag(quality)
                        }
                    }
                    Stepper(L10n.text("卫星数 \(draft.satellites)"), value: $draft.satellites, in: 0...99)
                } header: {
                    Text("NMEA")
                } footer: {
                    Text(L10n.text("定位质量对应 GGA 的 fix quality；0 表示无效，1 表示单点定位。"))
                }

                Section {
                    Stepper(L10n.text("上报周期 \(draft.rate) ms"), value: $draft.rate, in: 10...5000, step: 10)
                } header: {
                    Text(L10n.text("上报"))
                } footer: {
                    Text(L10n.text("设备在 0xFFFA 里指定的订阅周期优先于这里的值；这里只做下限保护。"))
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppTheme.background)
            .navigationTitle(L10n.text("定位参数"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("取消")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("应用")) {
                        guard CoordinateInput.parse("\(draft.latitude),\(draft.longitude)") != nil else {
                            invalidCoordinates = true
                            return
                        }
                        model.applyParameterDraft(draft)
                        dismiss()
                    }
                    .accessibilityIdentifier("config.apply")
                }
            }
        }
        .presentationDetents([.large])
        // This editor owns a local draft. Rebuild it for lock changes, not every streamed fix:
        // periodic whole-form updates can interrupt native switch/segmented tracking.
        .onReceive(model.objectWillChange.receive(on: RunLoop.main)
            .map { _ in model.routeEditingLocked }.removeDuplicates()) { editingLocked = $0 }
        .onChange(of: draft.latitude) { _ in invalidCoordinates = false }
        .onChange(of: draft.longitude) { _ in invalidCoordinates = false }
    }

    private func field(_ title: String, text: Binding<String>,
                       keyboard: UIKeyboardType, prompt: String = "") -> some View {
        LabeledContent(title) {
            TextField(prompt, text: text)
                .keyboardType(keyboard)
                .multilineTextAlignment(.trailing)
                .font(.body.monospacedDigit())
                .accessibilityIdentifier("config.field.\(title)")
        }
    }
}
