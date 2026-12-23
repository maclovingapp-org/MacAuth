import AppKit
import MacAuthCore
import MaclovingOnboarding
import SwiftUI

/// MacAuth's first-run pages, drawn by the shared MaclovingOnboarding template
/// in MacAuth's paper-and-wax style.
@MainActor
enum MacAuthOnboarding {
    /// Shows the pages once, on first launch. Never during UI tests.
    static func showIfNeeded(model: AppModel) {
        guard !model.configuration.isUITesting else { return }
        MaclovingOnboarding.showIfNeeded(style: style) { pages(model: model) }
    }

    /// Shows the pages again, from Help or Settings.
    static func show(model: AppModel) {
        MaclovingOnboarding.show(style: style) { pages(model: model) }
    }

    /// Writes light and dark PNGs of every page, for the owner's review.
    static func writeSnapshots(model: AppModel, to directory: URL) throws -> [URL] {
        try MaclovingOnboarding.writeSnapshots(style: style, to: directory) { pages(model: model) }
    }

    @OnboardingBuilder
    static func pages(model: AppModel) -> [OnboardingPage] {
        OnboardingPage.welcome(
            title: "Welcome to MacAuth",
            message: "Your two-factor codes, sealed on this Mac. Secret keys stay in its Keychain, with no account to create. Click a code to copy it."
        ) {
            WelcomeIllustration()
        }
        OnboardingPage.features(
            id: "add",
            title: "Add an account",
            message: "When a service shows a QR code for an authenticator app, choose one of these.",
            symbol: OnboardingSymbol("plus", tint: Color(nsColor: Seal.WaxColor.red.base)),
            items: [
                OnboardingItem(symbol: "qrcode.viewfinder", title: "Scan from Screen", detail: "Pick the window with the QR code. MacAuth reads one still frame and discards it."),
                OnboardingItem(symbol: "photo", title: "Import a QR image", detail: "Use a screenshot or a saved picture of the code."),
                OnboardingItem(symbol: "keyboard", title: "Enter the setup key", detail: "Type the key shown under “Can’t scan the code?”."),
            ]
        )
        OnboardingPage.custom(
            id: "lock",
            title: "Keep codes private",
            message: "You can change these later in Settings.",
            symbol: OnboardingSymbol("lock", tint: Color(nsColor: Seal.WaxColor.red.base))
        ) {
            OnboardingChoices(model: model)
        }
        OnboardingPage.done(
            title: "You’re ready",
            message: "Scan your first QR code with the red button at the bottom of the window.",
            items: [
                OnboardingItem(symbol: "magnifyingglass", title: "Find a code fast", detail: "Press ⌘F and type the service name."),
                OnboardingItem(symbol: "envelope.open", title: "Open an envelope", detail: "Click an account to see its details, favorite it or move it to a group."),
            ],
            finishTitle: "Open MacAuth"
        ) {
            WaxSeal(mark: .keyhole, size: 76)
                .padding(.vertical, 4)
        }
    }

    static var style: OnboardingStyle {
        var style = OnboardingStyle()
        style.titleFont = Seal.serif(40, relativeTo: .largeTitle)
        style.messageFont = .system(size: 15)
        style.itemTitleFont = .system(size: 14, weight: .semibold)
        style.bodyFont = .system(size: 13.5)
        style.noteFont = .system(size: 12.5)
        style.primaryText = Seal.ink
        style.secondaryText = Seal.ink2
        style.accent = Seal.wax
        style.groupBackground = Seal.paper
        style.separator = Seal.line
        style.cornerRadius = 16
        style.background = AnyView(Seal.desk)
        style.primaryButton = OnboardingButtonStyle(SealButtonStyle(kind: .wax, size: .large))
        style.secondaryButton = OnboardingButtonStyle(SealButtonStyle(kind: .paper, size: .large))
        style.pageTransition = { forward in
            .asymmetric(
                insertion: .move(edge: forward ? .bottom : .top).combined(with: .opacity),
                removal: .opacity
            )
        }
        return style
    }
}

/// A small live stack of three envelopes, like the main window.
private struct WelcomeIllustration: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(spacing: -18) {
                ForEach(Array(Self.samples.enumerated()), id: \.offset) { index, sample in
                    sampleCard(sample, now: context.date)
                        .zIndex(Double(index))
                }
            }
            .frame(width: 300)
            .padding(.top, 2)
        }
        .accessibilityElement()
        .accessibilityLabel("Three sample accounts, each sealed in an envelope with its code")
    }

    private static let samples = [("Example Mail", "you@example.com", "482 913"), ("Sample Bank", "Personal", "071 554")]

    private func sampleCard(_ sample: (String, String, String), now: Date) -> some View {
        let look = Seal.look(for: sample.0)
        return HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text(sample.0).font(Seal.serif(18)).foregroundStyle(Seal.ink)
                Text(sample.2).font(Seal.code(19)).foregroundStyle(Seal.ink).padding(.top, 2)
            }
            Spacer()
            ZStack {
                SealCountdownRing(period: 30, now: now, diameter: 48, decorative: false, lineWidth: 2.5)
                AccountSeal(name: sample.0, size: 38)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 10 + 18)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(look.tint.fill)
                .overlay(alignment: .top) { EnvelopeFlap(color: look.tint.flap).scaleEffect(0.8, anchor: .top) }
                .shadow(color: Seal.shadow, radius: 8, y: -4)
        }
    }
}

/// Privacy Lock and the menu bar, with MacAuth's own switches.
private struct OnboardingChoices: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: Binding(
                get: { model.preferences.lockPolicy.isEnabled },
                set: { enabled in
                    var policy = model.preferences.lockPolicy
                    policy.isEnabled = enabled
                    model.setLockPolicy(policy)
                }
            )) {
                choice("Require Touch ID to view codes", "Codes stay hidden until you unlock.")
            }
            .disabled(!model.lock.capability.isAvailable)
            SealDivider()
            Toggle(isOn: Binding(
                get: { model.preferences.showMenuBarExtra },
                set: { model.preferences.showMenuBarExtra = $0 }
            )) {
                choice("Show MacAuth in the menu bar", "Copy a favorite code without opening the window.")
            }
            if model.sync.unavailableReason == nil {
                SealDivider()
                Toggle(isOn: Binding(
                    get: { model.sync.isEnabled },
                    set: { enabled in Task { await model.setSyncEnabled(enabled) } }
                )) {
                    choice("Sync with iCloud", "The same accounts on all your Macs, end to end encrypted.")
                }
            }
        }
        .toggleStyle(SealSwitchStyle())
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .paperCard(radius: 18, elevation: 0.6)
        .frame(maxWidth: 440)
    }

    private func choice(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Seal.ink)
            Text(detail).font(.system(size: 12.5)).foregroundStyle(Seal.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }
}
