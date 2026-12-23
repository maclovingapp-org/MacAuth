import MacAuthCore
import SwiftUI

/// "Enter Setup Key": immediate validation and a live code preview.
struct ManualEntrySheet: View {
    let windowID: UUID
    @Environment(AppModel.self) private var model
    @State private var entry = ManualEntry()
    @State private var showsAdvanced = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var duplicate: AccountMetadata?
    @FocusState private var focusedField: ManualEntry.Field?

    var body: some View {
        let validation = entry.validate()
        SheetScaffold(title: "Enter Setup Key", systemImage: "keyboard", width: 500) {
            Text("Use the key the service shows under “Can’t scan the code?” or “Enter a setup key.” It’s stored only in this Mac’s Keychain.")
                .foregroundStyle(Seal.ink2)
                .fixedSize(horizontal: false, vertical: true)

            SealField(title: "Service", text: $entry.issuer, prompt: "e.g. Example Mail", identifier: "manual.service")
                .focused($focusedField, equals: .name)
            SealField(title: "Account", text: $entry.accountName, prompt: "e.g. name@example.com", identifier: "manual.account")
            fieldError(validation.errors[.name], visible: !entry.issuer.isEmpty || !entry.accountName.isEmpty)

            SealField(title: "Setup key", text: $entry.secretText, prompt: "Letters A–Z and digits 2–7",
                      isSecure: true, monospaced: true, identifier: "manual.secret")
                .focused($focusedField, equals: .secret)
            fieldError(validation.errors[.secret], visible: !entry.secretText.isEmpty)

            SealDisclosure(title: "Advanced", isExpanded: $showsAdvanced) {
                labelled("Type") {
                    SealSegments(title: "Type", selection: $entry.type, options: [
                        SealOption(value: .totp, title: "Time-based"),
                        SealOption(value: .hotp, title: "Counter-based"),
                    ])
                }
                labelled("Algorithm") {
                    SealChooser(title: "Algorithm", selection: $entry.algorithm,
                                options: OTPAlgorithm.allCases.map { SealOption(value: $0, title: $0.displayName) })
                }
                labelled("Digits") {
                    SealSegments(title: "Digits", selection: $entry.digits, options: [
                        SealOption(value: .six, title: "6"), SealOption(value: .eight, title: "8"),
                    ])
                }
                if entry.type == .totp {
                    SealField(title: "Period (seconds)", text: $entry.periodText)
                    fieldError(validation.errors[.period], visible: true)
                } else {
                    SealField(title: "Starting counter", text: $entry.counterText)
                    fieldError(validation.errors[.counter], visible: true)
                }
                Text("Only change these if the service tells you to. Most services use time-based, SHA-1, 6 digits, 30 seconds.")
                    .font(.system(size: 12))
                    .foregroundStyle(Seal.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let draft = validation.draft {
                HStack(alignment: .center) {
                    ParameterSummary(parameters: draft.parameters)
                    if draft.parameters.type == .totp {
                        LivePreview(draft: draft)
                    }
                }
                ForEach(Array(draft.warnings.enumerated()), id: \.offset) { _, warning in
                    SealNotice(text: warning.message, tone: .warning)
                }
            }

            if let duplicate {
                SealNotice(text: "This key is already in MacAuth as “\(duplicate.displayIssuer)”.", tone: .warning)
            }
            if let errorMessage {
                SealNotice(text: errorMessage, tone: .error)
            }
        } buttons: {
            Button("Cancel") { model.dismissPresentation() }
                .keyboardShortcut(.cancelAction)
            Button(duplicate == nil ? "Add Account" : "Add Anyway") {
                guard let draft = validation.draft else { return }
                save(draft)
            }
            .buttonStyle(SealButtonStyle(kind: .wax))
            .keyboardShortcut(.defaultAction)
            .disabled(!validation.isValid || isSaving)
            .accessibilityIdentifier("manual.add")
        }
        .onAppear { focusedField = .name }
        .onDisappear { entry = ManualEntry() }
    }

    private func labelled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(title).font(.system(size: 13.5)).foregroundStyle(Seal.ink)
            Spacer()
            content()
        }
    }

