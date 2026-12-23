import Foundation
import MaclovingKit
import Observation

/// Update state shown in Settings › Updates and Diagnostics.
enum UpdateStatus: Equatable, Sendable {
    /// No EdDSA public key was supplied at build time, or updates are off (UI tests).
    case notConfigured
    case idle

    var summary: String {
        switch self {
        case .notConfigured: "Local build — updates are off"
        case .idle: "Updates are signed and verified before installing"
        }
    }
}

/// Wraps Sparkle 2 through MaclovingKit, which supplies the macloving.app feed
/// and the beta channel. When updates are off, Sparkle is never instantiated,
/// so MacAuth makes no network requests at all.
@MainActor
@Observable
final class UpdateService {
    static let appSlug = "macauth"

    let status: UpdateStatus
    private(set) var lastUpdateCheckDate: Date?

    var automaticallyChecksForUpdates: Bool {
        didSet { macloving?.updates.controller.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates }
    }

    var automaticallyDownloadsUpdates: Bool {
        didSet { macloving?.updates.controller.updater.automaticallyDownloadsUpdates = automaticallyDownloadsUpdates }
    }

    /// Opts in to beta versions (tags like v1.1.0-beta.1) as well as stable ones.
    var betaUpdates: Bool {
        didSet { macloving?.updates.betaUpdates = betaUpdates }
    }

    @ObservationIgnored private var macloving: Macloving?

    /// True when Info.plist carries a non-empty `SUPublicEDKey`, which Sparkle
    /// needs to verify updates (populated from Config/Updates.xcconfig).
    nonisolated static func hasPublicKey(in info: [String: Any]?) -> Bool {
        guard let key = (info?["SUPublicEDKey"] as? String)?.trimmingCharacters(in: .whitespaces) else { return false }
        return !key.isEmpty && !key.hasPrefix("$(")
    }

    init(enabled: Bool = true) {
        status = enabled && Self.hasPublicKey(in: Bundle.main.infoDictionary) ? .idle : .notConfigured
        automaticallyChecksForUpdates = false
        automaticallyDownloadsUpdates = false
        betaUpdates = false
    }

    /// Starts Sparkle. Call it only once launch has finished: Sparkle shows its
    /// "Check for updates automatically?" prompt (on the second launch) right
    /// after it starts, and if that window is already up when macOS would open
    /// the main window, MacAuth launches without a main window.
    func start() {
        guard status == .idle, macloving == nil else { return }
        let macloving = Macloving(appSlug: Self.appSlug)
        let updater = macloving.updates.controller.updater
        // Read the settings before storing `macloving`, so the didSets don't
        // write them back (that would count as answering Sparkle's prompt).
        automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        automaticallyDownloadsUpdates = updater.automaticallyDownloadsUpdates
        betaUpdates = macloving.updates.betaUpdates
        lastUpdateCheckDate = updater.lastUpdateCheckDate
        self.macloving = macloving
    }

    var isConfigured: Bool { macloving != nil }

    /// "Report a Problem…" opens Macloving's support page.
    static let supportURL = URL(string: "https://macloving.app/support")!

    func checkForUpdates() {
        guard let macloving else { return }
        macloving.updates.checkForUpdates()
        lastUpdateCheckDate = macloving.updates.controller.updater.lastUpdateCheckDate
    }
}
