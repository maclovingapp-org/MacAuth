import Foundation
import MacAuthCore
import SwiftData

/// SwiftData-backed metadata store, isolated to its own model actor so no
/// persistence work runs on the main actor. Only value types cross the
/// actor boundary.
@ModelActor
actor SwiftDataMetadataStore: MetadataStore {
    func fetchAll() async throws -> MetadataSnapshot {
        let accounts = try modelContext.fetch(FetchDescriptor<AccountRecord>(sortBy: [SortDescriptor(\.sortOrder)]))
        let groups = try modelContext.fetch(FetchDescriptor<GroupRecord>(sortBy: [SortDescriptor(\.sortOrder)]))
        return MetadataSnapshot(
            accounts: accounts.compactMap(\.value),
            groups: groups.map(\.value)
        )
    }

    func upsert(accounts: [AccountMetadata]) async throws {
        guard !accounts.isEmpty else { return }
        let ids = accounts.map(\.id)
        let existing = try modelContext.fetch(FetchDescriptor<AccountRecord>(predicate: #Predicate { ids.contains($0.id) }))
        let byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for account in accounts {
            if let record = byID[account.id] {
                record.update(from: account)
            } else {
                modelContext.insert(AccountRecord(account))
            }
        }
        try modelContext.save()
    }

    func deleteAccounts(ids: Set<UUID>) async throws {
        guard !ids.isEmpty else { return }
        let list = Array(ids)
        try modelContext.delete(model: AccountRecord.self, where: #Predicate { list.contains($0.id) })
        try modelContext.save()
    }

    func upsert(groups: [AccountGroup]) async throws {
        guard !groups.isEmpty else { return }
        let ids = groups.map(\.id)
        let existing = try modelContext.fetch(FetchDescriptor<GroupRecord>(predicate: #Predicate { ids.contains($0.id) }))
        let byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for group in groups {
            if let record = byID[group.id] {
                record.name = group.name
                record.sortOrder = group.sortOrder
            } else {
                modelContext.insert(GroupRecord(group))
            }
        }
        try modelContext.save()
    }

    func deleteGroups(ids: Set<UUID>) async throws {
        guard !ids.isEmpty else { return }
        let list = Array(ids)
        try modelContext.delete(model: GroupRecord.self, where: #Predicate { list.contains($0.id) })
        try modelContext.save()
    }
}
