import Foundation
import Testing
@testable import Santiago

// LOGIC_TEST
struct LineOrderTests {
    /// The marks as letters: ‹ › around what runs its own way, [ ] for right to left, ^ at the start.
    private func shown(_ s: String, _ isRightToLeft: Bool = true) -> String {
        var out = "", open: [String] = []
        for c in LineOrder.line(s, isRightToLeft: isRightToLeft).unicodeScalars {
            switch c {
            case "\u{200F}": out += "^"
            case "\u{2068}": out += "‹"; open.append("›")
            case "\u{2067}": out += "["; open.append("]")
            case "\u{2069}": out += open.popLast() ?? "?"
            default: out.unicodeScalars.append(c)
            }
        }
        return out + open.joined()
    }

    @Test(arguments: [
        ("IC 1\u{A0}· منصة 7", "^‹IC 1›\u{A0}· ‹منصة 7›"),
        ("حافلة 107 · منصة T", "^‹حافلة 107› · ‹منصة T›"),
        ("120 m · 12:04 – 13:10 · Olten", "^‹120 m› · [12:04 – 13:10] · ‹Olten›"),
        // from when to when, alone too: the start is at the right; what has words keeps their way
        ("04:15 – 05:27", "^[04:15 – 05:27]"),
        ("Bern – Thun", "^‹Bern – Thun›"),
        // a change of platform is read from the old one to the new one
        ("منصة 7 → 5", "^‹منصة ‹7› ← ‹5››"),
        ("IC 1 · منصة T → U", "^‹IC 1› · ‹منصة ‹T› ← ‹U››"),
        ("منصة 7 → حافلة 5", "^‹منصة ‹7› ← ‹حافلة› 5›"),
        ("Bern → Zürich HB · غدا", "^‹Bern → Zürich HB› · ‹غدا›"),
        // from one floor to another: numbers only, as they are written
        ("−1 → 2", "^‹−1 → 2›"),
        // each line of very large text by itself; nothing for a part that is not there
        ("IC 1 · A\nS1 · B", "^‹IC 1› · ‹A›\n^‹S1› · ‹B›"),
        (" · A", "^ · ‹A›"),
        // one part alone needs nothing
        ("Zürich HB", "Zürich HB"), ("", ""),
    ])
    func keepsTheOrder(_ line: String, _ marked: String) { #expect(shown(line) == marked) }

    @Test(arguments: ["IC 1 · Platform 7", "Platform 7 → 5", "A\nB · C"])
    func aLineFromLeftToRightStaysAsItIs(_ line: String) { #expect(LineOrder.line(line, isRightToLeft: false) == line) }

    @Test func theArrowOfDirectionsTurnsTheWayTheLineIsRead() {
        #expect(AppSymbol.directions(isRightToLeft: false) == "arrow.turn.up.right")
        #expect(AppSymbol.directions(isRightToLeft: true) == "arrow.turn.up.left")
    }
}
