import Foundation

/// The same four states are consumed by the app and its Live Activity extension.
enum LocationStatus: String, Codable, CaseIterable {
    case effective, ineffective, stopped, unauthenticated
    var title: String {
        localizedTitle()
    }
    func localizedTitle(languageCode: String? = nil) -> String {
        switch self {
        case .effective: return L10n.text("已生效", languageCode: languageCode)
        case .ineffective: return L10n.text("未生效", languageCode: languageCode)
        case .stopped: return L10n.text("未启动", languageCode: languageCode)
        case .unauthenticated: return L10n.text("未认证", languageCode: languageCode)
        }
    }
    var symbol: String {
        switch self {
        case .effective: return "location.fill"
        case .ineffective: return "location.slash"
        case .stopped: return "pause.circle"
        case .unauthenticated: return "exclamationmark.shield"
        }
    }
}

struct LocationStatusSnapshot: Codable, Hashable {
    var status: LocationStatus
    var observedAt: Date
    var validUntil: Date?
    var languageCode: String? = nil

    struct Route: Codable, Hashable {
        let progress: Int
        let arrival: String
        let speedKmh: Int
        let paused: Bool
        let session: String
        var canDecrease = false
        var canIncrease = false
    }
    var route: Route?
    var pointName: String?
    var coordinates: String?
    var accuracy: Double?
    var altitude: Double?
    var refreshing: Bool?
    var refreshURL: URL? = nil

    var activityURL: URL? {
        if status == .ineffective, let refreshURL { return refreshURL }
        return URL(string: "iap2loc://console")
    }

    /// A suspended process cannot promise continued adoption. Expire the confirmation on the
    /// lock screen even when no further app callback can execute.
    func status(at now: Date, stale: Bool = false) -> LocationStatus {
        guard status == .effective else { return status }
        if stale || validUntil.map({ now >= $0 }) != false { return .ineffective }
        return .effective
    }
}
