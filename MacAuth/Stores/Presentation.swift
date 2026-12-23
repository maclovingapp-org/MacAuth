import Foundation
import MacAuthCore

/// A parsed account awaiting explicit confirmation. Holds the secret only in
/// `SecretBytes`; dropped on cancel, save, or lock.
struct PendingAccount: Identifiable {
    let id = UUID()
    var draft: ProvisioningDraft
    var duplicate: AccountMetadata?
}

struct BatchReview: Identifiable {
    struct Item: Identifiable {
        var id: UUID { draft.id }
        var draft: ProvisioningDraft
        var duplicate: AccountMetadata?
        var isSelected: Bool
    }

    let id = UUID()
    var title: String
    var items: [Item]
    var batch: MigrationBatchInfo?
    var skippedUnsupported: Int
    var skippedDuplicateInCode: Int
    /// Files from a multi-file import that had no authenticator code.
    var note: String? = nil
}

/// One file read during a multi-file import. `payloads` is nil when the file
/// couldn't be opened.
struct ScannedFile {
    var name: String
    var payloads: [String]?
}

struct ImportReport: Identifiable {
    let id = UUID()
    var title: String
    var summary: ImportSummary
    var note: String?
}

struct MessageSheet: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var message: String
    var systemImage: String
    var offersAlternatives: Bool
}

/// Sheets a main window can present. Each presentation targets one window so
/// a flow started in one window never appears in another.
enum WindowSheet: Identifiable {
    case scanEducation
    case captureRecovery
    case confirmSingle(PendingAccount)
    case confirmBatch(BatchReview)
    case manualEntry
    case importReport(ImportReport)
    case message(MessageSheet)
    case exportBackup
    case restoreBackup(URL)
    case editParameters(UUID)
    case diagnostics

    var id: String {
        switch self {
        case .scanEducation: "scanEducation"
        case .captureRecovery: "captureRecovery"
        case let .confirmSingle(pending): "confirm-\(pending.id)"
        case let .confirmBatch(review): "batch-\(review.id)"
        case .manualEntry: "manualEntry"
        case let .importReport(report): "import-\(report.id)"
        case let .message(message): "message-\(message.id)"
        case .exportBackup: "exportBackup"
        case let .restoreBackup(url): "restore-\(url.lastPathComponent.hashValue)"
        case let .editParameters(id): "parameters-\(id)"
        case .diagnostics: "diagnostics"
        }
    }

    /// Sheets that hold secret material and must close when MacAuth locks.
    var holdsSensitiveState: Bool {
        switch self {
        case .confirmSingle, .confirmBatch, .manualEntry, .exportBackup, .restoreBackup, .editParameters: true
        case .scanEducation, .captureRecovery, .importReport, .message, .diagnostics: false
        }
    }
}

struct WindowPresentation: Identifiable {
    let id = UUID()
    var windowID: UUID?
    var sheet: WindowSheet
}

/// A setup key revealed after device-owner authentication; concealed
/// automatically after `lifetime` or on lock.
struct RevealedSecret: Equatable {
    static let lifetime: Duration = .seconds(30)
    var accountID: UUID
    var groupedKey: String
}
