import AppKit
import MacAuthCore
import MaclovingOnboarding
import SwiftUI

/// MacAuth's own Settings window: pill tabs across the top and paper sections,
/// with MacAuth's switches, choosers and buttons.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general = "General"
        case security = "Security"
        case sync = "Sync"
        case privacy = "Privacy"
        case appearance = "Appearance"
        case updates = "Updates"
        case about = "About"
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @SceneStorage("MacAuth.settingsPane") private var paneStorage = Pane.general.rawValue
    @State private var sheet: SettingsSheet?

    var body: some View {
        let pane = Pane(rawValue: paneStorage) ?? .general
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Settings")
                    .font(Seal.serif(34, relativeTo: .largeTitle))
                    .foregroundStyle(Seal.ink)
                    .accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Pane.allCases) { item in
                            let isOn = item == pane
                            Button { paneStorage = item.rawValue } label: {
                                Text(item.rawValue)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(isOn ? Seal.paper : Seal.ink)
                                    .padding(.horizontal, 12)
                                    .frame(height: 32)
                                    .background(Capsule().fill(isOn ? Seal.ink : Seal.paper).shadow(color: Seal.shadow, radius: 1.5, y: 1))
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isOn ? .isSelected : [])
                            .accessibilityIdentifier("settings.tab.\(item.rawValue)")
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 2)
                }
                .scrollIndicators(.never)
            }
            .padding(.horizontal, 24)
            .padding(.top, 40)
            .padding(.bottom, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    switch pane {
                    case .general: GeneralSettings(sheet: $sheet)
                    case .security: SecuritySettings()
                    case .sync: SyncSettings()
                    case .privacy: CapturePrivacySettings()
                    case .appearance: AppearanceSettings()
                    case .updates: UpdateSettings()
                    case .about: AboutSettings(sheet: $sheet)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 10)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
        }
        .frame(width: 610)
        .frame(minHeight: 560, maxHeight: .infinity)
        .background(Seal.desk)
        .ignoresSafeArea()
        .sealSheet(item: $sheet) { sheet in
            switch sheet {
            case .export:
                ExportBackupSheet(isWindowPresentation: false) { self.sheet = nil }
            case let .restore(url):
                RestoreBackupSheet(url: url, windowID: nil, isWindowPresentation: false) { self.sheet = nil }
            case .diagnostics:
                DiagnosticsSheet(isWindowPresentation: false) { self.sheet = nil }
            }
        }
        .overlay(alignment: .bottom) { ToastOverlay(bottomPadding: 20) }
        .sealOverlayHost()
        .containerBackground(Seal.desk, for: .window)
        .onAppear {
            // UI testing only: open the pane named in the preview screen.
            if let screen = model.configuration.previewScreen, screen.hasPrefix("settings.") {
                paneStorage = String(screen.dropFirst("settings.".count))
            }
        }
        .background(WindowCaptureExclusion(excluded: model.preferences.excludeFromScreenCapture))
    }
}

enum SettingsSheet: Identifiable {
    case export
    case restore(URL)
    case diagnostics

    var id: String {
        switch self {
        case .export: "export"
        case let .restore(url): "restore-\(url.path.hashValue)"
        case .diagnostics: "diagnostics"
        }
    }
}

private struct GeneralSettings: View {
    @Binding var sheet: SettingsSheet?
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var preferences = model.preferences
        SealSection(footer: "Quick access to favorite and recent codes. The menu bar follows Privacy Lock.") {
            Toggle("Show MacAuth in the menu bar", isOn: $preferences.showMenuBarExtra)
                .toggleStyle(SealSwitchStyle())
        }

        SealSection(title: "Clipboard", footer: "MacAuth only clears the clipboard if it still contains the code MacAuth copied, so anything you copy afterwards is never removed.") {
            HStack {
                Text("Clear copied codes")
                Spacer()
                SealChooser(title: "Clear copied codes", selection: $preferences.clipboardClearDelay,
                            options: ClipboardClearDelay.allCases.map { SealOption(value: $0, title: $0.displayName) })
            }
            SealDivider()
            Toggle("Clear MacAuth’s copied code when MacAuth locks", isOn: $preferences.clearClipboardOnLock)
                .toggleStyle(SealSwitchStyle())
        }

        SealSection(title: "Backup", footer: "Backups are encrypted with a password you choose. Also keep each service’s recovery codes somewhere separate; MacAuth doesn’t store them.") {
            HStack(spacing: 8) {
                Button("Export Encrypted Backup…") { sheet = .export }
                    .disabled(model.vault.isEmpty)
                Button("Restore from Backup…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [AppModel.backupContentType, .data]
                    if panel.runModal() == .OK, let url = panel.url { sheet = .restore(url) }
                }
            }
            .buttonStyle(SealButtonStyle(kind: .paper, size: .small))
        }

