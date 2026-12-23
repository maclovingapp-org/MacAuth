import SwiftUI

/// First-run surface inside the stack: three ways to add an account and one
/// sentence on privacy.
struct EmptyStateView: View {
    let windowID: UUID
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                ForEach(0..<3) { index in
                    Circle()
                        .stroke(Seal.ink.opacity(0.09 - Double(index) * 0.025),
                                style: StrokeStyle(lineWidth: 2, dash: [CGFloat(6 + index * 3), CGFloat(7 + index * 3)]))
                        .frame(width: CGFloat(130 + index * 34), height: CGFloat(130 + index * 34))
                }
                WaxSeal(mark: .keyhole, size: 96)
            }
            .frame(height: 190)
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("Add your first account")
                    .font(Seal.serif(32, relativeTo: .title))
                    .foregroundStyle(Seal.ink)
                Text("Your secret keys stay on this Mac, protected by the Keychain.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Seal.ink2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 10) {
                Button { model.beginScan(in: windowID) } label: {
                    Label("Scan from Screen", systemImage: "qrcode.viewfinder")
                }
                .buttonStyle(SealButtonStyle(kind: .wax, size: .large, fullWidth: true))
                .accessibilityIdentifier("empty.scan")

                Button { model.importQRImage(in: windowID) } label: {
                    Label("Import QR Images", systemImage: "photo")
                }
                .buttonStyle(SealButtonStyle(kind: .paper, size: .large, fullWidth: true))
                .accessibilityIdentifier("empty.import")
                Button { model.present(.manualEntry, in: windowID) } label: {
                    Label("Enter Setup Key", systemImage: "keyboard")
                }
                .buttonStyle(SealButtonStyle(kind: .paper, size: .large, fullWidth: true))
                .accessibilityIdentifier("empty.manual")
            }
            .frame(maxWidth: 300)

            Button("Restore from an encrypted backup…") { model.chooseBackupToRestore(in: windowID) }
                .buttonStyle(SealButtonStyle(kind: .quiet))
        }
        .padding(.horizontal, 30)
        .padding(.bottom, 100)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
