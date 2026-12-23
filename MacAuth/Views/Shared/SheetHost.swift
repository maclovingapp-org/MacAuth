import SwiftUI

/// Routes a window presentation to its sheet.
struct SheetHost: View {
    let presentation: WindowPresentation
    let windowID: UUID

    @Environment(AppModel.self) private var model

    var body: some View {
        content
            .background(WindowCaptureExclusion(excluded: model.preferences.excludeFromScreenCapture))
    }

    @ViewBuilder
    private var content: some View {
        switch presentation.sheet {
        case .scanEducation:
            ScanPermissionSheet(windowID: windowID)
        case .captureRecovery:
            CaptureRecoverySheet(windowID: windowID)
        case let .confirmSingle(pending):
            ConfirmAccountSheet(pending: pending, windowID: windowID)
        case let .confirmBatch(review):
            BatchConfirmSheet(review: review, windowID: windowID)
        case .manualEntry:
            ManualEntrySheet(windowID: windowID)
        case let .importReport(report):
            ImportReportSheet(report: report)
        case let .message(message):
            MessageSheetView(message: message, windowID: windowID)
        case .exportBackup:
            ExportBackupSheet()
        case let .restoreBackup(url):
            RestoreBackupSheet(url: url, windowID: windowID)
        case let .editParameters(id):
            EditParametersSheet(accountID: id)
        case .diagnostics:
            DiagnosticsSheet()
        }
    }
}

struct MessageSheetView: View {
    let message: MessageSheet
    let windowID: UUID
    @Environment(AppModel.self) private var model

    var body: some View {
        SheetScaffold(title: message.title, systemImage: message.systemImage) {
            Text(message.message)
                .fixedSize(horizontal: false, vertical: true)
            if message.offersAlternatives {
                Text("You can also import a QR image, paste a setup link, or enter the setup key yourself.")
                    .foregroundStyle(Seal.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Enter Setup Key…") { model.present(.manualEntry, in: windowID) }
                    Button("Import QR Image…") {
                        model.dismissPresentation()
                        model.importQRImage(in: windowID)
                    }
                }
                .buttonStyle(SealButtonStyle(kind: .paper, size: .small))
            }
        } buttons: {
            Button("OK") { model.dismissPresentation() }
                .buttonStyle(SealButtonStyle(kind: .wax))
                .keyboardShortcut(.defaultAction)
        }
    }
}

struct ImportReportSheet: View {
    let report: ImportReport
    @Environment(AppModel.self) private var model

    var body: some View {
        let summary = report.summary
        SheetScaffold(title: report.title, systemImage: summary.added > 0 ? "checkmark" : "info") {
            VStack(spacing: 10) {
                SealRow("Added", value: "\(summary.added)")
                SealRow("Already in MacAuth (skipped)", value: "\(summary.skippedDuplicates)")
                if summary.invalid > 0 { SealRow("Unsupported or invalid", value: "\(summary.invalid)") }
                if summary.failed > 0 { SealRow("Couldn’t be saved", value: "\(summary.failed)") }
                if summary.cancelled > 0 { SealRow("Not selected", value: "\(summary.cancelled)") }
            }
            .monospacedDigit()
            .padding(14)
            .paperCard(radius: 16, elevation: 0.5)
            if summary.failed > 0 {
                SealNotice(text: "Accounts that couldn’t be saved were not partially added. Your existing accounts were not changed.", tone: .warning)
            }
            if let note = report.note {
                Text(note).fixedSize(horizontal: false, vertical: true)
            }
        } buttons: {
            Button("Done") { model.dismissPresentation() }
                .buttonStyle(SealButtonStyle(kind: .wax))
                .keyboardShortcut(.defaultAction)
        }
    }
}
