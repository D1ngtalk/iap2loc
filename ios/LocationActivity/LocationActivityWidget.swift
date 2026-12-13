import ActivityKit
import SwiftUI
import WidgetKit

@main
struct LocationActivityBundle: WidgetBundle {
    var body: some Widget { LocationActivityWidget() }
}

struct LocationActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LocationActivityAttributes.self) { context in
            let status = context.state.status(at: Date(), stale: context.isStale)
            let code = context.state.languageCode ?? AppLanguage.system.resolvedCode()
            HStack(spacing: 14) {
                Image(systemName: context.state.refresh == nil ? status.symbol : "arrow.clockwise")
                    .font(.title2).foregroundStyle(color(status))
                VStack(alignment: .leading, spacing: 4) {
                    Text("iap2loc").font(.caption).foregroundStyle(.secondary)
                    if let refresh = context.state.refresh {
                        RefreshActivityContent(refresh: refresh, code: code)
                    } else if context.state.refreshURL != nil {
                        Text(status.localizedTitle(languageCode: code)).font(.headline)
                        Text(L10n.text("轻点刷新定位", languageCode: code)).font(.subheadline)
                    } else { Text(status.localizedTitle(languageCode: code)).font(.headline) }
                }
                Spacer()
                if context.isStale && context.state.refresh == nil { Text(L10n.text("等待更新", languageCode: code)).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(18)
            .activityBackgroundTint(Color(uiColor: .secondarySystemBackground))
            .activitySystemActionForegroundColor(Color.primary)
            .widgetURL(context.state.activityURL)
        } dynamicIsland: { context in
            let status = context.state.status(at: Date(), stale: context.isStale)
            let code = context.state.languageCode ?? AppLanguage.system.resolvedCode()
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("iap2loc", systemImage: context.state.refresh == nil ? status.symbol : "arrow.clockwise")
                        .font(.headline).foregroundStyle(color(status))
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.refresh == nil {
                        Text(status.localizedTitle(languageCode: code)).font(.headline).foregroundStyle(color(status))
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if let refresh = context.state.refresh {
                        RefreshActivityContent(refresh: refresh, code: code)
                    } else {
                        Text(context.state.refreshURL != nil ? L10n.text("轻点刷新定位", languageCode: code) :
                             context.isStale ? L10n.text("等待应用更新定位状态", languageCode: code) : L10n.text("虚拟定位", languageCode: code))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.refresh == nil ? status.symbol : "arrow.clockwise").foregroundStyle(color(status))
            } compactTrailing: {
                if let refresh = context.state.refresh {
                    if refresh.phase == .countdown, let deadline = refresh.deadline {
                        Text(timerInterval: deadline.addingTimeInterval(-20)...deadline, countsDown: true)
                            .monospacedDigit().font(.caption).frame(width: 38)
                    } else {
                        Image(systemName: refresh.phase == .succeeded ? "checkmark" : "gearshape")
                    }
                } else {
                    Text(status.localizedTitle(languageCode: code)).font(.caption2.weight(.semibold)).foregroundStyle(color(status))
                }
            } minimal: {
                Image(systemName: context.state.refresh == nil ? status.symbol : "arrow.clockwise").foregroundStyle(color(status))
            }
            .widgetURL(context.state.activityURL)
            .keylineTint(color(status))
        }
    }

    private func color(_ status: LocationStatus) -> Color {
        switch status {
        case .effective: return .green
        case .ineffective: return .orange
        case .stopped: return .secondary
        case .unauthenticated: return .red
        }
    }
}

private struct RefreshActivityContent: View {
    let refresh: LocationRefreshPresentation
    let code: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(refresh.phase.title(languageCode: code)).font(.headline)
                    .lineLimit(1).minimumScaleFactor(0.7)
                if refresh.phase == .countdown, let deadline = refresh.deadline {
                    Text(timerInterval: deadline.addingTimeInterval(-20)...deadline, countsDown: true)
                        .font(.headline.monospacedDigit()).frame(width: 54)
                        .accessibilityLabel(L10n.text("刷新定位倒计时", languageCode: code))
                }
            }
            Text(refresh.phase.detail(languageCode: code)).font(.caption).foregroundStyle(.secondary)
                .lineLimit(2).minimumScaleFactor(0.85)
                .padding(.bottom, 5)
        }
    }
}
