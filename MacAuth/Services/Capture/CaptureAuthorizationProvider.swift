import CoreGraphics
import MacAuthCore

/// Public CoreGraphics preflight/request for Screen & System Audio Recording.
/// `request()` is only ever called in direct response to the user choosing
/// "Continue to macOS Permission". MacAuth never resets or edits TCC.
@MainActor
protocol CaptureAuthorizationProviding: AnyObject {
    func preflight() -> Bool
    func request() -> Bool
}

@MainActor
final class SystemCaptureAuthorization: CaptureAuthorizationProviding {
    func preflight() -> Bool { CGPreflightScreenCaptureAccess() }
    func request() -> Bool { CGRequestScreenCaptureAccess() }
}

/// UI-test double that reports a fixed state and never shows system UI.
@MainActor
final class SimulatedCaptureAuthorization: CaptureAuthorizationProviding {
    var granted: Bool
    var grantOnRequest: Bool

    init(state: CaptureAuthorization) {
        granted = state == .allowed
        grantOnRequest = false
    }

    func preflight() -> Bool { granted }

    func request() -> Bool {
        if grantOnRequest { granted = true }
        return granted
    }
}
