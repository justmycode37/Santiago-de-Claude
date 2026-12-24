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

    @Test func onlyGetOffIsFeltWhileSomethingLiesOverTheApp() {
        for h in Haptic.all {
            #expect(h.plays(isInFront: true))
            #expect(h.plays(isInFront: false) == (h == .getOff), "\(h)")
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

    private struct Felt: Equatable { var haptic: Haptic, from: Double, to: Double }
    /// What is felt of all that is asked for in each turn, and when.
    private func felt(_ turns: [(at: Double, asked: [Haptic])]) -> [Felt] {
        var gate = HapticGate()
        return turns.compactMap { t in
            for h in t.asked { _ = gate.ask(h) }
            return gate.next(at: t.at).map { Felt(haptic: $0.haptic, from: t.at + $0.wait, to: t.at + $0.wait + $0.haptic.length) }
        }
    }

    @Test func ofOneTurnOnlyTheStrongestIsFelt() {
        for asked in [[Haptic.select, .warning], [.warning, .select], [.select, .success, .select, .warning]] {
            #expect(felt([(1, asked)]).map(\.haptic) == [.warning], "\(asked)")
        }
        #expect(felt([(1, [.swap, .snap])]).map(\.haptic) == [.swap], "of two alike the first")
        var gate = HapticGate()
        let firsts = [gate.ask(.select), gate.ask(.warning)]
        #expect(firsts == [true, false], "one end of the turn for both")
        let ends = [gate.next(at: 1)?.haptic, gate.next(at: 1)?.haptic]
        #expect(ends == [.warning, nil])
    }

    @Test func nothingTwiceAtOnce() {
        #expect(felt([(1, [.swap]), (1.01, [.select]), (1.02, [.swap]), (1.06, [.select])]).map(\.from) == [1, 1.06])
        #expect(felt([(1, [.success]), (1.1, [.select]), (1.4, [.select])]).map(\.from) == [1, 1.4], "nothing lighter into a notice")
        #expect(felt([(2, [.getOff]), (2.9, [.failure]), (2.9, [.next]), (3.2, [.next])]).map(\.from) == [2, 3.2], "nothing into the pattern")
        let late = felt([(1, [.select]), (1.01, [.failure]), (1.02, [.success]), (1.1, [.getOff])])
        #expect(late.map(\.haptic) == [.select, .failure, .getOff], "what says more is felt all the same, after it")
        for (a, b) in zip(late, late.dropFirst()) { #expect(a.to <= b.from + 0.000_001, "\(a) \(b)") }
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
