import AppKit
import MacAuthCore
import SwiftUI

/// Optional menu bar extra (off by default): a small Sealed Stack of favorites,
/// or recent codes when there are no favorites. Follows Privacy Lock: nothing
/// is shown while locked.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                AppIconImage(size: 22)
                Text("MacAuth")
                    .font(Seal.serif(24, relativeTo: .title2))
                    .foregroundStyle(Seal.ink)
                Spacer()
                if !model.lock.isLocked {
                    Button { model.lock.lockNow() } label: { Image(systemName: "lock") }
                        .buttonStyle(SealRoundButtonStyle(diameter: 30))
                        .sealHelp("Lock MacAuth")
                        .accessibilityLabel("Lock")
                }
            }
            if model.lock.isLocked {
                VStack(spacing: 12) {
                    WaxSeal(mark: .keyhole, size: 64)
                    Text("MacAuth Is Locked")
                        .font(Seal.serif(22, relativeTo: .title3))
                        .foregroundStyle(Seal.ink)
                    Button(model.lock.capability.unlockLabel) {
                        Task { await model.lock.unlock() }
                    }
                    .buttonStyle(SealButtonStyle(kind: .wax))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            } else {
                SealSearchField(text: $query, prompt: "Search", focus: $searchFocused, showsShortcut: false)
                let accounts = visibleAccounts
                if accounts.isEmpty {
                    Text(model.vault.isEmpty ? "No accounts yet." : "No matches.")
                        .foregroundStyle(Seal.ink2)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                } else {
                    ScrollView {
                        LazyVStack(spacing: -18) {
                            ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
                                MiniEnvelope(account: account)
                                    .zIndex(Double(index))
                            }
                        }
                        .padding(.bottom, 18)
                    }
                    .scrollIndicators(.never)
                    .frame(maxHeight: 360)
                }
            }
            HStack {
                Button("Open MacAuth") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                .buttonStyle(SealButtonStyle(kind: .paper, size: .small))
                Spacer()
                Text("Click a code to copy")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Seal.ink3)
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(Seal.desk)
        .sealOverlayHost()
        .background(WindowCaptureExclusion(excluded: model.preferences.excludeFromScreenCapture))
    }

    private var visibleAccounts: [AccountMetadata] {
        let vault = model.vault
        let favorites = vault.accounts(in: .favorites, matching: query)
        if !favorites.isEmpty || !query.isEmpty {
            return Array((query.isEmpty ? favorites : vault.accounts(in: .all, matching: query)).prefix(12))
        }
        let recent = vault.accounts.sorted { ($0.lastUsedAt ?? $0.createdAt) > ($1.lastUsedAt ?? $1.createdAt) }
        return Array(recent.prefix(8))
    }
}

/// A small envelope: seal, names and code. Clicking anywhere copies.
private struct MiniEnvelope: View {
    let account: AccountMetadata
    @Environment(AppModel.self) private var model

    var body: some View {
        let look = Seal.look(for: account.displayIssuer)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Button {
            Task {
                if account.parameters.type == .hotp, model.codes.hotpCodes[account.id] == nil {
                    await model.generateHOTP(for: account.id, copy: true)
                } else {
                    await model.copyCode(for: account.id)
                }
            }
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    if account.parameters.type == .totp {
                        SealCountdownRing(period: account.parameters.period, now: model.codes.now, diameter: 40, decorative: false, lineWidth: 2)
                    }
                    AccountSeal(name: account.displayIssuer, size: 32)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(account.displayIssuer)
                        .font(Seal.serif(18, relativeTo: .headline))
                        .foregroundStyle(Seal.ink)
                        .lineLimit(1)
                    if !account.displayAccount.isEmpty {
                        Text(account.displayAccount)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Seal.ink2)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 6)
                code
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 12 + 18)
            .background {
                shape.fill(look.tint.fill)
                    .overlay(alignment: .top) { EnvelopeFlap(color: look.tint.flap).scaleEffect(0.6, anchor: .top) }
                    .shadow(color: Seal.shadow, radius: 6, y: -3)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .sealHelp("Click to copy")
        .onAppear { model.codes.rowAppeared(account.id) }
        .onDisappear { model.codes.rowDisappeared(account.id) }
        .accessibilityHint("Copies the code")
    }

    @ViewBuilder
    private var code: some View {
        if account.parameters.type == .hotp {
            Text(model.codes.hotpCodes[account.id].map { CodeFormatting.grouped($0.code) } ?? "Generate")
                .font(Seal.code(16))
                .foregroundStyle(Seal.ink2)
        } else if let value = model.codes.code(for: account.id) {
            Text(CodeFormatting.grouped(value))
                .font(Seal.code(18))
                .foregroundStyle(Seal.ink)
                .accessibilityValue(CodeFormatting.spokenDigits(value))
        } else {
            Text(CodeFormatting.placeholder(digits: account.parameters.digits))
                .font(Seal.code(18))
                .foregroundStyle(Seal.ink3)
        }
    }
}
