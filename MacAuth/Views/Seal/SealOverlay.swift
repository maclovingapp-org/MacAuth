import AppKit
import Observation
import SwiftUI

/// One entry in a MacAuth menu.
enum SealMenuItem: Identifiable {
    case action(id: String, title: String, symbol: String?, isDestructive: Bool, isEnabled: Bool, identifier: String?, perform: () -> Void)
    case header(String)
    case divider(String)

    static func action(_ title: String, symbol: String? = nil, destructive: Bool = false, enabled: Bool = true,
                       identifier: String? = nil, perform: @escaping () -> Void) -> SealMenuItem {
        .action(id: UUID().uuidString, title: title, symbol: symbol, isDestructive: destructive, isEnabled: enabled,
                identifier: identifier, perform: perform)
    }

    static var divider: SealMenuItem { .divider(UUID().uuidString) }

    var id: String {
        switch self {
        case let .action(id, _, _, _, _, _, _): id
        case let .header(title): "header-\(title)"
        case let .divider(id): id
        }
    }

    var isSelectable: Bool {
        if case let .action(_, _, _, _, enabled, _, _) = self { return enabled }
        return false
    }
}

/// A small dialog drawn in MacAuth's style, replacing system alerts.
struct SealDialog: Identifiable {
    let id = UUID()
    var title: String
    var message: String?
    /// When set, the dialog has one text field with this prompt and initial text.
    var field: (prompt: String, text: String)?
    var confirmTitle: String
    var isDestructive = false
    /// Return `false` to keep the dialog open (for example when the text is empty).
    var onConfirm: (String) -> Bool
}

/// Menus, tooltips and dialogs for one window. They draw inside the window,
/// above its content, in the same paper and wax as everything else.
@MainActor
@Observable
final class SealOverlayCenter {
    struct MenuRequest: Identifiable {
        let id = UUID()
        var anchor: CGRect
        var items: [SealMenuItem]
        var atPoint: Bool
    }

    struct TooltipRequest: Equatable {
        var text: String
        var anchor: CGRect
    }

    var menu: MenuRequest?
    var tooltip: TooltipRequest?
    var dialog: SealDialog?

    /// Opens a menu under `anchor` (a frame in the window), or at a point for right-click.
    func showMenu(at anchor: CGRect, items: [SealMenuItem], atPoint: Bool = false) {
        tooltip = nil
        menu = MenuRequest(anchor: anchor, items: items, atPoint: atPoint)
    }

    func showDialog(_ dialog: SealDialog) {
        menu = nil
        tooltip = nil
        self.dialog = dialog
    }

    func dismissAll() {
        menu = nil
        tooltip = nil
        dialog = nil
    }
}

/// The coordinate space every overlay is placed in: the window's whole content.
enum SealSpace {
    static let name = "sealRoot"
}

extension View {
    /// Hosts MacAuth's menus, tooltips and dialogs for this window.
    func sealOverlayHost() -> some View {
        modifier(SealOverlayHostModifier())
    }

    /// Keeps `frame` up to date with this view's frame in the window.
    func sealFrame(_ frame: Binding<CGRect>) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { frame.wrappedValue = proxy.frame(in: .named(SealSpace.name)) }
                    .onChange(of: proxy.frame(in: .named(SealSpace.name))) { _, new in frame.wrappedValue = new }
            }
        }
    }

    /// A MacAuth tooltip after a short hover. Also read by VoiceOver as a hint.
    func sealHelp(_ text: String) -> some View {
        modifier(SealHelpModifier(text: text))
    }

    /// Right-click (or Control-click) opens a MacAuth menu.
    func sealContextMenu(_ items: @escaping () -> [SealMenuItem]) -> some View {
        modifier(SealContextMenuModifier(items: items))
    }
}

private struct SealOverlayHostModifier: ViewModifier {
    @State private var center = SealOverlayCenter()

