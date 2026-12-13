import Foundation
import Combine

/// Only prompt once per uninterrupted period of non-adoption.
struct RefreshPrompt {
    static let delay: TimeInterval = 0.5
    private var since: Date?
    var waiting: Bool { since != nil && url == nil }
    private(set) var url: URL?
    mutating func observe(eligible: Bool, now: Date = Date()) -> Bool {
        guard eligible else { since = nil; url = nil; return false }
        guard let since else { self.since = now; return false }
        guard url == nil, now.timeIntervalSince(since) >= Self.delay else { return false }
        url = URL(string: "iap2loc://refresh/" + UUID().uuidString)
        return true
    }
}

struct LocationStatusInput {
    var credentialsValid: Bool
    var authenticationRejected: Bool
    var connected: Bool
    var running: Bool
    var fix: ReportedLocation?
    var connectionBeganAt: Date?

    func resolve(at now: Date) -> LocationStatusSnapshot {
        let status: LocationStatus
        if !credentialsValid || authenticationRejected { status = .unauthenticated }
        else if !connected { status = .stopped }
        else if running, let fix, fix.producedByAccessory == true, fix.isFresh(at: now),
                let connectionBeganAt, fix.timestamp >= connectionBeganAt { status = .effective }
        else { status = .ineffective }
        return LocationStatusSnapshot(status: status, observedAt: fix?.timestamp ?? now,
                                      validUntil: status == .effective ? fix?.expiresAt : nil)
    }
}

@MainActor
final class LocationStatusStore: ObservableObject {
    @Published private(set) var snapshot = LocationStatusSnapshot(status: .unauthenticated, observedAt: Date(), validUntil: nil)
    func update(_ input: LocationStatusInput, at now: Date = Date()) {
        var next = input.resolve(at: now)
        // A 400 ms session poll must not generate duplicate ActivityKit writes.
        if next.status == snapshot.status && next.validUntil == snapshot.validUntil { next.observedAt = snapshot.observedAt }
        if next != snapshot { snapshot = next }
    }
}
