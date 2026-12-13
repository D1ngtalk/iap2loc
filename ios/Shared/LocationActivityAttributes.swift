import ActivityKit
import Foundation

@available(iOS 16.2, *)
struct LocationActivityAttributes: ActivityAttributes {
    typealias ContentState = LocationStatusSnapshot
    var name: String = "iap2loc"
}

@available(iOS 16.2, *)
extension LocationStatusSnapshot {
    var activityContent: ActivityContent<LocationStatusSnapshot> {
        ActivityContent(state: self, staleDate: validUntil, relevanceScore: 100)
    }

    func refreshAlert(previous: LocationStatus?, background: Bool) -> AlertConfiguration? {
        guard background, previous == .effective, status == .ineffective, refreshURL != nil else { return nil }
        let message = L10n.text("轻点刷新定位", languageCode: languageCode)
        return AlertConfiguration(
            title: LocalizedStringResource(stringLiteral: status.localizedTitle(languageCode: languageCode)),
            body: LocalizedStringResource(stringLiteral: message), sound: .default)
    }
}
