import Foundation
import Testing
@testable import MacAuthCore

@Suite("Account repository")
struct AccountRepositoryTests {
    struct Harness {
        let secrets = InMemorySecretStore()
        let metadata = InMemoryMetadataStore()
        let repository: AccountRepository

        init() {
            repository = AccountRepository(secrets: secrets, metadata: metadata)
        }

        /// A fresh repository over the same stores, as after relaunch.
        func relaunched() -> AccountRepository {
            AccountRepository(secrets: secrets, metadata: metadata)
        }
    }

    static func draft(
        _ issuer: String = "Example",
        secret: [UInt8] = Array("12345678901234567890".utf8),
        parameters: OTPParameters = .totp()
    ) -> ProvisioningDraft {
        ProvisioningDraft(issuer: issuer, accountName: "user", secret: SecretBytes(copying: secret),
                          parameters: parameters, source: .manualEntry)
    }

    @Test("Add, read code, update details, and relaunch persistence")
    func addAndRead() async throws {
        let harness = Harness()
        try await harness.repository.load()
        let account = try await harness.repository.add(Self.draft(), options: AddOptions(isFavorite: true, note: "n"))
        #expect(account.lifecycle == .active)
        #expect(await harness.secrets.contains(account.id))

        let codes = await harness.repository.codes(for: [account.id], at: Date(timeIntervalSince1970: 59))
        #expect(codes[account.id] == .code("287082"))

        var edited = account
        edited.issuer = "  Renamed  "
        edited.parameters = .totp(digits: .eight) // must be ignored by updateDetails
        edited.fingerprint = Data([1, 2, 3])       // must be ignored
        let saved = try await harness.repository.updateDetails(edited)
        #expect(saved.issuer == "Renamed")
        #expect(saved.parameters == .totp())
        #expect(saved.fingerprint == account.fingerprint)

        let relaunched = harness.relaunched()
        let report = try await relaunched.load()
        #expect(report == ReconciliationReport())
        let snapshot = await relaunched.snapshot()
        #expect(snapshot.accounts.map(\.issuer) == ["Renamed"])
        #expect(snapshot.accounts.first?.isFavorite == true)
    }

