import AppKit
import MacAuthCore
import SwiftUI

extension FocusedValues {
    /// The focused main window's identity, so menu commands target it.
    @Entry var mainWindowID: UUID?
    /// The focused window's selected accounts.
    @Entry var selectedAccountIDs: Set<UUID>?
    /// Focuses the focused window's search field (⌘F).
    @Entry var focusSearch: (() -> Void)?
    /// Opens or closes the selected account's letter (its details).
    @Entry var toggleInspector: (() -> Void)?
}

/// One main window: a narrow stack of sealed envelopes. Each window has its own
/// identity, selection, filter and search; flows it starts present only here.
struct MainWindowRoot: View {
    @Environment(AppModel.self) private var model
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var windowID = UUID()

    var body: some View {
        ZStack {
            if model.lock.isLocked {
                LockView()
                    .transition(.opacity)
            } else {
                StackScreen(windowID: windowID)
                    .transition(.opacity)
            }
        }
        .softAnimation(model.lock.isLocked, reduceMotion: reduceMotion)
        .frame(width: Seal.windowWidth)
        .frame(minHeight: 600, maxHeight: .infinity)
        .background(Seal.desk)
        .ignoresSafeArea()
        .sealSheet(item: sheetBinding) { presentation in
            SheetHost(presentation: presentation, windowID: windowID)
        }
        .overlay(alignment: .bottom) { ToastOverlay() }
        .sealOverlayHost()
        .containerBackground(Seal.desk, for: .window)
        .task { await model.start() }
        .onChange(of: appearsActive, initial: true) { _, isActive in
            if isActive { model.windowBecameActive(windowID) }
        }
        .focusedSceneValue(\.mainWindowID, windowID)
        .background(WindowCaptureExclusion(excluded: model.preferences.excludeFromScreenCapture))
    }

    private var sheetBinding: Binding<WindowPresentation?> {
        Binding(
            get: {
                guard let presentation = model.presentation else { return nil }
                if model.lock.isLocked, presentation.sheet.holdsSensitiveState { return nil }
                if presentation.windowID == windowID { return presentation }
                if presentation.windowID == nil, appearsActive { return presentation }
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if let current = model.presentation, current.windowID == windowID || current.windowID == nil {
                    model.dismissPresentation()
                }
            }
        )
    }
}

/// Optionally asks macOS to exclude MacAuth's windows from screen capture and
/// sharing (`NSWindow.sharingType = .none`). This is best effort: MacAuth
/// does not claim it defeats every capture method.
struct WindowCaptureExclusion: NSViewRepresentable {
    var excluded: Bool

    func makeNSView(context: Context) -> CaptureExclusionView { CaptureExclusionView() }

    func updateNSView(_ view: CaptureExclusionView, context: Context) {
        view.excluded = excluded
    }

    final class CaptureExclusionView: NSView {
        var excluded = false {
            didSet { apply() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        private func apply() {
            window?.sharingType = excluded ? .none : .readOnly
        }
    }
}
