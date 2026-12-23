import AppKit
import MacAuthCore
import SwiftUI

/// One account as a sealed envelope: its paper tint, a flap notch, the service in
/// serif, the account, a large code you click to copy, and its wax seal with
/// the countdown pressed around it.
struct EnvelopeCard: View {
    let account: AccountMetadata
    var isSelected: Bool
    var onOpen: (EventModifiers) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let look = Seal.look(for: account.displayIssuer)
        let shape = RoundedRectangle(cornerRadius: Seal.cardRadius, style: .continuous)
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(account.displayIssuer)
                        .font(Seal.serif(25, relativeTo: .title2))
                        .foregroundStyle(Seal.ink)
                        .lineLimit(1)
                    if account.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Seal.wax)
                            .accessibilityLabel("Favorite")
                    }
                }
                if !account.displayAccount.isEmpty {
                    Text(account.displayAccount)
                        .font(.system(size: 13))
                        .foregroundStyle(Seal.ink2)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                        .truncationMode(.middle)
                }
                CodeBlock(account: account)
                    .padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            .zIndex(2)

            if model.preferences.showIssuerMarks {
                SealWithTimer(account: account)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 24)
        .padding(.bottom, 22 + Seal.cardOverlap)
        .frame(minHeight: 150 + Seal.cardOverlap - 10)
        .clipShape(shape)
        .background {
            shape.fill(look.tint.fill)
                .overlay(alignment: .top) { EnvelopeFlap(color: look.tint.flap) }
                .overlay(shape.strokeBorder(Seal.sheen, lineWidth: 1).mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center)))
                .shadow(color: Seal.shadow, radius: 11, y: -5)
        }
        .overlay {
            if isSelected {
                shape.strokeBorder(Seal.wax, lineWidth: 2)
                    .padding(.bottom, Seal.cardOverlap - 6)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(shape)
        .onTapGesture { onOpen(NSEvent.modifierFlags.eventModifiers) }
        .onAppear { model.codes.rowAppeared(account.id) }
        .onDisappear { model.codes.rowDisappeared(account.id) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityName)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityAction(named: "Open") { onOpen([]) }
        .accessibilityAction(named: account.parameters.type == .hotp ? "Generate and copy next code" : "Copy code") {
            Task {
                if account.parameters.type == .hotp {
                    await model.generateHOTP(for: account.id, copy: true)
                } else {
                    await model.copyCode(for: account.id)
                }
            }
        }
        .accessibilityAction(named: account.isFavorite ? "Remove from favorites" : "Add to favorites") {
            Task { try? await model.vault.setFavorite([account.id], !account.isFavorite) }
        }
    }

    private var accessibilityName: String {
        let parts = [account.displayIssuer, account.displayAccount].filter { !$0.isEmpty }
        return parts.joined(separator: ", ") + (account.isFavorite ? ", favorite" : "")
    }
}

/// The darker notch at the top of an envelope, where the flap meets the paper.
struct EnvelopeFlap: View {
    var color: Color

    var body: some View {
        FlapShape()
            .fill(color)
            .frame(width: 120, height: 16)
            .opacity(0.9)
            .accessibilityHidden(true)
    }

    private struct FlapShape: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.58, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.42, y: rect.maxY))
            path.closeSubpath()
            return path
        }
    }
}

/// The account's seal, the countdown ring around it and the seconds badge.
struct SealWithTimer: View {
    let account: AccountMetadata
    var sealSize: CGFloat = 84
    @Environment(AppModel.self) private var model

    var body: some View {
        let isTOTP = account.parameters.type == .totp && !model.vault.isSecretMissing(account.id)
        ZStack {
            if isTOTP, model.preferences.countdownStyle == .ring {
                SealCountdownRing(period: account.parameters.period, now: model.codes.now,
                                  diameter: sealSize + 22, decorative: true)
            }
            AccountSeal(name: account.displayIssuer, size: sealSize)
        }
        .frame(width: sealSize + 12, height: sealSize + 12)
        .overlay(alignment: .bottomTrailing) {
            if isTOTP {
                SecondsBadge(period: account.parameters.period, now: model.codes.now)
                    .offset(x: 4, y: 2)
            } else if account.parameters.type == .hotp, let display = model.codes.hotpCodes[account.id] {
                Text("#\(display.counter)")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(Seal.ink)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Seal.paper, in: Capsule())
                    .shadow(color: Seal.shadow, radius: 3, y: 2)
                    .accessibilityLabel("Counter \(display.counter)")
            }
        }
    }
}

