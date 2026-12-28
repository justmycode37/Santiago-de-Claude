import Foundation

/// The order of a line of parts ("IC 1 · Platform 7") in a language written from right to left. The system takes the direction of a line
/// from its first letter, so one that began with "IC 1" ran the other way than the line above it, and a change "7 → 5" was read as
/// from 5 to 7. The invisible marks of Unicode (UAX #9) say what belongs together. The app's `Text(line:)` shows a line this way; the texts themselves
/// stay without marks, as they are searched, compared and parted.
nonisolated enum LineOrder {
    static func line(_ s: String, isRightToLeft: Bool) -> String {
        guard isRightToLeft, s.contains("· ") || s.contains(" → ") || s.contains(" – ") else { return s }
        return s.components(separatedBy: "\n").map(row).joined(separator: "\n")
    }

    /// "Bay T", "5 min": what is short at the end of a part stays with the word before it, or a letter would have a line of its own.
    static func kept(_ s: String) -> String {
        s
            .replacing(#/(^|[ \u{A0}])([^·\s]{1,20}) (\S{1,3})(?=$|[ \u{A0}]·)/#) { "\($0.1)\($0.2)\u{A0}\($0.3)" }
    }

    private static let start = "\u{200F}", end = "\u{2069}", rightToLeft = "\u{2067}", ownWay = "\u{2068}"

    private static func row(_ s: String) -> String {
        var out = start, rest = s[...]
        while let dot = rest.firstMatch(of: #/[ \u{A0}]· /#) {
            out += part(rest[..<dot.range.lowerBound]) + dot.output
            rest = rest[dot.range.upperBound...]
        }
        return out + part(rest)
    }

    /// A part runs the way of its own words; one of numbers only that goes from one to the other ("12:04 – 13:10") as the line does.
    private static func part(_ s: Substring) -> String {
        if s.isEmpty { return "" }
        let isSpan = s.contains(" – ") && !s.contains(where: \.isLetter)
        return (isSpan ? rightToLeft : ownWay) + arrows(s) + end
    }

    /// In words written from right to left "7 → 5" goes on to the left, and the arrow with it.
    private static func arrows(_ s: Substring) -> String {
        guard s.first(where: \.isLetter).map(isRightToLeft) ?? false else { return String(s) }
        return String(s).replacing(#/(\S+) → (\S+)/#) { "\(ownWay)\($0.1)\(end) ← \(ownWay)\($0.2)\(end)" }
    }

    /// Hebrew, Arabic and the scripts of their blocks.
    private static func isRightToLeft(_ c: Character) -> Bool {
        c.unicodeScalars
            .contains {
                (0x0590 ... 0x08FF).contains($0.value) || (0xFB1D ... 0xFDFF).contains($0.value) || (0xFE70 ... 0xFEFC)
                    .contains($0.value) || (0x1E800 ... 0x1EFFF).contains($0.value)
            }
    }
}
