import AppKit
import MacAuthCore
import SwiftUI

/// Shown before the macOS permission prompt, only when the user first
/// chooses Scan from Screen.
struct ScanPermissionSheet: View {
    let windowID: UUID
    @Environment(AppModel.self) private var model

    var body: some View {
        SheetScaffold(title: "Allow MacAuth to see the QR code you choose", systemImage: "qrcode.viewfinder", width: 520) {
            Text("macOS requires Screen & System Audio Recording permission before MacAuth can read a QR code shown in another app.")
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 12) {
                PrivacyPoint(
                    systemImage: "rectangle.dashed",
                    title: "What MacAuth sees",
                    detail: "Only the window or display you select, for one still frame."
                )
                PrivacyPoint(
                    systemImage: "nosign",
                    title: "What MacAuth does not do",
                    detail: "No audio, no continuous recording, no background capture, no cloud upload."
                )
                PrivacyPoint(
                    systemImage: "tray",
                    title: "What is kept",
                    detail: "Only the account details you confirm. The captured image is discarded immediately after QR detection."
                )
            }
            .padding(14)
            .paperCard(Seal.paper, radius: 16, elevation: 0.5)

            Text("You can import or paste a QR image, or enter the setup key, without this permission.")
                .foregroundStyle(Seal.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Button("Use an Image Instead") {
                model.dismissPresentation()
                model.importQRImage(in: windowID)
            }
            .buttonStyle(SealButtonStyle(kind: .paper, size: .small))
        } buttons: {
            Button("Not Now") { model.dismissPresentation() }
                .keyboardShortcut(.cancelAction)
            Button("Continue to macOS Permission") {
                model.continueToPermission(in: windowID)
            }
            .buttonStyle(SealButtonStyle(kind: .wax))
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("permission.continue")
        }
    }
}

private struct PrivacyPoint: View {
    var systemImage: String
    var title: String
    var detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: systemImage)
                .frame(width: 20)
                .foregroundStyle(Seal.wax)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Seal.ink)
                Text(detail).font(.system(size: 13)).foregroundStyle(Seal.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Calm recovery when access is denied or needs a relaunch. All other ways
/// to add accounts remain available.
struct CaptureRecoverySheet: View {
    let windowID: UUID
    @Environment(AppModel.self) private var model

    var body: some View {
        let state = model.capture.authorization
        SheetScaffold(title: title(for: state), systemImage: "rectangle.dashed", width: 540) {
            HStack(spacing: 8) {
                Text("Current status:")
                    .foregroundStyle(Seal.ink2)
                Label(state.displayName, systemImage: state == .allowed ? "checkmark.circle" : "xmark.circle")
                    .fontWeight(.medium)
                    .foregroundStyle(state == .allowed ? Seal.good : Seal.wax)
            }
            .accessibilityElement(children: .combine)

            VStack(alignment: .leading, spacing: 8) {
                step(1, "Open System Settings, then choose Privacy & Security.")
                step(2, "Choose Screen & System Audio Recording.")
                step(3, "Turn on MacAuth.")
                step(4, "If macOS asks, quit and reopen MacAuth.")
            }
            .padding(14)
            .paperCard(Seal.paper, radius: 16, elevation: 0.5)

            Text("MacAuth appears in that list only after it has asked for access once. MacAuth never needs Camera, Accessibility, Input Monitoring, Full Disk Access, or microphone access.")
                .foregroundStyle(Seal.ink2)
                .fixedSize(horizontal: false, vertical: true)

            if state == .restartRequired {
                SealNotice(text: "If you’ve already turned MacAuth on, quit and reopen MacAuth so macOS applies the change.", tone: .warning)
            }

            HStack(spacing: 8) {
                Button("Check Again") { model.recheckCaptureAccess(in: windowID) }
                    .accessibilityIdentifier("recovery.checkAgain")
                Button("Quit MacAuth") { NSApp.terminate(nil) }
            }
            .buttonStyle(SealButtonStyle(kind: .paper, size: .small))

            SealDivider()

            Text("Without this permission:")
                .foregroundStyle(Seal.ink2)
            HStack(spacing: 8) {
                Button("Import QR Image…") {
                    model.dismissPresentation()
                    model.importQRImage(in: windowID)
                }
                Button("Enter Setup Key…") { model.present(.manualEntry, in: windowID) }
            }
            .buttonStyle(SealButtonStyle(kind: .paper, size: .small))
        } buttons: {
            Button("Close") { model.dismissPresentation() }
                .keyboardShortcut(.cancelAction)
            Button("Open System Settings") { model.capture.openSystemSettings() }
                .buttonStyle(SealButtonStyle(kind: .wax))
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("recovery.openSettings")
        }
    }

    private func title(for state: CaptureAuthorization) -> String {
        switch state {
        case .restartRequired: "Reopen MacAuth to finish turning on screen scanning"
        case .temporarilyUnavailable: "Screen scanning is temporarily unavailable"
        default: "Screen scanning is turned off"
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number).")
                .monospacedDigit()
                .foregroundStyle(Seal.wax)
                .frame(width: 18, alignment: .trailing)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
