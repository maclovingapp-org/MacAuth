import Foundation

/// Redacted error categories. These are the only facts recorded about failures:
/// no names, secrets, codes, URIs, images, or file paths.
public enum DiagnosticCategory: String, Sendable, Codable, CaseIterable {
    case keychainRead
    case keychainWrite
    case keychainDelete
    case keychainLocked
    case metadataWrite
    case reconciliation
    case captureDenied
    case captureCancelled
    case captureFailed
    case qrNotFound
    case qrUnrelated
    case provisioningInvalid
    case duplicateSkipped
    case importPartial
    case backupFailed
    case restoreFailed
    case authenticationFailed
    case updateCheckFailed
    case clockJump
}

public struct DiagnosticEvent: Sendable, Codable, Equatable {
    public var category: DiagnosticCategory
    /// Numeric status only (e.g. an OSStatus); never a message string.
    public var code: Int32?
    public var date: Date

    public init(category: DiagnosticCategory, code: Int32? = nil, date: Date = Date()) {
        self.category = category
        self.code = code
        self.date = date
    }
}

/// A bounded in-memory ring buffer of recent diagnostic events.
public struct DiagnosticRing: Sendable {
    public static let capacity = 50
    public private(set) var events: [DiagnosticEvent] = []

    public init() {}

    public mutating func record(_ event: DiagnosticEvent) {
        events.append(event)
        if events.count > Self.capacity { events.removeFirst(events.count - Self.capacity) }
    }
}

/// Everything shown in (and exported from) the diagnostics view. Built only
/// from non-sensitive facts; see `render()`.
public struct DiagnosticsReport: Sendable, Equatable {
    public var appVersion: String
    public var buildNumber: String
    public var osVersion: String
    public var architecture: String
    public var captureAuthorization: CaptureAuthorization
    public var privacyLockEnabled: Bool
    public var keychainMode: String
    public var schemaVersion: Int
    public var accountCount: Int
    public var hotpCount: Int
    public var groupCount: Int
    public var missingSecretCount: Int
    public var unlinkedSecretCount: Int
    public var updateStatus: String
    public var recentEvents: [DiagnosticEvent]

    public init(
        appVersion: String,
        buildNumber: String,
        osVersion: String,
        architecture: String,
        captureAuthorization: CaptureAuthorization,
        privacyLockEnabled: Bool,
        keychainMode: String,
        schemaVersion: Int,
        accountCount: Int,
        hotpCount: Int,
        groupCount: Int,
        missingSecretCount: Int,
        unlinkedSecretCount: Int,
        updateStatus: String,
        recentEvents: [DiagnosticEvent]
    ) {
        self.appVersion = appVersion
        self.buildNumber = buildNumber
        self.osVersion = osVersion
        self.architecture = architecture
        self.captureAuthorization = captureAuthorization
        self.privacyLockEnabled = privacyLockEnabled
        self.keychainMode = keychainMode
        self.schemaVersion = schemaVersion
        self.accountCount = accountCount
        self.hotpCount = hotpCount
        self.groupCount = groupCount
        self.missingSecretCount = missingSecretCount
        self.unlinkedSecretCount = unlinkedSecretCount
        self.updateStatus = updateStatus
        self.recentEvents = recentEvents
    }

    public func render() -> String {
        let formatter = ISO8601DateFormatter()
        var lines = [
            "MacAuth Diagnostics",
            "App version: \(appVersion) (\(buildNumber))",
            "macOS: \(osVersion)",
            "Architecture: \(architecture)",
            "Screen capture permission: \(captureAuthorization.rawValue)",
            "Privacy Lock: \(privacyLockEnabled ? "on" : "off")",
            "Keychain mode: \(keychainMode)",
            "Metadata schema: v\(schemaVersion)",
            "Accounts: \(accountCount) (HOTP: \(hotpCount)), groups: \(groupCount)",
            "Accounts missing a Keychain item: \(missingSecretCount)",
            "Unlinked Keychain items: \(unlinkedSecretCount)",
            "Updates: \(updateStatus)",
            "Recent events (\(recentEvents.count)):",
        ]
        for event in recentEvents {
            let code = event.code.map { " [\($0)]" } ?? ""
            lines.append("  \(formatter.string(from: event.date)) \(event.category.rawValue)\(code)")
        }
        lines.append("This report contains no account names, secrets, codes, setup links, images, or file paths.")
        return lines.joined(separator: "\n")
    }
}
