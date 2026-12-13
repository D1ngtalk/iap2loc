import ActivityKit

@available(iOS 16.2, *)
struct LocationActivityAttributes: ActivityAttributes {
    typealias ContentState = LocationStatusSnapshot
    var name: String = "iap2loc"
}

@available(iOS 16.2, *)
extension LocationStatusSnapshot {
    var activityContent: ActivityContent<LocationStatusSnapshot> {
        // Equal scores favor the older session activity over a new transient prompt.
        let isPrompt = status == .ineffective && refreshURL != nil
        return ActivityContent(state: self, staleDate: validUntil, relevanceScore: isPrompt ? 100 : 0)
    }
}
