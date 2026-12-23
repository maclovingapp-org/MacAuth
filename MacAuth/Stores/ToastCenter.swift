import Foundation
import Observation

struct Toast: Identifiable, Equatable {
    enum Style: Equatable {
        case success
        case info
        case undo(actionTitle: String)
        case warning
    }

    let id = UUID()
    var title: String
    var systemImage: String
    var style: Style
    var duration: Duration
}

/// Transient, quiet confirmations ("Copied", "Added securely", "Deleted — Undo").
/// Never carries codes, secrets, or account names.
@MainActor
@Observable
final class ToastCenter {
    private(set) var current: Toast?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?
    @ObservationIgnored private var undoAction: (() -> Void)?

    func show(_ toast: Toast, undo: (() -> Void)? = nil) {
        dismissTask?.cancel()
        undoAction = undo
        current = toast
        let id = toast.id
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: toast.duration)
            guard !Task.isCancelled else { return }
            self?.dismiss(id: id)
        }
    }

    func success(_ title: String, systemImage: String = "checkmark.circle.fill") {
        show(Toast(title: title, systemImage: systemImage, style: .success, duration: .seconds(2)))
    }

    func info(_ title: String, systemImage: String = "info.circle") {
        show(Toast(title: title, systemImage: systemImage, style: .info, duration: .seconds(3)))
    }

    func warning(_ title: String) {
        show(Toast(title: title, systemImage: "exclamationmark.triangle.fill", style: .warning, duration: .seconds(5)))
    }

    func performUndo() {
        let action = undoAction
        undoAction = nil
        dismiss(id: current?.id)
        action?()
    }

    func dismiss(id: UUID?) {
        guard let id, current?.id == id else { return }
        current = nil
        undoAction = nil
    }
}
