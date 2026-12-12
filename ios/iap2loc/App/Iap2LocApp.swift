import SwiftUI

@main
struct Iap2LocApp: App {
    @StateObject private var model = AppModel()
    @ObservedObject private var language = AppLanguageStore.shared

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .environmentObject(model)
                .environment(\.locale, language.locale)
        }
    }
}
