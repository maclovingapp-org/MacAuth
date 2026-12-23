import MacAuthCore
import SwiftUI

/// An opened envelope: the account as a letter, with its big code, its details
/// (edited and saved explicitly), its code settings, its setup key and Delete.
struct AccountLetter: View {
    let accountID: UUID
    let windowID: UUID
    let close: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        if let account = model.vault.account(accountID) {
            LetterBody(account: account, windowID: windowID, close: close)
                .id(account.id)
        }
    }
}

private struct LetterBody: View {
    let account: AccountMetadata
    let windowID: UUID
    let close: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(SealOverlayCenter.self) private var overlay
    @State private var issuer: String
    @State private var accountName: String
    @State private var groupID: UUID?
    @State private var note: String
    @State private var saveError: String?

    init(account: AccountMetadata, windowID: UUID, close: @escaping () -> Void) {
        self.account = account
        self.windowID = windowID
        self.close = close
        _issuer = State(initialValue: account.issuer)
        _accountName = State(initialValue: account.accountName)
        _groupID = State(initialValue: account.groupID)
        _note = State(initialValue: account.note)
    }

    private var isDirty: Bool {
        issuer != account.issuer || accountName != account.accountName || groupID != account.groupID || note != account.note
    }

    var body: some View {
        let look = Seal.look(for: account.displayIssuer)
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    letterHead
                    detailsSection
                    codeSection
                    setupKeySection
                    deleteSection
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 26)
            }
            .scrollIndicators(.never)
        }
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 26, bottomLeadingRadius: 14, bottomTrailingRadius: 14, topTrailingRadius: 26, style: .continuous)
                .fill(Seal.window)
                .overlay(alignment: .top) {
                    UnevenRoundedRectangle(topLeadingRadius: 26, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 26, style: .continuous)
                        .fill(look.tint.fill)
                        .frame(height: 300)
                        .overlay(alignment: .top) { EnvelopeFlap(color: look.tint.flap) }
                        .mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
                }
                .shadow(color: Seal.shadowStrong, radius: 24, y: -4)
        }
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 26, bottomLeadingRadius: 14, bottomTrailingRadius: 14, topTrailingRadius: 26, style: .continuous))
        .overlay(alignment: .topTrailing) {
            Button(action: close) { Image(systemName: "xmark") }
                .buttonStyle(SealRoundButtonStyle(diameter: 32))
                .keyboardShortcut(.cancelAction)
                .sealHelp("Close (Esc)")
                .accessibilityLabel("Close")
                .accessibilityIdentifier("letter.close")
                .padding(14)
        }
        .padding(.horizontal, 8)
        .padding(.top, 36)
        .padding(.bottom, 8)
        .onChange(of: account) { old, new in
            // Follow outside changes for fields not edited here.
            if issuer == old.issuer { issuer = new.issuer }
            if accountName == old.accountName { accountName = new.accountName }
            if groupID == old.groupID { groupID = new.groupID }
            if note == old.note { note = new.note }
        }
        .onAppear { model.codes.rowAppeared(account.id) }
        .onDisappear { model.codes.rowDisappeared(account.id) }
    }

    // MARK: Head

    private var letterHead: some View {
        VStack(spacing: 12) {
            if let group = model.vault.group(account.groupID) {
                Text(group.name.uppercased())
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(Seal.ink2)
            }
            ZStack {
                if account.parameters.type == .totp, !model.vault.isSecretMissing(account.id) {
                    SealCountdownRing(period: account.parameters.period, now: model.codes.now, diameter: 128, decorative: true, lineWidth: 3.5)
                }
                AccountSeal(name: account.displayIssuer, size: 104)
            }
            .frame(height: 150)
            VStack(spacing: 2) {
                Text(account.displayIssuer)
                    .font(Seal.serif(36, relativeTo: .largeTitle))
                    .foregroundStyle(Seal.ink)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                if !account.displayAccount.isEmpty {
                    Text(account.displayAccount)
                        .font(.system(size: 13.5))
                        .foregroundStyle(Seal.ink2)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                }
            }
            LetterCode(account: account)
                .padding(.top, 6)
            HStack(spacing: 10) {
                Button {
                    Task {
                        if account.parameters.type == .hotp, model.codes.hotpCodes[account.id] == nil {
                            await model.generateHOTP(for: account.id, copy: true)
                        } else {
                            await model.copyCode(for: account.id)
                        }
                    }
                } label: {
                    Label("Copy Code", systemImage: "doc.on.doc")
                }
                .buttonStyle(SealButtonStyle(kind: .wax, size: .large))
                .disabled(model.vault.isSecretMissing(account.id))
                .accessibilityIdentifier("letter.copy")
                Button {
                    Task { try? await model.vault.setFavorite([account.id], !account.isFavorite) }
                } label: {
                    Label(account.isFavorite ? "Favorite" : "Add to Favorites", systemImage: account.isFavorite ? "star.fill" : "star")
                }
                .buttonStyle(SealButtonStyle(kind: .paper, size: .large))
                .accessibilityIdentifier("letter.favorite")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 10)
    }

    // MARK: Details

    private var detailsSection: some View {
        SealSection(title: "Details") {
            SealField(title: "Service", text: $issuer, prompt: "e.g. Example Mail")
            SealField(title: "Account", text: $accountName, prompt: "e.g. name@example.com")
            HStack {
                Text("Group").font(.system(size: 13.5)).foregroundStyle(Seal.ink)
                Spacer()
                SealChooser(title: "Group", selection: $groupID, options: groupOptions)
            }
            SealField(title: "Note", text: $note, prompt: "Optional", axis: .vertical)
            if isDirty {
                HStack(spacing: 10) {
                    if let saveError {
                        SealNotice(text: saveError, tone: .error)
                    }
                    Spacer()
                    Button("Revert", action: revert)
                        .buttonStyle(SealButtonStyle(kind: .paper))
                    Button("Save Changes", action: save)
                        .buttonStyle(SealButtonStyle(kind: .wax))
                        .keyboardShortcut(.defaultAction)
                        .disabled(issuer.trimmingCharacters(in: .whitespaces).isEmpty
                                  && accountName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private var groupOptions: [SealOption<UUID?>] {
        [SealOption(value: nil, title: "None")] + model.vault.groups.map { SealOption(value: $0.id, title: $0.name) }
    }

    // MARK: Code

    private var codeSection: some View {
        SealSection(title: "Code") {
            SealRow("Type", value: account.parameters.type.displayName)
            SealRow("Algorithm", value: account.parameters.algorithm.displayName)
            SealRow("Digits", value: "\(account.parameters.digits.rawValue)")
            if account.parameters.type == .totp {
                SealRow("Refreshes every", value: "\(account.parameters.period) seconds")
            } else {
                SealRow(title: "Next counter") {
                    HStack(spacing: 8) {
                        Text("\(account.parameters.counter)").monospacedDigit()
                        Button("Edit…", action: editCounter)
                            .buttonStyle(SealButtonStyle(kind: .paper, size: .small))
                    }
                }
            }
            SealRow("Added", value: account.createdAt.formatted(date: .abbreviated, time: .shortened))
            if let lastUsed = account.lastUsedAt {
                SealRow("Last copied", value: lastUsed.formatted(.relative(presentation: .named)))
            }
            Button("Change Code Settings…") { model.present(.editParameters(account.id), in: windowID) }
                .buttonStyle(SealButtonStyle(kind: .paper, size: .small))
        }
    }

    // MARK: Setup key

    private var setupKeySection: some View {
        SealSection(title: "Setup Key", footer: "Anyone with this key can generate your codes. MacAuth asks for Touch ID or your password first.") {
            if let revealed = model.revealedSecret, revealed.accountID == account.id {
                Text(revealed.groupedKey)
                    .font(.system(size: 13.5, design: .monospaced))
                    .foregroundStyle(Seal.ink)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .pressedWell()
                    .accessibilityLabel("Setup key")
                HStack {
                    Button("Hide") { model.concealSecret() }
                        .buttonStyle(SealButtonStyle(kind: .paper, size: .small))
                    Spacer()
                    Text("Hides automatically in 30 seconds")
                        .font(.system(size: 12))
                        .foregroundStyle(Seal.ink2)
                }
            } else {
                HStack(spacing: 8) {
                    Button("Show Setup Key…") { Task { await model.revealSecret(for: account.id) } }
                    Button("Copy Setup Key…") { Task { await model.copySecret(for: account.id) } }
                }
                .buttonStyle(SealButtonStyle(kind: .paper, size: .small))
            }
        }
    }

    private var deleteSection: some View {
        SealSection(footer: (model.sync.isEnabled ? "This removes it from all your Macs. " : "") + "You can undo for a few seconds. Make sure you can still sign in to the service before deleting.") {
            Button {
                Task { await model.delete([account.id]) }
            } label: {
                Label("Delete Account", systemImage: "trash")
            }
            .buttonStyle(SealButtonStyle(kind: .danger, size: .small))
            .accessibilityIdentifier("letter.delete")
        }
    }

    // MARK: Actions

    private func revert() {
        issuer = account.issuer
        accountName = account.accountName
        groupID = account.groupID
        note = account.note
        saveError = nil
    }

    private func save() {
        var updated = account
        updated.issuer = issuer
        updated.accountName = accountName
        updated.groupID = groupID
        updated.note = note
        Task {
            do throws(RepositoryError) {
                try await model.vault.updateDetails(updated)
                saveError = nil
            } catch {
                saveError = error.message
            }
        }
    }

    private func editCounter() {
        let id = account.id
        overlay.showDialog(SealDialog(
            title: "Edit Counter",
            message: "Only change the counter to resynchronize with the service. A wrong value makes codes stop working until it’s corrected.",
            field: ("Counter", String(account.parameters.counter)),
            confirmTitle: "Save"
        ) { text in
            guard let value = UInt64(text.trimmingCharacters(in: .whitespaces)) else {
                model.toasts.warning("The counter must be a whole number.")
                return false
            }
            Task {
                do throws(RepositoryError) {
                    try await model.vault.setCounter(id, to: value)
                    model.codes.concealHOTP(id)
                } catch {
                    model.toasts.warning(error.message)
                }
            }
            return true
        })
    }
}

/// The code pressed into paper tiles, one per digit.
private struct LetterCode: View {
    let account: AccountMetadata
    @Environment(AppModel.self) private var model

    var body: some View {
        let code: String? = account.parameters.type == .hotp
            ? model.codes.hotpCodes[account.id]?.code
            : model.codes.code(for: account.id)
        let digits = Array(code ?? String(repeating: " ", count: account.parameters.digits.rawValue))
        let tile: CGFloat = digits.count > 6 ? 36 : 44
        HStack(spacing: 6) {
            ForEach(Array(digits.enumerated()), id: \.offset) { index, digit in
                if index == digits.count / 2 { Spacer().frame(width: 8) }
                Text(String(digit))
                    .font(Seal.code(tile * 0.72))
                    .foregroundStyle(code == nil ? Seal.ink3 : Seal.ink)
                    .frame(width: tile, height: tile * 1.25)
                    .pressedWell(radius: 10)
            }
        }
        .transaction { $0.animation = nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Code")
        .accessibilityValue(code.map(CodeFormatting.spokenDigits) ?? "Not generated")
        .accessibilityIdentifier("letter.code")
    }
}
