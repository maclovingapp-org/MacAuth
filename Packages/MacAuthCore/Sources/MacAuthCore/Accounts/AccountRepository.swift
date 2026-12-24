import Foundation

public enum RepositoryError: Error, Sendable, Equatable {
    case notLoaded
    case accountNotFound
    case duplicate(existingID: UUID)
    case secretStore(SecretStoreError)
    case metadataStore(String)
    case invalidParameters
    case wrongType

    public var message: String {
        switch self {
        case .notLoaded:
            "MacAuth is still loading your accounts."
        case .accountNotFound:
            "That account no longer exists."
        case .duplicate:
            "This account is already in MacAuth."
        case let .secretStore(error):
            error.message
        case .metadataStore:
            "MacAuth couldn’t save account details. Your existing accounts were not changed."
        case .invalidParameters:
            "Those settings aren’t valid for this account."
        case .wrongType:
            "That action isn’t available for this kind of account."
        }
    }
}

/// What launch-time reconciliation found and did. Contains no names or secrets.
public struct ReconciliationReport: Sendable, Equatable {
    public var promotedPendingAdds = 0
    public var discardedPendingAdds = 0
    public var finalizedDeletions = 0
    public var restoredFailedDeletions = 0
    public var missingSecretCount = 0
    public var unlinkedSecretCount = 0
    /// True when the Keychain could not be listed (e.g. locked); nothing was changed.
    public var deferred = false

    public init() {}
}

public struct VaultSnapshot: Sendable, Equatable {
    public var accounts: [AccountMetadata]
    public var groups: [AccountGroup]
    public var missingSecretIDs: Set<UUID>

    public init(accounts: [AccountMetadata] = [], groups: [AccountGroup] = [], missingSecretIDs: Set<UUID> = []) {
        self.accounts = accounts
        self.groups = groups
        self.missingSecretIDs = missingSecretIDs
    }
}

public struct ImportSummary: Sendable, Equatable {
    public var added = 0
    public var skippedDuplicates = 0
    public var invalid = 0
    public var failed = 0
    public var cancelled = 0
    public var addedIDs: [UUID] = []

    public init() {}

    public var total: Int { added + skippedDuplicates + invalid + failed + cancelled }
}

public struct DeletionReport: Sendable, Equatable {
    public var deleted: Set<UUID> = []
    /// Accounts restored because their Keychain item could not be removed.
    public var restored: Set<UUID> = []
    public var firstError: SecretStoreError?

    public init() {}
}

public enum CodeResult: Sendable, Equatable {
    case code(String)
    case unavailable(SecretStoreError)
}

/// Options chosen on the confirmation sheet.
public struct AddOptions: Sendable {
    public var groupID: UUID?
    public var isFavorite: Bool
    public var note: String
    public var allowDuplicate: Bool

    public init(groupID: UUID? = nil, isFavorite: Bool = false, note: String = "", allowDuplicate: Bool = false) {
        self.groupID = groupID
        self.isFavorite = isFavorite
        self.note = note
        self.allowDuplicate = allowDuplicate
    }
}

