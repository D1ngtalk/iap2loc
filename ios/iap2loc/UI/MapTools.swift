import SwiftUI

extension View {
    func buttonHint(_ text: String, show: @escaping (String) -> Void) -> some View {
        self.accessibilityHint(text)
            .highPriorityGesture(LongPressGesture(minimumDuration: 0.55).onEnded { _ in show(text) })
    }
}

struct MapStyleOptions: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let selection: ConsoleMapStyle
    var onSelect: (ConsoleMapStyle) -> Void
    var body: some View {
        VStack(spacing: 0) {
            ForEach(ConsoleMapStyle.allCases) { style in
                Button { onSelect(style) } label: {
                    HStack {
                        Text(style.title)
                        Spacer()
                        if selection == style { Image(systemName: "checkmark").foregroundStyle(AppTheme.accent) }
                    }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.text)
                    .padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityIdentifier("mapStyle.option.\(style.rawValue)")
            }
            .id(appLanguage.code)
        }
        .padding(.vertical, 9)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .contain).accessibilityIdentifier("console.mapStyle.options")
    }
}
