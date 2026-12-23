import Foundation
import MacAuthCore
import Observation

/// Collects redacted error categories (no text, no names, no secrets) for the
/// local diagnostics view. Kept in memory only.
@MainActor
@Observable
final class DiagnosticsCenter {
    private(set) var ring = DiagnosticRing()

    func record(_ category: DiagnosticCategory, code: Int32? = nil) {
        ring.record(DiagnosticEvent(category: category, code: code))
        Log.app.notice("Diagnostic event: \(category.rawValue, privacy: .public)")
    }
}
