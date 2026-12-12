import SwiftUI
import UniformTypeIdentifiers

/// Path mode's second half: import GPX, adjust speed and loop, and inspect or delete vertices.
/// Selecting points still happens on the map, which stays visible behind the sheet.
struct RouteSheet: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var showGPX = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent(L10n.text("路径点"), value: "\(model.route.count)")
                    LabeledContent(L10n.text("总长"), value: model.target.routeLengthMeters.distanceText)
                    LabeledContent(L10n.text("已走"), value: model.target.pathTravelledMeters.distanceText)
                    if model.target.pathTimed {
                        LabeledContent(L10n.text("GPX 时长"), value: hms(model.target.pathDurationSeconds))
                    }
                }

                Section {
                    if !model.target.pathTimed {
                        LabeledContent(L10n.text("速度 km/h")) {
                            TextField("5", text: $model.draft.pathSpeedKmh)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .font(.body.monospacedDigit())
                                .accessibilityLabel(L10n.text("路径速度"))
                        }
                    }
                    Toggle(L10n.text("循环"), isOn: $model.draft.pathLoop)
                } header: {
                    Text(L10n.text("回放"))
                } footer: {
                    Text(model.target.pathTimed
                         ? L10n.text("这条路径带 GPX 时间戳，按录制节奏回放。")
                         : L10n.text("地图上轻点添加路径点，长按已有路径点可删除。"))
                }

                Section(L10n.text("操作")) {
                    Button {
                        showGPX = true
                    } label: {
                        Label(L10n.text("导入 GPX"), systemImage: "doc.badge.plus")
                    }
                    .accessibilityIdentifier("route.import")
                    .disabled(model.routeEditingLocked)

                    Button(L10n.text("撤销上一次路径操作")) { model.undoRoutePoint() }
                        .disabled(model.routeEditingLocked || (model.routeUndoCount == 0 && !model.fittingRoute))

                    Button(L10n.text("清空路径"), role: .destructive) { model.clearRoute() }
                        .disabled(model.routeEditingLocked || model.route.isEmpty)
                }

                if !model.route.isEmpty {
                    Section(L10n.text("路径点")) {
                        ForEach(Array(model.route.indices.prefix(200)), id: \.self) { index in
                            let vertex = model.route[index]
                            HStack(spacing: 10) {
                                Text(String(format: "%02d", index + 1))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(AppTheme.accent)
                                    .frame(width: 24, alignment: .leading)
                                Text(String(format: "%.5f, %.5f", vertex.point.latitude, vertex.point.longitude))
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(AppTheme.text)
                                Spacer(minLength: 0)
                                if vertex.timeSeconds != nil {
                                    Image(systemName: "clock")
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.secondary)
                                }
                                Button {
                                    model.removeRoutePoint(at: index)
                                } label: {
                                    Image(systemName: "minus.circle")
                                        .foregroundStyle(AppTheme.error)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(L10n.text("删除第 \(index + 1) 个路径点"))
                                .disabled(model.routeEditingLocked)
                            }
                        }
                    }
                }
            }
            .navigationTitle(L10n.text("路径"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("完成")) {
                        model.applyDraft()
                        dismiss()
                    }
                }
            }
            .fileImporter(isPresented: $showGPX,
                          allowedContentTypes: [.xml, UTType(filenameExtension: "gpx") ?? .xml],
                          allowsMultipleSelection: false) { result in
                switch result {
                case let .success(urls):
                    if let url = urls.first {
                        model.importGPX(url)
                        model.mapRecenterToken += 1
                    }
                case let .failure(error):
                    model.showToast(L10n.text("导入失败：\(error.localizedDescription)"))
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func hms(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
    }
}
