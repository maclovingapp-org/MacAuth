import Foundation
import MacAuthCore
import Observation

/// Keeps this Mac's accounts and groups in step with iCloud Keychain while
/// iCloud sync is on. It runs only while MacAuth is unlocked and its account
/// list has loaded, every `interval` and right after a change here.
@MainActor
@Observable
final class SyncService {
    enum Status: Equatable {
        case off
        case unavailable(String)
        case syncing
        case upToDate(Date)
        case failed(String)

        var summary: String {
            switch self {
            case .off: "Off"
            case let .unavailable(reason): reason
            case .syncing: "Syncing…"
            case let .upToDate(date): "Up to date · \(date.formatted(date: .omitted, time: .shortened))"
            case let .failed(message): message
            }
        }
    }

    static let interval: Duration = .seconds(20)

    private(set) var status: Status = .off
    /// Why sync can't run on this Mac at all, if it can't.
    let unavailableReason: String?

    @ObservationIgnored private let store: (any SyncRecordStore)?
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private weak var vault: VaultStore?
    @ObservationIgnored var isLocked: () -> Bool = { false }
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var isRunning = false

    init(store: (any SyncRecordStore)?, unavailableReason: String?, preferences: Preferences, vault: VaultStore) {
        self.store = store
        self.unavailableReason = unavailableReason
        self.preferences = preferences
        self.vault = vault
        if let unavailableReason, preferences.syncEnabled { status = .unavailable(unavailableReason) }
    }

    var isEnabled: Bool { preferences.syncEnabled && store != nil }

    func start() {
        guard isEnabled else { return }
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.syncNow()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func setEnabled(_ enabled: Bool) {
        preferences.syncEnabled = enabled
        if enabled, store != nil {
            start()
        } else {
            loop?.cancel()
            loop = nil
            status = unavailableReason.map(Status.unavailable) ?? .off
            if !enabled {
                // Forget what was agreed, so turning it on again uploads and merges afresh.
                preferences.syncKnownAccounts = [:]
                preferences.syncKnownGroups = [:]
            }
        }
    }

    /// Runs one round soon, after a change on this Mac.
    func changedLocally() {
        guard isEnabled, !isRunning else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            await self?.syncNow()
        }
    }

    /// One full round: read iCloud, compare, then upload, apply or delete.
    func syncNow() async {
        guard isEnabled, !isRunning, !isLocked(), let store, let vault, vault.phase == .ready else { return }
        isRunning = true
        defer { isRunning = false }
        status = .syncing
        do {
            try await syncGroups(store: store, vault: vault)
            try await syncAccounts(store: store, vault: vault)
            await vault.refresh()
            status = .upToDate(Date())
        } catch {
            status = .failed(Self.message(for: error))
        }
    }

    // MARK: Rounds

    private func syncGroups(store: any SyncRecordStore, vault: VaultStore) async throws {
        let remoteRecords = try await store.groupRecords()
        let remoteByID = Dictionary(remoteRecords.map { ($0.id, $0) }, uniquingKeysWith: { $0.updatedAt >= $1.updatedAt ? $0 : $1 })
        let localGroups = Dictionary(uniqueKeysWithValues: vault.snapshot.groups.map { ($0.id, $0) })
        var known = preferences.syncKnownGroups
        let plan = SyncPlanner.plan(
            local: localGroups.mapValues { .init(digest: SyncGroupRecord.digest(name: $0.name, sortOrder: $0.sortOrder), modifiedAt: .distantPast) },
            remote: remoteByID.mapValues { .init(digest: $0.deleted ? nil : $0.contentDigest, modifiedAt: $0.updatedAt, deleted: $0.deleted) },
            known: known
        )
        for (id, action) in plan {
            switch action {
            case .push:
                guard let group = localGroups[id] else { continue }
                let record = SyncGroupRecord(group)
                try await store.write(record)
                known[id] = record.contentDigest
            case .pushDeletion:
                try await store.write(SyncGroupRecord(deletedID: id))
                known[id] = nil
            case .applyRemote:
                guard let record = remoteByID[id] else { continue }
                try await vault.repository.applySyncedGroup(id: id, name: record.name, sortOrder: record.sortOrder)
                known[id] = record.contentDigest
            case .deleteLocal:
                try await vault.repository.deleteGroup(id)
                known[id] = nil
            case .none:
                if let group = localGroups[id] {
                    known[id] = SyncGroupRecord.digest(name: group.name, sortOrder: group.sortOrder)
                } else {
                    known[id] = nil
                }
            }
        }
        preferences.syncKnownGroups = known
        await vault.refresh()
    }

    private func syncAccounts(store: any SyncRecordStore, vault: VaultStore) async throws {
        let remoteRecords = try await store.accountRecords()
        let remoteByID = Dictionary(remoteRecords.map { ($0.id, $0) }, uniquingKeysWith: { $0.updatedAt >= $1.updatedAt ? $0 : $1 })
        // Accounts waiting out their Undo, or still being added, are left alone this round.
        let settling = Set(vault.snapshot.accounts.filter { $0.lifecycle != .active }.map(\.id))
        let localAccounts = Dictionary(uniqueKeysWithValues: vault.snapshot.accounts
            .filter { $0.lifecycle == .active }
            .map { ($0.id, SyncedAccount($0)) })
        var known = preferences.syncKnownAccounts
        let plan = SyncPlanner.plan(
            local: localAccounts.mapValues { .init(digest: $0.contentDigest, modifiedAt: $0.modifiedAt) },
            remote: remoteByID.mapValues { record in
                .init(digest: record.account?.contentDigest, modifiedAt: record.account?.modifiedAt ?? record.updatedAt, deleted: record.deleted)
            },
            known: known
        )
        var firstError: Error?
        for (id, action) in plan where !settling.contains(id) {
            do {
                switch action {
                case .push:
                    guard let account = localAccounts[id] else { continue }
                    let secret = try await vault.repository.secretForSync(id)
                    var data = secret.makeDataCopy()
                    defer { SecretBytes.wipe(&data) }
                    try await store.write(SyncAccountRecord(id: id, account: account, secret: data))
                    known[id] = account.contentDigest
                case .pushDeletion:
                    try await store.write(SyncAccountRecord(deletedID: id))
                    known[id] = nil
                case .applyRemote:
                    guard let record = remoteByID[id], let account = record.account, var data = record.secret else { continue }
                    let secret = SecretBytes(consuming: &data)
                    try await vault.repository.applySynced(account, id: id, secret: secret)
                    known[id] = account.contentDigest
                case .deleteLocal:
                    try await vault.repository.removeSynced(id)
                    known[id] = nil
                case .none:
                    known[id] = localAccounts[id]?.contentDigest
                }
            } catch {
                // Keep going: one account that can't sync must not hold up the rest.
                if firstError == nil { firstError = error }
            }
        }
        preferences.syncKnownAccounts = known
        if let firstError { throw firstError }
    }

    private static func message(for error: Error) -> String {
        if let error = error as? SecretStoreError {
            switch error {
            case .unavailableWhileLocked: return "Waiting for this Mac to unlock"
            case .missingEntitlement: return "This copy of MacAuth can’t use iCloud Keychain"
            default: break
            }
        }
        if let error = error as? RepositoryError { return error.message }
        return "Couldn’t sync. MacAuth will try again shortly."
    }
}
