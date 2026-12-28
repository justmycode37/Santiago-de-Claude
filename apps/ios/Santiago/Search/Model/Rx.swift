import Foundation

/// A regular expression as the web's modules use them: `exec` gives the groups of the first match. `\d` is written
/// `[0-9]` in the patterns: ICU's also takes the digits of other scripts.
nonisolated struct Rx: Sendable {
    private let re: NSRegularExpression

    /// `ignoringCase` is the web's `i` flag. The patterns are constants of this app; a wrong one stops the tests.
    init(_ pattern: String, ignoringCase: Bool = false) {
        re = try! NSRegularExpression(pattern: pattern, options: ignoringCase ? [.caseInsensitive] : [])
    }

    struct Match {
        /// The whole match and the groups (nil: the group took no part).
        var groups: [String?]
        var range: Range<String.Index>
        subscript(i: Int) -> String? {
            groups.indices.contains(i) ? groups[i] : nil
        }
    }

    private static func match(_ m: NSTextCheckingResult, in s: String) -> Match? {
        guard let range = Range(m.range, in: s) else { return nil }
        return Match(
            groups: (0 ..< m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } },
            range: range
        )
    }

    func exec(_ s: String) -> Match? {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)).flatMap { Self.match($0, in: s) }
    }

    func test(_ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    func all(_ s: String) -> [Match] {
        re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Self.match($0, in: s) }
    }

    /// Every match replaced by what `with` makes of it.
    func replace(_ s: String, _ with: (Match) -> String) -> String {
        var out = "", at = s.startIndex
        for m in all(s) {
            out += s[at ..< m.range.lowerBound]
            out += with(m)
            at = m.range.upperBound
        }
        return out + s[at...]
    }

    func replace(_ s: String, _ with: String) -> String {
        replace(s) { _ in with }
    }

    /// The parts between the matches.
    func split(_ s: String) -> [String] {
        var out: [String] = [], at = s.startIndex
        for m in all(s) where !m.range.isEmpty {
            out.append(String(s[at ..< m.range.lowerBound]))
            at = m.range.upperBound
        }
        return out + [String(s[at...])]
    }
}
