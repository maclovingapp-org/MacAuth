import Foundation
import MacAuthCore

/// Clearly synthetic data for UI tests and performance runs. Secrets are
/// derived from the account index and are not real credentials.
enum UITestFixtures {
    /// Uses the public RFC 6238 sample key ("12345678901234567890").
    static let scanPayload = "otpauth://totp/Fixture%20Service:scan-test@example.test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Fixture%20Service"

    static let issuers = [
        "Aurora Mail", "Borealis Bank", "Cinder Cloud", "Delta Docs", "Ember Energy",
        "Fjord Forge", "Glacier Git", "Harbor Hosting", "Iris ID", "Juniper Jobs",
    ]

    static func syntheticEntries(count: Int) -> [BackupEntry] {
        (0..<count).map { index in
            var bytes = (0..<20).map { UInt8(truncatingIfNeeded: index &* 31 &+ $0 &* 7 &+ 11) }
            // Make every secret unique regardless of collisions above.
            bytes[0] = UInt8(truncatingIfNeeded: index)
            bytes[1] = UInt8(truncatingIfNeeded: index >> 8)
            let isHOTP = index % 25 == 24
            let parameters: OTPParameters = isHOTP
                ? .hotp(counter: UInt64(index))
                : .totp(digits: index % 7 == 3 ? .eight : .six)
            let issuer = issuers[index % issuers.count]
            return BackupEntry(
                draft: ProvisioningDraft(
                    issuer: issuer,
                    accountName: String(format: "user%03d@example.test", index),
                    secret: SecretBytes(consuming: &bytes),
                    parameters: parameters,
                    source: .manualEntry
                ),
                groupName: index % 3 == 0 ? "Work" : nil,
                isFavorite: index % 11 == 0
            )
        }
    }
}
