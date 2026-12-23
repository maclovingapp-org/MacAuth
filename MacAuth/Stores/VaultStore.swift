import Foundation
import MacAuthCore
import Observation

/// Main-actor view of the account repository: the current snapshot, search
/// index, and undoable deletion. All persistence happens inside the
/// repository actor.
@MainActor
@Observable
final class VaultStore {
    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    struct PendingDeletion: Equatable {
        var ids: Set<UUID>
        var deadline: Date
    }

    static let undoWindow: Duration = .seconds(6)

    private(set) var phase: Phase = .loading
    private(set) var snapshot = VaultSnapshot()
    private(set) var searchIndex = AccountSearchIndex(accounts: [], groups: [])
    private(set) var reconciliation: ReconciliationReport?
    private(set) var pendingDeletion: PendingDeletion?

    @ObservationIgnored let repository: AccountRepository
    @ObservationIgnored private var finalizeTask: Task<Void, Never>?
    /// Observed so views that look up one account (the inspector) refresh.
    private(set) var accountsByID: [UUID: AccountMetadata] = [:]
    @ObservationIgnored var diagnostics: DiagnosticsCenter?
    /// Reports Keychain removals that failed when the undo window closed.
    @ObservationIgnored var onDeletionFailure: ((String) -> Void)?
    /// Called after the accounts or groups change, so iCloud sync can follow.
    @ObservationIgnored var onChange: (() -> Void)?

    init(repository: AccountRepository) {
        self.repository = repository
    }

    // MARK: Loading

    func load() async {
        let signpostID = Log.signposter.makeSignpostID()
        let state = Log.signposter.beginInterval("RepositoryLoad", id: signpostID)
        defer { Log.signposter.endInterval("RepositoryLoad", state) }
        do {
            let report = try await repository.load()
            reconciliation = report
            if report.deferred { diagnostics?.record(.keychainLocked) }
            if report.missingSecretCount > 0 || report.restoredFailedDeletions > 0 {
                diagnostics?.record(.reconciliation)
            }
            await refresh()
            phase = .ready
        } catch {
            diagnostics?.record(.metadataWrite)
            phase = .failed(error.message)
        }
    }

    func refresh() async {
        apply(await repository.snapshot())
    }

    private func apply(_ newSnapshot: VaultSnapshot) {
        guard newSnapshot != snapshot else { return }
        snapshot = newSnapshot
        accountsByID = Dictionary(uniqueKeysWithValues: newSnapshot.accounts.map { ($0.id, $0) })
        searchIndex = AccountSearchIndex(accounts: newSnapshot.accounts, groups: newSnapshot.groups)
        onChange?()
    }

    // MARK: Queries

    var accounts: [AccountMetadata] { snapshot.accounts }
    var groups: [AccountGroup] { snapshot.groups }
    var isEmpty: Bool { snapshot.accounts.isEmpty }

    func account(_ id: UUID) -> AccountMetadata? { accountsByID[id] }
    func group(_ id: UUID?) -> AccountGroup? { id.flatMap { id in snapshot.groups.first { $0.id == id } } }
    func isSecretMissing(_ id: UUID) -> Bool { snapshot.missingSecretIDs.contains(id) }

    func accounts(in selection: SidebarSelection, matching query: String, now: Date = Date()) -> [AccountMetadata] {
        let scoped = snapshot.accounts.filter { selection.includes($0, now: now) }
        let ordered = selection == .recentlyAdded ? scoped.sorted { $0.createdAt > $1.createdAt } : scoped
        return searchIndex.filter(ordered, query: query)
    }

    func count(in selection: SidebarSelection, now: Date = Date()) -> Int {
        snapshot.accounts.lazy.filter { selection.includes($0, now: now) }.count
    }

    // MARK: Adding

    func duplicate(of draft: ProvisioningDraft) async -> AccountMetadata? {
        try? await repository.duplicate(of: draft)
    }

    func add(_ draft: ProvisioningDraft, options: AddOptions) async throws(RepositoryError) -> AccountMetadata {
        do {
            let account = try await repository.add(draft, options: options)
            await refresh()
            return account
        } catch {
            diagnostics?.record(error.diagnosticCategory)
            throw error
        }
    }

    func importEntries(_ entries: [BackupEntry]) async -> ImportSummary {
        let signpostID = Log.signposter.makeSignpostID()
        let state = Log.signposter.beginInterval("BulkImport", id: signpostID)
        defer { Log.signposter.endInterval("BulkImport", state) }
        let summary = await repository.importEntries(entries)
        // One snapshot refresh (and one index rebuild) for the whole batch.
        await refresh()
        if summary.failed > 0 || summary.invalid > 0 { diagnostics?.record(.importPartial) }
        return summary
    }

    // MARK: Editing

