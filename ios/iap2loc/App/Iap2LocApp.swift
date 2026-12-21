import SwiftUI

@main
struct Iap2LocApp: App {
    @ObservedObject private var model = AppModel.shared
    @ObservedObject private var language = AppLanguageStore.shared

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .environmentObject(model)
                .environment(\.locale, language.locale)
        }
    }
}
