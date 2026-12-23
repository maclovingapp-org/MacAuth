import Foundation

/// Where a draft came from. Used for confirmation copy and import summaries;
/// never persisted with the secret.
public enum ProvisioningSource: Sendable, Hashable {
    case otpauthURI
    case migration(MigrationBatchInfo)
    case manualEntry
    case backup
}

public struct MigrationBatchInfo: Sendable, Hashable {
    public var batchIndex: Int
    public var batchSize: Int
    public var batchID: Int32

    public init(batchIndex: Int, batchSize: Int, batchID: Int32) {
        self.batchIndex = batchIndex
        self.batchSize = batchSize
        self.batchID = batchID
    }

    /// 1-based position for display ("Code 2 of 3").
    public var displayPosition: Int { batchIndex + 1 }
    public var isFinal: Bool { batchIndex + 1 >= batchSize }
}

/// Non-fatal observations about provisioning data shown on the confirmation sheet.
public enum ProvisioningWarning: Sendable, Hashable {
    /// The label prefix and `issuer=` parameter disagree. MacAuth uses the parameter.
    case issuerMismatch(labelIssuer: String, parameterIssuer: String)
    /// Neither issuer nor account name was provided.
    case missingName
    /// The secret is shorter than RFC 4226's 128-bit minimum recommendation.
    case shortSecret(bits: Int)
    /// A TOTP URI carried a `counter` parameter, which TOTP does not use.
    case ignoredCounter

    public var message: String {
        switch self {
        case let .issuerMismatch(labelIssuer, parameterIssuer):
            "The code names two issuers (“\(labelIssuer)” and “\(parameterIssuer)”). MacAuth will use “\(parameterIssuer)”; check it before saving."
        case .missingName:
            "This setup code doesn’t name the service or account. Add a name so you can recognize it later."
        case let .shortSecret(bits):
            "This key is only \(bits) bits long. It will work, but the service uses a shorter key than recommended."
        case .ignoredCounter:
            "A counter value was included for a time-based code and will be ignored."
        }
    }
}

/// A parsed, not-yet-saved account. The secret lives only in `SecretBytes`.
public struct ProvisioningDraft: Sendable, Identifiable {
    public let id: UUID
    public var issuer: String
    public var accountName: String
    public let secret: SecretBytes
    public var parameters: OTPParameters
    public var warnings: [ProvisioningWarning]
    public var source: ProvisioningSource

    public init(
        id: UUID = UUID(),
        issuer: String,
        accountName: String,
        secret: SecretBytes,
        parameters: OTPParameters,
        warnings: [ProvisioningWarning] = [],
        source: ProvisioningSource
    ) {
        self.id = id
        self.issuer = issuer
        self.accountName = accountName
        self.secret = secret
        self.parameters = parameters
        self.warnings = warnings
        self.source = source
    }

    /// Issuer/account text safe to show in choosers. Never includes the secret.
    public var displayTitle: String {
        switch (issuer.isEmpty, accountName.isEmpty) {
        case (false, false): "\(issuer) — \(accountName)"
        case (false, true): issuer
        case (true, false): accountName
        case (true, true): "Unnamed account"
        }
    }
}

extension ProvisioningDraft: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "ProvisioningDraft(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// Everything that can go wrong while reading provisioning data. Messages
/// explain the problem and never echo the secret or the raw payload.
public enum ProvisioningError: Error, Sendable, Equatable {
    case empty
    case tooLarge
    case unsupportedScheme
    case unsupportedType
    case malformedURI
    case invalidLabel
    case missingSecret
    case invalidSecret(Base32.DecodingError)
    case secretTooShort
    case secretTooLong
    case duplicateParameter(String)
    case invalidAlgorithm
    case invalidDigits
    case invalidPeriod
    case missingCounter
    case invalidCounter
    case migrationMalformed
    case migrationUnsupportedVersion(Int)
    case migrationEmpty
    case migrationTooManyAccounts
    case migrationInvalidBatch

    public var title: String {
        switch self {
        case .empty, .unsupportedScheme, .unsupportedType:
            "Not an authenticator setup code"
        case .tooLarge:
            "Setup code is too large"
        case .migrationMalformed, .migrationUnsupportedVersion, .migrationEmpty,
             .migrationTooManyAccounts, .migrationInvalidBatch:
            "Transfer code can’t be imported"
        default:
            "Setup code isn’t valid"
        }
    }

    public var message: String {
        switch self {
        case .empty:
            "Nothing was found to read."
        case .tooLarge:
            "The data is larger than any authenticator setup code, so MacAuth didn’t read it."
        case .unsupportedScheme:
            "This QR code or link isn’t an authenticator setup code. Look for a code labeled “authenticator app” or “2-step verification” on the service’s security page."
        case .unsupportedType:
            "MacAuth supports time-based (TOTP) and counter-based (HOTP) codes. This code uses a different type."
        case .malformedURI:
            "The setup link is damaged or incomplete. Try generating a new code on the service’s website."
        case .invalidLabel:
            "The account name in this code contains characters MacAuth can’t display safely."
        case .missingSecret:
            "The setup code doesn’t include a secret key."
        case let .invalidSecret(reason):
            switch reason {
            case .invalidCharacter: "The setup key contains characters that aren’t allowed. Keys use letters A–Z and digits 2–7."
            case .invalidLength: "The setup key has the wrong length. Check that you copied all of it."
            case .invalidPadding: "The setup key has misplaced “=” characters."
            case .empty: "The setup key is empty."
            case .tooLong: "The setup key is far longer than any authenticator key."
            }
        case .secretTooShort:
            "The setup key is too short to be secure (at least 80 bits are required)."
        case .secretTooLong:
            "The setup key is longer than MacAuth supports."
        case let .duplicateParameter(name):
            "The setup link specifies “\(name)” more than once, so MacAuth can’t tell which value is intended."
        case .invalidAlgorithm:
            "The setup code asks for an unsupported algorithm. MacAuth supports SHA-1, SHA-256, and SHA-512."
        case .invalidDigits:
            "The setup code asks for an unsupported code length. MacAuth supports 6 or 8 digits."
        case .invalidPeriod:
            "The setup code asks for an unusual refresh interval. MacAuth supports 15 to 300 seconds."
        case .missingCounter:
            "Counter-based setup codes must include a starting counter."
        case .invalidCounter:
            "The starting counter in this setup code isn’t a valid number."
        case .migrationMalformed:
            "The transfer QR code is damaged or incomplete. Export the accounts again and scan the new code."
        case let .migrationUnsupportedVersion(version):
            "This transfer code uses format version \(version), which MacAuth doesn’t understand yet. No accounts were imported."
        case .migrationEmpty:
            "The transfer code doesn’t contain any accounts."
        case .migrationTooManyAccounts:
            "The transfer code contains more accounts than MacAuth will read from a single code."
        case .migrationInvalidBatch:
            "The transfer code’s batch information is inconsistent, so MacAuth didn’t import it."
        }
    }
}
