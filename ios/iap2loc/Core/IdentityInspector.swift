import Foundation
import Security

struct CertificateInfo {
    var summary: String
    var subject: String
    var issuer: String
    var notBefore: Date?
    var notAfter: Date?
    var serial: String

    func isValid(at date: Date = Date()) -> Bool {
        if let notBefore, date < notBefore { return false }
        if let notAfter, date > notAfter { return false }
        return true
    }
}

struct IdentityReport {
    var keyBits: Int
    var certificates: [CertificateInfo]
    /// nil when no certificate carried an EC public key to test against.
    var keyMatchesCertificate: Bool?
}

/// The inspect-identity command, as a library: what the key is, which certificates the chain
/// holds and whether the private key belongs to one of them.
enum IdentityInspector {
    static func isPrivateKey(_ bytes: Bytes) -> Bool {
        (try? MfiSigner.importKey(bytes)) != nil
    }

    /// Every certificate in a PKCS#7 container, in the order the container lists them.
    static func parseCertificates(_ bytes: Bytes) -> [SecCertificate] {
        let der = pemBody(bytes) ?? bytes
        var raws: [Bytes] = []
        collectCertificates(der, depth: 0, into: &raws)
        return raws.compactMap { SecCertificateCreateWithData(nil, Data($0) as CFData) }
    }

    static func inspect(pk8: Bytes, p7b: Bytes) throws -> IdentityReport {
        let signer = try MfiSigner.fromMaterial(pk8: pk8, certificate: p7b)
        let certificates = parseCertificates(p7b)
        if certificates.isEmpty {
            throw MfiError.importFailed(L10n.text("certificate.p7b 中没有可解析的证书"))
        }

        var probe = Bytes(repeating: 0, count: 32)
        var generator = SystemRandomNumberGenerator()
        for index in probe.indices { probe[index] = UInt8.random(in: 0...255, using: &generator) }
        let signature = try signer.signDigestDER(probe)

        var tested = false
        var matched = false
        for certificate in certificates {
            guard let publicKey = SecCertificateCopyKey(certificate) else { continue }
            guard SecKeyGetBlockSize(publicKey) == 32 else { continue }
            tested = true
            var error: Unmanaged<CFError>?
            let valid = SecKeyVerifySignature(
                publicKey,
                .ecdsaSignatureDigestX962SHA256,
                Data(probe) as CFData,
                Data(signature) as CFData,
                &error
            )
            if valid {
                matched = true
                break
            }
        }

        let infos = certificates.map { certificate -> CertificateInfo in
            let summary = subjectSummary(certificate)
            let der = [UInt8](SecCertificateCopyData(certificate) as Data)
            let parsed = parseCertificate(der)
            return CertificateInfo(
                summary: summary,
                subject: (parsed?.subject.isEmpty == false ? parsed?.subject : summary) ?? summary,
                issuer: parsed?.issuer ?? "",
                notBefore: parsed?.notBefore,
                notAfter: parsed?.notAfter,
                serial: parsed?.serial ?? ""
            )
        }

        return IdentityReport(keyBits: signer.keyBits, certificates: infos,
                              keyMatchesCertificate: tested ? matched : nil)
    }

    private static func subjectSummary(_ certificate: SecCertificate) -> String {
        guard let summary = SecCertificateCopySubjectSummary(certificate) else { return "certificate" }
        return summary as String
    }

    // MARK: - PKCS#7 walking

    /// A certs-only PKCS#7 is ContentInfo → [0] → SignedData → [0] certificates. Rather than
    /// hard-coding that path, walk every constructed value and keep the SEQUENCEs the Security
    /// framework accepts as certificates.
    private static func collectCertificates(_ bytes: Bytes, depth: Int, into found: inout [Bytes]) {
        guard depth < 8, found.count < 32 else { return }
        var offset = 0
        while offset < bytes.count {
            guard let tlv = try? Der.read(bytes, &offset) else { return }
            if tlv.tag == 0x30 {
                if SecCertificateCreateWithData(nil, Data(tlv.raw) as CFData) != nil {
                    found.append(tlv.raw)
                    continue
                }
                collectCertificates(tlv.value, depth: depth + 1, into: &found)
            } else if tlv.tag & 0x20 != 0 {
                collectCertificates(tlv.value, depth: depth + 1, into: &found)
            }
        }
    }

    /// The DER inside "-----BEGIN PKCS7-----" / "-----BEGIN CERTIFICATE-----" text, if any.
    static func pemBody(_ bytes: Bytes) -> Bytes? {
        guard let text = String(bytes: bytes, encoding: .ascii), text.contains("-----BEGIN") else { return nil }
        let lines = text.split(whereSeparator: \.isNewline)
            .filter { !$0.hasPrefix("-----") }
            .joined()
        return Data(base64Encoded: lines, options: .ignoreUnknownCharacters).map { [UInt8]($0) }
    }

    // MARK: - X.509 fields

    /// SecCertificateCopyValues and the kSecOIDX509V1* keys are macOS only, so the few fields the
    /// identity screen shows are read straight out of the DER.
    private struct ParsedCertificate {
        var subject: String
        var issuer: String
        var notBefore: Date?
        var notAfter: Date?
        var serial: String
    }