/// Coordinates the metadata store and the secret store so that, from the
/// user's point of view, every operation either happens completely or not at all.
///
/// Write ordering:
/// - add:    metadata(pendingAdd) → secret → metadata(active)
/// - delete: metadata(pendingDelete) → [undo window] → secret removal → metadata removal
///
/// A crash between steps leaves a `pendingAdd` or `pendingDelete` marker that
/// `load()` resolves. Reconciliation never deletes or flags anything on a
/// transient Keychain error such as "locked".
public actor AccountRepository {
    private let secrets: any SecretStore
    private let metadata: any MetadataStore

    private var accounts: [UUID: AccountMetadata] = [:]
    private var groups: [UUID: AccountGroup] = [:]
    private var missingSecretIDs: Set<UUID> = []
    private var secretCache: [UUID: SecretBytes] = [:]
    private var cachedFingerprintKey: SecretBytes?
    private var isLoaded = false
    /// While locked, codes are refused and no secret is cached, even by a
    /// request that was already in flight when the lock engaged.
    private var isLocked = false

    public init(secrets: any SecretStore, metadata: any MetadataStore) {
        self.secrets = secrets
        self.metadata = metadata
    }

    // MARK: Loading and reconciliation

    @discardableResult
    public func load() async throws(RepositoryError) -> ReconciliationReport {
        let stored: MetadataSnapshot
        do {
            stored = try await metadata.fetchAll()
        } catch {
            throw .metadataStore("fetch")
        }
        accounts = Dictionary(stored.accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        groups = Dictionary(stored.groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        missingSecretIDs = []
        isLoaded = true

        var report = ReconciliationReport()
        let identifiers: Set<UUID>
        do {
            identifiers = try await secrets.storedIdentifiers()
        } catch {
            // Locked or unavailable: change nothing, hide unfinished items, try later.
            report.deferred = true
            return report
        }

        var toSave: [AccountMetadata] = []
        var toDelete: Set<UUID> = []
        var removedSecretIDs: Set<UUID> = []
        for var account in accounts.values {
            switch account.lifecycle {
            case .pendingAdd:
                if identifiers.contains(account.id) {
                    account.lifecycle = .active
                    toSave.append(account)
                    report.promotedPendingAdds += 1
                } else {
                    toDelete.insert(account.id)
                    report.discardedPendingAdds += 1
                }
            case .pendingDelete:
                // The undo window ended with the previous session: finish the deletion.
                do {
                    try await secrets.removeSecret(for: account.id)
                    removedSecretIDs.insert(account.id)
                    toDelete.insert(account.id)
                    report.finalizedDeletions += 1
                } catch .notFound {
                    toDelete.insert(account.id)
                    report.finalizedDeletions += 1
                } catch {
                    account.lifecycle = .active
                    toSave.append(account)
                    report.restoredFailedDeletions += 1
                }
            case .active:
                if !identifiers.contains(account.id) {
                    missingSecretIDs.insert(account.id)
                }
            }
        }

        for account in toSave { accounts[account.id] = account }
        for id in toDelete { accounts.removeValue(forKey: id) }
        if !toSave.isEmpty { try? await metadata.upsert(accounts: toSave) }
        if !toDelete.isEmpty { try? await metadata.deleteAccounts(ids: toDelete) }

        report.missingSecretCount = missingSecretIDs.count
        report.unlinkedSecretCount = identifiers
            .subtracting(accounts.keys)
            .subtracting(removedSecretIDs)
            .count
        return report
    }

    public func snapshot() -> VaultSnapshot {
        VaultSnapshot(
            accounts: accounts.values
                .filter { $0.lifecycle == .active }
                .sorted(by: Self.accountOrder),
            groups: groups.values.sorted { ($0.sortOrder, $0.name) < ($1.sortOrder, $1.name) },
            missingSecretIDs: missingSecretIDs
        )
    }

    static func accountOrder(_ lhs: AccountMetadata, _ rhs: AccountMetadata) -> Bool {
        if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
        return lhs.createdAt < rhs.createdAt
    }

    // MARK: Adding

    /// Returns the existing active account that has the same secret and OTP
    /// parameters, if any.
    public func duplicate(of draft: ProvisioningDraft) async throws(RepositoryError) -> AccountMetadata? {
        let fingerprint = try await fingerprint(for: draft.secret, parameters: draft.parameters)
        return existingAccount(withFingerprint: fingerprint)
    }

    /// The oldest active account with `fingerprint` (deterministic when an
    /// intentional duplicate exists).
    private func existingAccount(withFingerprint fingerprint: Data) -> AccountMetadata? {
        accounts.values
            .filter { $0.lifecycle == .active && $0.fingerprint == fingerprint }
            .min(by: Self.accountOrder)
    }

    public func add(_ draft: ProvisioningDraft, options: AddOptions = AddOptions()) async throws(RepositoryError) -> AccountMetadata {
        guard isLoaded else { throw .notLoaded }
        guard draft.parameters.type == .hotp || draft.parameters.isPeriodValid else { throw .invalidParameters }

        let fingerprint = try await fingerprint(for: draft.secret, parameters: draft.parameters)
        if !options.allowDuplicate,
           let existing = existingAccount(withFingerprint: fingerprint) {
            throw .duplicate(existingID: existing.id)
        }

        let groupID = options.groupID.flatMap { groups[$0] == nil ? nil : $0 }
        var account = AccountMetadata(
            issuer: draft.issuer.trimmingCharacters(in: .whitespacesAndNewlines),
            accountName: draft.accountName.trimmingCharacters(in: .whitespacesAndNewlines),
            parameters: draft.parameters,
            groupID: groupID,
            isFavorite: options.isFavorite,
            note: options.note,
            sortOrder: nextSortOrder(),
            fingerprint: fingerprint,
            lifecycle: .pendingAdd
        )

        // 1. Record intent.
        do {
            try await metadata.upsert(accounts: [account])
        } catch {
            throw .metadataStore("add-intent")
        }
        accounts[account.id] = account

        // 2. Store the secret.
        do {
            try await secrets.store(draft.secret, for: account.id)
        } catch {
            accounts.removeValue(forKey: account.id)
            try? await metadata.deleteAccounts(ids: [account.id])
            throw .secretStore(error)
        }

        // 3. Commit. If this write fails the Keychain item exists and the
        //    pendingAdd marker is promoted on next launch, so the add stands.
        account.lifecycle = .active
        accounts[account.id] = account
        try? await metadata.upsert(accounts: [account])
        return account
    }

    /// Imports many accounts, resolving group names and skipping duplicates.
    public func importEntries(
        _ entries: [BackupEntry],
        defaultGroupID: UUID? = nil
    ) async -> ImportSummary {
        var summary = ImportSummary()
        var seenFingerprints: Set<Data> = []
        for entry in entries {
            if Task.isCancelled {
                summary.cancelled += 1
                continue
            }
            let draft = entry.draft
            guard draft.parameters.type == .hotp || draft.parameters.isPeriodValid else {
                summary.invalid += 1
                continue
            }
            do {
                let fingerprint = try await fingerprint(for: draft.secret, parameters: draft.parameters)
                if seenFingerprints.contains(fingerprint)
                    || existingAccount(withFingerprint: fingerprint) != nil {
                    summary.skippedDuplicates += 1
                    continue
                }
                seenFingerprints.insert(fingerprint)
                var groupID = defaultGroupID
                if let name = entry.groupName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    groupID = try await groupNamed(name, createIfNeeded: true)?.id
                }
                let account = try await add(
                    draft,
                    options: AddOptions(groupID: groupID, isFavorite: entry.isFavorite, note: entry.note)
                )
                summary.added += 1
                summary.addedIDs.append(account.id)
            } catch .duplicate {
                summary.skippedDuplicates += 1
            } catch {
                summary.failed += 1
            }
        }
        return summary
    }

    // MARK: Editing

    /// Saves display metadata. The secret, fingerprint, OTP parameters, and
    /// lifecycle cannot be changed through this path.
    @discardableResult
    public func updateDetails(_ updated: AccountMetadata) async throws(RepositoryError) -> AccountMetadata {
        guard var account = accounts[updated.id], account.lifecycle == .active else { throw .accountNotFound }
        account.issuer = updated.issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        account.accountName = updated.accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        account.groupID = updated.groupID.flatMap { groups[$0] == nil ? nil : $0 }
        account.isFavorite = updated.isFavorite
        account.note = updated.note
        account.style = updated.style
        account.modifiedAt = Date()
        try await persist(account)
        return account
    }

    /// Changes OTP parameters (advanced). The caller is responsible for warning
    /// the user; the fingerprint is recomputed so duplicate detection stays correct.
    @discardableResult
    public func updateParameters(_ id: UUID, to parameters: OTPParameters) async throws(RepositoryError) -> AccountMetadata {
        guard accounts[id]?.lifecycle == .active else { throw .accountNotFound }
        guard parameters.type == .hotp || parameters.isPeriodValid else { throw .invalidParameters }
        let secret = try await loadSecret(id)
        let fingerprint = try await fingerprint(for: secret, parameters: parameters)
        // Read the account only now: it may have been edited while waiting above.
        guard var account = accounts[id], account.lifecycle == .active else { throw .accountNotFound }
        account.parameters = parameters
        account.fingerprint = fingerprint
        account.modifiedAt = Date()
        try await persist(account)
        return account
    }

    public func setFavorite(_ ids: Set<UUID>, _ isFavorite: Bool) async throws(RepositoryError) {
        try await mutate(ids) { $0.isFavorite = isFavorite }
    }

    public func move(_ ids: Set<UUID>, toGroup groupID: UUID?) async throws(RepositoryError) {
        let target = groupID.flatMap { groups[$0] == nil ? nil : $0 }
        try await mutate(ids) { $0.groupID = target }
    }

    public func markUsed(_ id: UUID, at date: Date = Date()) async {
        guard var account = accounts[id] else { return }
        account.lastUsedAt = date
        accounts[id] = account
        try? await metadata.upsert(accounts: [account])
    }

    /// Applies a user-chosen order. `orderedIDs` may be a subset (e.g. one
    /// group); those accounts are renumbered within their existing slots.
    public func reorder(_ orderedIDs: [UUID]) async throws(RepositoryError) {
        let slots = orderedIDs.compactMap { accounts[$0]?.sortOrder }.sorted()
        guard slots.count == orderedIDs.count else { throw .accountNotFound }
        var changed: [AccountMetadata] = []
        // Re-space if slots collide, which happens after many inserts.
        let needsRespacing = Set(slots).count != slots.count
        for (index, id) in orderedIDs.enumerated() {
            guard var account = accounts[id] else { continue }
            account.sortOrder = needsRespacing ? (slots.first ?? 0) + Double(index) : slots[index]
            accounts[id] = account
            changed.append(account)
        }
        do {
            try await metadata.upsert(accounts: changed)
        } catch {
            throw .metadataStore("reorder")
        }
    }

    // MARK: Deleting (undoable)

    public func markForDeletion(_ ids: Set<UUID>) async throws(RepositoryError) {
        try await mutate(ids, requireActive: true) { $0.lifecycle = .pendingDelete }
        for id in ids { evictSecret(id) }
    }

    public func undoDeletion(_ ids: Set<UUID>) async throws(RepositoryError) {
        let pending = ids.filter { accounts[$0]?.lifecycle == .pendingDelete }
        try await mutate(pending, requireActive: false) { $0.lifecycle = .active }
    }

    /// Removes Keychain items and then metadata. If a Keychain removal fails
    /// for a reason other than "already gone", the account is restored and the
    /// failure reported instead of pretending the deletion succeeded.
    public func finalizeDeletion(_ ids: Set<UUID>) async -> DeletionReport {
        var report = DeletionReport()
        var restored: [AccountMetadata] = []
        for id in ids {
            guard var account = accounts[id], account.lifecycle == .pendingDelete else { continue }
            do {
                try await secrets.removeSecret(for: id)
                report.deleted.insert(id)
            } catch .notFound {
                report.deleted.insert(id)
            } catch {
                account.lifecycle = .active
                accounts[id] = account
                restored.append(account)
                report.restored.insert(id)
                if report.firstError == nil { report.firstError = error }
            }
        }
        for id in report.deleted {
            accounts.removeValue(forKey: id)
            missingSecretIDs.remove(id)
            evictSecret(id)
        }
        if !report.deleted.isEmpty { try? await metadata.deleteAccounts(ids: report.deleted) }
        if !restored.isEmpty { try? await metadata.upsert(accounts: restored) }
        return report
    }

    // MARK: Codes

    /// Generates TOTP codes (and HOTP codes at the stored counter, without
    /// advancing) for the requested accounts.
    public func codes(for ids: [UUID], at date: Date) async -> [UUID: CodeResult] {
        var results: [UUID: CodeResult] = [:]
        for id in ids {
            guard !isLocked else { return [:] }
            guard let account = accounts[id], account.lifecycle == .active else { continue }
            do {
                let secret = try await loadSecret(id)
                if let code = try? OTPGenerator.code(secret: secret, parameters: account.parameters, at: date) {
                    results[id] = .code(code)
                }
            } catch let .secretStore(error) {
                results[id] = .unavailable(error)
            } catch {
                continue
            }
        }
        return results
    }

    /// HOTP: generates the code for the stored counter and persists
    /// `counter + 1` *before* returning the code. If persisting fails, no code
    /// is returned, so the counter can never silently fall out of sync.
    public func generateNextHOTP(_ id: UUID) async throws(RepositoryError) -> (code: String, usedCounter: UInt64) {
        guard let requested = accounts[id], requested.lifecycle == .active else { throw .accountNotFound }
        guard requested.parameters.type == .hotp else { throw .wrongType }
        let secret = try await loadSecret(id)
        // Read the counter only now: another request may have used it while
        // this one waited for the Keychain.
        guard var account = accounts[id], account.lifecycle == .active else { throw .accountNotFound }
        guard account.parameters.type == .hotp else { throw .wrongType }
        let used = account.parameters.counter
        guard used < UInt64.max else { throw .invalidParameters }
        let code = OTPGenerator.hotp(
            secret: secret,
            counter: used,
            algorithm: account.parameters.algorithm,
            digits: account.parameters.digits
        )
        account.parameters.counter = used + 1
        account.modifiedAt = Date()
        try await persist(account)
        return (code, used)
    }

    /// Guarded counter editor for resynchronising HOTP accounts.
    public func setCounter(_ id: UUID, to counter: UInt64) async throws(RepositoryError) {
        guard var account = accounts[id], account.lifecycle == .active else { throw .accountNotFound }
        guard account.parameters.type == .hotp else { throw .wrongType }
        account.parameters.counter = counter
        account.modifiedAt = Date()
        try await persist(account)
    }

    // MARK: Sensitive access (callers must have authenticated the device owner)

    public func revealSecret(_ id: UUID) async throws(RepositoryError) -> SecretBytes {
        guard accounts[id]?.lifecycle == .active else { throw .accountNotFound }
        // Read fresh from the store rather than the cache.
        do {
            return try await secrets.secret(for: id)
        } catch {
            throw .secretStore(error)
        }
    }

    public func backupEntries(for ids: Set<UUID>? = nil) async throws(RepositoryError) -> [BackupEntry] {
        let selected = snapshot().accounts.filter { ids?.contains($0.id) ?? true }
        var entries: [BackupEntry] = []
        for account in selected {
            let secret: SecretBytes
            do {
                secret = try await secrets.secret(for: account.id)
            } catch {
                throw .secretStore(error)
            }
            entries.append(BackupEntry(
                draft: ProvisioningDraft(
                    id: account.id,
                    issuer: account.issuer,
                    accountName: account.accountName,
                    secret: secret,
                    parameters: account.parameters,
                    source: .backup
                ),
                groupName: account.groupID.flatMap { groups[$0]?.name },
                isFavorite: account.isFavorite,
                note: account.note
            ))
        }
        return entries
    }

    /// Privacy Lock hook. Locking purges the cache and makes `codes(for:at:)`
    /// return nothing until unlocked.
    public func setLocked(_ locked: Bool) {
        isLocked = locked
        if locked { purgeSecretCache() }
    }

    /// Drops every cached secret and the fingerprint key.
    public func purgeSecretCache() {
        secretCache.removeAll()
        cachedFingerprintKey = nil
    }

    public var cachedSecretCount: Int { secretCache.count }

    // MARK: Groups

    public func createGroup(named name: String) async throws(RepositoryError) -> AccountGroup {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .invalidParameters }
        let order = (groups.values.map(\.sortOrder).max() ?? 0) + 1
        let group = AccountGroup(name: trimmed, sortOrder: order)
        do {
            try await metadata.upsert(groups: [group])
        } catch {
            throw .metadataStore("group")
        }
        groups[group.id] = group
        return group
    }

    public func renameGroup(_ id: UUID, to name: String) async throws(RepositoryError) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var group = groups[id], !trimmed.isEmpty else { throw .invalidParameters }
        group.name = trimmed
        do {
            try await metadata.upsert(groups: [group])
        } catch {
            throw .metadataStore("group")
        }
        groups[id] = group
    }

    /// Deletes a group; its accounts move to "no group" and are never deleted.
    public func deleteGroup(_ id: UUID) async throws(RepositoryError) {
        guard groups[id] != nil else { return }
        let members = Set(accounts.values.filter { $0.groupID == id }.map(\.id))
        try await mutate(members, requireActive: false) { $0.groupID = nil }
        do {
            try await metadata.deleteGroups(ids: [id])
        } catch {
            throw .metadataStore("group")
        }
        groups.removeValue(forKey: id)
    }

    public func reorderGroups(_ orderedIDs: [UUID]) async throws(RepositoryError) {
        var changed: [AccountGroup] = []
        for (index, id) in orderedIDs.enumerated() {
            guard var group = groups[id] else { continue }
            group.sortOrder = Double(index)
            groups[id] = group
            changed.append(group)
        }
        do {
            try await metadata.upsert(groups: changed)
        } catch {
            throw .metadataStore("group")
        }
    }

    // MARK: Sync

    /// Adds or updates an account from another Mac, keeping its identity and
    /// its edit time. The secret is stored first, so a failed write leaves no
    /// account without a secret.
    public func applySynced(_ synced: SyncedAccount, id: UUID, secret: SecretBytes) async throws(RepositoryError) {
        guard isLoaded else { throw .notLoaded }
        guard synced.parameters.type == .hotp || synced.parameters.isPeriodValid else { throw .invalidParameters }
        let groupID = synced.groupID.flatMap { groups[$0] == nil ? nil : $0 }
        let fingerprint = try await fingerprint(for: secret, parameters: synced.parameters)
        if var account = accounts[id] {
            if account.parameters != synced.parameters { account.fingerprint = fingerprint }
            account.issuer = synced.issuer
            account.accountName = synced.accountName
            account.parameters = synced.parameters
            account.groupID = groupID
            account.isFavorite = synced.isFavorite
            account.note = synced.note
            account.sortOrder = synced.sortOrder
            account.modifiedAt = synced.modifiedAt
            try await persist(account)
            return
        }
        let account = AccountMetadata(
            id: id,
            issuer: synced.issuer,
            accountName: synced.accountName,
            parameters: synced.parameters,
            groupID: groupID,
            isFavorite: synced.isFavorite,
            note: synced.note,
            sortOrder: synced.sortOrder,
            createdAt: synced.createdAt,
            modifiedAt: synced.modifiedAt,
            fingerprint: fingerprint,
            lifecycle: .active
        )
        do {
            try await secrets.store(secret, for: id)
        } catch .alreadyExists {
            // A secret left from an earlier copy of this account; replace it.
            try? await secrets.removeSecret(for: id)
            do { try await secrets.store(secret, for: id) } catch { throw .secretStore(error) }
        } catch {
            throw .secretStore(error)
        }
        try await persist(account)
        missingSecretIDs.remove(id)
    }

    /// Deletes an account another Mac deleted. There is no Undo here: the
    /// Undo already happened on the Mac where it was deleted.
    public func removeSynced(_ id: UUID) async throws(RepositoryError) {
        guard accounts[id] != nil else { return }
        do {
            try await secrets.removeSecret(for: id)
        } catch .notFound {
        } catch {
            throw .secretStore(error)
        }
        accounts.removeValue(forKey: id)
        missingSecretIDs.remove(id)
        evictSecret(id)
        try? await metadata.deleteAccounts(ids: [id])
    }

    /// Adds or renames a group from another Mac, keeping its identity.
    public func applySyncedGroup(id: UUID, name: String, sortOrder: Double) async throws(RepositoryError) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .invalidParameters }
        let group = AccountGroup(id: id, name: trimmed, sortOrder: sortOrder)
        do {
            try await metadata.upsert(groups: [group])
        } catch {
            throw .metadataStore("group")
        }
        groups[id] = group
    }

    /// An account's secret for uploading to iCloud Keychain. Refused while locked.
    public func secretForSync(_ id: UUID) async throws(RepositoryError) -> SecretBytes {
        guard !isLocked else { throw .secretStore(.unavailableWhileLocked) }
        return try await loadSecret(id)
    }

    // MARK: Internals

    private func groupNamed(_ name: String, createIfNeeded: Bool) async throws(RepositoryError) -> AccountGroup? {
        if let existing = groups.values.first(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) {
            return existing
        }
        return createIfNeeded ? try await createGroup(named: name) : nil
    }

    private func nextSortOrder() -> Double {
        (accounts.values.map(\.sortOrder).max() ?? 0) + 1
    }

    private func loadSecret(_ id: UUID) async throws(RepositoryError) -> SecretBytes {
        if let cached = secretCache[id] { return cached }
        do {
            let secret = try await secrets.secret(for: id)
            // The actor may have been locked while awaiting the Keychain.
            if !isLocked { secretCache[id] = secret }
            missingSecretIDs.remove(id)
            return secret
        } catch {
            if error == .notFound { missingSecretIDs.insert(id) }
            throw .secretStore(error)
        }
    }

    private func evictSecret(_ id: UUID) {
        secretCache.removeValue(forKey: id)
    }

    private func fingerprint(for secret: SecretBytes, parameters: OTPParameters) async throws(RepositoryError) -> Data {
        let key: SecretBytes
        if let cachedFingerprintKey {
            key = cachedFingerprintKey
        } else {
            do {
                key = try await secrets.fingerprintKey()
            } catch {
                throw .secretStore(error)
            }
            cachedFingerprintKey = key
        }
        return SecretFingerprint.compute(secret: secret, parameters: parameters, key: key)
    }

    private func persist(_ account: AccountMetadata) async throws(RepositoryError) {
        let previous = accounts[account.id]
        accounts[account.id] = account
        do {
            try await metadata.upsert(accounts: [account])
        } catch {
            accounts[account.id] = previous
            throw .metadataStore("update")
        }
    }

    private func mutate(
        _ ids: Set<UUID>,
        requireActive: Bool = true,
        _ change: (inout AccountMetadata) -> Void
    ) async throws(RepositoryError) {
        var previous: [AccountMetadata] = []
        var changed: [AccountMetadata] = []
        for id in ids {
            guard var account = accounts[id] else { continue }
            if requireActive, account.lifecycle != .active { continue }
            previous.append(account)
            change(&account)
            account.modifiedAt = Date()
            changed.append(account)
            accounts[id] = account
        }
        guard !changed.isEmpty else { return }
        do {
            try await metadata.upsert(accounts: changed)
        } catch {
            for account in previous { accounts[account.id] = account }
            throw .metadataStore("update")
        }
    }
}
