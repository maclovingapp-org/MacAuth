import Foundation

/// Parses `otpauth://` Key URIs and recognises `otpauth-migration://` transfer
/// payloads.
///
/// Format reference: the public "Key Uri Format" description
/// (`otpauth://TYPE/LABEL?PARAMETERS`). The parser is intentionally strict:
/// security-relevant fields are never guessed, and malformed input is rejected
/// with an explanation instead of being coerced into a different account.
public enum ProvisioningParser {
    public static let maximumURILength = 4_096
    public static let maximumMigrationURILength = 16_384
    public static let maximumLabelComponentLength = 256
    public static let minimumSecretBytes = 10     // 80 bits
    public static let recommendedSecretBytes = 16 // 128 bits (RFC 4226 §4 R6)
    public static let maximumSecretBytes = 128

    public enum Payload: Sendable {
        case single(ProvisioningDraft)
        case migration(MigrationImport)
    }

    /// Cheap check used to filter QR candidates before parsing.
    public static func looksLikeProvisioning(_ text: String) -> Bool {
        let lowered = text.prefix(24).lowercased()
        return lowered.hasPrefix("otpauth://") || lowered.hasPrefix("otpauth-migration://")
    }

    public static func parse(_ rawText: String) throws(ProvisioningError) -> Payload {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw .empty }
        guard text.utf8.count <= maximumMigrationURILength else { throw .tooLarge }

