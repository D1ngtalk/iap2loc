import SwiftUI
import UIKit

/// Shared semantic tokens for both system appearances. Sizes are deliberately small and the type uses
/// system text styles, so Dynamic Type and the SF Pro optical sizes both keep working.
enum AppTheme {
    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 255) / 255,
                           green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
    static let background = adaptive(0xF2F5F9, 0x04080D)
    static let surface = adaptive(0xFFFFFF, 0x0A1018)
    static let elevated = adaptive(0xE6EDF5, 0x121B26)
    static let accent = adaptive(0x0067CB, 0x33D1FA)
    static let cyan = accent
    static let violet = adaptive(0x6353DA, 0x7866FF)
    static let text = Color(uiColor: .label)
    static let secondary = Color(uiColor: .secondaryLabel)
    static let separator = Color(uiColor: .separator)
    static let success = adaptive(0x137B53, 0x52DBA8)
    static let warning = adaptive(0x956000, 0xFFC261)
    static let error = adaptive(0xC3263E, 0xFF6B78)
    static let onAccent = adaptive(0xFFFFFF, 0x031729)
    static let inset: CGFloat = 16
    static let radius: CGFloat = 20
    static let panelRadius: CGFloat = 28
}

extension View {
    /// Native Liquid Glass when the SDK has it, otherwise the system blur material. Never a hand
    /// drawn translucent rectangle: on iOS 26 the glass curves and refracts the map underneath.
    @ViewBuilder
    func liquidGlass<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        modifier(GlassSurface(shape: shape, interactive: interactive))
    }

    @ViewBuilder
    func locationActionStyle(destructive: Bool = false, enabled: Bool = true) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glassProminent).tint(enabled ? (destructive ? AppTheme.error : AppTheme.accent) : AppTheme.secondary.opacity(0.22))
                .controlSize(.large).buttonBorderShape(.capsule)
        } else {
            self.buttonStyle(.borderedProminent).tint(enabled ? (destructive ? AppTheme.error : AppTheme.accent) : AppTheme.secondary.opacity(0.22))
                .controlSize(.large).buttonBorderShape(.capsule)
        }
        #else
        self.buttonStyle(.borderedProminent).tint(enabled ? (destructive ? AppTheme.error : AppTheme.accent) : AppTheme.secondary.opacity(0.22))
            .controlSize(.large).buttonBorderShape(.capsule)
        #endif
    }

    func floatingShadow() -> some View {
        shadow(color: .black.opacity(0.32), radius: 18, y: 8)
    }

    func appSurface() -> some View {
        self.background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: AppTheme.radius, style: .continuous)
                .strokeBorder(AppTheme.separator))
    }

    func settingsCanvas() -> some View {
        self.scrollContentBackground(.hidden)
            .background(AppTheme.background)
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct GlassSurface<S: Shape>: ViewModifier {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let shape: S
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(AppTheme.surface, in: shape)
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                content.glassEffect(.regular.interactive(interactive), in: shape)
            } else {
                content.background(.ultraThinMaterial, in: shape)
            }
            #else
            content.background(.ultraThinMaterial, in: shape)
            #endif
        }
    }
}

/// Group only neighbouring map controls; distant surfaces must not merge across the map.
struct GlassGroup<Content: View>: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    var spacing: CGFloat = 6
    @ViewBuilder var content: () -> Content

    @ViewBuilder var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

struct StatusPill: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let text: String
    var color: Color = AppTheme.accent
    var symbol: String? = nil
    var font: Font = .caption.weight(.semibold)

    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol) }
            Text(text)
        }
        .font(font)
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(color.opacity(0.12), in: Capsule())
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct PrimaryActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.bold))
            .foregroundStyle(AppTheme.onAccent)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(AppTheme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.35)
    }
}

struct SecondaryActionStyle: ButtonStyle {
    var destructive = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(destructive ? AppTheme.error : AppTheme.accent)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .frame(minHeight: 44)
            .background((destructive ? AppTheme.error : AppTheme.accent).opacity(configuration.isPressed ? 0.20 : 0.08),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .opacity(isEnabled ? 1 : 0.35)
    }
}

/// Small secondary action inside the map panel: icon + label, no chrome.
struct QuietActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var horizontalPadding: CGFloat = 14

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.footnote.weight(.semibold))
            .foregroundStyle(AppTheme.text)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
            .background(AppTheme.text.opacity(configuration.isPressed ? 0.14 : 0.07),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .opacity(isEnabled ? 1 : 0.4)
    }
}

struct MetricView: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let title: String
    let value: String
    var unit = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(AppTheme.secondary)
            Text(value)
                .font(.system(.title3, design: .monospaced).weight(.medium))
                .foregroundStyle(AppTheme.text)
                .fixedSize(horizontal: false, vertical: true)
            if !unit.isEmpty {
                Text(unit).font(.caption2).foregroundStyle(AppTheme.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
