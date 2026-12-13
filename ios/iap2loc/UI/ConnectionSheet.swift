import SwiftUI
import UIKit

/// Where the two states become visible side by side: the location the user asked for, and the
/// accessory link that makes it possible. Also the only place to retry or read endpoint diagnostics.
struct ConnectionSheet: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @ObservedObject var model: AppModel
    @Binding var tab: Int
    @Environment(\.dismiss) private var dismiss
    @State private var detent: PresentationDetent = .large

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent(L10n.text("当前状态")) {
                        StatusPill(text: model.locationStatus.title, color: locationColor,
                                   symbol: model.locationStatus.symbol)
                    }
                    LabeledContent(L10n.text("坐标策略")) {
                        StatusPill(text: model.mapDatum.policyDescription,
                                   color: model.mapDatum.confirmedProjection == nil ? AppTheme.secondary : AppTheme.success)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L10n.text("坐标策略"))
                    .accessibilityValue(model.mapDatum.policyDescription)
                    .accessibilityIdentifier("connection.coordinatePolicy")
                    LabeledContent(L10n.text("系统采纳")) {
                        StatusPill(text: model.verificationText, color: adoptionColor)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L10n.text("系统采纳"))
                    .accessibilityValue(model.verificationText)
                    .accessibilityIdentifier("connection.adoption")
                    if let fix = model.reporter.fix {
                        LabeledContent(L10n.text("最近定位精度"), value: String(format: "±%.0f m", fix.accuracy))
                        if !fix.isFresh(at: Date()) {
                            Text(L10n.text("系统定位已过期，等待新数据。"))
                                .font(.caption).foregroundStyle(AppTheme.secondary)
                        } else if !fix.isVisible(at: Date()) {
                            Text(L10n.text("定位精度不足，系统位置暂不显示在地图上。"))
                                .font(.caption).foregroundStyle(AppTheme.secondary)
                        }
                    }
                    if let distance = model.distanceToDevice {
                        LabeledContent(L10n.text("系统定位距目标"), value: distance.distanceText)
                    }
                    LocationRefreshControls(model: model, controller: model.locationRefresh)
                } header: {
                    Text(L10n.text("定位状态"))
                } footer: {
                    Text(L10n.text("配件已连接并运行，且有效系统定位来自配件时显示「已生效」。"))
                }

                Section {
                    LabeledContent(L10n.text("连接")) {
                        StatusPill(text: model.accessoryState.title, color: linkColor)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L10n.text("虚拟配件连接"))
                    .accessibilityValue(model.accessoryState.title)
                    .accessibilityIdentifier("connection.link")
                    if let session = model.sessions.first {
                        LabeledContent(L10n.text("阶段")) {
                            StageBadge(stage: session.stage)
                        }
                        .accessibilityIdentifier("connection.stage")
                        LabeledContent(L10n.text("链路")) {
                            StatusPill(text: session.link, color: transportLinkColor(session.link))
                        }
                        .accessibilityIdentifier("connection.linkState")
                        LabeledContent(L10n.text("已发送"), value: "\(session.sent)")
                        LabeledContent(L10n.text("认证")) {
                            StatusPill(text: authenticationText(session), color: authenticationColor(session))
                        }
                        .accessibilityIdentifier("connection.authentication")
                        if let error = session.error {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(AppTheme.error)
                        }
                    } else if model.locationState == .idle {
                        Text(L10n.text("启动定位时会自动注册并连接虚拟配件，不需要手动操作。"))
                            .font(.footnote)
                            .foregroundStyle(AppTheme.secondary)
                    }
                    if let diagnostic = model.accessoryDiagnostic {
                        Text(diagnostic)
                            .font(.caption)
                            .foregroundStyle(AppTheme.warning)
                    }
                } header: {
                    Text(L10n.text("虚拟配件"))
                } footer: {
                    Text(L10n.text("iOS 只允许 App 在明确的后台模式下继续工作。锁屏或切到后台后能否保持连接，取决于「运行偏好」里的后台保活和系统调度。"))
                }

                Section {
                    if case .failed = model.locationState {
                        Button {
                            model.retryAccessory()
                        } label: {
                            Label(L10n.text("重新连接虚拟配件"), systemImage: "arrow.clockwise")
                        }
                        .disabled(!model.endpointAvailable || !model.targetSelected)
                        .accessibilityIdentifier("connection.retry")
                    }

                    Button(action: LocationSettingsShortcut.install) {
                        Label(L10n.text("添加快捷方式"), systemImage: "plus.app")
                    }.accessibilityIdentifier("connection.refresh.installShortcut")
                    Button {
                        dismiss()
                        tab = 1
                    } label: {
                        Label(L10n.text("查看日志"), systemImage: "terminal")
                    }

                    NavigationLink {
                        CoordinateDiagnostics(model: model)
                    } label: {
                        Label(L10n.text("定位坐标诊断"), systemImage: "scope")
                    }
                    .accessibilityIdentifier("connection.coordinates")

                    NavigationLink {
                        endpointDiagnostics
                    } label: {
                        Label(L10n.text("端点诊断"), systemImage: "stethoscope")
                    }
                }

                if !model.endpointAvailable {
                    Section(L10n.text("不可用原因")) {
                        Text(VirtualAccessory.loadError ?? L10n.text("CoreAccessories 无法加载"))
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle(L10n.text("定位状态"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.text("完成")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
    }

    private var endpointDiagnostics: some View {
        ScrollView {
            Text(model.endpointDiagnostics)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .background(AppTheme.background)
        .navigationTitle(L10n.text("端点诊断"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var locationColor: Color {
        switch model.locationStatus {
        case .effective: return AppTheme.success
        case .ineffective: return AppTheme.warning
        case .unauthenticated: return AppTheme.error
        case .stopped: return AppTheme.secondary
        }
    }

    private var linkColor: Color {
        switch model.accessoryState {
        case .ready: return AppTheme.success
        case .connecting: return AppTheme.warning
        case .failed, .unavailable: return AppTheme.error
        case .idle: return AppTheme.secondary
        }
    }

    private var adoptionColor: Color {
        model.systemLocationFromAccessory ? AppTheme.success : AppTheme.secondary
    }

    private func transportLinkColor(_ state: String) -> Color {
        switch LinkState(rawValue: state) {
        case .some(.normal): return AppTheme.success
        case .some(.dead): return AppTheme.error
        case .some(.detect), .some(.negotiate): return AppTheme.warning
        case .none: return AppTheme.secondary
        }
    }

    private func authenticationColor(_ session: SessionSnapshot) -> Color {
        if session.authenticated { return AppTheme.success }
        if session.authenticationFailed { return AppTheme.error }
        return session.hasIdentity ? AppTheme.warning : AppTheme.secondary
    }

    private func authenticationText(_ session: SessionSnapshot) -> String {
        if session.authenticated { return L10n.text("已认证") }
        if session.authenticationFailed { return L10n.text("被拒绝") }
        return session.hasIdentity ? L10n.text("待认证") : L10n.text("未配置 MFi 身份")
    }
}

private struct CoordinateDiagnostics: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @ObservedObject var model: AppModel
    @State private var copied = false

    private func coordinate(_ point: GeoPoint) -> String {
        String(format: "%.8f, %.8f", point.latitude, point.longitude)
    }

    private func observation(_ fix: ReportedLocation?) -> String {
        guard let fix else { return L10n.text("暂无数据") }
        let source = fix.producedByAccessory.map { $0 ? L10n.text("配件") : L10n.text("非配件") } ?? L10n.text("未知")
        return coordinate(fix.point) + L10n.text("\n精度 ±\(fix.accuracy) m · 来源：\(source)")
            + L10n.text("\n时间：") + ISO8601DateFormatter().string(from: fix.timestamp)
    }

    private var report: String {
        var lines = [L10n.text("iap2loc \(AppModel.version) 定位坐标诊断"),
                     L10n.text("模式：\(model.target.mode.rawValue)"),
                     L10n.text("地图坐标：") + model.mapDatum.policyDescription,
                     L10n.text("发送位置地图坐标：") + coordinate(GeoPoint(model.targetOnMap.latitude, model.targetOnMap.longitude)),
                     L10n.text("选点：") + coordinate(GeoPoint(model.target.latitude, model.target.longitude)),
                     L10n.text("实际发送坐标：") + coordinate(model.targetPoint),
                     L10n.text("随机偏移半径：\(model.target.jitterMeters) m"),
                     L10n.text("随机精度：\(model.target.jitterAccuracy)"),
                     "Core Location：\n" + observation(model.reporter.fix),
                     L10n.text("MapKit 蓝点：\n") + observation(model.mapLocationObservation?.fix)]
        if let point = model.mapLocationObservation?.markerPoint {
            lines.append(L10n.text("蓝点屏幕位置反算：") + coordinate(point))
        }
        if let fix = model.mapLocationObservation?.fix {
            lines.append(L10n.text("地图蓝点原始坐标距实际发送坐标：\(Geo.distance(model.targetPoint, fix.point)) m"))
            lines.append(L10n.text("地图蓝点换算后距实际发送坐标：\(Geo.distance(model.targetPoint, model.mapDatum.wgs(fromMap: fix.coordinate))) m"))
        }
        return lines.joined(separator: "\n\n")
    }

    var body: some View {
        List {
            Section(L10n.text("目标")) {
                coordinateRow(L10n.text("选点坐标"), value: coordinate(GeoPoint(model.target.latitude, model.target.longitude)))
                coordinateRow(L10n.text("实际发送坐标"), value: coordinate(model.targetPoint))
                LabeledContent(L10n.text("随机偏移半径"), value: "\(model.target.jitterMeters) m")
                LabeledContent(L10n.text("随机精度"), value: model.target.jitterAccuracy ? L10n.text("开启") : L10n.text("关闭"))
                if model.target.mode == .path {
                    Text(L10n.text("路径模式下，实际发送坐标为起点；逐帧发送位置请核对协议日志。"))
                        .font(.footnote).foregroundStyle(AppTheme.secondary)
                }
            }
            Section(L10n.text("系统回报 · Core Location")) {
                Text(observation(model.reporter.fix))
                    .font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
            }
            Section(L10n.text("地图蓝点 · MapKit")) {
                Text(observation(model.mapLocationObservation?.fix))
                    .font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                if let fix = model.mapLocationObservation?.fix {
                    LabeledContent(L10n.text("蓝点原始坐标距目标"), value: Geo.distance(model.targetPoint, fix.point).distanceText)
                    LabeledContent(L10n.text("蓝点换算后距目标"), value: Geo.distance(model.targetPoint,
                        model.mapDatum.wgs(fromMap: fix.coordinate)).distanceText)
                }
                if let point = model.mapLocationObservation?.markerPoint {
                    coordinateRow(L10n.text("屏幕位置反算"), value: coordinate(point))
                }
            }
            Section {
                Button {
                    UIPasteboard.general.string = report
                    copied = true
                } label: {
                    Label(copied ? L10n.text("已复制定位诊断") : L10n.text("复制定位诊断"),
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .accessibilityIdentifier("connection.copyCoordinates")
            } footer: {
                Text(L10n.text("屏幕反算坐标仅用于核对蓝点的显示投影，不会用于定位下发或「已生效」判定。"))
            }
        }
        .settingsCanvas()
        .navigationTitle(L10n.text("定位坐标诊断"))
    }

    private func coordinateRow(_ title: String, value: String) -> some View {
        LabeledContent(title) {
            Text(value).font(.system(.footnote, design: .monospaced))
                .multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }
}
