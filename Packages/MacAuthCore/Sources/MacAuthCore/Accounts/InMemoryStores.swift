import Foundation

/// Test and UI-test double for the Keychain. Supports failure injection so
/// locked, duplicate, and interrupted operations can be exercised without
/// touching the user's real Keychain.
public actor InMemorySecretStore: SecretStore {
    private var items: [UUID: SecretBytes] = [:]
    private var key: SecretBytes?

    /// When set, every operation fails with this error (simulates a locked Keychain).
    public var forcedError: SecretStoreError?
    /// One-shot failures for specific operations.
    public var failNextStore: SecretStoreError?
    public var failNextRemove: SecretStoreError?
    public private(set) var readCount = 0

    public init() {}

    public func setForcedError(_ error: SecretStoreError?) { forcedError = error }
    public func setFailNextStore(_ error: SecretStoreError?) { failNextStore = error }
    public func setFailNextRemove(_ error: SecretStoreError?) { failNextRemove = error }

    /// Inserts an item directly, bypassing the repository (simulates orphans).
    public func inject(_ secret: SecretBytes, for id: UUID) { items[id] = secret }
    public func contains(_ id: UUID) -> Bool { items[id] != nil }
    public var itemCount: Int { items.count }

    public func store(_ secret: SecretBytes, for id: UUID) async throws(SecretStoreError) {
        if let forcedError { throw forcedError }
        if let error = failNextStore { failNextStore = nil; throw error }
        guard items[id] == nil else { throw .alreadyExists }
        items[id] = SecretBytes(copying: secret.withUnsafeBytes { Array($0) })
    }

    public func secret(for id: UUID) async throws(SecretStoreError) -> SecretBytes {
        if let forcedError { throw forcedError }
        readCount += 1
        guard let secret = items[id] else { throw .notFound }
        return secret
    }

    public func removeSecret(for id: UUID) async throws(SecretStoreError) {
        if let forcedError { throw forcedError }
        if let error = failNextRemove { failNextRemove = nil; throw error }
        guard items.removeValue(forKey: id) != nil else { throw .notFound }
    }

    public func storedIdentifiers() async throws(SecretStoreError) -> Set<UUID> {
        if let forcedError { throw forcedError }
        return Set(items.keys)
    }

    public func fingerprintKey() async throws(SecretStoreError) -> SecretBytes {
        if let forcedError { throw forcedError }
        if let key { return key }
        let created = SecretBytes.random(count: 32)
        key = created
        return created
    }
}

/// Test and UI-test double for the SwiftData metadata store.
public actor InMemoryMetadataStore: MetadataStore {
    private var accounts: [UUID: AccountMetadata] = [:]
    private var groups: [UUID: AccountGroup] = [:]
    public var failNextWrite: MetadataStoreError?
    public private(set) var writeCount = 0

    public init(snapshot: MetadataSnapshot = MetadataSnapshot()) {
        for account in snapshot.accounts { accounts[account.id] = account }
        for group in snapshot.groups { groups[group.id] = group }
    }

    public func setFailNextWrite(_ error: MetadataStoreError?) { failNextWrite = error }

    public func fetchAll() async throws -> MetadataSnapshot {
        MetadataSnapshot(
            accounts: accounts.values.sorted { $0.sortOrder < $1.sortOrder },
            groups: groups.values.sorted { $0.sortOrder < $1.sortOrder }
        )
    }

    public func upsert(accounts newAccounts: [AccountMetadata]) async throws {
        try consumeFailure()
        for account in newAccounts { accounts[account.id] = account }
    }

    public func deleteAccounts(ids: Set<UUID>) async throws {
        try consumeFailure()
        for id in ids { accounts.removeValue(forKey: id) }
    }

    public func upsert(groups newGroups: [AccountGroup]) async throws {
        try consumeFailure()
        for group in newGroups { groups[group.id] = group }
    }

    public func deleteGroups(ids: Set<UUID>) async throws {
        try consumeFailure()
        for id in ids { groups.removeValue(forKey: id) }
    }

    private func consumeFailure() throws {
        writeCount += 1
        if let error = failNextWrite {
            failNextWrite = nil
            throw error
        }
    }
}