    func updateDetails(_ account: AccountMetadata) async throws(RepositoryError) {
        try await perform { repo async throws(RepositoryError) in _ = try await repo.updateDetails(account) }
    }

    func updateParameters(_ id: UUID, to parameters: OTPParameters) async throws(RepositoryError) {
        try await perform { repo async throws(RepositoryError) in _ = try await repo.updateParameters(id, to: parameters) }
    }

    func setFavorite(_ ids: Set<UUID>, _ isFavorite: Bool) async throws(RepositoryError) {
        try await perform { repo async throws(RepositoryError) in _ = try await repo.setFavorite(ids, isFavorite) }
    }

    func move(_ ids: Set<UUID>, toGroup groupID: UUID?) async throws(RepositoryError) {
        try await perform { repo async throws(RepositoryError) in _ = try await repo.move(ids, toGroup: groupID) }
    }

    func setCounter(_ id: UUID, to counter: UInt64) async throws(RepositoryError) {
        try await perform { repo async throws(RepositoryError) in _ = try await repo.setCounter(id, to: counter) }
    }

    /// Applies a drag reorder within the currently visible list.
    func reorder(visible: [AccountMetadata], from source: IndexSet, to destination: Int) async throws(RepositoryError) {
        let ids = visible.map(\.id)
        let moving = source.sorted().map { ids[$0] }
        var reordered = ids.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let insertion = destination - source.filter { $0 < destination }.count
        reordered.insert(contentsOf: moving, at: min(max(0, insertion), reordered.count))
        try await perform { repo async throws(RepositoryError) in _ = try await repo.reorder(reordered) }
    }

    func markUsed(_ id: UUID) {
        Task {
            await repository.markUsed(id)
            await refresh()
        }
    }

    // MARK: Groups

    @discardableResult
    func createGroup(named name: String) async throws(RepositoryError) -> AccountGroup {
        let group = try await repository.createGroup(named: name)
        await refresh()
        return group
    }

    func renameGroup(_ id: UUID, to name: String) async throws(RepositoryError) {
        try await perform { repo async throws(RepositoryError) in _ = try await repo.renameGroup(id, to: name) }
    }

    func deleteGroup(_ id: UUID) async throws(RepositoryError) {
        try await perform { repo async throws(RepositoryError) in _ = try await repo.deleteGroup(id) }
    }

    // MARK: Deleting with Undo

    /// Hides the accounts immediately; the Keychain items are removed only
    /// after the undo window passes (or on quit).
    func delete(_ ids: Set<UUID>) async throws(RepositoryError) {
        guard !ids.isEmpty else { return }
        // Finish any earlier pending deletion first so undo is unambiguous.
        await finalizePendingDeletion()
        try await perform { repo async throws(RepositoryError) in _ = try await repo.markForDeletion(ids) }
        pendingDeletion = PendingDeletion(ids: ids, deadline: Date().addingTimeInterval(6))
        finalizeTask = Task { [weak self] in
            try? await Task.sleep(for: Self.undoWindow)
            guard !Task.isCancelled, let self else { return }
            if let message = await self.finalizePendingDeletion() {
                self.onDeletionFailure?(message)
            }
        }
    }

    func undoDeletion() async {
        guard let pending = pendingDeletion else { return }
        finalizeTask?.cancel()
        finalizeTask = nil
        pendingDeletion = nil
        try? await repository.undoDeletion(pending.ids)
        await refresh()
    }

    /// Returns a user-facing message if some Keychain items could not be removed.
    @discardableResult
    func finalizePendingDeletion() async -> String? {
        guard let pending = pendingDeletion else { return nil }
        finalizeTask?.cancel()
        finalizeTask = nil
        pendingDeletion = nil
        let report = await repository.finalizeDeletion(pending.ids)
        await refresh()
        guard let error = report.firstError, !report.restored.isEmpty else { return nil }
        diagnostics?.record(.keychainDelete)
        let count = report.restored.count
        return "\(count == 1 ? "An account" : "\(count) accounts") couldn’t be deleted and \(count == 1 ? "was" : "were") restored. \(error.message)"
    }

    // MARK: Helpers

    private func perform(_ operation: (AccountRepository) async throws(RepositoryError) -> Void) async throws(RepositoryError) {
        do {
            try await operation(repository)
        } catch {
            diagnostics?.record(error.diagnosticCategory)
            await refresh()
            throw error
        }
        await refresh()
    }
}

extension RepositoryError {
    var diagnosticCategory: DiagnosticCategory {
        switch self {
        case let .secretStore(error):
            switch error {
            case .unavailableWhileLocked: .keychainLocked
            case .notFound: .keychainRead
            default: .keychainWrite
            }
        case .duplicate: .duplicateSkipped
        case .metadataStore, .notLoaded: .metadataWrite
        case .accountNotFound, .invalidParameters, .wrongType: .provisioningInvalid
        }
    }
}
