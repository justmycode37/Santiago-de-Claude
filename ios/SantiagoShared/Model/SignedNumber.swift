import Foundation

/// "+3 min", "−2": a number with its sign, for the app and its widgets. In a language written from right to left the sign would stand on
/// the far side of the number ("3+ د"); there the two are held together by the invisible marks of Unicode (UAX #9), as in `LineOrder`.
nonisolated enum SignedNumber {
    private static let leftToRight = "\u{2066}", end = "\u{2069}"

    /// `amount` is the number as it is written, with its unit if it has one ("3 min", "3′"); without it, the number alone.
    static func text(_ n: Int, amount: String? = nil, isRightToLeft: Bool) -> String {
        let sign = n < 0 ? "−" : "+", amount = amount ?? String(abs(n))
        guard isRightToLeft, let number = amount.firstRange(of: #/\d+′?/#) else { return sign + amount }
        return "\(amount[..<number.lowerBound])\(leftToRight)\(sign)\(amount[number])\(end)\(amount[number.upperBound...])"
    }

    /// The same text for VoiceOver, without the marks.
    static func spoken(_ s: String) -> String { s.replacing(leftToRight, with: "").replacing(end, with: "") }
}
