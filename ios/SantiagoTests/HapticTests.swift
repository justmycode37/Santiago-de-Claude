// LOGIC_TEST
import CoreHaptics
import Testing
@testable import Santiago

struct HapticTests {
    @Test func offSilencesAllButGetOff() {
        for h in Haptic.all {
            #expect(h.plays(isOn: true))
            #expect(h.plays(isOn: false) == (h == .getOff), "\(h)")
        }
    }

    @Test func everyPatternIsValid() throws {
        var patterns = 0
        for h in Haptic.all {
            guard case .pattern(let pulses, _) = h.feel else { #expect(try h.pattern() == nil); continue }
            patterns += 1
            let made = try #require(try h.pattern())
            #expect(made.duration > 0 && made.duration < 1.2 && h.length < 1.2, "\(h) \(made.duration)")
            for p in pulses { #expect(0...1 ~= p.strength && 0...1 ~= p.sharpness && p.at >= 0 && p.length >= 0) }
        }
        #expect(patterns == 2)
    }

    @Test func impactsAreWithinBounds() {
        for h in Haptic.all { if case .impact(_, let s) = h.feel { #expect(s > 0 && s <= 1, "\(h)") } }
    }

    /// Different meanings feel different, also on from off.
    @Test func everyMeaningHasItsOwnFeel() {
        for (i, a) in Haptic.all.enumerated() {
            for b in Haptic.all[(i + 1)...] { #expect(a.feel != b.feel, "\(a) \(b)") }
        }
    }

    @Test func getOffIsTheStrongest() throws {
        guard case .pattern(let pulses, let instead) = Haptic.getOff.feel else { Issue.record("no pattern"); return }
        #expect(pulses.contains { $0.length > 0 } && pulses.contains { $0.length == 0 })
        #expect(pulses.allSatisfy { $0.strength == 1 } && instead == .warning)
    }

    /// (`#expect` cannot call what changes a value)
    private func felt(_ all: [(Haptic, Double)]) -> [Bool] {
        var gate = HapticGate()
        return all.map { gate.lets($0.0, at: $0.1) }
    }

    @Test func nothingTwiceAtOnce() {
        #expect(felt([(.swap, 1), (.select, 1.01), (.swap, 1.02), (.select, 1.06)]) == [true, false, false, true])
        #expect(felt([(.select, 1), (.failure, 1.01)]) == [true, true], "what says more is felt all the same")
        #expect(felt([(.getOff, 2), (.failure, 2.9), (.next, 2.9), (.next, 3.2)]) == [true, false, false, true], "nothing into the pattern")
    }

    @Test func thePointIsFeltOncePerPassing() {
        var p = HapticPoint(0.5, slack: 0.04, isPast: false)
        let there = [0.1, 0.45, 0.52, 0.56, 0.52, 0.48, 0.55, 0.9].map { p.passes($0) }
        #expect(there == [false, false, false, true, false, false, false, false])
        let back = [0.6, 0.45, 0.3, 0.52, 0.6].map { p.passes($0) }
        #expect(back == [false, true, false, false, true])
        let rests = [true, false, false].map { p.settles($0) }
        #expect(rests == [false, true, false], "a flick is felt as it comes to rest")
    }
}
