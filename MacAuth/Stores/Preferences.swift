import Foundation
import MacAuthCore
import Observation

enum CodeSize: String, CaseIterable, Identifiable, Sendable {
    case standard
    case large

    var id: String { rawValue }
    var displayName: String { self == .standard ? "Standard" : "Large" }
    var pointSize: Double { self == .standard ? 32 : 40 }
}

enum CountdownStyle: String, CaseIterable, Identifiable, Sendable {
    case ring
    case seconds

    var id: String { rawValue }
    var displayName: String { self == .ring ? "Ring" : "Seconds" }
}

/// Light, dark, or following the Mac.
enum AppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }
}

/// User preferences, persisted in UserDefaults. Contains no secrets and no
/// account names — only switches and non-sensitive state flags.
@MainActor
@Observable
final class Preferences {
    @ObservationIgnored private let defaults: UserDefaults

    private enum Key {
        static let lockPolicy = "lockPolicy"
        static let clipboardClearDelay = "clipboardClearDelay"
        static let clearClipboardOnLock = "clearClipboardOnLock"
        static let showMenuBarExtra = "showMenuBarExtra"
        static let excludeFromScreenCapture = "excludeFromScreenCapture"
        static let hasSeenScanEducation = "hasSeenScanEducation"
        static let hasRequestedCaptureAccess = "hasRequestedCaptureAccess"
        static let visitedCaptureSettings = "visitedCaptureSettings"
        static let dismissedRecoveryReminder = "dismissedRecoveryReminder"
        static let codeSize = "codeSize"
        static let countdownStyle = "countdownStyle"
        static let showIssuerMarks = "showIssuerMarks"
        static let appearance = "appearance"
        static let syncEnabled = "syncEnabled"
        static let syncKnownAccounts = "syncKnownAccounts"
        static let syncKnownGroups = "syncKnownGroups"
    }

    var lockPolicy: LockPolicy {
        didSet { defaults.set(try? JSONEncoder().encode(lockPolicy), forKey: Key.lockPolicy) }
    }
    var clipboardClearDelay: ClipboardClearDelay {
        didSet { defaults.set(clipboardClearDelay.rawValue, forKey: Key.clipboardClearDelay) }
    }
    var clearClipboardOnLock: Bool {
        didSet { defaults.set(clearClipboardOnLock, forKey: Key.clearClipboardOnLock) }
    }
    var showMenuBarExtra: Bool {
        didSet { defaults.set(showMenuBarExtra, forKey: Key.showMenuBarExtra) }
    }
    var excludeFromScreenCapture: Bool {
        didSet { defaults.set(excludeFromScreenCapture, forKey: Key.excludeFromScreenCapture) }
    }
    var hasSeenScanEducation: Bool {
        didSet { defaults.set(hasSeenScanEducation, forKey: Key.hasSeenScanEducation) }
    }
    var hasRequestedCaptureAccess: Bool {
        didSet { defaults.set(hasRequestedCaptureAccess, forKey: Key.hasRequestedCaptureAccess) }
    }
    var visitedCaptureSettings: Bool {
        didSet { defaults.set(visitedCaptureSettings, forKey: Key.visitedCaptureSettings) }
    }
    var dismissedRecoveryReminder: Bool {
        didSet { defaults.set(dismissedRecoveryReminder, forKey: Key.dismissedRecoveryReminder) }
    }
    var codeSize: CodeSize {
        didSet { defaults.set(codeSize.rawValue, forKey: Key.codeSize) }
    }
    var countdownStyle: CountdownStyle {
        didSet { defaults.set(countdownStyle.rawValue, forKey: Key.countdownStyle) }
    }
    var showIssuerMarks: Bool {
        didSet { defaults.set(showIssuerMarks, forKey: Key.showIssuerMarks) }
    }

    var appearance: AppearanceMode {
        didSet { defaults.set(appearance.rawValue, forKey: Key.appearance) }
    }

    /// iCloud sync is off until the person turns it on.
    var syncEnabled: Bool {
        didSet { defaults.set(syncEnabled, forKey: Key.syncEnabled) }
    }

    /// The content digest (no names or secrets) of each account and group as
    /// it last agreed with iCloud. Lets sync tell edits from deletions.
    var syncKnownAccounts: [UUID: Data] {
        get { Self.decodeDigests(defaults.dictionary(forKey: Key.syncKnownAccounts)) }
        set { defaults.set(Self.encodeDigests(newValue), forKey: Key.syncKnownAccounts) }
    }

    var syncKnownGroups: [UUID: Data] {
        get { Self.decodeDigests(defaults.dictionary(forKey: Key.syncKnownGroups)) }
        set { defaults.set(Self.encodeDigests(newValue), forKey: Key.syncKnownGroups) }
    }

    private static func decodeDigests(_ raw: [String: Any]?) -> [UUID: Data] {
        var result: [UUID: Data] = [:]
        for (key, value) in raw ?? [:] {
            if let id = UUID(uuidString: key), let data = value as? Data { result[id] = data }
        }
        return result
    }

    private static func encodeDigests(_ digests: [UUID: Data]) -> [String: Data] {
        Dictionary(uniqueKeysWithValues: digests.map { ($0.key.uuidString, $0.value) })
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.clearClipboardOnLock: true,
            Key.showIssuerMarks: true,
            Key.clipboardClearDelay: ClipboardClearDelay.never.rawValue,
        ])
        lockPolicy = defaults.data(forKey: Key.lockPolicy)
            .flatMap { try? JSONDecoder().decode(LockPolicy.self, from: $0) } ?? LockPolicy()
        clipboardClearDelay = ClipboardClearDelay(rawValue: defaults.integer(forKey: Key.clipboardClearDelay)) ?? .never
        clearClipboardOnLock = defaults.bool(forKey: Key.clearClipboardOnLock)
        showMenuBarExtra = defaults.bool(forKey: Key.showMenuBarExtra)
        excludeFromScreenCapture = defaults.bool(forKey: Key.excludeFromScreenCapture)
        hasSeenScanEducation = defaults.bool(forKey: Key.hasSeenScanEducation)
        hasRequestedCaptureAccess = defaults.bool(forKey: Key.hasRequestedCaptureAccess)
        visitedCaptureSettings = defaults.bool(forKey: Key.visitedCaptureSettings)
        dismissedRecoveryReminder = defaults.bool(forKey: Key.dismissedRecoveryReminder)
        codeSize = defaults.string(forKey: Key.codeSize).flatMap(CodeSize.init(rawValue:)) ?? .standard
        countdownStyle = defaults.string(forKey: Key.countdownStyle).flatMap(CountdownStyle.init(rawValue:)) ?? .ring
        showIssuerMarks = defaults.bool(forKey: Key.showIssuerMarks)
        appearance = defaults.string(forKey: Key.appearance).flatMap(AppearanceMode.init(rawValue:)) ?? .system
        syncEnabled = defaults.bool(forKey: Key.syncEnabled)
    }
}
