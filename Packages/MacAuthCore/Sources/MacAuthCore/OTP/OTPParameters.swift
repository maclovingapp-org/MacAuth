import Foundation

public enum OTPType: String, Sendable, Codable, CaseIterable, Hashable {
    case totp
    case hotp

    public var displayName: String {
        switch self {
        case .totp: "Time-based (TOTP)"
        case .hotp: "Counter-based (HOTP)"
        }
    }
}

public enum OTPAlgorithm: String, Sendable, Codable, CaseIterable, Hashable {
    case sha1 = "SHA1"
    case sha256 = "SHA256"
    case sha512 = "SHA512"

    public var displayName: String {
        switch self {
        case .sha1: "SHA-1"
        case .sha256: "SHA-256"
        case .sha512: "SHA-512"
        }
    }
}

/// Only deliberately supported code lengths are representable.
public enum OTPDigits: Int, Sendable, Codable, CaseIterable, Hashable {
    case six = 6
    case eight = 8

    var modulus: UInt32 {
        switch self {
        case .six: 1_000_000
        case .eight: 100_000_000
        }
    }
}

/// The non-secret parameters that, together with a secret, define an OTP generator.
public struct OTPParameters: Sendable, Codable, Hashable {
    public static let defaultPeriod = 30
    /// Accepted TOTP periods in seconds. Wide enough for real services (15–300),
    /// narrow enough to reject nonsense such as 0 or a year.
    public static let periodRange = 15...300

    public var type: OTPType
    public var algorithm: OTPAlgorithm
    public var digits: OTPDigits
    /// TOTP step length in seconds. Ignored for HOTP.
    public var period: Int
    /// HOTP moving factor: the counter value the *next* generated code will use.
    /// Ignored for TOTP.
    public var counter: UInt64

    public init(
        type: OTPType = .totp,
        algorithm: OTPAlgorithm = .sha1,
        digits: OTPDigits = .six,
        period: Int = OTPParameters.defaultPeriod,
        counter: UInt64 = 0
    ) {
        self.type = type
        self.algorithm = algorithm
        self.digits = digits
        self.period = period
        self.counter = counter
    }

    public static func totp(
        algorithm: OTPAlgorithm = .sha1,
        digits: OTPDigits = .six,
        period: Int = defaultPeriod
    ) -> OTPParameters {
        OTPParameters(type: .totp, algorithm: algorithm, digits: digits, period: period)
    }

    public static func hotp(
        algorithm: OTPAlgorithm = .sha1,
        digits: OTPDigits = .six,
        counter: UInt64
    ) -> OTPParameters {
        OTPParameters(type: .hotp, algorithm: algorithm, digits: digits, counter: counter)
    }

    public var isPeriodValid: Bool { Self.periodRange.contains(period) }
}
