import SwiftUI

/// The single surface shown while MacAuth is locked: a sealed envelope. No codes,
/// names, counts, or search results exist in the view hierarchy.
struct LockView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let lock = model.lock
        VStack(spacing: 22) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Seal.Tint.cream.fill)
                    .overlay(alignment: .top) { EnvelopeFlap(color: Seal.Tint.cream.flap).scaleEffect(x: 2.2, y: 5, anchor: .top) }
                    .frame(width: 250, height: 170)
                    .shadow(color: Seal.shadow, radius: 14, y: 8)
                WaxSeal(mark: .keyhole, size: 104)
                    .offset(y: 8)
            }
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("MacAuth Is Locked")
                    .font(Seal.serif(34, relativeTo: .largeTitle))
                    .foregroundStyle(Seal.ink)
                    .accessibilityAddTraits(.isHeader)
                Text("Your verification codes are hidden until you unlock.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Seal.ink2)
                    .multilineTextAlignment(.center)
            }

            Button {
                Task { await lock.unlock() }
            } label: {
                Label(lock.capability.unlockLabel, systemImage: lock.capability.systemImage)
                    .frame(minWidth: 200)
            }
            .buttonStyle(SealButtonStyle(kind: .wax, size: .large))
            .keyboardShortcut(.defaultAction)
            .disabled(lock.isAuthenticating)
            .accessibilityIdentifier("lock.unlock")

            if let failure = lock.lastFailure {
                SealNotice(text: failure, tone: .error)
                    .frame(maxWidth: 320)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Seal.desk)
        .onAppear { lock.refreshCapability() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lockSurface")
    }
}
