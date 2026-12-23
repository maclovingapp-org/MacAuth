import Foundation

/// Presentation helpers for generated codes. Copying always uses the raw,
/// unspaced digits; grouping is visual only.
public enum CodeFormatting {
    /// `123456` → `123 456`, `12345678` → `1234 5678`.
    public static func grouped(_ code: String) -> String {
        guard code.count == 6 || code.count == 8 else { return code }
        let middle = code.index(code.startIndex, offsetBy: code.count / 2)
        return "\(code[..<middle]) \(code[middle...])"
    }

    /// Placeholder with the same shape as a real code, for locked or not-yet
    /// generated HOTP rows.
    public static func placeholder(digits: OTPDigits) -> String {
        grouped(String(repeating: "•", count: digits.rawValue))
    }

    /// A VoiceOver-friendly rendering that reads digits individually in two
    /// groups: "1 2 3, 4 5 6".
    public static func spokenDigits(_ code: String) -> String {
        let groups = grouped(code).split(separator: " ")
        return groups.map { $0.map(String.init).joined(separator: " ") }.joined(separator: ", ")
    }
}
