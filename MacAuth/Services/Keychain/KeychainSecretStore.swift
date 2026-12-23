import Foundation
import MacAuthCore
import Security

/// One `kSecClassGenericPassword` item per account:
/// - service: `<bundle id>.otp`, account: the account UUID, data: raw secret bytes.
/// - accessibility: `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` (readable only
///   while the Mac is unlocked, never migrated to another device, never synced).
///
/// The duplicate-fingerprint key is a separate item under `<bundle id>.fingerprint`.
///
/// Keychain choice: the data-protection Keychain is preferred. It requires a
/// signing identity with an application identifier; ad-hoc "Sign to Run
/// Locally" builds get `errSecMissingEntitlement`, so those builds fall back to
/// the login (file-based) Keychain, which ignores accessibility classes. The
/// active mode is shown in Diagnostics and documented in Docs/Security.md.
///
/// All methods are nonisolated and run off the main actor.
final class KeychainSecretStore: SecretStore {
    enum Mode: String, Sendable {
        case dataProtection = "data-protection"
        case fileBased = "login keychain (local signing)"
    }

    let mode: Mode
    private let service: String
    private let fingerprintService: String
    private static let fingerprintAccount = "fingerprint-key"

    init(bundleIdentifier: String, mode: Mode) {
        self.mode = mode
        self.service = bundleIdentifier + ".otp"
        self.fingerprintService = bundleIdentifier + ".fingerprint"
    }

    /// Detects whether this signature can use the data-protection Keychain.
    /// The signature must carry an application identifier; a read probe alone
    /// isn't enough, because newer macOS releases answer a read of a missing
    /// item with `errSecItemNotFound` even when writes would be rejected with
    /// `errSecMissingEntitlement`. Nothing is written.
    static func detectMode(bundleIdentifier: String) -> Mode {
        guard hasApplicationIdentifier() else { return .fileBased }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: bundleIdentifier + ".probe",
            kSecAttrAccount as String: "probe",
            kSecUseDataProtectionKeychain as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return status == errSecMissingEntitlement ? .fileBased : .dataProtection
    }

    private static func hasApplicationIdentifier() -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return ["com.apple.application-identifier", "keychain-access-groups"].contains { key in
            SecTaskCopyValueForEntitlement(task, key as CFString, nil) != nil
        }
    }

    // MARK: SecretStore

    func store(_ secret: SecretBytes, for id: UUID) async throws(SecretStoreError) {
        var data = secret.makeDataCopy()
        defer { SecretBytes.wipe(&data) }
        var attributes = baseQuery(service: service, account: id.uuidString)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrLabel as String] = "MacAuth verification code secret"
        attributes[kSecAttrDescription as String] = "MacAuth OTP"
        if mode == .dataProtection {
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        let status = SecItemAdd(attributes as CFDictionary, nil)
        try Self.check(status)
    }

    func secret(for id: UUID) async throws(SecretStoreError) -> SecretBytes {
        try readData(service: service, account: id.uuidString)
    }

    func removeSecret(for id: UUID) async throws(SecretStoreError) {
        let status = SecItemDelete(baseQuery(service: service, account: id.uuidString) as CFDictionary)
        try Self.check(status)
    }

    func storedIdentifiers() async throws(SecretStoreError) -> Set<UUID> {
        var query = baseQuery(service: service, account: nil)
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try Self.check(status)
        guard let items = result as? [[String: Any]] else { return [] }
        return Set(items.compactMap { ($0[kSecAttrAccount as String] as? String).flatMap(UUID.init(uuidString:)) })
    }

    func fingerprintKey() async throws(SecretStoreError) -> SecretBytes {
        do {
            return try readData(service: fingerprintService, account: Self.fingerprintAccount)
        } catch .notFound {
            let key = SecretBytes.random(count: 32)
            var data = key.makeDataCopy()
            defer { SecretBytes.wipe(&data) }
            var attributes = baseQuery(service: fingerprintService, account: Self.fingerprintAccount)
            attributes[kSecValueData as String] = data
            attributes[kSecAttrLabel as String] = "MacAuth duplicate-detection key"
            if mode == .dataProtection {
                attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            }
            let status = SecItemAdd(attributes as CFDictionary, nil)
            if status == errSecDuplicateItem {
                // Another window created it concurrently; read the winner.
                return try readData(service: fingerprintService, account: Self.fingerprintAccount)
            }
            try Self.check(status)
            return key
        }
    }

    // MARK: Helpers

    private func baseQuery(service: String, account: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        if mode == .dataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
            // Never sync OTP secrets through iCloud Keychain.
            query[kSecAttrSynchronizable as String] = false
        }
        return query
    }

    private func readData(service: String, account: String) throws(SecretStoreError) -> SecretBytes {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        try Self.check(status)
        guard var data = result as? Data else { throw .failure(status: errSecDecode) }
        result = nil
        return SecretBytes(consuming: &data)
    }

    private static func check(_ status: OSStatus) throws(SecretStoreError) {
        switch status {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            throw .notFound
        case errSecDuplicateItem:
            throw .alreadyExists
        case errSecInteractionNotAllowed, errSecNotAvailable:
            Log.keychain.error("Keychain unavailable: \(status, privacy: .public)")
            throw .unavailableWhileLocked
        case errSecUserCanceled, errSecAuthFailed:
            throw .userCanceled
        case errSecMissingEntitlement:
            Log.keychain.error("Keychain entitlement missing: \(status, privacy: .public)")
            throw .missingEntitlement
        default:
            Log.keychain.error("Keychain failure: \(status, privacy: .public)")
            throw .failure(status: status)
        }
    }
}
