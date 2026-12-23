import Foundation
import MacAuthCore
import SwiftData
import Testing
@testable import MacAuth

@Suite("SwiftData metadata store")
struct MetadataStoreTests {
    func makeStore() throws -> SwiftDataMetadataStore {
        SwiftDataMetadataStore(modelContainer: try MetadataContainerFactory.makeContainer(inMemory: true))
    }

    @Test("Upsert, fetch, update, and delete round-trip non-secret metadata")
    func roundTrip() async throws {
        let store = try makeStore()
        let group = AccountGroup(name: "Work")
        var account = AccountMetadata(issuer: "Example", accountName: "qa", parameters: .hotp(counter: .max),
                                      groupID: group.id, isFavorite: true, note: "n", fingerprint: Data(repeating: 7, count: 32))
        try await store.upsert(groups: [group])
        try await store.upsert(accounts: [account])
        var snapshot = try await store.fetchAll()
        #expect(snapshot.accounts == [account])
        #expect(snapshot.groups == [group])
        #expect(snapshot.accounts.first?.parameters.counter == .max) // unsigned 64-bit preserved

        account.issuer = "Renamed"
        try await store.upsert(accounts: [account])
        snapshot = try await store.fetchAll()
        #expect(snapshot.accounts.map(\.issuer) == ["Renamed"])

        try await store.deleteAccounts(ids: [account.id])
        try await store.deleteGroups(ids: [group.id])
        snapshot = try await store.fetchAll()
        #expect(snapshot.accounts.isEmpty)
        #expect(snapshot.groups.isEmpty)
    }

    @Test("The schema has no field that can hold a secret or provisioning URI")
    func schemaHasNoSecretFields() {
        let names = Set(Schema(versionedSchema: MacAuthSchemaV1.self).entities.flatMap { $0.attributes.map(\.name) })
        for forbidden in ["secret", "seed", "uri", "otpauth", "key", "code"] {
            #expect(!names.contains { $0.lowercased().contains(forbidden) }, "\(forbidden)")
        }
    }
}
