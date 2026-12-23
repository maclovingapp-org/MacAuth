import Foundation

/// Keyed digest used to detect duplicate accounts without persisting secrets.
///
/// `HMAC-SHA256(fingerprintKey, domain ‖ type ‖ algorithm ‖ digits ‖ period ‖ secret)`
///
/// The key is a random 256-bit value stored as its own Keychain item, so the
/// metadata database alone cannot be used to test guesses of a secret. The
/// HOTP counter is excluded because it changes over an account's lifetime.
public enum SecretFingerprint {
    static let domain = Array("MacAuth.fingerprint.v1".utf8)

    public static func compute(secret: SecretBytes, parameters: OTPParameters, key: SecretBytes) -> Data {
        var hmac = HMAC<SHA256>(key: key.symmetricKey())
        hmac.update(data: domain)
        hmac.update(data: Array(parameters.type.rawValue.utf8))
        hmac.update(data: [0])
        hmac.update(data: Array(parameters.algorithm.rawValue.utf8))
        hmac.update(data: [0, UInt8(parameters.digits.rawValue)])
        let period = parameters.type == .totp ? UInt32(clamping: parameters.period) : 0
        withUnsafeBytes(of: period.bigEndian) { hmac.update(data: $0) }
        secret.withUnsafeBytes { hmac.update(data: $0) }
        return Data(hmac.finalize())
    }
}
