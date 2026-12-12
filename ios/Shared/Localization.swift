import Foundation
import Combine

enum AppLanguage: String, CaseIterable, Identifiable {
    case system, simplifiedChinese = "zh-Hans", english = "en"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return L10n.text("跟随系统")
        case .simplifiedChinese: return "简体中文"
        case .english: return "English"
        }
    }

    func resolvedCode(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        guard self == .system else { return rawValue }
        for language in preferredLanguages {
            let prefix = language.lowercased().split(separator: "-").first.map(String.init)
            if prefix == "zh" { return "zh-Hans" }
            if prefix == "en" { return "en" }
        }
        return "en"
    }
}

/// Kept separate from accessory configuration: changing language never restarts a session.
final class AppLanguageStore: ObservableObject {
    static let shared = AppLanguageStore()
    private let defaults: UserDefaults
    private var localeObserver: NSObjectProtocol?
    @Published var selection: AppLanguage {
        didSet { defaults.set(selection.rawValue, forKey: "appLanguage") }
    }
    var code: String { selection.resolvedCode() }
    var locale: Locale { Locale(identifier: code) }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        selection = AppLanguage(rawValue: defaults.string(forKey: "appLanguage") ?? "system") ?? .system
        localeObserver = NotificationCenter.default.addObserver(
            forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.objectWillChange.send() }
    }
    deinit { if let localeObserver { NotificationCenter.default.removeObserver(localeObserver) } }
}

enum L10n {
    private static let bundles: [String: Bundle] = Dictionary(uniqueKeysWithValues: ["en", "zh-Hans"].compactMap { code in
        Bundle.main.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:)).map { (code, $0) }
    })
    private static let tokenPattern = try! NSRegularExpression(pattern: #"\{(\d+)\}"#)
    /// Interpolated values remain data, never localization keys. Numbered tokens allow reordering.
    struct Message: ExpressibleByStringLiteral, ExpressibleByStringInterpolation {
        typealias StringInterpolation = Interpolation
        var key: String
        var arguments: [String]
        init(stringLiteral value: String) { key = value; arguments = [] }
        init(stringInterpolation: Interpolation) {
            key = stringInterpolation.key; arguments = stringInterpolation.arguments
        }
        struct Interpolation: StringInterpolationProtocol {
            var key = ""
            var arguments: [String] = []
            init(literalCapacity: Int, interpolationCount: Int) {
                key.reserveCapacity(literalCapacity); arguments.reserveCapacity(interpolationCount)
            }
            mutating func appendLiteral(_ literal: String) { key += literal }
            mutating func appendInterpolation<T>(_ value: T) {
                key += "{\(arguments.count)}"; arguments.append(String(describing: value))
            }
        }
    }

    static func text(_ message: Message, languageCode: String? = nil) -> String {
        let code = languageCode ?? AppLanguageStore.shared.code
        let bundle = bundles[code] ?? bundles["en"] ?? .main
        var result = bundle.localizedString(forKey: message.key, value: message.key, table: "Localizable")
        // Replace only tokens present in the translated template, without interpreting user data.
        let matches = tokenPattern.matches(in: result, range: NSRange(result.startIndex..., in: result))
        for match in matches.reversed() {
            guard let indexRange = Range(match.range(at: 1), in: result),
                  let index = Int(result[indexRange]), message.arguments.indices.contains(index),
                  let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: message.arguments[index])
        }
        return result
    }
}
