import SwiftUI

/// A quiet confirmation in an ink capsule above the toolbar, e.g. "Added securely".
struct ToastOverlay: View {
    var bottomPadding: CGFloat = 96
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let toasts = model.toasts
        ZStack {
            if let toast = toasts.current {
                HStack(spacing: 10) {
                    Image(systemName: toast.systemImage)
                        .foregroundStyle(iconColor(toast.style))
                    Text(toast.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Seal.paper)
                    if case let .undo(actionTitle) = toast.style {
                        Button(actionTitle) { toasts.performUndo() }
                            .buttonStyle(.plain)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Seal.waxSoft)
                            .keyboardShortcut("z", modifiers: .command)
                            .accessibilityIdentifier("toast.undo")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Seal.ink, in: Capsule())
                .shadow(color: Seal.shadowStrong, radius: 12, y: 6)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                // Contain, not combine, so VoiceOver and UI tests can reach Undo on its own.
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("toast")
            }
        }
        .padding(.bottom, bottomPadding)
        .softAnimation(toasts.current?.id, reduceMotion: reduceMotion)
        .onChange(of: toasts.current?.id) { _, _ in
            if let title = toasts.current?.title {
                AccessibilityNotification.Announcement(title).post()
            }
        }
    }

    private func iconColor(_ style: Toast.Style) -> Color {
        switch style {
        case .success: Seal.good
        case .info, .undo: Seal.paper3
        case .warning: Seal.caution
        }
    }
}

/// Notes above the stack: recovery-code reminder, clock change and Keychain availability.
struct BannerStack: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 8) {
            if model.vault.reconciliation?.deferred == true {
                Banner(
                    systemImage: "lock.trianglebadge.exclamationmark",
                    text: "The Keychain is locked or unavailable, so codes can’t be shown yet. Your accounts are safe.",
                    actionTitle: "Try Again"
                ) { Task { await model.vault.load() } }
            }
            if model.codes.clockChangeDetected {
                Banner(
                    systemImage: "clock.badge.exclamationmark",
                    text: "Your Mac’s clock changed. Verification codes depend on the correct time in Date & Time settings.",
                    actionTitle: "Dismiss"
                ) { model.codes.dismissClockHint() }
            }
            if model.showsRecoveryReminder {
                Banner(
                    systemImage: "key.viewfinder",
                    text: "Keep each service’s recovery codes somewhere separate from this Mac, such as a password manager or printed copy.",
                    actionTitle: "Got It"
                ) { model.preferences.dismissedRecoveryReminder = true }
            }
        }
        .padding(.bottom, 8)
    }
}

struct Banner: View {
    var systemImage: String
    var text: String
    var actionTitle: String
    var action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: systemImage)
                    .foregroundStyle(Seal.wax)
                    .accessibilityHidden(true)
                Text(text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Seal.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(actionTitle, action: action)
                    .buttonStyle(SealButtonStyle(kind: .paper, size: .small))
            }
        }
        .padding(14)
        .paperCard(Seal.paper, radius: 16, elevation: 0.6)
        .accessibilityElement(children: .contain)
    }
}
