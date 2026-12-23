import Foundation
import MacAuthCore
import Security

/// Where sync records live. Production: iCloud Keychain.
protocol SyncRecordStore: Sendable {
    func accountRecords() async throws(SecretStoreError) -> [SyncAccountRecord]
    func groupRecords() async throws(SecretStoreError) -> [SyncGroupRecord]
    func write(_ record: SyncAccountRecord) async throws(SecretStoreError)
    func write(_ record: SyncGroupRecord) async throws(SecretStoreError)
}

/// Sync records as synchronizable items in MacAuth's own Keychain group, so
/// iCloud Keychain carries them end to end encrypted to the person's other
/// Macs. One item per account (its details and secret) and one per group:
/// - service `<bundle id>.sync.account` / `.sync.group`, account: the UUID,
///   data: a JSON record.
/// - `kSecAttrSynchronizable = true`, accessible only while the Mac is
///   unlocked (`kSecAttrAccessibleWhenUnlocked`; synced items can't be
///   "this device only").
///
/// These items exist only while the person has turned on iCloud sync. The
/// local, never-synced secret items are unchanged. Requires the
/// data-protection Keychain.
final class KeychainSyncStore: SyncRecordStore {
    private let accountService: String
    private let groupService: String

    init(bundleIdentifier: String) {
        accountService = bundleIdentifier + ".sync.account"
        groupService = bundleIdentifier + ".sync.group"
    }

    func accountRecords() async throws(SecretStoreError) -> [SyncAccountRecord] {
        try readAll(service: accountService).compactMap { data in
            var data = data
            defer { SecretBytes.wipe(&data) }
            return try? Self.decoder.decode(SyncAccountRecord.self, from: data)
        }
    }

    func groupRecords() async throws(SecretStoreError) -> [SyncGroupRecord] {
        try readAll(service: groupService).compactMap { try? Self.decoder.decode(SyncGroupRecord.self, from: $0) }
    }

    func write(_ record: SyncAccountRecord) async throws(SecretStoreError) {
        guard var data = try? Self.encoder.encode(record) else { throw .failure(status: errSecParam) }
        defer { SecretBytes.wipe(&data) }
        try upsert(service: accountService, account: record.id.uuidString, data: data, label: "MacAuth synced account")
    }

    func write(_ record: SyncGroupRecord) async throws(SecretStoreError) {
        guard let data = try? Self.encoder.encode(record) else { throw .failure(status: errSecParam) }
        try upsert(service: groupService, account: record.id.uuidString, data: data, label: "MacAuth synced group")
    }

    // MARK: Keychain

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    private func baseQuery(service: String, account: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: true,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        return query
    }

    private func readAll(service: String) throws(SecretStoreError) -> [Data] {
        var query = baseQuery(service: service, account: nil)
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try Self.check(status)
        return result as? [Data] ?? []
    }

    private func upsert(service: String, account: String, data: Data, label: String) throws(SecretStoreError) {
        let query = baseQuery(service: service, account: account)
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrLabel as String] = label
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            try Self.check(SecItemAdd(attributes as CFDictionary, nil))
        } else {
            try Self.check(status)
        }
    }

    private static func check(_ status: OSStatus) throws(SecretStoreError) {
        switch status {
        case errSecSuccess: return
        case errSecItemNotFound: throw .notFound
        case errSecDuplicateItem: throw .alreadyExists
        case errSecInteractionNotAllowed, errSecNotAvailable: throw .unavailableWhileLocked
        case errSecMissingEntitlement: throw .missingEntitlement
        default:
            Log.keychain.error("Sync Keychain failure: \(status, privacy: .public)")
            throw .failure(status: status)
        }
    }
}

/// Sync records in memory, for tests and UI testing. Two models can share one
/// store to act like two Macs on the same iCloud account.
actor InMemorySyncStore: SyncRecordStore {
    private var accounts: [UUID: SyncAccountRecord] = [:]
    private var groups: [UUID: SyncGroupRecord] = [:]

    func accountRecords() async throws(SecretStoreError) -> [SyncAccountRecord] { Array(accounts.values) }
    func groupRecords() async throws(SecretStoreError) -> [SyncGroupRecord] { Array(groups.values) }
    func write(_ record: SyncAccountRecord) async throws(SecretStoreError) { accounts[record.id] = record }
    func write(_ record: SyncGroupRecord) async throws(SecretStoreError) { groups[record.id] = record }
}
