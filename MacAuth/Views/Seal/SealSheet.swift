import SwiftUI

extension View {
    /// Presents `content` as a MacAuth sheet: a sheet of paper that slides up over
    /// a dimmed window, instead of a system sheet.
    func sealSheet<Item: Identifiable, Sheet: View>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> Sheet) -> some View {
        modifier(SealSheetModifier(item: item, sheet: content))
    }

    func sealSheet<Sheet: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Sheet) -> some View {
        sealSheet(item: Binding<PresentedFlag?>(
            get: { isPresented.wrappedValue ? PresentedFlag() : nil },
            set: { if $0 == nil { isPresented.wrappedValue = false } }
        )) { _ in content() }
    }
}

private struct PresentedFlag: Identifiable { let id = "presented" }

private struct SealSheetModifier<Item: Identifiable, Sheet: View>: ViewModifier {
    @Binding var item: Item?
    let sheet: (Item) -> Sheet
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(item == nil)
            .accessibilityHidden(item != nil)
            .overlay {
                ZStack(alignment: .bottom) {
                    if let current = item {
                        Seal.scrim
                            .ignoresSafeArea()
                            .transition(.opacity)
                            .accessibilityHidden(true)
                        sheet(current)
                            .id(current.id)
                            .frame(maxWidth: .infinity)
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                            .accessibilityAddTraits(.isModal)
                    }
                }
                .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.42, dampingFraction: 0.88), value: item?.id)
            }
    }
}

/// The paper a sheet is written on: a serif title with an optional seal or symbol,
/// scrolling content, and a row of buttons at the bottom.
struct SheetScaffold<Content: View, Buttons: View>: View {
    var title: String
    var systemImage: String?
    var width: Double = 480
    @ViewBuilder var content: Content
    @ViewBuilder var buttons: Buttons

    var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(spacing: 0) {
                handle
                page
                buttonRow
            }
            VStack(spacing: 0) {
                handle
                ScrollView { page }
                    .scrollIndicators(.never)
                buttonRow
            }
        }
        .frame(maxWidth: min(width, Seal.windowWidth - 16))
        .background(alignment: .bottom) {
            UnevenRoundedRectangle(topLeadingRadius: 26, bottomLeadingRadius: 14, bottomTrailingRadius: 14, topTrailingRadius: 26, style: .continuous)
                .fill(Seal.window)
                .shadow(color: Seal.shadowStrong, radius: 24, y: -4)
        }
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 26, bottomLeadingRadius: 14, bottomTrailingRadius: 14, topTrailingRadius: 26, style: .continuous))
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        .padding(.top, 44)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .accessibilityElement(children: .contain)
    }

    private var handle: some View {
        Capsule()
            .fill(Seal.line)
            .frame(width: 36, height: 4)
            .padding(.top, 10)
            .accessibilityHidden(true)
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 12) {
                if let systemImage {
                    WaxSeal(mark: .symbol(systemImage), size: 44)
                }
                Text(title)
                    .font(Seal.serif(28, relativeTo: .title))
                    .foregroundStyle(Seal.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            content
                .font(.system(size: 13.5))
                .foregroundStyle(Seal.ink)
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var buttonRow: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)
            buttons
        }
        .buttonStyle(SealButtonStyle(kind: .paper))
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(Seal.window)
        .overlay(alignment: .top) { SealDivider() }
    }
}
