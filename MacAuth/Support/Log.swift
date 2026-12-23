import Foundation
import OSLog

/// Narrow logging categories. Rules for every call site:
/// - Never interpolate secrets, codes, provisioning URIs, issuer/account text,
///   backup passwords, file paths, or image data.
/// - Interpolate only enum categories and numeric status codes, marked `.public`.
enum Log {
    static let subsystem = Bundle.main.bundleIdentifier ?? "com.macloving.macauth"

    static let app = Logger(subsystem: subsystem, category: "app")
    static let vault = Logger(subsystem: subsystem, category: "vault")
    static let keychain = Logger(subsystem: subsystem, category: "keychain")
    static let capture = Logger(subsystem: subsystem, category: "capture")
    static let lock = Logger(subsystem: subsystem, category: "lock")
    static let backup = Logger(subsystem: subsystem, category: "backup")
    static let updates = Logger(subsystem: subsystem, category: "updates")

    /// Signposts for Instruments. Interval names are static and non-sensitive.
    static let signposter = OSSignposter(subsystem: subsystem, category: .pointsOfInterest)
}
