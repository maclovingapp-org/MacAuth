import Foundation

/// Precomputed, folded search text for each account. Built once per snapshot
/// change so typing never re-folds hundreds of strings. Indexes only issuer,
/// account name, group name, and note — never secrets or codes.
public struct AccountSearchIndex: Sendable {
    private var entries: [UUID: String] = [:]

    public init(accounts: [AccountMetadata], groups: [AccountGroup]) {
        let groupNames = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0.name) })
        for account in accounts {
            let fields = [
                account.issuer,
                account.accountName,
                account.groupID.flatMap { groupNames[$0] } ?? "",
                account.note,
            ]
            entries[account.id] = Self.fold(fields.joined(separator: "\u{1F}"))
        }
    }

    public static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Every whitespace-separated query token must appear somewhere.
    public func matches(_ id: UUID, query: String) -> Bool {
        let tokens = Self.fold(query).split(whereSeparator: \.isWhitespace)
        guard !tokens.isEmpty else { return true }
        guard let haystack = entries[id] else { return false }
        return tokens.allSatisfy { haystack.contains($0) }
    }

    public func filter(_ accounts: [AccountMetadata], query: String) -> [AccountMetadata] {
        let tokens = Self.fold(query).split(whereSeparator: \.isWhitespace)
        guard !tokens.isEmpty else { return accounts }
        return accounts.filter { account in
            guard let haystack = entries[account.id] else { return false }
            return tokens.allSatisfy { haystack.contains($0) }
        }
    }
}

/// Sidebar destinations.
public enum SidebarSelection: Hashable, Sendable, Codable {
    case all
    case favorites
    case recentlyAdded
    case group(UUID)

    /// Accounts added within this window appear under Recently Added.
    public static let recentWindow: TimeInterval = 14 * 24 * 60 * 60

    public func includes(_ account: AccountMetadata, now: Date) -> Bool {
        switch self {
        case .all: true
        case .favorites: account.isFavorite
        case .recentlyAdded: now.timeIntervalSince(account.createdAt) <= Self.recentWindow
        case let .group(id): account.groupID == id
        }
    }

    /// Whether manual drag reordering is meaningful for this list.
    public var supportsReordering: Bool {
        switch self {
        case .all, .favorites, .group: true
        case .recentlyAdded: false
        }
    }
}