        let lowered = text.prefix(24).lowercased()
        if lowered.hasPrefix("otpauth-migration://") {
            return .migration(try MigrationPayloadDecoder.decode(uri: text))
        }
        guard lowered.hasPrefix("otpauth://") else { throw .unsupportedScheme }
        guard text.utf8.count <= maximumURILength else { throw .tooLarge }
        return .single(try parseKeyURI(text))
    }

    // MARK: otpauth://

    static func parseKeyURI(_ text: String) throws(ProvisioningError) -> ProvisioningDraft {
        let components = try splitURI(text, schemeLength: "otpauth://".count)

        let type: OTPType
        switch components.host.lowercased() {
        case "totp": type = .totp
        case "hotp": type = .hotp
        case "": throw .malformedURI
        default: throw .unsupportedType
        }

        guard let label = components.path.removingPercentEncoding else { throw .invalidLabel }
        let (labelIssuer, accountName) = try splitLabel(label)

        let query = try parseQuery(components.query)

        guard let secretText = query["secret"], !secretText.isEmpty else { throw .missingSecret }
        let secret = try decodeSecret(secretText)

        var warnings: [ProvisioningWarning] = []

        let issuer: String
        if let parameterIssuer = query["issuer"] {
            let cleaned = try cleanLabelComponent(parameterIssuer)
            issuer = cleaned
            if let labelIssuer, !labelIssuer.isEmpty,
               labelIssuer.compare(cleaned, options: [.caseInsensitive]) != .orderedSame {
                warnings.append(.issuerMismatch(labelIssuer: labelIssuer, parameterIssuer: cleaned))
            }
        } else {
            issuer = labelIssuer ?? ""
        }

        let algorithm: OTPAlgorithm
        if let value = query["algorithm"] {
            guard let parsed = OTPAlgorithm(rawValue: value.uppercased()) else { throw .invalidAlgorithm }
            algorithm = parsed
        } else {
            algorithm = .sha1
        }

        let digits: OTPDigits
        if let value = query["digits"] {
            guard let number = strictInteger(value), let parsed = OTPDigits(rawValue: number) else {
                throw .invalidDigits
            }
            digits = parsed
        } else {
            digits = .six
        }

        var parameters: OTPParameters
        switch type {
        case .totp:
            var period = OTPParameters.defaultPeriod
            if let value = query["period"] {
                guard let number = strictInteger(value), OTPParameters.periodRange.contains(number) else {
                    throw .invalidPeriod
                }
                period = number
            }
            if query["counter"] != nil { warnings.append(.ignoredCounter) }
            parameters = .totp(algorithm: algorithm, digits: digits, period: period)
        case .hotp:
            guard let value = query["counter"] else { throw .missingCounter }
            guard let counter = strictUInt64(value) else { throw .invalidCounter }
            parameters = .hotp(algorithm: algorithm, digits: digits, counter: counter)
        }

        if issuer.isEmpty, accountName.isEmpty { warnings.append(.missingName) }
        if secret.count < recommendedSecretBytes { warnings.append(.shortSecret(bits: secret.count * 8)) }

        return ProvisioningDraft(
            issuer: issuer,
            accountName: accountName,
            secret: secret,
            parameters: parameters,
            warnings: warnings,
            source: .otpauthURI
        )
    }

    // MARK: Shared helpers

    struct URIComponents {
        var host: Substring
        var path: Substring
        var query: Substring
    }

    /// Splits `scheme://host/path?query#fragment` without normalising anything.
    static func splitURI(_ text: String, schemeLength: Int) throws(ProvisioningError) -> URIComponents {
        var rest = text.dropFirst(schemeLength)
        if let hashIndex = rest.firstIndex(of: "#") { rest = rest[..<hashIndex] }

        var query: Substring = ""
        if let questionIndex = rest.firstIndex(of: "?") {
            query = rest[rest.index(after: questionIndex)...]
            rest = rest[..<questionIndex]
        }
        var host = rest
        var path: Substring = ""
        if let slashIndex = rest.firstIndex(of: "/") {
            host = rest[..<slashIndex]
            path = rest[rest.index(after: slashIndex)...]
        }
        // Reject whitespace or control characters anywhere in the structural parts.
        let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        for part in [host, path, query] where part.unicodeScalars.contains(where: forbidden.contains) {
            throw .malformedURI
        }
        return URIComponents(host: host, path: path, query: query)
    }

    /// Parses `k=v&k=v`. Keys are case-insensitive. Any repeated key is an error:
    /// guessing which duplicate "wins" could silently change the account.
    static func parseQuery(_ query: Substring) throws(ProvisioningError) -> [String: String] {
        var result: [String: String] = [:]
        for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let rawKey = parts.first?.removingPercentEncoding, !rawKey.isEmpty else {
                throw .malformedURI
            }
            let key = rawKey.lowercased()
            let rawValue = parts.count > 1 ? parts[1] : ""
            guard let value = rawValue.removingPercentEncoding else { throw .malformedURI }
            guard result[key] == nil else { throw .duplicateParameter(key) }
            result[key] = value
        }
        return result
    }

    /// `Issuer:account` → (issuer, account). A label without a colon is an account name.
    static func splitLabel(_ label: String) throws(ProvisioningError) -> (issuer: String?, account: String) {
        if let colon = label.firstIndex(of: ":") {
            let issuer = try cleanLabelComponent(String(label[..<colon]))
            let account = try cleanLabelComponent(String(label[label.index(after: colon)...]))
            return (issuer, account)
        }
        return (nil, try cleanLabelComponent(label))
    }

    static func cleanLabelComponent(_ value: String) throws(ProvisioningError) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard trimmed.count <= maximumLabelComponentLength else { throw .invalidLabel }
        guard !trimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw .invalidLabel
        }
        return trimmed
    }

    static func decodeSecret(_ text: String) throws(ProvisioningError) -> SecretBytes {
        let secret: SecretBytes
        do {
            secret = try Base32.decode(text)
        } catch {
            throw .invalidSecret(error)
        }
        try validateSecretSize(secret.count)
        return secret
    }

    static func validateSecretSize(_ count: Int) throws(ProvisioningError) {
        guard count >= minimumSecretBytes else { throw .secretTooShort }
        guard count <= maximumSecretBytes else { throw .secretTooLong }
    }

    /// ASCII digits only: no sign, whitespace, or leading "+".
    static func strictInteger(_ text: String) -> Int? {
        guard !text.isEmpty, text.count <= 9, text.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
        return Int(text)
    }

    static func strictUInt64(_ text: String) -> UInt64? {
        guard !text.isEmpty, text.count <= 20, text.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
        return UInt64(text)
    }
}