    func body(content: Content) -> some View {
        content
            .environment(center)
            .overlay {
                GeometryReader { proxy in
                    ZStack(alignment: .topLeading) {
                        if let menu = center.menu {
                            Color.black.opacity(0.001)
                                .onTapGesture { center.menu = nil }
                                .accessibilityHidden(true)
                            SealMenuPanel(request: menu, bounds: proxy.size) { center.menu = nil }
                        }
                        if let tooltip = center.tooltip, center.menu == nil, center.dialog == nil {
                            SealTooltipView(request: tooltip, bounds: proxy.size)
                                .allowsHitTesting(false)
                        }
                        if let dialog = center.dialog {
                            SealDialogView(dialog: dialog) { center.dialog = nil }
                                .frame(width: proxy.size.width, height: proxy.size.height)
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                }
            }
            .coordinateSpace(name: SealSpace.name)
    }
}

// MARK: - Menu

private struct SealMenuPanel: View {
    let request: SealOverlayCenter.MenuRequest
    let bounds: CGSize
    let dismiss: () -> Void
    @State private var highlighted: String?
    @State private var size: CGSize = .zero
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(request.items) { item in
                row(item)
            }
        }
        .padding(6)
        .frame(minWidth: 200, alignment: .leading)
        .fixedSize()
        .paperCard(Seal.paper, radius: 14, elevation: 1.6)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .offset(position)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.return) { activate(); return .handled }
        .onKeyPress(.space) { activate(); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
        .onExitCommand { dismiss() }
        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel("Menu")
    }

    private var position: CGSize {
        let anchor = request.anchor
        var x = request.atPoint ? anchor.minX : anchor.minX
        var y = request.atPoint ? anchor.minY : anchor.maxY + 6
        if x + size.width > bounds.width - 8 { x = max(8, bounds.width - size.width - 8) }
        if y + size.height > bounds.height - 8 {
            y = request.atPoint ? max(8, anchor.minY - size.height) : max(8, anchor.minY - size.height - 6)
        }
        return CGSize(width: x, height: y)
    }

    @ViewBuilder
    private func row(_ item: SealMenuItem) -> some View {
        switch item {
        case let .header(title):
            Text(title.uppercased())
                .font(.system(size: 10.5, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(Seal.ink3)
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
        case .divider:
            SealDivider().padding(.vertical, 4).padding(.horizontal, 6)
        case let .action(id, title, symbol, destructive, enabled, identifier, perform):
            let isHighlighted = highlighted == id
            Button {
                dismiss()
                perform()
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: symbol ?? "circle")
                        .font(.system(size: 12.5, weight: .medium))
                        .frame(width: 16)
                        .opacity(symbol == nil ? 0 : 1)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.system(size: 13.5))
                    Spacer(minLength: 12)
                }
                .foregroundStyle(isHighlighted ? Color.white : (destructive ? Seal.wax : Seal.ink))
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isHighlighted ? (destructive ? Seal.waxDeep : Seal.wax) : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.4)
            .onHover { if $0, enabled { highlighted = id } else if highlighted == id { highlighted = nil } }
            .accessibilityIdentifier(identifier ?? "menu.\(title)")
        }
    }

    private func move(_ step: Int) {
        let selectable = request.items.filter(\.isSelectable).map(\.id)
        guard !selectable.isEmpty else { return }
        let index = highlighted.flatMap { selectable.firstIndex(of: $0) } ?? (step > 0 ? -1 : selectable.count)
        highlighted = selectable[(index + step + selectable.count) % selectable.count]
    }

    private func activate() {
        guard let highlighted, let item = request.items.first(where: { $0.id == highlighted }),
              case let .action(_, _, _, _, enabled, _, perform) = item, enabled else { return }
        dismiss()
        perform()
    }
}

// MARK: - Tooltip

private struct SealTooltipView: View {
    let request: SealOverlayCenter.TooltipRequest
    let bounds: CGSize
    @State private var size: CGSize = .zero

    var body: some View {
        Text(request.text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Seal.paper)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: 260, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Seal.ink, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(color: Seal.shadow, radius: 6, y: 3)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .offset(position)
            .transition(.opacity)
            .accessibilityHidden(true)
    }

