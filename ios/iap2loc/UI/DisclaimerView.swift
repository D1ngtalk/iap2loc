import SwiftUI
import CryptoKit
import UIKit

/// The supplied document is bundled verbatim and remains readable without a network connection.
enum DisclaimerDocument {
    static var revision: String {
        SHA256.hash(data: Data((text ?? "").replacingOccurrences(of: "\r\n", with: "\n").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
    static var text: String? {
        guard let url = Bundle.main.url(forResource: "disclaimer", withExtension: "md") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

struct DisclaimerView: View {
    @Environment(\.dismiss) private var dismiss
    var onReadComplete: () -> Void = {}
    @State private var recordedRead = false
    private let paragraphs = DisclaimerDocument.text?.replacingOccurrences(of: "\r\n", with: "\n")
        .components(separatedBy: "\n\n").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
              ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let paragraphs {
                        ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                            block(paragraph)
                        }
                        Text("已阅读至末尾").font(.footnote).foregroundStyle(AppTheme.secondary)
                            .accessibilityIdentifier("disclaimer.end")
                    } else {
                        Text("无法读取免责声明，请重新安装完整的应用。").foregroundStyle(AppTheme.error)
                    }
                }
                .frame(maxWidth: 720, alignment: .leading).padding(20)
                .frame(maxWidth: .infinity)
                .textSelection(.enabled)
                .background(DisclaimerScrollObserver { recordReading() })
              }
              .accessibilityIdentifier("disclaimer.scroll")
            .background(AppTheme.background)
            .navigationTitle("免责声明").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("disclaimer.done")
                        .accessibilityValue(recordedRead ? "已阅读" : "未读完")
                }
            }
        }
        .tint(AppTheme.accent)
    }

    private func recordReading() {
        guard paragraphs != nil, !recordedRead else { return }
        recordedRead = true
        onReadComplete()
    }

    @ViewBuilder private func block(_ paragraph: String) -> some View {
        if paragraph == "---" { Divider() }
        else if paragraph.hasPrefix("#") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(paragraph.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                    Text(line.drop(while: { $0 == "#" || $0 == " " }))
                        .font(line.hasPrefix("##") ? .headline : .title2.bold())
                        .foregroundStyle(AppTheme.text).accessibilityAddTraits(.isHeader)
                }
            }
        } else if paragraph.hasPrefix("- ") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(paragraph.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").accessibilityHidden(true)
                        prose(String(line.dropFirst(2)))
                    }
                }
            }
        } else if let url = URL(string: paragraph), paragraph.hasPrefix("https://") {
            Link(paragraph, destination: url).font(.body)
        } else { prose(paragraph) }
    }

    private func prose(_ text: String) -> some View {
        Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
             ?? AttributedString(text))
            .font(.body).foregroundStyle(AppTheme.text)
            .fixedSize(horizontal: false, vertical: true)
    }
}

enum DisclaimerReadingProgress {
    static func reachedEnd(contentHeight: CGFloat, offsetY: CGFloat,
                           viewportHeight: CGFloat, bottomInset: CGFloat) -> Bool {
        guard contentHeight.isFinite, offsetY.isFinite, viewportHeight.isFinite,
              bottomInset.isFinite, contentHeight > 0, viewportHeight > 0 else { return false }
        // The entire end marker must be visible; the 20 pt of trailing padding needn't be read.
        return offsetY + viewportHeight - bottomInset >= contentHeight - 20 - 2
    }
}

/// Read the real scroll geometry, including safe-area insets, after layout has settled.
/// Eager paragraph layout prevents a lazy stack's estimated height from marking an early end.
private struct DisclaimerScrollObserver: UIViewRepresentable {
    var onReadComplete: () -> Void
    func makeUIView(context: Context) -> ObserverView { ObserverView(frame: .zero) }
    func updateUIView(_ view: ObserverView, context: Context) {
        view.onReadComplete = onReadComplete
        view.scheduleCheck()
    }

    final class ObserverView: UIView {
        var onReadComplete: (() -> Void)?
        private weak var scroll: UIScrollView?
        private var observations: [NSKeyValueObservation] = []
        private var checkPending = false
        private var reported = false
        override init(frame: CGRect) { super.init(frame: frame); isUserInteractionEnabled = false }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { observations.removeAll(); scroll = nil }
            else { attach() }
        }
        override func layoutSubviews() { super.layoutSubviews(); attach(); scheduleCheck() }
        private func attach() {
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor {
                if let candidate = view as? UIScrollView {
                    guard scroll !== candidate else { return }
                    observations.removeAll()
                    scroll = candidate
                    observations = [
                        candidate.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in self?.scheduleCheck() },
                        candidate.observe(\.contentSize, options: [.new]) { [weak self] _, _ in self?.scheduleCheck() },
                        candidate.observe(\.bounds, options: [.new]) { [weak self] _, _ in self?.scheduleCheck() }
                    ]
                    scheduleCheck()
                    return
                }
                ancestor = view.superview
            }
        }
        func scheduleCheck() {
            guard !reported, !checkPending else { return }
            checkPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.checkPending = false
                guard let scroll = self.scroll, scroll.window != nil, self.bounds.height > 0,
                      scroll.contentSize.height >= self.bounds.height - 2,
                      DisclaimerReadingProgress.reachedEnd(contentHeight: scroll.contentSize.height,
                          offsetY: scroll.contentOffset.y, viewportHeight: scroll.bounds.height,
                          bottomInset: scroll.adjustedContentInset.bottom) else { return }
                self.reported = true
                self.onReadComplete?()
            }
        }
    }
}
