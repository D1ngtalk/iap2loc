import SwiftUI

struct LocationRefreshControls: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @ObservedObject var model: AppModel
    @ObservedObject var controller: LocationRefreshController
    @State private var starting = false

    var body: some View {
        if controller.state.phase != .idle {
            VStack(alignment: .leading, spacing: 6) {
                Text(controller.state.phase.title()).font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("connection.refresh.phase")
                Text(controller.state.phase.detail()).font(.footnote).foregroundStyle(AppTheme.secondary)
                if controller.state.phase == .countdown, let deadline = controller.state.deadline {
                    Text(timerInterval: deadline.addingTimeInterval(-20)...deadline, countsDown: true)
                        .font(.title3.monospacedDigit()).accessibilityIdentifier("connection.refresh.countdown")
                }
            }
        }
        if controller.backgroundPaused {
            Text(L10n.text("后台检测已暂停，请返回 iap2loc 继续确认定位状态。"))
                .font(.footnote).foregroundStyle(AppTheme.warning)
        }
        if let diagnostic = controller.diagnostic {
            Text(diagnostic).font(.footnote).foregroundStyle(AppTheme.warning)
        }
        if controller.state.phase.isActive {
            Button { Task { await controller.openSettings() } } label: {
                Label(L10n.text("打开定位服务设置"), systemImage: "arrow.up.forward.app")
            }.disabled(controller.preparingVideo).accessibilityIdentifier("connection.refresh.settings")
            if controller.videoFailed {
                Button(L10n.text("不使用画中画，直接打开设置")) { controller.runShortcut() }
                    .accessibilityIdentifier("connection.refresh.withoutVideo")
            }
            Button(L10n.text("取消刷新"), role: .cancel) { controller.cancel() }
                .accessibilityIdentifier("connection.refresh.cancel")
        } else {
            Button {
                starting = true
                Task { await controller.start(); starting = false }
            } label: {
                Label(L10n.text("刷新定位"), systemImage: "arrow.clockwise")
            }
            .disabled(starting || !model.hasRunningSession)
            .accessibilityIdentifier("connection.refresh")
            .onAppear { controller.prepareVideo() }
            .onDisappear { controller.releasePreparedVideo() }
            if !model.hasRunningSession {
                Text(L10n.text("请先启动定位，再刷新系统定位。"))
                    .font(.footnote).foregroundStyle(AppTheme.secondary)
            }
        }
        Button(action: LocationSettingsShortcut.install) {
            Label(L10n.text("添加快捷方式"), systemImage: "plus.app")
        }.accessibilityIdentifier("connection.refresh.installShortcut")
    }
}