/// The code. Clicking it copies (for TOTP), the same as the copy icon beside it.
struct CodeBlock: View {
    let account: AccountMetadata
    var size: CGFloat?
    @Environment(AppModel.self) private var model

    var body: some View {
        let size = size ?? model.preferences.codeSize.pointSize
        Group {
            if model.vault.isSecretMissing(account.id) {
                SealNotice(text: "Secret missing. Restore it from a backup or add the account again.", tone: .warning)
            } else if account.parameters.type == .hotp {
                hotpBlock(size: size)
            } else if let code = model.codes.code(for: account.id) {
                Button {
                    Task { await model.copyCode(for: account.id) }
                } label: {
                    HStack(spacing: 8) {
                        Text(CodeFormatting.grouped(code))
                            .font(Seal.code(size))
                            .foregroundStyle(Seal.ink)
                            .fixedSize()
                            .accessibilityLabel("Code")
                            .accessibilityValue(CodeFormatting.spokenDigits(code))
                            .accessibilityIdentifier("code.\(account.id.uuidString)")
                        CopyGlyph(account: account)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .sealHelp("Click to copy")
                .accessibilityHint("Copies the code")
            } else if model.codes.unavailable[account.id] != nil {
                SealNotice(text: "Unavailable while the Keychain is locked. Your account is safe.", tone: .note)
            } else {
                Text(CodeFormatting.placeholder(digits: account.parameters.digits))
                    .font(Seal.code(size))
                    .foregroundStyle(Seal.ink3)
                    .accessibilityLabel("Loading code")
            }
        }
        .transaction { $0.animation = nil }
    }

    @ViewBuilder
    private func hotpBlock(size: CGFloat) -> some View {
        if let display = model.codes.hotpCodes[account.id] {
            Button {
                Task { await model.copyCode(for: account.id) }
            } label: {
                HStack(spacing: 8) {
                    Text(CodeFormatting.grouped(display.code))
                        .font(Seal.code(size))
                        .foregroundStyle(Seal.ink)
                        .fixedSize()
                        .accessibilityLabel("Code")
                        .accessibilityValue(CodeFormatting.spokenDigits(display.code))
                        .accessibilityIdentifier("code.\(account.id.uuidString)")
                    CopyGlyph(account: account)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sealHelp("Click to copy")
        } else {
            HStack(spacing: 10) {
                Text(CodeFormatting.placeholder(digits: account.parameters.digits))
                    .font(Seal.code(size))
                    .foregroundStyle(Seal.ink3)
                    .accessibilityHidden(true)
                Button {
                    Task { await model.generateHOTP(for: account.id, copy: false) }
                } label: {
                    Label("Generate", systemImage: "arrow.clockwise")
                }
                .buttonStyle(SealButtonStyle(kind: .paper, size: .small))
                .sealHelp("Generates the next code and advances the counter. Only generate a code when you’re about to use it.")
                .accessibilityIdentifier("hotp.generate.\(account.id.uuidString)")
            }
        }
    }
}

/// The small copy icon after a code. It is its own button for VoiceOver and tests.
private struct CopyGlyph: View {
    let account: AccountMetadata
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            Task {
                if account.parameters.type == .hotp, model.codes.hotpCodes[account.id] == nil {
                    await model.generateHOTP(for: account.id, copy: true)
                } else {
                    await model.copyCode(for: account.id)
                }
            }
        } label: {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Seal.ink3)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Copy code")
        .accessibilityIdentifier("copy.\(account.id.uuidString)")
    }
}

extension NSEvent.ModifierFlags {
    var eventModifiers: EventModifiers {
        var result: EventModifiers = []
        if contains(.command) { result.insert(.command) }
        if contains(.shift) { result.insert(.shift) }
        if contains(.option) { result.insert(.option) }
        if contains(.control) { result.insert(.control) }
        return result
    }
}
