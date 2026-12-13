import SwiftUI

struct RootView: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let model: AppModel
    @ObservedObject private var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected = 0
    @State private var toast: String?
    @State private var refreshBanner: URL?
    @State private var showOnboarding = false

    init(model: AppModel) {
        self.model = model
        self.settings = model.settings
    }

    var body: some View {
        // Native TabView on purpose: on iOS 26 SwiftUI renders the system Liquid Glass tab bar and
        // on iOS 16 it falls back to the system material. No opaque UITabBarAppearance override,
        // which would flatten the glass into a solid strip.
        TabView(selection: $selected) {
            ConsoleView(tab: $selected)
                .tabItem { Label(L10n.text("控制台"), systemImage: selected == 0 ? "location.fill" : "location") }
                .tag(0)

            LogView()
                .tabItem { Label(L10n.text("日志"), systemImage: selected == 1 ? "terminal.fill" : "terminal") }
                .tag(1)

            SettingsView()
                .tabItem { Label(L10n.text("设置"), systemImage: selected == 2 ? "gearshape.fill" : "gearshape") }
                .tag(2)
        }
        .onOpenURL { url in
            guard url.scheme == "iap2loc" else { return }
            selected = 0
            if url.host == "refresh" { Task { await model.handleRefreshLink(url) } }
        }
        .tint(AppTheme.accent)
        .preferredColorScheme(settings.appearance.colorScheme)
        .onReceive(model.$refreshBanner.removeDuplicates()) { refreshBanner = $0 }
        .overlay(alignment: .top) {
            if let url = refreshBanner, scenePhase == .active {
                Button {
                    Task { await model.handleRefreshLink(url) }
                } label: {
                    Label(L10n.text("轻点刷新定位"), systemImage: "arrow.clockwise")
                        .font(.headline).foregroundStyle(.orange)
                        .padding(.horizontal, 20).frame(minHeight: 44)
                        .background(.black, in: Capsule())
                }
                .accessibilityIdentifier("refresh.fallback")
                .task(id: url) {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if !Task.isCancelled, refreshBanner == url { refreshBanner = nil }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let toast {
                ToastBanner(text: toast)
                    .padding(.bottom, 76)
                    .allowsHitTesting(false)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: toast)
        // Packet counters and live fixes belong to the console, not the TabView/navigation tree.
        .onReceive(model.$toast.removeDuplicates()) { toast = $0 }
        .onReceive(model.$showOnboarding.removeDuplicates()) { showOnboarding = $0 }
        .onAppear { model.setSceneActive(scenePhase == .active) }
        .onReceive(appLanguage.$selection.dropFirst()) { _ in
            // Only refresh presentation; never touch the accessory lifecycle or target.
            DispatchQueue.main.async { model.refreshLocalizedPresentation() }
        }
        .onChange(of: scenePhase) { phase in
            // The endpoint does not survive every suspension; rebuild it when the app returns
            // instead of leaving a stale "定位中" on screen.
            model.setSceneActive(phase == .active)
            if phase == .active { model.resumeIfNeeded() }
        }
        .sheet(isPresented: Binding(
            get: { showOnboarding && !settings.onboardingDone },
            set: { model.showOnboarding = $0 }
        )) {
            OnboardingView(onFinish: {
                model.settings.onboardingDone = true
                model.showOnboarding = false
            })
        }
    }
}
