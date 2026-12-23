import CryptoKit
import Foundation

/// The parts of an account that sync between Macs. Usage times and the
/// fingerprint stay on each Mac (the fingerprint key never leaves it).
public struct SyncedAccount: Codable, Sendable, Equatable {
    public var issuer: String
    public var accountName: String
    public var parameters: OTPParameters
    public var groupID: UUID?
    public var isFavorite: Bool
    public var note: String
    public var sortOrder: Double
    public var createdAt: Date
    public var modifiedAt: Date

    public init(_ account: AccountMetadata) {
        issuer = account.issuer
        accountName = account.accountName
        parameters = account.parameters
        groupID = account.groupID
        isFavorite = account.isFavorite
        note = account.note
        sortOrder = account.sortOrder
        createdAt = account.createdAt
        modifiedAt = account.modifiedAt
    }

    /// A digest of everything that syncs except `modifiedAt`, used to tell
    /// whether this Mac or iCloud changed since they last agreed.
    public var contentDigest: Data {
        var copy = self
        copy.modifiedAt = .distantPast
        return SyncDigest.of(copy)
    }
}

/// One account in iCloud Keychain. `secret` is present unless `deleted`.
public struct SyncAccountRecord: Codable, Sendable {
    public static let currentVersion = 1
    public var version = SyncAccountRecord.currentVersion
    public var id: UUID
    public var deleted: Bool
    public var account: SyncedAccount?
    public var secret: Data?
    public var updatedAt: Date

    public init(id: UUID, account: SyncedAccount, secret: Data, updatedAt: Date = Date()) {
        self.id = id
        deleted = false
        self.account = account
        self.secret = secret
        self.updatedAt = updatedAt
    }

    public init(deletedID id: UUID, at date: Date = Date()) {
        self.id = id
        deleted = true
        account = nil
        secret = nil
        updatedAt = date
    }
}

/// One group in iCloud Keychain.
public struct SyncGroupRecord: Codable, Sendable, Equatable {
    public var version = 1
    public var id: UUID
    public var deleted: Bool
    public var name: String
    public var sortOrder: Double
    public var updatedAt: Date

    public init(_ group: AccountGroup, updatedAt: Date = Date()) {
        id = group.id
        deleted = false
        name = group.name
        sortOrder = group.sortOrder
        self.updatedAt = updatedAt
    }

    public init(deletedID id: UUID, at date: Date = Date()) {
        self.id = id
        deleted = true
        name = ""
        sortOrder = 0
        updatedAt = date
    }

    public static func digest(name: String, sortOrder: Double) -> Data {
        SyncDigest.of(["name": name, "order": String(sortOrder)])
    }

    public var contentDigest: Data { Self.digest(name: name, sortOrder: sortOrder) }
}

public enum SyncDigest {
    public static func of<T: Encodable>(_ value: T) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = (try? encoder.encode(value)) ?? Data()
        return Data(SHA256.hash(data: data))
    }
}

/// What to do with one account or group.
public enum SyncAction: Equatable, Sendable {
    /// Upload this Mac's version.
    case push
    /// This Mac deleted it: record the deletion in iCloud.
    case pushDeletion
    /// Another Mac changed or added it: apply iCloud's version here.
    case applyRemote
    /// Another Mac deleted it: delete it here too.
    case deleteLocal
    /// Already in agreement.
    case none
}

/// Decides, for each item, whether this Mac or iCloud has the newer version.
///
/// It compares three things per item: this Mac's current content, iCloud's
/// content, and the content both last agreed on (`known`). An item one side
/// changed since then follows that side. When both changed, the newer edit
/// wins. A deletion on another Mac is followed only if this Mac hasn't edited
/// the item since; an edit here brings it back. An item iCloud has never seen
/// is uploaded, and one this Mac has never seen is added.
public enum SyncPlanner {
    public struct Local: Equatable, Sendable {
        public var digest: Data
        public var modifiedAt: Date
        public init(digest: Data, modifiedAt: Date) {
            self.digest = digest
            self.modifiedAt = modifiedAt
        }
    }

    public struct Remote: Equatable, Sendable {
        public var digest: Data?
        public var modifiedAt: Date
        public var deleted: Bool
        public init(digest: Data?, modifiedAt: Date, deleted: Bool) {
            self.digest = digest
            self.modifiedAt = modifiedAt
            self.deleted = deleted
        }
    }

    public static func plan(local: [UUID: Local], remote: [UUID: Remote], known: [UUID: Data]) -> [UUID: SyncAction] {
        var actions: [UUID: SyncAction] = [:]
        for id in Set(local.keys).union(remote.keys).union(known.keys) {
            actions[id] = action(local: local[id], remote: remote[id], known: known[id])
        }
        return actions
    }

    public static func action(local: Local?, remote: Remote?, known: Data?) -> SyncAction {
        switch (local, remote) {
        case (nil, nil):
            return .none
        case (.some, nil):
            return .push
        case let (nil, .some(remote)):
            if remote.deleted { return .none }
            return known == nil ? .applyRemote : .pushDeletion
        case let (.some(local), .some(remote)):
            if remote.deleted {
                // Follow the deletion unless this Mac edited the item since they agreed.
                if let known, local.digest == known { return .deleteLocal }
                return .push
            }
            guard let remoteDigest = remote.digest else { return .push }
            if remoteDigest == local.digest { return .none }
            let localChanged = known.map { local.digest != $0 } ?? true
            let remoteChanged = known.map { remoteDigest != $0 } ?? true
            switch (localChanged, remoteChanged) {
            case (true, false): return .push
            case (false, true): return .applyRemote
            default: return local.modifiedAt >= remote.modifiedAt ? .push : .applyRemote
            }
        }
    }
}
