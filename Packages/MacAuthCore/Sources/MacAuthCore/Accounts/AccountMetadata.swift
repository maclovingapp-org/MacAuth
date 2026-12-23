import Foundation

/// Non-secret account description persisted in the metadata store.
///
/// Invariant: nothing in this type is secret. The OTP seed lives only in the
/// Keychain, keyed by `id`. `fingerprint` is a keyed HMAC used for duplicate
/// detection; without the separate Keychain-held key it reveals nothing.
public struct AccountMetadata: Sendable, Codable, Hashable, Identifiable {
    public enum Lifecycle: String, Sendable, Codable, Hashable {
        /// Metadata written, secret write not yet confirmed.
        case pendingAdd
        case active
        /// Hidden from the UI while Undo is available; removed on finalisation.
        case pendingDelete
    }

    public let id: UUID
    public var issuer: String
    public var accountName: String
    public var parameters: OTPParameters
    public var groupID: UUID?
    public var isFavorite: Bool
    public var note: String
    public var sortOrder: Double
    public var createdAt: Date
    public var modifiedAt: Date
    public var lastUsedAt: Date?
    public var style: AccountStyle
    public var fingerprint: Data
    public var lifecycle: Lifecycle

    public init(
        id: UUID = UUID(),
        issuer: String,
        accountName: String,
        parameters: OTPParameters,
        groupID: UUID? = nil,
        isFavorite: Bool = false,
        note: String = "",
        sortOrder: Double = 0,
        createdAt: Date = Date(),
        modifiedAt: Date? = nil,
        lastUsedAt: Date? = nil,
        style: AccountStyle? = nil,
        fingerprint: Data = Data(),
        lifecycle: Lifecycle = .active
    ) {
        self.id = id
        self.issuer = issuer
        self.accountName = accountName
        self.parameters = parameters
        self.groupID = groupID
        self.isFavorite = isFavorite
        self.note = note
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt ?? createdAt
        self.lastUsedAt = lastUsedAt
        self.style = style ?? AccountStyle.deterministic(for: issuer.isEmpty ? accountName : issuer)
        self.fingerprint = fingerprint
        self.lifecycle = lifecycle
    }

    /// Primary line for lists: issuer if known, otherwise the account name.
    public var displayIssuer: String {
        if !issuer.isEmpty { return issuer }
        if !accountName.isEmpty { return accountName }
        return "Unnamed account"
    }

    /// Secondary line: the account name when an issuer is shown above it.
    public var displayAccount: String {
        issuer.isEmpty ? "" : accountName
    }
}

/// Local, privacy-preserving visual identity for an account. No favicons are
/// fetched; marks are deterministic monograms or a user-chosen local image.
public struct AccountStyle: Sendable, Codable, Hashable {
    public static let paletteCount = 12

    /// Index into the app's restrained gradient palette.
    public var paletteIndex: Int
    /// File name of a user-supplied icon copied into the app container.
    public var customIconFileName: String?

    public init(paletteIndex: Int, customIconFileName: String? = nil) {
        self.paletteIndex = paletteIndex
        self.customIconFileName = customIconFileName
    }

    /// Stable across launches and machines (FNV-1a over the lowercased name),
    /// unlike `String.hashValue`, which is randomly seeded per process.
    public static func deterministic(for name: String) -> AccountStyle {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in name.lowercased().utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return AccountStyle(paletteIndex: Int(hash % UInt64(paletteCount)))
    }

    /// One or two uppercase letters for the issuer mark.
    public static func monogram(for name: String) -> String {
        let words = name
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .filter { !$0.isEmpty }
        guard let first = words.first?.first else { return "?" }
        if words.count > 1, let second = words[1].first {
            return String([first, second]).uppercased()
        }
        return String(first).uppercased()
    }
}

public struct AccountGroup: Sendable, Codable, Hashable, Identifiable {
    public let id: UUID
    public var name: String
    public var sortOrder: Double

    public init(id: UUID = UUID(), name: String, sortOrder: Double = 0) {
        self.id = id
        self.name = name
        self.sortOrder = sortOrder
    }
}
