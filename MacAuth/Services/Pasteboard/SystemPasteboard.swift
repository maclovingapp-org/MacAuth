import AppKit
import MacAuthCore

/// Writes codes to the general pasteboard with the nspasteboard.org
/// "concealed" and "transient" markers, which well-behaved clipboard managers
/// honour by not recording the item. MacAuth never polls the pasteboard.
@MainActor
final class SystemPasteboard: PasteboardAccess {
    private static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    var changeCount: Int { pasteboard.changeCount }

    func writeConcealedString(_ string: String) -> Int {
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, Self.concealedType, Self.transientType], owner: nil)
        pasteboard.setString(string, forType: .string)
        pasteboard.setData(Data(), forType: Self.concealedType)
        pasteboard.setData(Data(), forType: Self.transientType)
        return pasteboard.changeCount
    }

    /// Read only at a scheduled clear time, to confirm ownership.
    func currentString() -> String? {
        pasteboard.string(forType: .string)
    }

    func clearContents() {
        pasteboard.clearContents()
    }
}
