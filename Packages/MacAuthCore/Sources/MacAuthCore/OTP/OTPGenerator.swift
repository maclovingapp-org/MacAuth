import Foundation

/// RFC 4226 (HOTP) and RFC 6238 (TOTP) composition over CryptoKit HMAC.
///
/// This file contains the only OTP-specific logic in MacAuth: counter encoding,
/// dynamic truncation, and time-step calculation. The HMAC primitive itself
/// always comes from CryptoKit.
public enum OTPGenerator {
    public enum GenerationError: Error, Sendable, Equatable {
        case invalidPeriod
        case timeBeforeEpoch
    }

    /// RFC 4226 §5.3: HOTP(K, C) = Truncate(HMAC(K, C)) mod 10^digits.
    public static func hotp(
        secret: SecretBytes,
        counter: UInt64,
        algorithm: OTPAlgorithm,
        digits: OTPDigits
    ) -> String {
        let key = secret.symmetricKey()
        // RFC 4226 §5.2: the counter is an 8-byte big-endian value.
        let message = withUnsafeBytes(of: counter.bigEndian) { Data($0) }
        let binary: UInt32
        switch algorithm {
        case .sha1:
            binary = truncate(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case .sha256:
            binary = truncate(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case .sha512:
            binary = truncate(HMAC<SHA512>.authenticationCode(for: message, using: key))
        }
        return format(binary % digits.modulus, digits: digits)
    }

    /// RFC 6238 §4: T = floor((unixTime - T0) / X), with T0 = 0.
    public static func timeStep(unixTime: Int64, period: Int) throws(GenerationError) -> UInt64 {
        // The arithmetic is valid for any positive step; the accepted product
        // range is enforced where parameters enter the app (parsers, editors).
        guard period > 0 else { throw .invalidPeriod }
        guard unixTime >= 0 else { throw .timeBeforeEpoch }
        return UInt64(unixTime) / UInt64(period)
    }

    public static func totp(
        secret: SecretBytes,
        unixTime: Int64,
        period: Int,
        algorithm: OTPAlgorithm,
        digits: OTPDigits
    ) throws(GenerationError) -> String {
        let step = try timeStep(unixTime: unixTime, period: period)
        return hotp(secret: secret, counter: step, algorithm: algorithm, digits: digits)
    }

    /// Generates the code for `parameters` at `date`. For HOTP this uses the
    /// stored counter without advancing it; advancing is an explicit,
    /// persisted repository operation.
    public static func code(
        secret: SecretBytes,
        parameters: OTPParameters,
        at date: Date
    ) throws(GenerationError) -> String {
        switch parameters.type {
        case .totp:
            try totp(
                secret: secret,
                unixTime: Int64(date.timeIntervalSince1970.rounded(.down)),
                period: parameters.period,
                algorithm: parameters.algorithm,
                digits: parameters.digits
            )
        case .hotp:
            hotp(secret: secret, counter: parameters.counter, algorithm: parameters.algorithm, digits: parameters.digits)
        }
    }

    // MARK: Internals

    /// RFC 4226 §5.4 dynamic truncation.
    static func truncate<MAC: MessageAuthenticationCode>(_ mac: MAC) -> UInt32 {
        mac.withUnsafeBytes { bytes -> UInt32 in
            let offset = Int(bytes[bytes.count - 1] & 0x0F)
            return (UInt32(bytes[offset] & 0x7F) << 24)
                | (UInt32(bytes[offset + 1]) << 16)
                | (UInt32(bytes[offset + 2]) << 8)
                | UInt32(bytes[offset + 3])
        }
    }

    /// Left-pads with zeros; leading zeros are significant in OTP codes.
    static func format(_ value: UInt32, digits: OTPDigits) -> String {
        let raw = String(value)
        return String(repeating: "0", count: max(0, digits.rawValue - raw.count)) + raw
    }
}
