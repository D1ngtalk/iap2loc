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
                Image(systemName: status.symbol).font(.title2).foregroundStyle(color(status))
                VStack(alignment: .leading, spacing: 4) {
                    Text("iap2loc").font(.caption).foregroundStyle(.secondary)
                    Text(status.localizedTitle(languageCode: code)).font(.headline)
                    if context.state.refreshURL != nil {
                        Text(L10n.text("轻点刷新定位", languageCode: code)).font(.subheadline)
                    }
                }
                Spacer()
                if context.isStale { Text(L10n.text("等待更新", languageCode: code)).font(.caption).foregroundStyle(.secondary) }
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
                    Label("iap2loc", systemImage: status.symbol).font(.headline).foregroundStyle(color(status))
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(status.localizedTitle(languageCode: code)).font(.headline).foregroundStyle(color(status))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.isStale {
                        Text(L10n.text("等待应用更新定位状态", languageCode: code))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        ActivityDetails(state: context.state, code: code)
                    }
                }
            } compactLeading: {
                Image(systemName: status.symbol).foregroundStyle(color(status))
            } compactTrailing: {
                Text(status.localizedTitle(languageCode: code)).font(.caption2.weight(.semibold)).foregroundStyle(color(status))
            } minimal: {
                Image(systemName: status.symbol).foregroundStyle(color(status))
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

private struct ActivityDetails: View {
    let state: LocationStatusSnapshot
    let code: String

    private func title(_ key: L10n.Message) -> String {
        L10n.text(key, languageCode: code)
    }

    @ViewBuilder var body: some View {
        if state.refreshing == true {
            Label(title("正在刷新定位"), systemImage: "arrow.clockwise").foregroundStyle(.orange)
        } else if let url = state.refreshURL, state.status == .ineffective {
            HStack {
                Text(title("需要刷新定位")).font(.subheadline)
                Spacer()
                Link(destination: url) {
                    Label(title("刷新定位"), systemImage: "arrow.clockwise")
                        .font(.footnote.bold()).padding(10).background(.orange, in: Capsule())
                        .foregroundStyle(.black)
                }
            }
        } else if state.status == .effective, let point = state.coordinates {
            Text(point).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
        } else if state.status == .effective, let route = state.route {
            VStack(spacing: 6) {
                HStack {
                    Text(title("路径进度") + " " + String(route.progress) + "%")
                    Spacer()
                    Text(title("到达时间") + " " + route.arrival)
                }.font(.caption).lineLimit(1).minimumScaleFactor(0.75)
                ProgressView(value: Double(route.progress), total: 100).tint(.green)
                HStack {
                    if let url = URL(string: "iap2loc://speed/" + route.session) {
                        Link(destination: url) {
                            Label(String(route.speedKmh) + " km/h", systemImage: "speedometer")
                                .font(.headline.monospacedDigit()).padding(.vertical, 8)
                        }
                    }
                    Spacer()
                    if #available(iOS 17.0, *) {
                        Button(intent: RoutePlaybackIntent(session: route.session, paused: !route.paused)) {
                            playbackLabel(route)
                        }.buttonStyle(.bordered)
                    } else if let url = URL(string: "iap2loc://playback/" + route.session + (route.paused ? "/resume" : "/pause")) {
                        Link(destination: url) { playbackLabel(route) }
                    }
                }
            }
        }
    }

    private func playbackLabel(_ route: LocationStatusSnapshot.Route) -> some View {
        Label(title(route.paused ? "继续移动" : "暂停移动"),
              systemImage: route.paused ? "play.fill" : "pause.fill").font(.footnote.bold())
    }
}
