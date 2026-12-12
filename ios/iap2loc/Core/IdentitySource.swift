import Foundation

struct ResolvedIdentity {
    var signer: MfiSigner?
    var description: String
}

/// Optional identity source. The app installs a provider that reads the files the user imported;
/// a bare build falls back to whatever directory a request names.
protocol IdentityProvider: AnyObject {
    var name: String { get }
    /// Human readable problem to surface in the console, if any.
    var warning: String? { get }
    func resolve(_ directory: String?) throws -> ResolvedIdentity
    /// Called once when the console starts, before any session exists.
    func prime()
}

/// Optional metadata for a distribution-supplied identity provider.
protocol ProvisionedIdentityProvider: IdentityProvider {
    var report: IdentityReport? { get }
    var statusDescription: String { get }
}

enum IdentitySource {
    static var provider: IdentityProvider?

    static var warning: String? { provider?.warning }

    static func resolve(_ directory: String?) throws -> ResolvedIdentity {
        if let provider { return try provider.resolve(directory) }

        if let directory, !directory.isEmpty {
            let url = URL(fileURLWithPath: directory)
            return ResolvedIdentity(signer: try MfiSigner.load(directory: url), description: L10n.text("文件 \(url.path)"))
        }

        return ResolvedIdentity(signer: nil, description: L10n.text("无"))
    }

    static func prime() {
        provider?.prime()
    }
}
