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
            VStack(spacing: 10) {
                HStack {
                    brand(status)
                    Spacer()
                    heading(status, code)
                }
                details(context, code, inIsland: false)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            .activityBackgroundTint(.black)
            .activitySystemActionForegroundColor(.white)
            .widgetURL(context.state.activityURL)
        } dynamicIsland: { context in
            let status = context.state.status(at: Date(), stale: context.isStale)
            let code = context.state.languageCode ?? AppLanguage.system.resolvedCode()
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    brand(status).padding(.leading, 12)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    heading(status, code).padding(.trailing, 12)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    details(context, code, inIsland: true).padding(.horizontal, 4).padding(.top, 4)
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

    private func brand(_ status: LocationStatus) -> some View {
        Label("iap2loc", systemImage: status.symbol).font(.subheadline.bold())
            .foregroundStyle(color(status)).lineLimit(1).minimumScaleFactor(0.75)
    }

    private func heading(_ status: LocationStatus, _ code: String) -> some View {
        Text(status.localizedTitle(languageCode: code)).font(.subheadline.bold())
            .foregroundStyle(color(status)).lineLimit(1).minimumScaleFactor(0.65)
    }

    private func details(_ context: ActivityViewContext<LocationActivityAttributes>, _ code: String, inIsland: Bool) -> some View {
        Group {
            if context.isStale {
                Text(L10n.text("等待应用更新定位状态", languageCode: code)).font(.caption)
            } else {
                ActivityDetails(state: context.state, code: code, inIsland: inIsland)
            }
        }.foregroundStyle(.white).environment(\.colorScheme, .dark)
    }

    private func color(_ status: LocationStatus) -> Color {
        switch status {
        case .effective: return .green
        case .ineffective: return .orange
        case .stopped: return .white.opacity(0.8)
        case .unauthenticated: return .red
        }
    }
}

private struct ActivityDetails: View {
    let state: LocationStatusSnapshot
    let code: String
    let inIsland: Bool

    private func title(_ key: L10n.Message) -> String {
        L10n.text(key, languageCode: code)
    }

    @ViewBuilder var body: some View {
        if state.refreshing == true {
            Label(title("正在刷新定位"), systemImage: "arrow.clockwise").foregroundStyle(.orange)
        } else if let url = state.refreshURL, state.status == .ineffective {
            HStack {
                Text(title("系统未采纳定位")).font(.subheadline).lineLimit(2).minimumScaleFactor(0.8)
                Spacer()
                Link(destination: url) {
                    Label(title("刷新定位缓存"), systemImage: "arrow.clockwise")
                        .font(.footnote.bold()).lineLimit(1).minimumScaleFactor(0.72).padding(10).background(.orange, in: Capsule())
                        .foregroundStyle(.black)
                }
            }
        } else if state.status == .effective, let point = state.coordinates {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Text(state.pointName ?? title("已选择位置"))
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    Text(point).monospacedDigit().layoutPriority(1)
                }
                .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
                .privacySensitive()
                HStack {
                    Text(title("精度") + " " + (state.accuracy.map { String(format: "±%.1f m", $0) } ?? "—"))
                    Spacer()
                    Text(title("海拔") + " " + (state.altitude.map { String(format: "%.1f m", $0) } ?? "—"))
                }.font(.subheadline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, inIsland ? 12 : 0).padding(.bottom, inIsland ? 6 : 0)
            }
        } else if state.status == .effective, let route = state.route {
            VStack(spacing: 6) {
                HStack {
                    Text(title("路径进度") + " " + String(route.progress) + "%")
                    Spacer()
                    Text(title("到达时间") + " " + route.arrival)
                }.font(.caption).lineLimit(1).minimumScaleFactor(0.75)
                ProgressView(value: Double(route.progress), total: 100).tint(.green)
                HStack(spacing: 6) {
                    speedButton(route, increase: false)
                    Text(String(route.speedKmh) + " km/h")
                        .font(.subheadline.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                    speedButton(route, increase: true)
                    Spacer(minLength: 2)
                    if #available(iOS 17.0, *) {
                        Button(intent: RoutePlaybackIntent(session: route.session, paused: !route.paused)) {
                            playbackLabel(route)
                        }.buttonStyle(.bordered).tint(.blue)
                    } else if let url = URL(string: "iap2loc://playback/" + route.session + (route.paused ? "/resume" : "/pause")) {
                        Link(destination: url) { playbackLabel(route) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func speedButton(_ route: LocationStatusSnapshot.Route, increase: Bool) -> some View {
        let enabled = increase ? route.canIncrease : route.canDecrease
        let icon = Image(systemName: increase ? "plus" : "minus")
            .font(.body.bold()).foregroundStyle(.white).frame(width: 34, height: 34)
            .background(.white.opacity(0.18), in: Circle())
            .accessibilityLabel(increase ? title("加速") : title("减速"))
        if !enabled {
            icon.opacity(0.35)
        } else if #available(iOS 17.0, *) {
            Button(intent: RouteSpeedIntent(session: route.session, increase: increase)) { icon }
                .buttonStyle(.plain)
        } else if let url = URL(string: "iap2loc://speed/" + route.session + (increase ? "/plus" : "/minus")) {
            Link(destination: url) { icon }
        }
    }

    private func playbackLabel(_ route: LocationStatusSnapshot.Route) -> some View {
        Label(title(route.paused ? "继续移动" : "暂停移动"),
              systemImage: route.paused ? "play.fill" : "pause.fill")
            .font(.footnote.bold()).foregroundStyle(.blue)
            .lineLimit(1).minimumScaleFactor(0.9).layoutPriority(1)
    }
}
