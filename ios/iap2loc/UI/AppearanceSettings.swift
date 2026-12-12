import SwiftUI

struct AppearanceSettings: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @ObservedObject var settings: AppSettings
    var body: some View {
        Form {
            Section {
                ForEach(AppAppearance.allCases) { appearance in
                    Button { settings.appearance = appearance } label: {
                        HStack {
                            Text(appearance.title).foregroundStyle(AppTheme.text)
                            Spacer()
                            if settings.appearance == appearance { Image(systemName: "checkmark").foregroundStyle(AppTheme.accent) }
                        }.frame(minHeight: 32).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("appearance." + appearance.rawValue)
                    .accessibilityValue(settings.appearance == appearance ? L10n.text("已选择") : "")
                }
                .id(appLanguage.code)
            } footer: { Text(L10n.text("跟随系统会自动切换浅色与深色外观。")) }
        }.settingsCanvas().navigationTitle(L10n.text("外观"))
    }
}
