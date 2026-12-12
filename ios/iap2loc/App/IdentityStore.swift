import Foundation
import Combine

/// MFi material the user imported, kept in Documents/identity so the Files app can also drop the
/// two files there directly.
final class IdentityStore: ObservableObject, IdentityProvider {
    struct ImportOutcome {
        var keyImported = false
        var certificateImported = false
        var problems: [String] = []
    }

    static let maxFileSize = 1 << 20

    let directory: URL
    private let fileManager = FileManager.default
    private let provisioned: ProvisionedIdentityProvider?
    var hasProvisionedIdentity: Bool { provisioned != nil }
    @Published private(set) var usingProvisioned = false
    var provisionedDescription: String? { usingProvisioned ? provisioned?.statusDescription : nil }

    @Published private(set) var hasKey = false
    @Published private(set) var hasCertificate = false
    @Published private(set) var report: IdentityReport?
    @Published private(set) var reportError: String?
    @Published private(set) var lastImport: ImportOutcome?

    var keyURL: URL { directory.appendingPathComponent(MfiSigner.keyFile) }
    var certificateURL: URL { directory.appendingPathComponent(MfiSigner.certificateFile) }

    var isComplete: Bool { hasKey && hasCertificate }

    func hasValidCredentials(at now: Date = Date()) -> Bool {
        (isComplete || usingProvisioned) && reportError == nil && report?.keyMatchesCertificate == true &&
            report?.certificates.isEmpty == false &&
            report?.certificates.allSatisfy { $0.isValid(at: now) } == true
    }

    var missingFile: String? {
        if hasKey && !hasCertificate { return MfiSigner.certificateFile }
        if hasCertificate && !hasKey { return MfiSigner.keyFile }
        return nil
    }

    init(directory: URL, provisioned: ProvisionedIdentityProvider? = ProvisionedIdentity.load()) {
        self.directory = directory
        self.provisioned = provisioned
        refresh()
    }

    var name: String { "imported" }

    var warning: String? {
        if usingProvisioned { return provisioned?.warning }
        if let missingFile {
            return L10n.text("自定义 MFi 身份尚未完整导入，还需要 \(missingFile)。当前仍可连接和识别，但认证不会通过。")
        }
        if isComplete {
            if let report, report.keyMatchesCertificate == false {
                return L10n.text("私钥与证书不匹配：认证会失败，请重新导入配套的 identity.pk8 与 certificate.p7b。")
            }
            return nil
        }
        return L10n.text("尚未导入 MFi 身份（identity.pk8 与 certificate.p7b）：可以创建虚拟配件并完成识别，但认证不会通过，iPhone 不会采用这里发送的定位。")
    }

    func prime() {
        refresh()
    }

    func refresh() {
        hasKey = fileManager.fileExists(atPath: keyURL.path)
        hasCertificate = fileManager.fileExists(atPath: certificateURL.path)
        report = nil
        reportError = nil
        usingProvisioned = false

        if !hasKey && !hasCertificate, let provisioned {
            provisioned.prime()
            usingProvisioned = true
            report = provisioned.report
            reportError = provisioned.warning
            return
        }

        guard isComplete else { return }
        do {
            let key = try Data(contentsOf: keyURL)
            let certificate = try Data(contentsOf: certificateURL)
            report = try IdentityInspector.inspect(pk8: [UInt8](key), p7b: [UInt8](certificate))
        } catch {
            reportError = error.localizedDescription
        }
    }

    func resolve(_ directory: String?) throws -> ResolvedIdentity {
        if let directory, !directory.isEmpty {
            let url = URL(fileURLWithPath: directory)
            if !fileManager.fileExists(atPath: url.path), let provisioned { return try provisioned.resolve(nil) }
            return ResolvedIdentity(signer: try MfiSigner.load(directory: url), description: L10n.text("文件 \(url.path)"))
        }
        if !hasKey && !hasCertificate, let provisioned { return try provisioned.resolve(nil) }
        guard isComplete else { return ResolvedIdentity(signer: nil, description: L10n.text("无")) }
        return ResolvedIdentity(signer: try MfiSigner.load(directory: self.directory), description: L10n.text("已导入的 MFi 身份"))
    }

    @discardableResult
    func importFiles(_ urls: [URL]) -> ImportOutcome {
        var outcome = ImportOutcome()
        var key: Bytes?
        var certificate: Bytes?

        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }

            let bytes: Bytes
            do {
                let data = try Data(contentsOf: url)
                guard data.count <= IdentityStore.maxFileSize else {
                    outcome.problems.append(L10n.text("\(url.lastPathComponent)：文件过大，不像是密钥或证书"))
                    continue
                }
                bytes = [UInt8](data)
            } catch {
                outcome.problems.append(L10n.text("\(url.lastPathComponent)：无法读取（\(error.localizedDescription)）"))
                continue
            }

            classify(name: url.lastPathComponent, bytes: bytes, key: &key, certificate: &certificate, problems: &outcome.problems)
        }

        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            if let key {
                try write(key, to: keyURL)
                outcome.keyImported = true
            }
            if let certificate {
                try write(certificate, to: certificateURL)
                outcome.certificateImported = true
            }
        } catch {
            outcome.problems.append(L10n.text("保存失败：\(error.localizedDescription)"))
        }

        lastImport = outcome
        refresh()
        return outcome
    }

    private func classify(name: String, bytes: Bytes, key: inout Bytes?, certificate: inout Bytes?, problems: inout [String]) {
        let candidates = [bytes, IdentityInspector.pemBody(bytes)].compactMap { $0 }
        for candidate in candidates where IdentityInspector.isPrivateKey(candidate) {
            key = candidate
            return
        }
        if !IdentityInspector.parseCertificates(bytes).isEmpty {
            certificate = bytes
            return
        }
        if let text = String(bytes: bytes.prefix(80), encoding: .ascii), text.contains("EC PRIVATE KEY") {
            problems.append(L10n.text("\(name)：这是 SEC1 格式（BEGIN EC PRIVATE KEY）的私钥，请先转换为 PKCS#8，例如 ") +
                            "openssl pkcs8 -topk8 -nocrypt -in key.pem -outform DER -out identity.pk8")
            return
        }
        problems.append(L10n.text("\(name)：无法识别，需要 identity.pk8（私钥）或 certificate.p7b（证书链）；压缩包请先解压"))
    }

    private func write(_ bytes: Bytes, to url: URL) throws {
        try Data(bytes).write(to: url, options: .atomic)
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func delete() {
        try? fileManager.removeItem(at: keyURL)
        try? fileManager.removeItem(at: certificateURL)
        lastImport = nil
        refresh()
    }
}
