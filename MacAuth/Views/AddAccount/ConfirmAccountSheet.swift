import MacAuthCore
import SwiftUI

/// Explicit confirmation before anything is saved: parsed parameters,
/// warnings, duplicate notice, editable display names, and destination group.
/// The secret itself is never displayed here.
struct ConfirmAccountSheet: View {
    let pending: PendingAccount
    let windowID: UUID
    @Environment(AppModel.self) private var model
    @State private var issuer: String
    @State private var accountName: String
    @State private var groupID: UUID?
    @State private var isFavorite = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(pending: PendingAccount, windowID: UUID) {
        self.pending = pending
        self.windowID = windowID
        _issuer = State(initialValue: pending.draft.issuer)
        _accountName = State(initialValue: pending.draft.accountName)
    }

    private var parameters: OTPParameters { pending.draft.parameters }
    private var hasName: Bool {
        !issuer.trimmingCharacters(in: .whitespaces).isEmpty || !accountName.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        let name = issuer.isEmpty ? accountName : issuer
        SheetScaffold(title: "Add this account?", width: 500) {
            HStack(spacing: 14) {
                AccountSeal(name: name, size: 58)
                VStack(alignment: .leading, spacing: 2) {
                    Text(issuer.isEmpty ? "Unnamed service" : issuer)
                        .font(Seal.serif(24, relativeTo: .title2))
                    Text(accountName).font(.system(size: 13)).foregroundStyle(Seal.ink2)
                }
                Spacer(minLength: 4)
                if parameters.type == .totp {
                    LivePreview(draft: pending.draft)
                }
            }
            .padding(14)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Seal.look(for: name).tint.fill)
                    .shadow(color: Seal.shadow, radius: 6, y: 3)
            }

            SealField(title: "Service", text: $issuer)
            SealField(title: "Account", text: $accountName)
            HStack {
                Text("Group")
                Spacer()
                SealChooser(title: "Group", selection: $groupID,
                            options: [SealOption(value: nil, title: "None")] + model.vault.groups.map { SealOption(value: $0.id, title: $0.name) })
            }
            Toggle("Favorite", isOn: $isFavorite)
                .toggleStyle(SealSwitchStyle())

            ParameterSummary(parameters: parameters)

            ForEach(Array(pending.draft.warnings.enumerated()), id: \.offset) { _, warning in
                SealNotice(text: warning.message, tone: .warning)
            }

            if let duplicate = pending.duplicate {
                SealNotice(text: "This account is already in MacAuth as “\(duplicate.displayIssuer)\(duplicate.displayAccount.isEmpty ? "" : ", \(duplicate.displayAccount)")”. Adding it again creates a second copy.",
                           tone: .warning, identifier: "confirm.duplicateWarning")
            }

            if let errorMessage {
                SealNotice(text: errorMessage, tone: .error)
            }
        } buttons: {
            Button("Cancel") { model.dismissPresentation() }
                .keyboardShortcut(.cancelAction)
            Button(pending.duplicate == nil ? "Add Account" : "Add Anyway") { save() }
                .buttonStyle(SealButtonStyle(kind: .wax))
                .keyboardShortcut(.defaultAction)
                .disabled(!hasName || isSaving)
                .accessibilityIdentifier("confirm.add")
        }
    }

    private func save() {
        isSaving = true
        var draft = pending.draft
        draft.issuer = issuer
        draft.accountName = accountName
        let options = AddOptions(groupID: groupID, isFavorite: isFavorite, allowDuplicate: pending.duplicate != nil)
        Task {
            errorMessage = await model.confirmAdd(draft, options: options, in: windowID)
            isSaving = false
        }
    }
}

/// Current code for a draft, so the user can compare with the service before
/// saving. Computed locally; refreshes once per second while shown.
struct LivePreview: View {
    let draft: ProvisioningDraft

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let code = (try? OTPGenerator.code(secret: draft.secret, parameters: draft.parameters, at: context.date)) ?? ""
            VStack(alignment: .trailing, spacing: 2) {
                Text(CodeFormatting.grouped(code))
                    .font(Seal.code(22))
                    .foregroundStyle(Seal.ink)
                Text("Preview · \(CodeTiming.secondsRemaining(at: context.date, period: draft.parameters.period))s")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Seal.ink2)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Preview code")
            .accessibilityValue(CodeFormatting.spokenDigits(code))
        }
    }
}

