import Foundation
import MacAuthCore
import SwiftData

/// SwiftData schema for non-secret metadata. Secrets are never stored here.
enum MacAuthSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    static var models: [any PersistentModel.Type] { [AccountRecord.self, GroupRecord.self] }

    @Model
    final class AccountRecord {
        @Attribute(.unique) var id: UUID
        var issuer: String
        var accountName: String
        var typeRaw: String
        var algorithmRaw: String
        var digits: Int
        var period: Int
        /// Stored as a string: SwiftData's integer columns are signed 64-bit,
        /// and the HOTP counter is an unsigned 64-bit value.
        var counterText: String
        var groupID: UUID?
        var isFavorite: Bool
        var note: String
        var sortOrder: Double
        var createdAt: Date
        var modifiedAt: Date
        var lastUsedAt: Date?
        var paletteIndex: Int
        var customIconFileName: String?
        /// Keyed HMAC for duplicate detection (see SecretFingerprint). Not the secret.
        var fingerprint: Data
        var lifecycleRaw: String

        init(_ account: AccountMetadata) {
            id = account.id
            issuer = account.issuer
            accountName = account.accountName
            typeRaw = account.parameters.type.rawValue
            algorithmRaw = account.parameters.algorithm.rawValue
            digits = account.parameters.digits.rawValue
            period = account.parameters.period
            counterText = String(account.parameters.counter)
            groupID = account.groupID
            isFavorite = account.isFavorite
            note = account.note
            sortOrder = account.sortOrder
            createdAt = account.createdAt
            modifiedAt = account.modifiedAt
            lastUsedAt = account.lastUsedAt
            paletteIndex = account.style.paletteIndex
            customIconFileName = account.style.customIconFileName
            fingerprint = account.fingerprint
            lifecycleRaw = account.lifecycle.rawValue
        }

        func update(from account: AccountMetadata) {
            issuer = account.issuer
            accountName = account.accountName
            typeRaw = account.parameters.type.rawValue
            algorithmRaw = account.parameters.algorithm.rawValue
            digits = account.parameters.digits.rawValue
            period = account.parameters.period
            counterText = String(account.parameters.counter)
            groupID = account.groupID
            isFavorite = account.isFavorite
            note = account.note
            sortOrder = account.sortOrder
            createdAt = account.createdAt
            modifiedAt = account.modifiedAt
            lastUsedAt = account.lastUsedAt
            paletteIndex = account.style.paletteIndex
            customIconFileName = account.style.customIconFileName
            fingerprint = account.fingerprint
            lifecycleRaw = account.lifecycle.rawValue
        }

        /// Returns nil for rows with unrecognised values rather than guessing.
        var value: AccountMetadata? {
            guard let type = OTPType(rawValue: typeRaw),
                  let algorithm = OTPAlgorithm(rawValue: algorithmRaw),
                  let digits = OTPDigits(rawValue: digits),
                  let counter = UInt64(counterText),
                  let lifecycle = AccountMetadata.Lifecycle(rawValue: lifecycleRaw) else {
                return nil
            }
            return AccountMetadata(
                id: id,
                issuer: issuer,
                accountName: accountName,
                parameters: OTPParameters(type: type, algorithm: algorithm, digits: digits, period: period, counter: counter),
                groupID: groupID,
                isFavorite: isFavorite,
                note: note,
                sortOrder: sortOrder,
                createdAt: createdAt,
                modifiedAt: modifiedAt,
                lastUsedAt: lastUsedAt,
                style: AccountStyle(paletteIndex: paletteIndex, customIconFileName: customIconFileName),
                fingerprint: fingerprint,
                lifecycle: lifecycle
            )
        }
    }

    @Model
    final class GroupRecord {
        @Attribute(.unique) var id: UUID
        var name: String
        var sortOrder: Double

        init(_ group: AccountGroup) {
            id = group.id
            name = group.name
            sortOrder = group.sortOrder
        }

        var value: AccountGroup { AccountGroup(id: id, name: name, sortOrder: sortOrder) }
    }
}

enum MacAuthMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [MacAuthSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

typealias AccountRecord = MacAuthSchemaV1.AccountRecord
typealias GroupRecord = MacAuthSchemaV1.GroupRecord

enum MetadataContainerFactory {
    static let schemaVersion = 1

    static func makeContainer(inMemory: Bool) throws -> ModelContainer {
        let schema = Schema(versionedSchema: MacAuthSchemaV1.self)
        let configuration = ModelConfiguration(
            "MacAuth",
            schema: schema,
            isStoredInMemoryOnly: inMemory,
            allowsSave: true,
            groupContainer: .none,
            cloudKitDatabase: .none // local-only: never synced
        )
        return try ModelContainer(for: schema, migrationPlan: MacAuthMigrationPlan.self, configurations: [configuration])
    }
}
