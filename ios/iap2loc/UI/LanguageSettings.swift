import SwiftUI

struct LanguageSettings: View {
    @ObservedObject private var language = AppLanguageStore.shared

    var body: some View {
        Form {
            Section {
                ForEach(AppLanguage.allCases) { option in
                    Button { language.selection = option } label: {
                        HStack {
                            Text(option.title).foregroundStyle(AppTheme.text)
                            Spacer()
                            if language.selection == option {
                                Image(systemName: "checkmark").foregroundStyle(AppTheme.accent)
                            }
                        }
                        .frame(minHeight: 32).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("language." + option.rawValue)
                    .accessibilityValue(language.selection == option ? L10n.text("已选择") : "")
                }
                .id(language.code)
            } footer: {
                Text(L10n.text("默认跟随系统语言。不支持的系统语言使用英文。更改后立即生效，不影响正在运行的定位。"))
            }
        }
        .settingsCanvas()
        .navigationTitle(L10n.text("语言"))
    }
}
