import Foundation
import SwiftUI

/// Tracks whether the current touch already triggered a long-press action, so a native
/// SwiftUI Button keeps its tap unobstructed on iOS 16–17 without firing a trailing tap
/// after a long press.
struct ButtonHintGate {
    private(set) var hintFired = false
    private(set) var suppressTap = false

    init() {}

    mutating func beginPress() {
        hintFired = false
        suppressTap = false
    }

    /// Returns true once per touch when the long-press threshold is reached.
    mutating func fireHint() -> Bool {
        guard !hintFired else { return false }
        hintFired = true
        suppressTap = true
        return true
    }

    mutating func endTouch() {
        hintFired = false
        suppressTap = false
    }

    /// Returns true when a normal tap should invoke the button's primary action.
    mutating func consumeTap() -> Bool {
        if suppressTap {
            suppressTap = false
            hintFired = false
            return false
        }
        return true
    }
}

/// Reference storage for `ButtonHintGate` so gesture `.updating` callbacks can reset
/// touch state synchronously without mutating SwiftUI `@State` during a view update.
final class ButtonHintGateBox {
    var gate = ButtonHintGate()
    init() {}
}

/// Distinguishes single and double taps without `LongPressGesture.exclusively(before: TapGesture)`,
/// which can swallow taps on iOS 16–17.
struct DoubleTapDetector {
    var window: TimeInterval = 0.35
    private var lastTap: TimeInterval?

    init(window: TimeInterval = 0.35) {
        self.window = window
    }

    mutating func registerTap(at now: TimeInterval) -> Bool {
        if let previous = lastTap, now >= previous, now - previous <= window {
            lastTap = nil
            return true
        }
        lastTap = now
        return false
    }

    mutating func reset() {
        lastTap = nil
    }
}

/// Native Button with a simultaneous long-press action that avoids `.highPriorityGesture`
/// (which blocks button taps on iOS 16 and iOS 17) while suppressing the trailing tap
/// when a long press fires.
struct LongPressButton<Label: View>: View {
    let minimumDuration: Double
    let action: () -> Void
    let onLongPress: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var box = ButtonHintGateBox()
    @GestureState private var pressing = false

    init(minimumDuration: Double = 0.55,
         action: @escaping () -> Void,
         onLongPress: @escaping () -> Void,
         @ViewBuilder label: @escaping () -> Label) {
        self.minimumDuration = minimumDuration
        self.action = action
        self.onLongPress = onLongPress
        self.label = label
    }

    var body: some View {
        Button {
            if box.gate.consumeTap() { action() }
        } label: {
            label()
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: minimumDuration)
                .updating($pressing) { current, state, _ in
                    if current && !state { box.gate.beginPress() }
                    state = current
                }
                .onEnded { _ in
                    if box.gate.fireHint() { onLongPress() }
                }
        )
    }
}

struct HintButton<Label: View>: View {
    let hint: String
    let showHint: (String) -> Void
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    init(hint: String,
         showHint: @escaping (String) -> Void,
         action: @escaping () -> Void,
         @ViewBuilder label: @escaping () -> Label) {
        self.hint = hint
        self.showHint = showHint
        self.action = action
        self.label = label
    }

    var body: some View {
        LongPressButton(action: action, onLongPress: { showHint(hint) }, label: label)
            .accessibilityHint(hint)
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
