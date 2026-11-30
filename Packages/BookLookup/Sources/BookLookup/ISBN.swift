import Foundation

/// A checksum-validated ISBN, normalised to ISBN-13. It reads an ISBN-10 or ISBN-13 as typed or scanned, with
/// hyphens, spaces or full-width digits.
public struct ISBN: Hashable, Sendable, CustomStringConvertible {
    /// The 13 ASCII digits.
    public let digits: String

    public init?(_ text: String) {
        let compact = text.precomposedStringWithCompatibilityMapping.uppercased().replacing(/[\p{Pd}\s]/, with: "")
        if compact.wholeMatch(of: /97[89][0-9]{10}/) != nil {
            guard Self.checkDigit(compact.prefix(12)) == compact.last?.wholeNumberValue else { return nil }
            digits = compact
        } else if compact.wholeMatch(of: /[0-9]{9}[0-9X]/) != nil {
            let weighted = zip(compact, (1...10).reversed()).reduce(0) { $0 + ($1.0.wholeNumberValue ?? 10) * $1.1 }
            guard weighted.isMultiple(of: 11) else { return nil }
            let body = "978" + compact.prefix(9)
            digits = body + String(Self.checkDigit(body))
        } else {
            return nil
        }
    }

    /// The ISBN group prefix for Japan, whose books openBD knows best.
    public var isJapanese: Bool { digits.hasPrefix("9784") }

    public var description: String { digits }

    private static func checkDigit(_ twelve: some StringProtocol) -> Int {
        let sum = twelve.enumerated().reduce(0) { sum, digit in
            sum + (digit.element.wholeNumberValue ?? 0) * (digit.offset.isMultiple(of: 2) ? 1 : 3)
        }
        return (10 - sum % 10) % 10
    }
}
