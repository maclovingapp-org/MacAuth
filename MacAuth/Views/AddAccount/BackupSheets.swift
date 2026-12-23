import AppKit
import MacAuthCore
import SwiftUI

/// Encrypted backup export. Warns that the file contains 2FA seeds, requires
/// a confirmed password, then device-owner authentication. No password hint
/// exists and the password is never stored.
struct ExportBackupSheet: View {
    /// True when shown through a main window's presentation; false in Settings.
    var isWindowPresentation = true
    var onClose: (() -> Void)?
    @Environment(AppModel.self) private var model
    @State private var password = ""
    @State private var confirmation = ""
    @State private var acknowledged = false
    @State private var isWorking = false
    @State private var errorMessage: String?

    private var passwordsMatch: Bool { !password.isEmpty && password == confirmation }
    private var isLongEnough: Bool { password.count >= BackupArchive.minimumPasswordLength }

    var body: some View {
        SheetScaffold(title: "Export Encrypted Backup", systemImage: "lock.doc", width: 500) {
            SealNotice(text: "The backup contains the secret keys for all of your two-factor accounts. Anyone with the file and its password can generate your codes.", tone: .warning)

            SealField(title: "Backup password", text: $password, isSecure: true)
            SealField(title: "Confirm password", text: $confirmation, isSecure: true)

            VStack(alignment: .leading, spacing: 4) {
                requirement("At least \(BackupArchive.minimumPasswordLength) characters", met: isLongEnough)
                requirement("Passwords match", met: passwordsMatch)
            }

            Toggle("I’ll store this password safely. MacAuth can’t recover it.", isOn: $acknowledged)
                .toggleStyle(SealCheckboxStyle())

            if let errorMessage {
                SealNotice(text: errorMessage, tone: .error)
            }
            if isWorking {
                HStack(spacing: 8) { SealSpinner(size: 14); Text("Encrypting…").foregroundStyle(Seal.ink2) }
            }
        } buttons: {
            Button("Cancel") { close() }
                .keyboardShortcut(.cancelAction)
            Button("Choose Location…") {
                isWorking = true
                let value = password
                Task {
                    errorMessage = await model.exportBackup(password: value)
                    isWorking = false
                    if errorMessage == nil { close() }
                }
            }
            .buttonStyle(SealButtonStyle(kind: .wax))
            .keyboardShortcut(.defaultAction)
            .disabled(!(passwordsMatch && isLongEnough && acknowledged) || isWorking)
        }
        .onDisappear {
            password = ""
            confirmation = ""
        }
    }

    private func close() {
        password = ""
        confirmation = ""
        if isWindowPresentation { model.dismissPresentation() } else { onClose?() }
    }

    private func requirement(_ text: String, met: Bool) -> some View {
        Label(text, systemImage: met ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 12.5))
            .foregroundStyle(met ? Seal.good : Seal.ink2)
            .accessibilityValue(met ? "met" : "not met")
    }
}

struct RestoreBackupSheet: View {
    let url: URL
    let windowID: UUID?
    var isWindowPresentation = true
    var onClose: (() -> Void)?
    @Environment(AppModel.self) private var model
    @State private var password = ""
    @State private var isWorking = false
    @State private var errorMessage: String?

    var body: some View {
        SheetScaffold(title: "Restore from Backup", systemImage: "arrow.counterclockwise", width: 460) {
            Text("Enter the password used when this backup was created. Accounts already in MacAuth are skipped, so nothing is duplicated.")
                .fixedSize(horizontal: false, vertical: true)
            Label(url.deletingPathExtension().lastPathComponent, systemImage: "doc")
                .foregroundStyle(Seal.ink2)
            SealField(title: "Backup password", text: $password, isSecure: true)
                .onSubmit(restore)
            if let errorMessage {
                SealNotice(text: errorMessage, tone: .error)
            }
            if isWorking {
                HStack(spacing: 8) { SealSpinner(size: 14); Text("Decrypting…").foregroundStyle(Seal.ink2) }
            }
        } buttons: {
            Button("Cancel") {
                password = ""
                if isWindowPresentation { model.dismissPresentation() } else { onClose?() }
            }
            .keyboardShortcut(.cancelAction)
            Button("Restore", action: restore)
                .buttonStyle(SealButtonStyle(kind: .wax))
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty || isWorking)
        }
        .onDisappear { password = "" }
    }

    private func restore() {
        guard !password.isEmpty, !isWorking else { return }
        isWorking = true
        let value = password
        Task {
            errorMessage = await model.restoreBackup(from: url, password: value, in: windowID)
            isWorking = false
            if errorMessage == nil {
                password = ""
                // In Settings, close; in a window the import report replaces this sheet.
                if !isWindowPresentation { onClose?() }
            }
        }
    }
}

struct DiagnosticsSheet: View {
    var isWindowPresentation = true
    var onClose: (() -> Void)?
    @Environment(AppModel.self) private var model
    @State private var copied = false

    var body: some View {
        let report = model.diagnosticsReport().render()
        SheetScaffold(title: "Diagnostics", systemImage: "stethoscope", width: 560) {
            Text("This report is created on this Mac and is never sent anywhere. It contains no account names, secrets, codes, setup links, images, or file paths.")
                .foregroundStyle(Seal.ink2)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(report)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Seal.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(height: 240)
            .pressedWell(radius: 12)
        } buttons: {
            Button(copied ? "Copied" : "Copy Report") {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(report, forType: .string)
                copied = true
            }
            Button("Done") {
                if isWindowPresentation { model.dismissPresentation() } else { onClose?() }
            }
            .buttonStyle(SealButtonStyle(kind: .wax))
            .keyboardShortcut(.defaultAction)
        }
    }
}