    @ViewBuilder
    private func fieldError(_ message: String?, visible: Bool) -> some View {
        if let message, visible {
            SealNotice(text: message, tone: .error)
        }
    }

    private func save(_ draft: ProvisioningDraft) {
        isSaving = true
        Task {
            if duplicate == nil, let existing = await model.vault.duplicate(of: draft) {
                duplicate = existing
                isSaving = false
                return
            }
            errorMessage = await model.confirmAdd(
                draft,
                options: AddOptions(allowDuplicate: duplicate != nil),
                in: windowID
            )
            isSaving = false
        }
    }
}

/// A section that opens and closes, with a turning chevron.
struct SealDisclosure<Content: View>: View {
    var title: String
    @Binding var isExpanded: Bool
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    Text(title).font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(Seal.ink2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            if isExpanded {
                VStack(alignment: .leading, spacing: 12) { content }
                    .padding(14)
                    .paperCard(Seal.paper, radius: 16, elevation: 0.5)
            }
        }
    }
}

/// Advanced OTP parameter changes, behind an explicit warning.
struct EditParametersSheet: View {
    let accountID: UUID
    @Environment(AppModel.self) private var model
    @State private var algorithm: OTPAlgorithm = .sha1
    @State private var digits: OTPDigits = .six
    @State private var periodText = "30"
    @State private var acknowledged = false
    @State private var errorMessage: String?

    var body: some View {
        let account = model.vault.account(accountID)
        SheetScaffold(title: "Change Code Settings", systemImage: "exclamationmark", width: 480) {
            Text("Changing these settings makes MacAuth generate different codes. Only change them if the service’s setup instructions list different values. Otherwise sign-in will fail.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Algorithm")
                    Spacer()
                    SealChooser(title: "Algorithm", selection: $algorithm,
                                options: OTPAlgorithm.allCases.map { SealOption(value: $0, title: $0.displayName) })
                }
                HStack {
                    Text("Digits")
                    Spacer()
                    SealSegments(title: "Digits", selection: $digits, options: [
                        SealOption(value: .six, title: "6"), SealOption(value: .eight, title: "8"),
                    ])
                }
                if account?.parameters.type == .totp {
                    SealField(title: "Period (seconds)", text: $periodText)
                }
            }
            .padding(14)
            .paperCard(Seal.paper, radius: 16, elevation: 0.5)
            Toggle("I understand this changes the codes MacAuth generates", isOn: $acknowledged)
                .toggleStyle(SealCheckboxStyle())
            if let errorMessage {
                SealNotice(text: errorMessage, tone: .error)
            }
        } buttons: {
            Button("Cancel") { model.dismissPresentation() }
                .keyboardShortcut(.cancelAction)
            Button("Save") { save(account) }
                .buttonStyle(SealButtonStyle(kind: .wax))
                .keyboardShortcut(.defaultAction)
                .disabled(!acknowledged || account == nil)
        }
        .onAppear {
            guard let account else { return }
            algorithm = account.parameters.algorithm
            digits = account.parameters.digits
            periodText = String(account.parameters.period)
        }
    }

    private func save(_ account: AccountMetadata?) {
        guard let account else { return }
        var parameters = account.parameters
        parameters.algorithm = algorithm
        parameters.digits = digits
        if parameters.type == .totp {
            guard let period = Int(periodText), OTPParameters.periodRange.contains(period) else {
                errorMessage = "Use a period from \(OTPParameters.periodRange.lowerBound) to \(OTPParameters.periodRange.upperBound) seconds."
                return
            }
            parameters.period = period
        }
        Task {
            do throws(RepositoryError) {
                try await model.vault.updateParameters(account.id, to: parameters)
                model.codes.invalidate(account.id)
                model.dismissPresentation()
            } catch {
                errorMessage = error.message
            }
        }
    }
}
