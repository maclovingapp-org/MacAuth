import AppKit
import Foundation
import MacAuthCore
import Observation

/// Screen-scan permission and capture flow. Permission is requested only
/// when the user chooses "Continue to macOS Permission"; never at launch.
@MainActor
@Observable
final class CaptureCoordinator {
    enum Phase: Equatable {
        case idle
        case picking
        case detecting
    }

    private(set) var authorization: CaptureAuthorization = .notDetermined
    private(set) var phase: Phase = .idle

    @ObservationIgnored private let authorizationProvider: any CaptureAuthorizationProviding
    @ObservationIgnored private let capturer: any ScreenCapturing
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private var captureTask: Task<Void, Never>?
    @ObservationIgnored var diagnostics: DiagnosticsCenter?

    init(
        authorizationProvider: any CaptureAuthorizationProviding,
        capturer: any ScreenCapturing,
        preferences: Preferences
    ) {
        self.authorizationProvider = authorizationProvider
        self.capturer = capturer
        self.preferences = preferences
        refreshAuthorization()
    }

    var isBusy: Bool { phase != .idle }

    /// Preflight only; never prompts.
    func refreshAuthorization() {
        authorization = CaptureAuthorizationResolver.resolve(CaptureAuthorizationInputs(
            preflightGranted: authorizationProvider.preflight(),
            hasRequestedBefore: preferences.hasRequestedCaptureAccess,
            visitedSystemSettingsSinceRequest: preferences.visitedCaptureSettings
        ))
        if authorization == .allowed { preferences.visitedCaptureSettings = false }
    }

    /// Asks macOS for access. Only called from the education sheet's primary button.
    func requestAccess() -> Bool {
        preferences.hasSeenScanEducation = true
        preferences.hasRequestedCaptureAccess = true
        let granted = authorizationProvider.request()
        refreshAuthorization()
        if !granted { diagnostics?.record(.captureDenied) }
        return granted
    }

    func openSystemSettings() {
        preferences.visitedCaptureSettings = true
        SystemSettingsOpener.open()
    }

    /// Runs the one-shot picker → still → detection pipeline.
    func capture() async -> Result<[String], ScreenCaptureError> {
        guard phase == .idle else { return .failure(.busy) }
        phase = .picking
        defer { phase = .idle }
        do {
            let payloads = try await capturer.captureQRPayloads()
            return .success(payloads)
        } catch {
            switch error {
            case .cancelled: diagnostics?.record(.captureCancelled)
            case .permissionDenied:
                diagnostics?.record(.captureDenied)
                preferences.hasRequestedCaptureAccess = true
                refreshAuthorization()
                if authorization == .allowed { authorization = .restartRequired }
            default: diagnostics?.record(.captureFailed)
            }
            return .failure(error)
        }
    }
}
