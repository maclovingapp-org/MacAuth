import Foundation

/// Abstracts the system pasteboard so clipboard ownership rules can be tested.
@MainActor
public protocol PasteboardAccess: AnyObject {
    var changeCount: Int { get }
    /// Writes `string` (marked concealed/transient where supported) and returns the new change count.
    func writeConcealedString(_ string: String) -> Int
    func currentString() -> String?
    func clearContents()
}

public enum ClipboardClearDelay: Int, Sendable, Codable, CaseIterable, Hashable {
    case never = 0
    case seconds15 = 15
    case seconds30 = 30
    case seconds60 = 60

    public var duration: Duration? {
        self == .never ? nil : .seconds(rawValue)
    }

    public var displayName: String {
        switch self {
        case .never: "Never"
        case .seconds15: "After 15 seconds"
        case .seconds30: "After 30 seconds"
        case .seconds60: "After 1 minute"
        }
    }
}

/// Copies codes only on explicit request and clears them later only if the
/// clipboard still holds exactly what MacAuth wrote. A newer copy by the user
/// (or any other app) is never touched. The pasteboard is never read in the
/// background: the only read happens at the scheduled clear time, to compare.
@MainActor
public final class ClipboardGuard {
    public struct Ticket: Sendable, Equatable {
        public let changeCount: Int
        fileprivate let sequence: Int
    }

    private let pasteboard: any PasteboardAccess
    private var outstanding: (ticket: Ticket, value: String)?
    private var sequence = 0

    public init(pasteboard: any PasteboardAccess) {
        self.pasteboard = pasteboard
    }

    /// Copies `code` and returns a ticket if a later clear should be scheduled.
    @discardableResult
    public func copy(_ code: String, scheduleClear: Bool) -> Ticket? {
        let changeCount = pasteboard.writeConcealedString(code)
        sequence += 1
        // Always remember the latest copy so locking can clear it, even when
        // no timed clear is scheduled.
        let ticket = Ticket(changeCount: changeCount, sequence: sequence)
        outstanding = (ticket, code)
        return scheduleClear ? ticket : nil
    }

    /// Records a copy that SwiftUI performed (e.g. the ⌘C copy command) so it
    /// can still be cleared later. Only adopts it if the pasteboard now holds `code`.
    @discardableResult
    public func adoptSystemCopy(of code: String) -> Ticket? {
        guard pasteboard.currentString() == code else { return nil }
        sequence += 1
        let ticket = Ticket(changeCount: pasteboard.changeCount, sequence: sequence)
        outstanding = (ticket, code)
        return ticket
    }

    /// Clears the pasteboard if, and only if, it is unchanged since `ticket`.
    /// Returns whether it cleared.
    @discardableResult
    public func clearIfOwned(_ ticket: Ticket) -> Bool {
        guard let outstanding, outstanding.ticket == ticket else { return false }
        self.outstanding = nil
        guard pasteboard.changeCount == ticket.changeCount,
              pasteboard.currentString() == outstanding.value else {
            return false
        }
        pasteboard.clearContents()
        return true
    }

    /// On lock: clear immediately if MacAuth's code is still on the clipboard.
    @discardableResult
    public func clearOwnedNow() -> Bool {
        guard let outstanding else { return false }
        return clearIfOwned(outstanding.ticket)
    }

    public var hasOutstandingCopy: Bool { outstanding != nil }
}
