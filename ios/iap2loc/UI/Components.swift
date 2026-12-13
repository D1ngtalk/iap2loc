import SwiftUI
import UIKit

struct SectionCard<Content: View>: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(.headline)
                .foregroundStyle(AppTheme.text)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 20)
        .overlay(alignment: .bottom) { Rectangle().fill(AppTheme.separator).frame(height: 1) }
    }
}

struct ValueRow: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let label: String
    let value: String
    var mono = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(label).foregroundStyle(AppTheme.secondary)
                Spacer(minLength: 12)
                valueText.fixedSize()
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(label).foregroundStyle(AppTheme.secondary)
                valueText
            }
        }
        .font(.subheadline)
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private var valueText: some View {
        Text(value)
            .font(mono ? .system(.subheadline, design: .monospaced) : .subheadline)
            .foregroundStyle(AppTheme.text)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct NumberField: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let title: String
    var placeholder = ""
    @Binding var text: String
    var keyboard: UIKeyboardType = .numbersAndPunctuation
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                                : AnyLayout(HStackLayout(spacing: 16))
        layout {
            Text(title).font(.subheadline).foregroundStyle(AppTheme.secondary)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            TextField(placeholder, text: $text)
                .keyboardType(keyboard)
                .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                .font(.system(.subheadline, design: .monospaced))
                .foregroundStyle(AppTheme.text)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : 190)
                .background(AppTheme.elevated.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel(title)
        }
    }
}

struct StageBadge: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let stage: SessionStage

    private var color: Color {
        switch stage {
        case .streaming: return AppTheme.success
        case .waitingSubscription: return AppTheme.cyan
        case .authenticating, .identifying, .connecting, .link: return AppTheme.warning
        case .failed: return AppTheme.error
        case .stopped: return AppTheme.secondary
        }
    }

    var body: some View {
        StatusPill(text: stage.text, color: color, symbol: stage == .streaming ? "waveform" : nil)
    }
}

struct StatusDot: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let ok: Bool
    var body: some View {
        Circle()
            .fill(ok ? AppTheme.success : AppTheme.secondary)
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}

struct ToastBanner: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let text: String

    var body: some View {
        Label(text, systemImage: "info.circle.fill")
            .font(.footnote.weight(.medium))
            .foregroundStyle(AppTheme.text)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .liquidGlass(in: Capsule())
            .overlay(Capsule().strokeBorder(AppTheme.accent.opacity(0.28)))
            .padding(.horizontal, 20)
            .accessibilityLabel(text)
    }
}

struct HintText: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(AppTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension Double {
    /// "1.23 km" or "850 m", whichever reads better.
    var distanceText: String {
        if self >= 1000 { return String(format: "%.2f km", self / 1000) }
        return String(format: "%.0f m", self)
    }
}

extension Date {
    var shortTimeText: String { Log.format(self) }
}

/// Format the full log only after an explicit export, never while a settings list is rendering.
struct LogExportButton<Label: View>: View {
    @ObservedObject private var language = AppLanguageStore.shared
    @ViewBuilder var label: () -> Label
    @State private var export: LogExport?

    var body: some View {
        Button { export = LogExport(text: Log.exportText()) } label: { label() }
            .sheet(item: $export) { export in LogShareSheet(text: export.text) }
    }
}

private struct LogExport: Identifiable {
    let id = UUID()
    let text: String
}

private struct LogShareSheet: UIViewControllerRepresentable {
    let text: String
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
