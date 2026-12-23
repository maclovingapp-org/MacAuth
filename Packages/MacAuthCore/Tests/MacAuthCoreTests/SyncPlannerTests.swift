import Foundation
import Testing
@testable import MacAuthCore

@Suite("iCloud sync planning")
struct SyncPlannerTests {
    private let a = Data([1]), b = Data([2]), c = Data([3])
    private let early = Date(timeIntervalSince1970: 100), late = Date(timeIntervalSince1970: 200)

    private func local(_ digest: Data, _ date: Date? = nil) -> SyncPlanner.Local {
        .init(digest: digest, modifiedAt: date ?? early)
    }

    private func remote(_ digest: Data?, _ date: Date? = nil, deleted: Bool = false) -> SyncPlanner.Remote {
        .init(digest: digest, modifiedAt: date ?? early, deleted: deleted)
    }

    @Test("New on this Mac uploads; new in iCloud is added here")
    func newItems() {
        #expect(SyncPlanner.action(local: local(a), remote: nil, known: nil) == .push)
        #expect(SyncPlanner.action(local: nil, remote: remote(a), known: nil) == .applyRemote)
    }

    @Test("Deleted here records a deletion; deleted elsewhere deletes here")
    func deletions() {
        #expect(SyncPlanner.action(local: nil, remote: remote(a), known: a) == .pushDeletion)
        #expect(SyncPlanner.action(local: local(a), remote: remote(nil, deleted: true), known: a) == .deleteLocal)
        #expect(SyncPlanner.action(local: nil, remote: remote(nil, deleted: true), known: a) == .none)
    }

    @Test("An edit here brings back an account deleted on another Mac")
    func editBeatsDeletion() {
        #expect(SyncPlanner.action(local: local(b), remote: remote(nil, deleted: true), known: a) == .push)
    }

    @Test("The side that changed wins; when both changed, the newer edit wins")
    func edits() {
        #expect(SyncPlanner.action(local: local(a), remote: remote(a), known: nil) == .none)
        #expect(SyncPlanner.action(local: local(b), remote: remote(a), known: a) == .push)
        #expect(SyncPlanner.action(local: local(a), remote: remote(b), known: a) == .applyRemote)
        #expect(SyncPlanner.action(local: local(b, late), remote: remote(c, early), known: a) == .push)
        #expect(SyncPlanner.action(local: local(b, early), remote: remote(c, late), known: a) == .applyRemote)
    }

    @Test("A record missing from iCloud is uploaded again")
    func missingRemote() {
        #expect(SyncPlanner.action(local: local(a), remote: nil, known: a) == .push)
    }

    @Test("Digests ignore edit times but see every synced field")
    func digests() {
        let account = AccountMetadata(issuer: "Example", accountName: "me", parameters: .totp())
        var synced = SyncedAccount(account)
        let before = synced.contentDigest
        synced.modifiedAt = Date(timeIntervalSince1970: 5)
        #expect(synced.contentDigest == before)
        synced.isFavorite.toggle()
        #expect(synced.contentDigest != before)
        synced.isFavorite.toggle()
        synced.sortOrder += 1
        #expect(synced.contentDigest != before)
    }
}