    @Test("Duplicate detection uses secret and parameters, not names")
    func duplicates() async throws {
        let harness = Harness()
        try await harness.repository.load()
        let first = try await harness.repository.add(Self.draft("A"))
        await #expect(throws: RepositoryError.duplicate(existingID: first.id)) {
            try await harness.repository.add(Self.draft("Different name"))
        }
        // Same secret with different digits is a different account.
        _ = try await harness.repository.add(Self.draft("A", parameters: .totp(digits: .eight)))
        // Explicitly allowed duplicate.
        _ = try await harness.repository.add(Self.draft("A"), options: AddOptions(allowDuplicate: true))
        #expect(await harness.repository.snapshot().accounts.count == 3)
        #expect(try await harness.repository.duplicate(of: Self.draft("Z"))?.id == first.id)
    }

    @Test("Metadata never contains secret bytes, Base32, or provisioning URIs")
    func metadataHasNoSecrets() async throws {
        let harness = Harness()
        try await harness.repository.load()
        let sentinel = Array("SENTINEL-SECRET-0123".utf8)
        _ = try await harness.repository.add(Self.draft(secret: sentinel))
        let snapshot = try await harness.metadata.fetchAll()
        let encoded = try JSONEncoder().encode(snapshot.accounts)
        let sentinelBase32 = Base32.encode(bytes: sentinel)
        for needle in [Data(sentinel), Data(sentinelBase32.utf8), Data(sentinel).base64EncodedData(), Data("otpauth".utf8)] {
            #expect(encoded.range(of: needle) == nil)
        }
        #expect(snapshot.accounts.first?.fingerprint.count == 32)
    }

    @Test("Keychain failure during add leaves no metadata behind")
    func interruptedAdd() async throws {
        let harness = Harness()
        try await harness.repository.load()
        await harness.secrets.setFailNextStore(.unavailableWhileLocked)
        await #expect(throws: RepositoryError.secretStore(.unavailableWhileLocked)) {
            try await harness.repository.add(Self.draft())
        }
        #expect(try await harness.metadata.fetchAll().accounts.isEmpty)
        #expect(await harness.repository.snapshot().accounts.isEmpty)
    }

    @Test("Metadata failure before the secret write stores nothing")
    func metadataFailureFirst() async throws {
        let harness = Harness()
        try await harness.repository.load()
        await harness.metadata.setFailNextWrite(MetadataStoreError("disk full"))
        await #expect(throws: RepositoryError.metadataStore("add-intent")) {
            try await harness.repository.add(Self.draft())
        }
        #expect(await harness.secrets.itemCount == 0)
    }

    @Test("Reconciliation resolves pending adds and deletes, flags missing secrets, keeps orphans")
    func reconciliation() async throws {
        let harness = Harness()
        let promotedID = UUID(), discardedID = UUID(), deletingID = UUID(), missingID = UUID(), orphanID = UUID()
        let secret = SecretBytes(copying: [UInt8](repeating: 1, count: 20))
        await harness.secrets.inject(secret, for: promotedID)
        await harness.secrets.inject(secret, for: deletingID)
        await harness.secrets.inject(secret, for: orphanID)
        try await harness.metadata.upsert(accounts: [
            AccountMetadata(id: promotedID, issuer: "P", accountName: "", parameters: .totp(), lifecycle: .pendingAdd),
            AccountMetadata(id: discardedID, issuer: "D", accountName: "", parameters: .totp(), lifecycle: .pendingAdd),
            AccountMetadata(id: deletingID, issuer: "X", accountName: "", parameters: .totp(), lifecycle: .pendingDelete),
            AccountMetadata(id: missingID, issuer: "M", accountName: "", parameters: .totp(), lifecycle: .active),
        ])

        let report = try await harness.repository.load()
        #expect(report.promotedPendingAdds == 1)
        #expect(report.discardedPendingAdds == 1)
        #expect(report.finalizedDeletions == 1)
        #expect(report.missingSecretCount == 1)
        #expect(report.unlinkedSecretCount == 1)
        #expect(!report.deferred)

        let snapshot = await harness.repository.snapshot()
        #expect(Set(snapshot.accounts.map(\.id)) == [promotedID, missingID])
        #expect(snapshot.missingSecretIDs == [missingID])
        #expect(await harness.secrets.contains(orphanID)) // never deleted automatically
        #expect(!(await harness.secrets.contains(deletingID)))
        let stored = try await harness.metadata.fetchAll().accounts
        #expect(Set(stored.map(\.id)) == [promotedID, missingID])
    }

    @Test("A locked Keychain defers reconciliation and changes nothing")
    func lockedKeychainDefers() async throws {
        let harness = Harness()
        let id = UUID()
        try await harness.metadata.upsert(accounts: [
            AccountMetadata(id: id, issuer: "A", accountName: "", parameters: .totp(), lifecycle: .active),
            AccountMetadata(issuer: "B", accountName: "", parameters: .totp(), lifecycle: .pendingDelete),
        ])
        await harness.secrets.setForcedError(.unavailableWhileLocked)
        let report = try await harness.repository.load()
        #expect(report.deferred)
        #expect(report.missingSecretCount == 0)
        #expect(try await harness.metadata.fetchAll().accounts.count == 2)
        let codes = await harness.repository.codes(for: [id], at: Date())
        #expect(codes[id] == .unavailable(.unavailableWhileLocked))
    }

    @Test("Delete is undoable, then final; Keychain failure restores the account")
    func deleteUndo() async throws {
        let harness = Harness()
        try await harness.repository.load()
        let a = try await harness.repository.add(Self.draft("A"))
        let b = try await harness.repository.add(Self.draft("B", secret: [UInt8](repeating: 2, count: 20)))

        try await harness.repository.markForDeletion([a.id])
        #expect(await harness.repository.snapshot().accounts.map(\.id) == [b.id])
        try await harness.repository.undoDeletion([a.id])
        #expect(await harness.repository.snapshot().accounts.count == 2)

        try await harness.repository.markForDeletion([a.id, b.id])
        await harness.secrets.setFailNextRemove(.unavailableWhileLocked)
        let report = await harness.repository.finalizeDeletion([a.id, b.id])
        #expect(report.deleted.count == 1)
        #expect(report.restored.count == 1)
        #expect(report.firstError == .unavailableWhileLocked)
        let remaining = await harness.repository.snapshot().accounts
        #expect(remaining.count == 1)
        #expect(await harness.secrets.itemCount == 1)
        #expect(try await harness.metadata.fetchAll().accounts.count == 1)
    }

    @Test("Pending deletion left by a crash is completed on next launch")
    func pendingDeleteAcrossLaunch() async throws {
        let harness = Harness()
        try await harness.repository.load()
        let a = try await harness.repository.add(Self.draft())
        try await harness.repository.markForDeletion([a.id])
        let relaunched = harness.relaunched()
        let report = try await relaunched.load()
        #expect(report.finalizedDeletions == 1)
        #expect(await harness.secrets.itemCount == 0)
    }

    @Test("HOTP advances exactly once per explicit action and survives relaunch")
    func hotpAdvance() async throws {
        let harness = Harness()
        try await harness.repository.load()
        let account = try await harness.repository.add(Self.draft(parameters: .hotp(counter: 0)))

        // Viewing codes never advances the counter.
        _ = await harness.repository.codes(for: [account.id], at: Date())
        _ = await harness.repository.codes(for: [account.id], at: Date())
        #expect(await harness.repository.snapshot().accounts.first?.parameters.counter == 0)

        let first = try await harness.repository.generateNextHOTP(account.id)
        #expect(first.code == "755224")
        #expect(first.usedCounter == 0)
        let second = try await harness.repository.generateNextHOTP(account.id)
        #expect(second.code == "287082")
        #expect(second.usedCounter == 1)

        let relaunched = harness.relaunched()
        try await relaunched.load()
        #expect(await relaunched.snapshot().accounts.first?.parameters.counter == 2)
        #expect(try await relaunched.generateNextHOTP(account.id).code == "359152")

        // Guarded counter editor for resynchronisation.
        try await relaunched.setCounter(account.id, to: 9)
        #expect(try await relaunched.generateNextHOTP(account.id).code == "520489")
    }

    @Test("HOTP counter is not advanced when persisting fails")
    func hotpPersistFailure() async throws {
        let harness = Harness()
        try await harness.repository.load()
        let account = try await harness.repository.add(Self.draft(parameters: .hotp(counter: 3)))
        await harness.metadata.setFailNextWrite(MetadataStoreError("io"))
        await #expect(throws: RepositoryError.self) { try await harness.repository.generateNextHOTP(account.id) }
        #expect(await harness.repository.snapshot().accounts.first?.parameters.counter == 3)
        await #expect(throws: RepositoryError.wrongType) {
            let totp = try await harness.repository.add(Self.draft("T", secret: [UInt8](repeating: 5, count: 20)))
            _ = try await harness.repository.generateNextHOTP(totp.id)
        }
    }

    @Test("Purging on lock clears cached secrets")
    func purge() async throws {
        let harness = Harness()
        try await harness.repository.load()
        let account = try await harness.repository.add(Self.draft())
        _ = await harness.repository.codes(for: [account.id], at: Date())
        #expect(await harness.repository.cachedSecretCount == 1)
        await harness.repository.purgeSecretCache()
        #expect(await harness.repository.cachedSecretCount == 0)
        let reads = await harness.secrets.readCount
        _ = await harness.repository.codes(for: [account.id], at: Date())
        #expect(await harness.secrets.readCount == reads + 1)
    }

    @Test("Locked repository refuses codes and never caches secrets")
    func lockedRepository() async throws {
        let harness = Harness()
        try await harness.repository.load()
        let account = try await harness.repository.add(Self.draft())
        _ = await harness.repository.codes(for: [account.id], at: Date())
        await harness.repository.setLocked(true)
        #expect(await harness.repository.cachedSecretCount == 0)
        #expect(await harness.repository.codes(for: [account.id], at: Date()).isEmpty)
        #expect(await harness.repository.cachedSecretCount == 0)
        await harness.repository.setLocked(false)
        #expect(await harness.repository.codes(for: [account.id], at: Date(timeIntervalSince1970: 59))[account.id] == .code("287082"))
    }

    @Test("Import summary counts added, duplicates, invalid, and failures; groups are created by name")
    func importSummary() async throws {
        let harness = Harness()
        try await harness.repository.load()
        _ = try await harness.repository.add(Self.draft("Existing"))
        var invalid = Self.draft("Bad", secret: [UInt8](repeating: 3, count: 20))
        invalid.parameters.period = 5
        let entries = [
            BackupEntry(draft: Self.draft("Dup")),                                                    // duplicate of existing
            BackupEntry(draft: Self.draft("New", secret: [UInt8](repeating: 4, count: 20)), groupName: "Work"),
            BackupEntry(draft: Self.draft("New again", secret: [UInt8](repeating: 4, count: 20))),     // duplicate within import
            BackupEntry(draft: invalid),
            BackupEntry(draft: Self.draft("Fav", secret: [UInt8](repeating: 6, count: 20)), groupName: "work", isFavorite: true),
        ]
        let summary = await harness.repository.importEntries(entries)
        #expect(summary.added == 2)
        #expect(summary.skippedDuplicates == 2)
        #expect(summary.invalid == 1)
        #expect(summary.failed == 0)
        let snapshot = await harness.repository.snapshot()
        #expect(snapshot.groups.map(\.name) == ["Work"])
        #expect(snapshot.accounts.filter { $0.groupID == snapshot.groups.first?.id }.count == 2)
    }

    @Test("Backup entries round-trip through the archive and merge without duplicates")
    func backupMerge() async throws {
        let source = Harness()
        try await source.repository.load()
        _ = try await source.repository.add(Self.draft("One"))
        _ = try await source.repository.add(Self.draft("Two", secret: [UInt8](repeating: 8, count: 20)))
        let password = SecretBytes(copying: Array("a long backup password".utf8))
        let data = try BackupArchive.seal(
            try await source.repository.backupEntries(), password: password,
            iterations: PasswordKDF.minimumIterations, creatorVersion: "test"
        )

        let destination = Harness()
        try await destination.repository.load()
        _ = try await destination.repository.add(Self.draft("One already here"))
        let contents = try BackupArchive.open(data, password: password)
        let summary = await destination.repository.importEntries(contents.entries)
        #expect(summary.added == 1)
        #expect(summary.skippedDuplicates == 1)
    }

    @Test("Reordering and groups")
    func reorderAndGroups() async throws {
        let harness = Harness()
        try await harness.repository.load()
        let a = try await harness.repository.add(Self.draft("A", secret: [UInt8](repeating: 1, count: 20)))
        let b = try await harness.repository.add(Self.draft("B", secret: [UInt8](repeating: 2, count: 20)))
        let c = try await harness.repository.add(Self.draft("C", secret: [UInt8](repeating: 3, count: 20)))
        try await harness.repository.reorder([c.id, a.id, b.id])
        #expect(await harness.repository.snapshot().accounts.map(\.issuer) == ["C", "A", "B"])

        let group = try await harness.repository.createGroup(named: "  Personal ")
        #expect(group.name == "Personal")
        try await harness.repository.move([a.id, b.id], toGroup: group.id)
        try await harness.repository.setFavorite([c.id], true)
        try await harness.repository.deleteGroup(group.id)
        let snapshot = await harness.repository.snapshot()
        #expect(snapshot.groups.isEmpty)
        #expect(snapshot.accounts.allSatisfy { $0.groupID == nil })
        #expect(snapshot.accounts.count == 3) // deleting a group never deletes accounts
        #expect(snapshot.accounts.first { $0.id == c.id }?.isFavorite == true)
    }

    @Test("Changing OTP parameters recomputes the fingerprint")
    func parameterChange() async throws {
        let harness = Harness()
        try await harness.repository.load()
        let account = try await harness.repository.add(Self.draft())
        let updated = try await harness.repository.updateParameters(account.id, to: .totp(digits: .eight))
        #expect(updated.fingerprint != account.fingerprint)
        await #expect(throws: RepositoryError.invalidParameters) {
            try await harness.repository.updateParameters(account.id, to: .totp(period: 1))
        }
        // The original parameters are no longer a duplicate; the new ones are.
        #expect(try await harness.repository.duplicate(of: Self.draft()) == nil)
        #expect(try await harness.repository.duplicate(of: Self.draft(parameters: .totp(digits: .eight)))?.id == account.id)
    }

    @Test("Synced accounts keep their identity, update in place and delete without Undo")
    func syncedAccounts() async throws {
        let source = Harness()
        try await source.repository.load()
        let original = try await source.repository.add(Self.draft("Synced"))
        let secret = try await source.repository.secretForSync(original.id)

        let target = Harness()
        try await target.repository.load()
        let group = AccountGroup(name: "Work")
        try await target.repository.applySyncedGroup(id: group.id, name: group.name, sortOrder: 1)
        var synced = SyncedAccount(original)
        synced.groupID = group.id
        try await target.repository.applySynced(synced, id: original.id, secret: secret)
        var copy = try #require(await target.repository.snapshot().accounts.first)
        #expect(copy.id == original.id)
        #expect(copy.groupID == group.id)
        let codes = await target.repository.codes(for: [copy.id], at: Date(timeIntervalSince1970: 59))
        #expect(codes[copy.id] == .code("287082"))

        synced.issuer = "Renamed"
        synced.modifiedAt = Date(timeIntervalSince1970: 1_000)
        try await target.repository.applySynced(synced, id: original.id, secret: secret)
        copy = try #require(await target.repository.snapshot().accounts.first)
        #expect(copy.issuer == "Renamed")
        #expect(copy.modifiedAt == synced.modifiedAt)
        #expect(await target.repository.snapshot().accounts.count == 1)

        try await target.repository.removeSynced(original.id)
        #expect(await target.repository.snapshot().accounts.isEmpty)
        #expect(!(await target.secrets.contains(original.id)))
    }

    @Test("Simultaneous HOTP requests never hand out the same counter twice")
    func concurrentHOTP() async throws {
        for _ in 0..<50 {
            let harness = Harness()
            try await harness.repository.load()
            let account = try await harness.repository.add(Self.draft(parameters: .hotp(counter: 0)))
            // A fresh repository has no cached secret, so every request first waits for the store.
            let repository = harness.relaunched()
            try await repository.load()
            let used = try await withThrowingTaskGroup(of: UInt64.self) { group in
                for _ in 0..<50 {
                    group.addTask { try await repository.generateNextHOTP(account.id).usedCounter }
                }
                return try await group.reduce(into: [UInt64]()) { $0.append($1) }
            }
            #expect(used.sorted() == Array(0..<50))
            #expect(await repository.snapshot().accounts.first?.parameters.counter == 50)
        }
    }

    @Test("A rename made while OTP settings are being saved is kept")
    func editDuringParameterChange() async throws {
        for _ in 0..<100 {
            let harness = Harness()
            try await harness.repository.load()
            let account = try await harness.repository.add(Self.draft("Old name"))
            let repository = harness.relaunched()
            try await repository.load()
            var renamed = account
            renamed.issuer = "New name"
            async let parameters = repository.updateParameters(account.id, to: .totp(digits: .eight))
            async let details = repository.updateDetails(renamed)
            _ = try await (parameters, details)
            let saved = await repository.snapshot().accounts.first
            #expect(saved?.issuer == "New name")
            #expect(saved?.parameters == .totp(digits: .eight))
        }
    }
}
