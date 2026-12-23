import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#elseif canImport(_CryptoExtras)
import _CryptoExtras
#endif

/// PBKDF2-HMAC-SHA256 from a reviewed system implementation.
///
/// macOS: CommonCrypto's `CCKeyDerivationPBKDF`.
/// Linux (tests only): swift-crypto's `_CryptoExtras` PBKDF2, which produces
/// identical output; the shared RFC test vectors prove both paths agree.
public enum PasswordKDF {
    public enum KDFError: Error, Sendable, Equatable {
        case invalidParameters
        case derivationFailed
    }

    /// Minimum accepted when *reading* a backup (defends against a crafted
    /// file forcing a trivially weak key).
    public static let minimumIterations: UInt32 = 100_000
    /// Floor used when *creating* a backup, per current OWASP guidance.
    public static let minimumCreationIterations: UInt32 = 600_000
    /// Upper bound on read, so a crafted file cannot hang the app.
    public static let maximumIterations: UInt32 = 20_000_000

    public static func deriveKey(
        password: SecretBytes,
        salt: [UInt8],
        iterations: UInt32,
        byteCount: Int = 32
    ) throws(KDFError) -> SymmetricKey {
        guard iterations > 0, byteCount > 0, !salt.isEmpty else { throw .invalidParameters }
        var derived = [UInt8](repeating: 0, count: byteCount)
        defer { SecretBytes.wipe(&derived) }

        #if canImport(CommonCrypto)
        let status = password.withUnsafeBytes { passwordBuffer in
            salt.withUnsafeBufferPointer { saltBuffer in
                derived.withUnsafeMutableBufferPointer { output in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBuffer.baseAddress?.assumingMemoryBound(to: CChar.self),
                        passwordBuffer.count,
                        saltBuffer.baseAddress,
                        saltBuffer.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        iterations,
                        output.baseAddress,
                        output.count
                    )
                }
            }
        }
        guard status == Int32(kCCSuccess) else { throw .derivationFailed }
        return SymmetricKey(data: derived)
        #elseif canImport(_CryptoExtras)
        do {
            let key = try password.withUnsafeBytes { passwordBuffer in
                try KDF.Insecure.PBKDF2.deriveKey(
                    from: passwordBuffer,
                    salt: salt,
                    using: .sha256,
                    outputByteCount: byteCount,
                    unsafeUncheckedRounds: Int(iterations)
                )
            }
            return key
        } catch {
            throw .derivationFailed
        }
        #else
        #error("No PBKDF2 implementation is available on this platform.")
        #endif
    }

    /// Chooses an iteration count that takes roughly `targetSeconds` on this Mac,
    /// never below `minimumCreationIterations`.
    public static func calibratedIterations(targetSeconds: Double = 0.5) -> UInt32 {
        let probeIterations: UInt32 = 50_000
        let probePassword = SecretBytes(copying: Array("calibration-probe".utf8))
        let salt = [UInt8](repeating: 0xA5, count: 16)
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            _ = try? deriveKey(password: probePassword, salt: salt, iterations: probeIterations)
        }
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        guard seconds > 0 else { return minimumCreationIterations }
        let scaled = Double(probeIterations) * targetSeconds / seconds
        let rounded = UInt32(min(Double(maximumIterations / 2), max(Double(minimumCreationIterations), scaled)))
        return (rounded / 10_000) * 10_000
    }
}