    private static func parseCertificate(_ der: Bytes) -> ParsedCertificate? {
        var offset = 0
        guard let certificate = try? Der.read(der, &offset), certificate.tag == 0x30 else { return nil }

        var inner = 0
        guard let tbs = try? Der.read(certificate.value, &inner), tbs.tag == 0x30 else { return nil }

        var tbsOffset = 0
        guard var serial = try? Der.read(tbs.value, &tbsOffset) else { return nil }
        if serial.tag == 0xA0 { // version [0] EXPLICIT
            guard let next = try? Der.read(tbs.value, &tbsOffset) else { return nil }
            serial = next
        }
        guard serial.tag == 0x02,
              let signature = try? Der.read(tbs.value, &tbsOffset), signature.tag == 0x30,
              let issuer = try? Der.read(tbs.value, &tbsOffset), issuer.tag == 0x30,
              let validity = try? Der.read(tbs.value, &tbsOffset), validity.tag == 0x30,
              let subject = try? Der.read(tbs.value, &tbsOffset), subject.tag == 0x30 else {
            return nil
        }

        var validityOffset = 0
        let notBefore = (try? Der.read(validity.value, &validityOffset)).flatMap(asn1Time)
        let notAfter = (try? Der.read(validity.value, &validityOffset)).flatMap(asn1Time)

        var serialBytes = serial.value
        while serialBytes.count > 1 && serialBytes.first == 0 { serialBytes.removeFirst() }

        return ParsedCertificate(
            subject: distinguishedName(subject.value),
            issuer: distinguishedName(issuer.value),
            notBefore: notBefore,
            notAfter: notAfter,
            serial: serialBytes.hex
        )
    }

    private static func distinguishedName(_ bytes: Bytes) -> String {
        var offset = 0
        var parts: [String] = []

        while offset < bytes.count {
            guard let rdn = try? Der.read(bytes, &offset), rdn.tag == 0x31 else { break }
            var rdnOffset = 0
            while rdnOffset < rdn.value.count {
                guard let attribute = try? Der.read(rdn.value, &rdnOffset), attribute.tag == 0x30 else { break }
                var attributeOffset = 0
                guard let oid = try? Der.read(attribute.value, &attributeOffset), oid.tag == 0x06,
                      let value = try? Der.read(attribute.value, &attributeOffset) else { break }
                let label = oidLabel(oid.value)
                let text = stringValue(value)
                guard !text.isEmpty else { continue }
                parts.append(label.isEmpty ? text : "\(label)=\(text)")
            }
        }

        return parts.joined(separator: ", ")
    }

    private static func oidLabel(_ oid: Bytes) -> String {
        switch oid {
        case [0x55, 0x04, 0x03]: return "CN"
        case [0x55, 0x04, 0x06]: return "C"
        case [0x55, 0x04, 0x07]: return "L"
        case [0x55, 0x04, 0x08]: return "ST"
        case [0x55, 0x04, 0x0A]: return "O"
        case [0x55, 0x04, 0x0B]: return "OU"
        case [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x01]: return "EMAIL"
        default: return ""
        }
    }

    private static func stringValue(_ tlv: Der.TLV) -> String {
        switch tlv.tag {
        case 0x0C, 0x13, 0x16, 0x1A:
            return String(bytes: tlv.value, encoding: .utf8) ?? ""
        case 0x14:
            return String(bytes: tlv.value, encoding: .isoLatin1) ?? ""
        case 0x1E: // BMPString: UTF-16 big endian
            var text = ""
            var index = 0
            while index + 1 < tlv.value.count {
                let scalar = (UInt32(tlv.value[index]) << 8) | UInt32(tlv.value[index + 1])
                if let unicode = Unicode.Scalar(scalar) { text.unicodeScalars.append(unicode) }
                index += 2
            }
            return text
        default:
            return tlv.value.hex
        }
    }

    private static func asn1Time(_ tlv: Der.TLV) -> Date? {
        guard tlv.tag == 0x17 || tlv.tag == 0x18,
              let text = String(bytes: tlv.value, encoding: .ascii) else { return nil }

        var digits = text
        var offsetMinutes = 0
        if digits.hasSuffix("Z") {
            digits.removeLast()
        } else if let marker = digits.firstIndex(where: { $0 == "+" || $0 == "-" }) {
            let sign = digits[marker] == "+" ? 1 : -1
            let zone = String(digits[digits.index(after: marker)...])
            digits = String(digits[..<marker])
            if zone.count >= 2, let hours = Int(zone.prefix(2)) {
                let minutes = zone.count >= 4 ? Int(zone.dropFirst(2).prefix(2)) ?? 0 : 0
                offsetMinutes = sign * (hours * 60 + minutes)
            }
        }

        let values = digits.compactMap { $0.wholeNumberValue }
        guard values.count >= 12 else { return nil }

        let yearIndex = tlv.tag == 0x17 ? 0 : 2
        let year: Int
        if tlv.tag == 0x17 {
            year = values[0] >= 50 ? 1900 + values[0] * 10 + values[1] : 2000 + values[0] * 10 + values[1]
        } else {
            year = values[0] * 1000 + values[1] * 100 + values[2] * 10 + values[3]
        }

        let monthIndex = yearIndex + 2
        guard values.count >= monthIndex + 5 else { return nil }
        var components = DateComponents()
        components.year = year
        components.month = values[monthIndex]
        components.day = values[monthIndex + 1]
        components.hour = values[monthIndex + 2]
        components.minute = values[monthIndex + 3]
        components.second = values[monthIndex + 4]

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? TimeZone.current
        guard let date = calendar.date(from: components) else { return nil }
        return date.addingTimeInterval(TimeInterval(-offsetMinutes * 60))
    }
}