        SealSection(title: "Welcome") {
            HStack {
                Text("See the welcome pages again")
                Spacer()
                Button("Show Welcome") { MacAuthOnboarding.show(model: model) }
                    .buttonStyle(SealButtonStyle(kind: .paper, size: .small))
            }
        }
    }
}

private struct SecuritySettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let lock = model.lock
        let policy = model.preferences.lockPolicy
        SealSection(title: "Privacy Lock", footer: lockFooter(lock)) {
            Toggle("Require Touch ID or your password to view codes", isOn: Binding(
                get: { policy.isEnabled },
                set: { enabled in
                    var updated = policy
                    updated.isEnabled = enabled
                    model.setLockPolicy(updated)
                }
            ))
            .toggleStyle(SealSwitchStyle())
            .disabled(!lock.capability.isAvailable && !policy.isEnabled)
            SealDivider()
            HStack {
                Text("Lock automatically")
                Spacer()
                SealChooser(title: "Lock automatically", selection: Binding(
                    get: { policy.timing },
                    set: { timing in
                        var updated = policy
                        updated.timing = timing
                        model.setLockPolicy(updated)
                    }
                ), options: AutoLockTiming.allCases.map { SealOption(value: $0, title: $0.displayName) })
            }
            .disabled(!policy.isEnabled)
            .opacity(policy.isEnabled ? 1 : 0.45)
            SealDivider()
            Toggle("Lock when the Mac sleeps or the screen locks", isOn: Binding(
                get: { policy.lockOnSleep },
                set: { value in
                    var updated = policy
                    updated.lockOnSleep = value
                    model.setLockPolicy(updated)
                }
            ))
            .toggleStyle(SealSwitchStyle())
            .disabled(!policy.isEnabled)
        }
        .onAppear { lock.refreshCapability() }

        SealSection(title: "Sensitive actions") {
            SealRow("Show or copy a setup key", value: "Always asks")
            SealRow("Export a backup", value: "Always asks")
            SealRow("Delete several accounts", value: "Always asks")
        }

        SealSection(title: "Storage") {
            SealRow("Secrets", value: model.sync.isEnabled ? "Keychain, synced with iCloud" : "Keychain, this Mac only")
            SealRow("Keychain mode", value: model.keychainModeDescription)
            SealRow("Sync", value: model.sync.isEnabled ? "iCloud Keychain, end to end encrypted" : "Off. Nothing leaves this Mac")
        }
    }

    private func lockFooter(_ lock: LockController) -> String {
        if case let .unavailable(reason) = lock.capability { return reason }
        return "While locked, codes, names, search results, and the menu bar are hidden. You can always lock manually with ⌘L."
    }
}

private struct SyncSettings: View {
    @Environment(AppModel.self) private var model
    @State private var isChanging = false

