import Foundation

/// Version and build facts read from the bundle. `Config/Version.xcconfig` is
/// the single source; nothing here hardcodes a version.
enum AppInfo {
    static var marketingVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    /// Version and build, for files and Diagnostics only. On screen, show
    /// `marketingVersion` alone.
    static var versionDescription: String { "\(marketingVersion) (\(buildNumber))" }

    static var bundleIdentifier: String { Bundle.main.bundleIdentifier ?? "com.macloving.macauth" }

    static var osVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    static var architecture: String {
        #if arch(arm64)
        "arm64"
        #else
        "unknown"
        #endif
    }
}