struct ParameterSummary: View {
    let parameters: OTPParameters

    var body: some View {
        HStack(spacing: 16) {
            item("Type", parameters.type == .totp ? "Time-based" : "Counter-based")
            item("Digits", "\(parameters.digits.rawValue)")
            item("Algorithm", parameters.algorithm.displayName)
            if parameters.type == .totp {
                item("Period", "\(parameters.period)s")
            } else {
                item("Counter", "\(parameters.counter)")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pressedWell(radius: 14)
    }

    private func item(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 11)).foregroundStyle(Seal.ink2)
            Text(value).font(.system(size: 13, weight: .semibold)).foregroundStyle(Seal.ink)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Several candidates (multiple QR codes or a transfer code). Only names are
/// listed; secrets are never shown.
struct BatchConfirmSheet: View {
    @State var review: BatchReview
    let windowID: UUID
    @Environment(AppModel.self) private var model
    @State private var groupID: UUID?
    @State private var isSaving = false

    var body: some View {
        let selectedCount = review.items.filter(\.isSelected).count
        SheetScaffold(title: review.title, systemImage: "square.stack.3d.up", width: 540) {
            if let batch = review.batch, batch.batchSize > 1 {
                SealNotice(text: "Transfer code \(batch.displayPosition) of \(batch.batchSize)")
            }
            VStack(spacing: 0) {
                ForEach($review.items) { $item in
                    Toggle(isOn: $item.isSelected) {
                        HStack(spacing: 10) {
                            AccountSeal(name: item.draft.displayTitle, size: 30)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.draft.displayTitle).font(.system(size: 13.5, weight: .medium))
                                Text(detail(for: item))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(item.duplicate == nil ? Seal.ink2 : Seal.caution)
                            }
                        }
                    }
                    .toggleStyle(SealCheckboxStyle())
                    // Duplicates are skipped on import; say so instead of offering a no-op.
                    .disabled(item.duplicate != nil)
                    .opacity(item.duplicate != nil ? 0.55 : 1)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 12)
                    if item.id != review.items.last?.id { SealDivider().padding(.horizontal, 12) }
                }
            }
            .paperCard(Seal.paper, radius: 16, elevation: 0.5)

            if let note = review.note {
                SealNotice(text: note, tone: .warning, identifier: "batch.note")
            }
            if review.skippedUnsupported > 0 {
                SealNotice(text: "\(review.skippedUnsupported) \(review.skippedUnsupported == 1 ? "account uses" : "accounts use") unsupported settings and will be skipped.", tone: .warning)
            }
            HStack {
                Text("Add to group")
                Spacer()
                SealChooser(title: "Add to group", selection: $groupID,
                            options: [SealOption(value: nil, title: "None")] + model.vault.groups.map { SealOption(value: $0.id, title: $0.name) })
            }
        } buttons: {
            Button("Cancel") { model.dismissPresentation() }
                .keyboardShortcut(.cancelAction)
            Button(selectedCount == 1 ? "Add 1 Account" : "Add \(selectedCount) Accounts") {
                isSaving = true
                let review = review
                let groupID = groupID
                Task {
                    await model.confirmBatch(review, groupID: groupID, in: windowID)
                    isSaving = false
                }
            }
            .buttonStyle(SealButtonStyle(kind: .wax))
            .keyboardShortcut(.defaultAction)
            .disabled(selectedCount == 0 || isSaving)
            .accessibilityIdentifier("batch.add")
        }
    }

    private func detail(for item: BatchReview.Item) -> String {
        var parts = [item.draft.parameters.type == .totp ? "Time-based" : "Counter-based", "\(item.draft.parameters.digits.rawValue) digits"]
        if item.duplicate != nil { parts.append("Already in MacAuth") }
        return parts.joined(separator: " · ")
    }
}
