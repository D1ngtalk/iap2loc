import AppIntents
import Foundation

@available(iOS 17.0, *)
struct RoutePlaybackIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Route playback"
    static var isDiscoverable: Bool { false }
    @MainActor static var apply: ((String, Bool) -> Void)?

    @Parameter(title: "Session") var session: String
    @Parameter(title: "Paused") var paused: Bool

    init() {}

    init(session: String, paused: Bool) {
        self.session = session
        self.paused = paused
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        Self.apply?(session, paused)
        return .result()
    }
}

@available(iOS 17.0, *)
struct RouteSpeedIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Adjust route speed"
    static var isDiscoverable: Bool { false }
    @MainActor static var apply: ((String, Bool) -> Void)?

    @Parameter(title: "Session") var session: String
    @Parameter(title: "Increase") var increase: Bool

    init() {}

    init(session: String, increase: Bool) {
        self.session = session
        self.increase = increase
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        Self.apply?(session, increase)
        return .result()
    }
}
