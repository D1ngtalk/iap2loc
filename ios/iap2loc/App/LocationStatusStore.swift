import Foundation
import Combine

struct LocationStatusInput {
    var credentialsValid: Bool
    var authenticationRejected: Bool
    var connected: Bool
    var running: Bool
    var fix: ReportedLocation?
    var connectionBeganAt: Date?
    var distanceMeters: Double?
    var radiusMeters: Double?

    func resolve(at now: Date) -> LocationStatusSnapshot {
        let status: LocationStatus
        if !credentialsValid || authenticationRejected { status = .unauthenticated }
        else if !connected { status = .stopped }
        else if running, let fix, fix.producedByAccessory == true, fix.isFresh(at: now),
                let connectionBeganAt, fix.timestamp >= connectionBeganAt,
                let distanceMeters, let radiusMeters, radiusMeters.isFinite,
                distanceMeters >= 0, distanceMeters <= radiusMeters { status = .effective }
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
