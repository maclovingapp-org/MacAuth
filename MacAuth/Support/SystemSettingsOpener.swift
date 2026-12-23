import AppKit

/// Opens System Settings using only documented NSWorkspace API.
///
/// macOS 26 does not document a public deep link to the Screen & System Audio
/// Recording pane, so MacAuth opens System Settings itself and shows numbered
/// instructions instead of relying on an undocumented preference-pane URL.
@MainActor
enum SystemSettingsOpener {
    static let applicationURL = URL(fileURLWithPath: "/System/Applications/System Settings.app")

    static func open() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration) { _, error in
            if let error {
                Log.app.error("Could not open System Settings: \((error as NSError).code, privacy: .public)")
            }
        }
    }
}
