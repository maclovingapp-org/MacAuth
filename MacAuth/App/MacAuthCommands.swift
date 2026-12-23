import AppKit
import SwiftUI

/// Menu commands and shortcuts. Each targets the focused main window.
///
/// Shortcuts: ⌘N Add Account · ⌥⌘S Scan from Screen · ⌘O Import QR Images ·
/// ⇧⌘V Paste QR or Setup Link · ⌘F Search · ⌘L Lock · ⌘C Copy Code (list focus)
/// · ⌥⌘N New Window · ⌥⌘I Show Details.
struct MacAuthCommands: Commands {
    let model: AppModel
    @FocusedValue(\.mainWindowID) private var windowID
    @FocusedValue(\.selectedAccountIDs) private var selection
    @FocusedValue(\.focusSearch) private var focusSearch
    @FocusedValue(\.toggleInspector) private var toggleInspector
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Add Account…") { model.present(.manualEntry, in: windowID) }
                .keyboardShortcut("n")
                .disabled(model.lock.isLocked)
            Button("Scan from Screen…") { model.beginScan(in: windowID) }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(model.lock.isLocked || model.capture.isBusy)
            Button("Import QR Images…") { model.importQRImage(in: windowID) }
                .keyboardShortcut("o")
                .disabled(model.lock.isLocked)
            Button("Paste QR or Setup Link") { model.pasteSetupCode(in: windowID) }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(model.lock.isLocked)
            Divider()
            Button("New Window") { openWindow(id: "main") }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Divider()
            Button("Export Encrypted Backup…") { model.present(.exportBackup, in: windowID) }
                .disabled(model.lock.isLocked || model.vault.isEmpty)
            Button("Restore from Backup…") { model.chooseBackupToRestore(in: windowID) }
                .disabled(model.lock.isLocked)
        }

        // There is no sidebar, so there's no Hide Sidebar item.
        CommandGroup(replacing: .sidebar) {}

        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { openWindow(id: "settings") }
                .keyboardShortcut(",")
        }

        CommandGroup(after: .textEditing) {
            Button("Search Codes") { focusSearch?() }
                .keyboardShortcut("f")
                .disabled(focusSearch == nil || model.lock.isLocked)
        }

        CommandMenu("Account") {
            let ids = selection ?? []
            let single = ids.count == 1 ? ids.first : nil
            Button("Copy Code") {
                if let single { Task { await model.copyCode(for: single) } }
            }
            .disabled(single == nil || model.lock.isLocked)
            Button("Generate Next Code") {
                if let single { Task { await model.generateHOTP(for: single, copy: false) } }
            }
            .disabled(single.flatMap { model.vault.account($0) }?.parameters.type != .hotp || model.lock.isLocked)
            Divider()
            Button("Toggle Favorite") {
                let accounts = ids.compactMap { model.vault.account($0) }
                let makeFavorite = !accounts.allSatisfy(\.isFavorite)
                Task { try? await model.vault.setFavorite(ids, makeFavorite) }
            }
            .keyboardShortcut("d")
            .disabled(ids.isEmpty || model.lock.isLocked)
            Button("Open Envelope") { toggleInspector?() }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(toggleInspector == nil || model.lock.isLocked)
            Divider()
            Button("Delete") { Task { await model.delete(ids) } }
                .disabled(ids.isEmpty || model.lock.isLocked)
            Divider()
            Button("Lock MacAuth") { model.lock.lockNow() }
                .keyboardShortcut("l")
                .disabled(model.lock.isLocked)
        }

        CommandGroup(after: .appSettings) {
            Button("Check for Updates…") { model.updates.checkForUpdates() }
                .disabled(!model.updates.isConfigured)
        }

        CommandGroup(replacing: .help) {
            Button("Welcome to MacAuth") { MacAuthOnboarding.show(model: model) }
            Divider()
            Button("MacAuth Privacy & Permissions") {
                model.showMessage(
                    "How MacAuth protects your accounts",
                    "Secret keys are stored in this Mac’s Keychain. They leave it only if you turn on iCloud sync, which uses end-to-end encrypted iCloud Keychain. Scan from Screen reads one still image of the window or display you pick, then discards it. MacAuth has no account and no analytics.",
                    systemImage: "hand.raised",
                    in: windowID
                )
            }
            Button("Diagnostics…") { model.present(.diagnostics, in: windowID) }
            Divider()
            Button("Report a Problem…") { NSWorkspace.shared.open(UpdateService.supportURL) }
        }
    }
}
