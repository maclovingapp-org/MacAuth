import Foundation

// MARK: - Secret storage seam

public enum SecretStoreError: Error, Sendable, Equatable {
    case notFound
    case alreadyExists
    /// The Keychain is locked or requires user interaction that isn't allowed now.
    case unavailableWhileLocked
    case userCanceled
    /// The app's signature lacks the entitlement needed for this Keychain.
    case missingEntitlement
    case failure(status: Int32)

    /// Transient errors must never cause data to be deleted or marked missing.
    public var isTransient: Bool {
        switch self {
        case .notFound, .alreadyExists: false
        case .unavailableWhileLocked, .userCanceled, .missingEntitlement, .failure: true
        }
    }

    public var message: String {
        switch self {
        case .notFound:
            "The secret for this account is missing from the Keychain."
        case .alreadyExists:
            "A Keychain item for this account already exists."
        case .unavailableWhileLocked:
            "The Keychain is locked. Unlock your Mac and try again. Your accounts are safe."
        case .userCanceled:
            "Keychain access was canceled. Nothing was changed."
        case .missingEntitlement:
            "This build of MacAuth isn’t signed in a way that allows Keychain access. Your existing data was not changed."
        case let .failure(status):
            "The Keychain reported an unexpected problem (code \(status)). Your existing accounts were not changed."
        }
    }
}

/// Where OTP secrets live. Production: one Keychain generic-password item per
/// account. Tests and UI-test mode: an in-memory actor.
public protocol SecretStore: Sendable {
    func store(_ secret: SecretBytes, for id: UUID) async throws(SecretStoreError)
    func secret(for id: UUID) async throws(SecretStoreError) -> SecretBytes
    func removeSecret(for id: UUID) async throws(SecretStoreError)
    /// Identifiers of all account items, without reading their data.
    func storedIdentifiers() async throws(SecretStoreError) -> Set<UUID>
    /// Loads (or creates on first use) the key used for duplicate fingerprints.
    func fingerprintKey() async throws(SecretStoreError) -> SecretBytes
}

// MARK: - Metadata seam

public struct MetadataSnapshot: Sendable, Equatable {
    public var accounts: [AccountMetadata]
    public var groups: [AccountGroup]

    public init(accounts: [AccountMetadata] = [], groups: [AccountGroup] = []) {
        self.accounts = accounts
        self.groups = groups
    }
}

public struct MetadataStoreError: Error, Sendable, Equatable {
    public var reason: String
    public init(_ reason: String) { self.reason = reason }
}

/// Where non-secret metadata lives. Production: SwiftData in the app container.
public protocol MetadataStore: Sendable {
    func fetchAll() async throws -> MetadataSnapshot
    func upsert(accounts: [AccountMetadata]) async throws
    func deleteAccounts(ids: Set<UUID>) async throws
    func upsert(groups: [AccountGroup]) async throws
    func deleteGroups(ids: Set<UUID>) async throws
}
