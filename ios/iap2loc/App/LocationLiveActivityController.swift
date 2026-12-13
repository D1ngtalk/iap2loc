import ActivityKit
import Foundation

/// Availability facade keeps the application usable on iOS 16.0 and 16.1.
@MainActor
final class LocationLiveActivityController {
    private var storage: Any?
    @available(iOS 16.2, *) private var driver: LiveActivityDriver {
        if let driver = storage as? LiveActivityDriver { return driver }
        let driver = LiveActivityDriver()
        storage = driver
        return driver
    }
    func begin(_ snapshot: LocationStatusSnapshot, desired: Bool, enabled: Bool, foreground: Bool) {
        var snapshot = snapshot
        snapshot.languageCode = AppLanguageStore.shared.code
        if #available(iOS 16.2, *) { driver.begin(snapshot, desired: desired, enabled: enabled, foreground: foreground) }
    }
    func synchronize(_ snapshot: LocationStatusSnapshot, desired: Bool, enabled: Bool, foreground: Bool) {
        var snapshot = snapshot
        snapshot.languageCode = AppLanguageStore.shared.code
        if #available(iOS 16.2, *) { driver.synchronize(snapshot, desired: desired, enabled: enabled, foreground: foreground) }
    }
}

@available(iOS 16.2, *)
@MainActor
private final class LiveActivityDriver {
    private var activity: Activity<LocationActivityAttributes>?
    private var pending: (LocationStatusSnapshot, Bool)?
    private var last: LocationStatusSnapshot?
    private var alertedURL: URL?
    private var task: Task<Void, Never>?
    private var stateTask: Task<Void, Never>?

    init() {
        // An activity from an earlier process cannot certify a new accessory session.
        let previous = Activity<LocationActivityAttributes>.activities
        Task {
            let stopped = LocationStatusSnapshot(status: .stopped, observedAt: Date(), validUntil: nil)
            for activity in previous {
                await activity.end(stopped.activityContent, dismissalPolicy: .immediate)
            }
        }
    }

    func begin(_ snapshot: LocationStatusSnapshot, desired: Bool, enabled: Bool, foreground: Bool) {
        guard desired, enabled, foreground, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if activity == nil {
            do {
                let created = try Activity.request(attributes: LocationActivityAttributes(),
                    content: snapshot.activityContent, pushType: nil)
                activity = created
                alertedURL = nil
                last = snapshot
                stateTask?.cancel()
                stateTask = Task { [weak self] in
                    for await state in created.activityStateUpdates {
                        guard !Task.isCancelled else { return }
                        if state == .dismissed || state == .ended {
                            if self?.activity?.id == created.id { self?.activity = nil; self?.last = nil }
                            return
                        }
                    }
                }
            } catch { Log.warn(L10n.text("实时活动无法启动：\(error.localizedDescription)")) }
        }
        synchronize(snapshot, desired: desired, enabled: enabled, foreground: foreground)
    }

    func synchronize(_ snapshot: LocationStatusSnapshot, desired: Bool, enabled: Bool, foreground: Bool) {
        guard activity != nil else { return }
        let end = !desired || !enabled || !ActivityAuthorizationInfo().areActivitiesEnabled
        guard end || snapshot != last else { return }
        last = snapshot
        pending = (snapshot, end)
        guard task == nil else { return }
        // Serialize writes; a slow update may never overwrite a newer disconnect/stop result.
        task = Task { [weak self] in
            guard let self else { return }
            while let (snapshot, end) = self.pending {
                self.pending = nil
                guard let activity = self.activity else { continue }
                let content = snapshot.activityContent
                if end {
                    self.activity = nil
                    self.last = nil
                    await activity.end(content, dismissalPolicy: .after(Date().addingTimeInterval(10)))
                } else {
                    // Resolve after coalescing so a superseded prompt never alerts.
                    let alert = snapshot.refreshAlert(previousURL: self.alertedURL)
                    if alert != nil {
                        self.alertedURL = snapshot.refreshURL
                        Log.info("Refresh: requesting alert on existing location activity")
                    }
                    await activity.update(content, alertConfiguration: alert)
                }
            }
            self.task = nil
        }
    }
}
