import Foundation
import LocalAuthentication

enum AuthCapability: Equatable, Sendable {
    case touchID
    case watch
    case passwordOnly
    case unavailable(reason: String)

    var isAvailable: Bool {
        if case .unavailable = self { return false }
        return true
    }

    var unlockLabel: String {
        switch self {
        case .touchID: "Unlock with Touch ID"
        case .watch: "Unlock with Apple Watch"
        case .passwordOnly, .unavailable: "Unlock with Password"
        }
    }

    var systemImage: String {
        switch self {
        case .touchID: "touchid"
        case .watch: "applewatch"
        case .passwordOnly, .unavailable: "lock.open"
        }
    }
}

enum AuthOutcome: Equatable, Sendable {
    case success
    case cancelled
    case failed
    case unavailable(String)
}

@MainActor
protocol DeviceAuthenticating: AnyObject {
    func capability() -> AuthCapability
    func authenticate(reason: String) async -> AuthOutcome
}

/// LocalAuthentication with `.deviceOwnerAuthentication`, so Touch ID, Apple
/// Watch, or the Mac's login password can all satisfy it.
@MainActor
final class DeviceOwnerAuthenticator: DeviceAuthenticating {
    func capability() -> AuthCapability {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return .unavailable(reason: Self.explain(error))
        }
        switch context.biometryType {
        case .touchID: return .touchID
        default:
            var watchError: NSError?
            if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithWatch, error: &watchError) {
                return .watch
            }
            return .passwordOnly
        }
    }

    func authenticate(reason: String) async -> AuthOutcome {
        await Self.evaluate(reason: reason)
    }

    /// The context is created and used entirely off the main actor.
    nonisolated private static func evaluate(reason: String) async -> AuthOutcome {
        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        do {
            let success = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            return success ? .success : .failed
        } catch let error as LAError {
            switch error.code {
            case .userCancel, .appCancel, .systemCancel:
                return .cancelled
            case .passcodeNotSet, .biometryNotAvailable, .notInteractive:
                return .unavailable(explain(error as NSError))
            default:
                return .failed
            }
        } catch {
            return .failed
        }
    }

    nonisolated private static func explain(_ error: NSError?) -> String {
        guard let error, error.domain == LAError.errorDomain, let code = LAError.Code(rawValue: error.code) else {
            return "This Mac can’t verify its owner right now."
        }
        switch code {
        case .passcodeNotSet:
            return "Your Mac user account needs a password before MacAuth can lock."
        case .biometryLockout:
            return "Touch ID is locked. Use your password to unlock your Mac first."
        default:
            return "This Mac can’t verify its owner right now."
        }
    }
}

/// UI-test double: never shows system UI.
@MainActor
final class SimulatedAuthenticator: DeviceAuthenticating {
    var succeeds: Bool
    init(succeeds: Bool) { self.succeeds = succeeds }
    func capability() -> AuthCapability { .passwordOnly }
    func authenticate(reason: String) async -> AuthOutcome { succeeds ? .success : .failed }
}
