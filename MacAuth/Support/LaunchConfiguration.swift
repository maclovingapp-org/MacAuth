import Foundation
import MacAuthCore

/// Launch-argument switches used by UI tests and manual QA. In UI-test mode
/// MacAuth never touches the real Keychain, SwiftData store, screen-capture
/// permission, or LocalAuthentication, and uses a throwaway defaults suite.
struct LaunchConfiguration: Sendable {
    var isUITesting = false
    var seedAccountCount = 0
    var simulatedCaptureAuthorization: CaptureAuthorization?
    var privacyLockEnabled = false
    var authenticationSucceeds = true
    var appearance: String?
    /// UI-testing only: a screen to open on launch, for screenshot review
    /// (letter, addMenu, moreMenu, contextMenu, newGroup, manual, scan, settings.<Pane>).
    var previewScreen: String?

    /// The app is only hosting unit tests. It must not open windows, start
    /// services, or touch the real Keychain, database or settings.
    static let isHostingUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    static let current: LaunchConfiguration = {
        var configuration = LaunchConfiguration(arguments: ProcessInfo.processInfo.arguments)
        if isHostingUnitTests { configuration.isUITesting = true }
        return configuration
    }()

    init(arguments: [String]) {
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        isUITesting = arguments.contains("-MacAuthUITesting")
        seedAccountCount = value(after: "-MacAuthSeedAccounts").flatMap(Int.init) ?? 0
        simulatedCaptureAuthorization = value(after: "-MacAuthCaptureState").flatMap(CaptureAuthorization.init(rawValue:))
        privacyLockEnabled = value(after: "-MacAuthPrivacyLock") == "YES"
        authenticationSucceeds = value(after: "-MacAuthAuthResult") != "fail"
        appearance = value(after: "-MacAuthAppearance")
        previewScreen = isUITesting ? value(after: "-MacAuthPreviewScreen") : nil
    }
}