    private var position: CGSize {
        var x = request.anchor.midX - size.width / 2
        x = min(max(8, x), bounds.width - size.width - 8)
        var y = request.anchor.minY - size.height - 6
        if y < 8 { y = request.anchor.maxY + 6 }
        return CGSize(width: x, height: y)
    }
}

private struct SealHelpModifier: ViewModifier {
    let text: String
    @Environment(SealOverlayCenter.self) private var overlay: SealOverlayCenter?
    @State private var frame: CGRect = .zero
    @State private var task: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .sealFrame($frame)
            .onHover { inside in
                task?.cancel()
                guard let overlay else { return }
                if inside {
                    task = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(700))
                        guard !Task.isCancelled else { return }
                        overlay.tooltip = .init(text: text, anchor: frame)
                    }
                } else if overlay.tooltip?.text == text {
                    overlay.tooltip = nil
                }
            }
            .onDisappear {
                task?.cancel()
                if overlay?.tooltip?.text == text { overlay?.tooltip = nil }
            }
            .accessibilityHint(text)
    }
}

// MARK: - Context menu

private struct SealContextMenuModifier: ViewModifier {
    let items: () -> [SealMenuItem]
    @Environment(SealOverlayCenter.self) private var overlay: SealOverlayCenter?
    @State private var frame: CGRect = .zero

    func body(content: Content) -> some View {
        content
            .sealFrame($frame)
            .overlay {
                SecondaryClickCatcher { point in
                    overlay?.showMenu(at: CGRect(x: frame.minX + point.x, y: frame.minY + point.y, width: 0, height: 0),
                                      items: items(), atPoint: true)
                }
            }
    }
}

/// A transparent view that takes only right-clicks and Control-clicks; every other
/// click passes through to the SwiftUI content underneath.
private struct SecondaryClickCatcher: NSViewRepresentable {
    var onClick: (CGPoint) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onClick = onClick
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onClick = onClick
    }

    final class CatcherView: NSView {
        var onClick: ((CGPoint) -> Void)?
        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            let secondary = event.type == .rightMouseDown
                || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            return secondary ? super.hitTest(point) : nil
        }

        override func rightMouseDown(with event: NSEvent) {
            onClick?(convert(event.locationInWindow, from: nil))
        }

        override func mouseDown(with event: NSEvent) {
            onClick?(convert(event.locationInWindow, from: nil))
        }

        override func menu(for event: NSEvent) -> NSMenu? { nil }
    }
}

// MARK: - Dialog

private struct SealDialogView: View {
    let dialog: SealDialog
    let dismiss: () -> Void
    @State private var text = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        ZStack {
            Seal.scrim
                .ignoresSafeArea()
                .onTapGesture {}
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 14) {
                Text(dialog.title)
                    .font(Seal.serif(26, relativeTo: .title2))
                    .foregroundStyle(Seal.ink)
                    .accessibilityAddTraits(.isHeader)
                if let message = dialog.message {
                    Text(message)
                        .font(.system(size: 13))
                        .foregroundStyle(Seal.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let field = dialog.field {
                    SealField(title: "", text: $text, prompt: field.prompt, identifier: "dialog.field")
                        .focused($fieldFocused)
                        .onSubmit(confirm)
                }
                HStack(spacing: 10) {
                    Spacer()
                    Button("Cancel", action: dismiss)
                        .buttonStyle(SealButtonStyle(kind: .paper))
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("dialog.cancel")
                    Button(dialog.confirmTitle, action: confirm)
                        .buttonStyle(SealButtonStyle(kind: dialog.isDestructive ? .danger : .wax))
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("dialog.confirm")
                }
            }
            .padding(22)
            .frame(width: 340)
            .paperCard(Seal.window, radius: 22, elevation: 2)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
        .onAppear {
            text = dialog.field?.text ?? ""
            fieldFocused = dialog.field != nil
        }
        .onExitCommand(perform: dismiss)
        .transition(.opacity)
    }

    private func confirm() {
        if dialog.onConfirm(text) { dismiss() }
    }
}
