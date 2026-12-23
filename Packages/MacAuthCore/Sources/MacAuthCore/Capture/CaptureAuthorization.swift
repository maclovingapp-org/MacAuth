import Foundation

/// Screen & System Audio Recording authorization as MacAuth models it.
///
/// macOS exposes only a boolean preflight, so "not determined" versus "denied"
/// is inferred from whether MacAuth has asked before, and "restart required"
/// from the user having visited System Settings without the preflight changing
/// (macOS applies the change to running apps only after a relaunch).
public enum CaptureAuthorization: String, Sendable, Equatable, Codable {
    case notDetermined
    case allowed
    case denied
    case temporarilyUnavailable
    case restartRequired

    public var displayName: String {
        switch self {
        case .notDetermined: "Not requested yet"
        case .allowed: "Allowed"
        case .denied: "Not allowed"
        case .temporarilyUnavailable: "Temporarily unavailable"
        case .restartRequired: "Waiting for MacAuth to reopen"
        }
    }
}

public struct CaptureAuthorizationInputs: Sendable, Equatable {
    public var preflightGranted: Bool
    public var hasRequestedBefore: Bool
    public var visitedSystemSettingsSinceRequest: Bool
    public var captureServiceAvailable: Bool

    public init(
        preflightGranted: Bool,
        hasRequestedBefore: Bool,
        visitedSystemSettingsSinceRequest: Bool = false,
        captureServiceAvailable: Bool = true
    ) {
        self.preflightGranted = preflightGranted
        self.hasRequestedBefore = hasRequestedBefore
        self.visitedSystemSettingsSinceRequest = visitedSystemSettingsSinceRequest
        self.captureServiceAvailable = captureServiceAvailable
    }
}

public enum CaptureAuthorizationResolver {
    public static func resolve(_ inputs: CaptureAuthorizationInputs) -> CaptureAuthorization {
        if inputs.preflightGranted {
            return inputs.captureServiceAvailable ? .allowed : .temporarilyUnavailable
        }
        guard inputs.hasRequestedBefore else { return .notDetermined }
        return inputs.visitedSystemSettingsSinceRequest ? .restartRequired : .denied
    }
}

/// Outcome of interpreting every QR payload found in one image.
public struct QRInterpretation: Sendable {
    public var drafts: [ProvisioningDraft] = []
    public var migrations: [MigrationImport] = []
    /// QR codes that are not authenticator setup codes (URLs, text, …).
    public var unrelatedCount = 0
    /// Setup codes that were recognised but invalid; the first error is kept for display.
    public var invalidCount = 0
    public var firstError: ProvisioningError?

    public init() {}

    public var isEmpty: Bool { drafts.isEmpty && migrations.isEmpty }
    public var candidateCount: Int { drafts.count + migrations.reduce(0) { $0 + $1.drafts.count } }
}

public enum QRPayloadInterpreter {
    /// Maximum QR payloads considered from one image.
    public static let maximumPayloads = 16

    /// Parses decoded QR strings. Payloads are de-duplicated first; raw text is
    /// dropped as soon as it has been parsed.
    public static func interpret(_ payloads: [String]) -> QRInterpretation {
        var result = QRInterpretation()
        var seen: Set<String> = []
        for payload in payloads.prefix(maximumPayloads) where seen.insert(payload).inserted {
            guard ProvisioningParser.looksLikeProvisioning(payload) else {
                result.unrelatedCount += 1
                continue
            }
            do {
                switch try ProvisioningParser.parse(payload) {
                case let .single(draft):
                    let isDuplicate = result.drafts.contains {
                        $0.parameters == draft.parameters && $0.secret.constantTimeEquals(draft.secret)
                    }
                    if !isDuplicate { result.drafts.append(draft) }
                case let .migration(migration):
                    result.migrations.append(migration)
                }
            } catch {
                result.invalidCount += 1
                if result.firstError == nil { result.firstError = error }
            }
        }
        return result
    }
}