    var body: some View {
        let sync = model.sync
        SealSection(footer: sync.unavailableReason ?? "Turning sync on asks for Touch ID or your password. Turning it off keeps every account on this Mac.") {
            Toggle(isOn: Binding(
                get: { sync.isEnabled },
                set: { enabled in
                    isChanging = true
                    Task {
                        await model.setSyncEnabled(enabled)
                        isChanging = false
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sync with iCloud").font(.system(size: 13.5, weight: .semibold))
                    Text("Keep the same accounts, groups and favorites on every Mac signed in to your Apple Account.")
                        .font(.system(size: 12))
                        .foregroundStyle(Seal.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(SealSwitchStyle())
            .disabled(isChanging || sync.unavailableReason != nil)
            .accessibilityIdentifier("sync.toggle")
            if sync.isEnabled {
                SealDivider()
                SealRow("Status", value: sync.status.summary)
                Button("Sync Now") { Task { await sync.syncNow() } }
                    .buttonStyle(SealButtonStyle(kind: .paper, size: .small))
                    .disabled(sync.status == .syncing)
            }
        }

        SealSection(title: "How it works") {
            point("lock.icloud", "End to end encrypted", "Accounts travel through iCloud Keychain, like your passwords. Apple can’t read them.")
            point("macbook.and.iphone", "Every Mac you approve", "A new Mac gets your accounts only after you approve it with your password or another device.")
            point("trash", "Deletes everywhere", "Deleting an account removes it from all your Macs, after the few seconds you have to undo.")
            point("key", "Turn on iCloud Keychain", "On each Mac: System Settings › Apple Account › iCloud › Passwords & Keychain.")
        }
    }

    private func point(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(Seal.wax)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Seal.ink)
                Text(detail).font(.system(size: 12.5)).foregroundStyle(Seal.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct CapturePrivacySettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var preferences = model.preferences
        let capture = model.capture
        SealSection(title: "Scan from Screen", footer: "Used only when you choose Scan from Screen: one still frame of the window or display you pick, read on this Mac and discarded right away. No audio, no recording, no background capture.") {
            SealRow("Screen & System Audio Recording", value: capture.authorization.displayName)
            HStack(spacing: 8) {
                Button("Open System Settings") { capture.openSystemSettings() }
                Button("Check Again") { capture.refreshAuthorization() }
            }
            .buttonStyle(SealButtonStyle(kind: .paper, size: .small))
        }
        .onAppear { capture.refreshAuthorization() }

        SealSection(title: "Never requested") {
            Text("Camera, microphone, Accessibility, Input Monitoring, Full Disk Access, Automation, contacts, notifications, and location.")
                .foregroundStyle(Seal.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }

        SealSection(footer: "Best effort: some capture methods may still see MacAuth’s windows.") {
            Toggle("Ask macOS to hide MacAuth windows from screen sharing", isOn: $preferences.excludeFromScreenCapture)
                .toggleStyle(SealSwitchStyle())
        }

        SealSection(title: "Network") {
            SealRow("Account data", value: "Never sent")
            SealRow("Wax seals", value: "Drawn on this Mac")
            SealRow("Analytics", value: "None")
        }
    }
}

private struct AppearanceSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var preferences = model.preferences
        SealSection(title: "Look", footer: "MacAuth follows the Mac's Light or Dark setting unless you choose one here. Reduce Motion and larger text are respected everywhere.") {
            HStack {
                Text("Appearance")
                Spacer()
                SealSegments(title: "Appearance", selection: $preferences.appearance, options: [
                    SealOption(value: .system, title: "Automatic"),
                    SealOption(value: .light, title: "Light"),
                    SealOption(value: .dark, title: "Dark"),
                ])
            }
            SealDivider()
            HStack {
                Text("Code size")
                Spacer()
                SealSegments(title: "Code size", selection: $preferences.codeSize,
                             options: CodeSize.allCases.map { SealOption(value: $0, title: $0.displayName) })
            }
            SealDivider()
            HStack {
                Text("Time remaining")
                Spacer()
                SealSegments(title: "Time remaining", selection: $preferences.countdownStyle, options: [
                    SealOption(value: .ring, title: "Ring and seconds"),
                    SealOption(value: .seconds, title: "Seconds only"),
                ])
            }
            SealDivider()
            Toggle("Show wax seals", isOn: $preferences.showIssuerMarks)
                .toggleStyle(SealSwitchStyle())
        }
    }
}

private struct UpdateSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var updates = model.updates
        SealSection(footer: updates.isConfigured
            ? "Updates come from macloving.app and are verified with an EdDSA signature and Apple code signing before they install."
            : "This is a local build without an update signing key, so MacAuth makes no update requests.") {
            SealRow("Status", value: updates.status.summary)
            if let date = updates.lastUpdateCheckDate {
                SealRow("Last checked", value: date.formatted(date: .abbreviated, time: .shortened))
            }
            SealDivider()
            Toggle("Check for updates automatically", isOn: $updates.automaticallyChecksForUpdates)
                .toggleStyle(SealSwitchStyle())
                .disabled(!updates.isConfigured)
            Toggle("Download and install updates automatically", isOn: $updates.automaticallyDownloadsUpdates)
                .toggleStyle(SealSwitchStyle())
                .disabled(!updates.isConfigured || !updates.automaticallyChecksForUpdates)
            Toggle("Get beta updates", isOn: $updates.betaUpdates)
                .toggleStyle(SealSwitchStyle())
                .disabled(!updates.isConfigured)
            Button("Check for Updates…") { updates.checkForUpdates() }
                .buttonStyle(SealButtonStyle(kind: .wax, size: .small))
                .disabled(!updates.isConfigured)
        }
    }
}

private struct AboutSettings: View {
    @Binding var sheet: SettingsSheet?

    var body: some View {
        VStack(spacing: 12) {
            AppIconImage(size: 84)
            Text("MacAuth")
                .font(Seal.serif(34, relativeTo: .largeTitle))
                .foregroundStyle(Seal.ink)
            // Version only: build numbers are never shown on screen (Diagnostics keeps it).
            Text("Version \(AppInfo.marketingVersion)")
                .foregroundStyle(Seal.ink2)
                .textSelection(.enabled)
            Text("A private, local authenticator for your Mac. Codes follow RFC 6238 (TOTP) and RFC 4226 (HOTP). No account, no tracking, and iCloud sync only if you turn it on.")
                .foregroundStyle(Seal.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 380)
            Button("Diagnostics…") { sheet = .diagnostics }
                .buttonStyle(SealButtonStyle(kind: .paper, size: .small))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .paperCard(radius: 20, elevation: 0.6)
    }
}
