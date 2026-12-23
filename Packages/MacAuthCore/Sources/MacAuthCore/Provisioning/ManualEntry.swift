import Foundation

/// Validation for the "Enter Setup Key" form. Produces per-field messages for
/// immediate feedback and, when valid, a draft for the live preview.
public struct ManualEntry: Sendable, Equatable {
    public enum Field: String, Sendable, Hashable {
        case name, secret, period, counter
    }

    public var issuer = ""
    public var accountName = ""
    public var secretText = ""
    public var type: OTPType = .totp
    public var algorithm: OTPAlgorithm = .sha1
    public var digits: OTPDigits = .six
    public var periodText = String(OTPParameters.defaultPeriod)
    public var counterText = "0"

    public init() {}

    public struct Validation: Sendable {
        public var errors: [Field: String] = [:]
        public var draft: ProvisioningDraft?
        public var isValid: Bool { errors.isEmpty && draft != nil }
    }

    /// Validates every field. Messages never echo the secret.
    public func validate() -> Validation {
        var validation = Validation()
        let issuer = issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        let accountName = accountName.trimmingCharacters(in: .whitespacesAndNewlines)

        if issuer.isEmpty, accountName.isEmpty {
            validation.errors[.name] = "Enter the service name or the account name."
        } else if issuer.count > ProvisioningParser.maximumLabelComponentLength
                    || accountName.count > ProvisioningParser.maximumLabelComponentLength {
            validation.errors[.name] = "Names can be up to \(ProvisioningParser.maximumLabelComponentLength) characters."
        }

        var secret: SecretBytes?
        if secretText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            validation.errors[.secret] = "Enter the setup key shown by the service."
        } else {
            do {
                secret = try ProvisioningParser.decodeSecret(secretText)
            } catch {
                validation.errors[.secret] = error.message
            }
        }

        var parameters = OTPParameters(type: type, algorithm: algorithm, digits: digits)
        switch type {
        case .totp:
            if let period = ProvisioningParser.strictInteger(periodText.trimmingCharacters(in: .whitespaces)),
               OTPParameters.periodRange.contains(period) {
                parameters.period = period
            } else {
                validation.errors[.period] = "Use a whole number of seconds from \(OTPParameters.periodRange.lowerBound) to \(OTPParameters.periodRange.upperBound)."
            }
        case .hotp:
            if let counter = ProvisioningParser.strictUInt64(counterText.trimmingCharacters(in: .whitespaces)) {
                parameters.counter = counter
            } else {
                validation.errors[.counter] = "Use a whole number, usually 0 or 1 for a new account."
            }
        }

        if validation.errors.isEmpty, let secret {
            var warnings: [ProvisioningWarning] = []
            if secret.count < ProvisioningParser.recommendedSecretBytes {
                warnings.append(.shortSecret(bits: secret.count * 8))
            }
            validation.draft = ProvisioningDraft(
                issuer: issuer,
                accountName: accountName,
                secret: secret,
                parameters: parameters,
                warnings: warnings,
                source: .manualEntry
            )
        }
        return validation
    }
}

extension ManualEntry: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "ManualEntry(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}
