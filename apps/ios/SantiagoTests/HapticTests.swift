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
            for p in pulses { #expect(0 ... 1 ~= p.strength && 0 ... 1 ~= p.sharpness && p.at >= 0 && p.length >= 0) }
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

    /// Turned past north by two fingers: felt there, either way, and not where the angle jumps.
    @Test func northIsFeltOnce() {
        var p = HapticPoint(0, slack: 1.5, isPast: true)
        let turned = [20.0, 6, 1, -1, -2, -9, -1, 1, 3].map { p.passes($0) }
        #expect(turned == [false, false, false, false, true, false, false, false, true])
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
            return gate.next(at: t.at).map { Felt(
                haptic: $0.haptic,
                from: t.at + $0.wait,
                to: t.at + $0.wait + $0.haptic.length
            ) }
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
        #expect(
            felt([(1, [.swap]), (1.01, [.select]), (1.06, [.swap]), (1.11, [.select])]).map(\.from) == [1, 1.11],
            "one in a tenth of a second"
        )
        #expect(
            felt([(1, [.success]), (1.1, [.select]), (1.4, [.select])]).map(\.from) == [1, 1.4],
            "nothing lighter into a notice"
        )
        #expect(
            felt([(2, [.getOff]), (2.9, [.failure]), (2.9, [.next]), (3.2, [.next])]).map(\.from) == [2, 3.2],
            "nothing into the pattern"
        )
        let late = felt([(1, [.select]), (1.01, [.failure]), (1.02, [.success]), (1.1, [.getOff])])
        #expect(late.map(\.haptic) == [.select, .failure, .getOff], "what says more is felt all the same, after it")
        for (a, b) in zip(late, late.dropFirst()) { #expect(a.to <= b.from + 0.000_001, "\(a) \(b)") }
    }

    /// A recorder: what a hand feels of what happens on the screen, each thing in a turn of its own.
    private struct Hand {
        enum Event { case down, up, plays([Haptic]), answers([Haptic]) }
        private(set) var felt: [Haptic] = []
        private var gate = HapticGate()

        mutating func see(_ events: [(at: Double, Event)]) -> [Haptic] {
            for (at, e) in events {
                switch e {
                case .down: gate.touch.begins()
                case .up: gate.touch.ends(at: at)
                case .plays(let all): for h in all { _ = gate.ask(h) }
                case .answers(let all): for h in all where gate.touch.waits(at: at) { _ = gate.ask(h) }
                }
                if let h = gate.next(at: at)?.haptic { felt.append(h) }
            }
            return felt
        }
    }
    private func hand(_ events: [(at: Double, Hand.Event)]) -> [Haptic] {
        var h = Hand(); return h.see(events)
    }

    @Test func oneTouchOneAnswer() {
        #expect(hand([(0, .answers([.snap])), (5, .answers([.open]))]) == [], "what the app does by itself")
        #expect(
            hand([(0, .down), (0.4, .up), (0.41, .answers([.snap])), (0.8, .answers([.snap]))]) == [.snap],
            "the sheet let go, then its card grows"
        )
        #expect(
            hand([(0, .down), (0.1, .up), (0.1, .answers([.open, .select])), (0.3, .answers([.snap]))]) == [.open],
            "a row opens a card, and the sheet comes up"
        )
        #expect(
            hand([(0, .down), (0.1, .up), (0.1, .answers([.select, .open]))]) == [.open],
            "whichever is asked for first"
        )
        #expect(
            hand([(0, .down), (0.1, .up), (0.1, .plays([.toggle(true)])), (0.12, .answers([.select]))]) ==
                [.toggle(true)],
            "the star, and its button a turn later"
        )
        #expect(
            hand(
                [(0, .down), (0.5, .plays([.lift])), (0.6, .answers([.open])), (0.9, .up), (0.95, .answers([.open]))]
            ) ==
                [.lift],
            "a long press drops a pin, and its card opens"
        )
        #expect(hand([(0, .down), (0.1, .up), (1, .answers([.snap]))]) == [], "too late to be its answer")
        #expect(
            hand(
                [(0, .down), (0.1, .up), (0.1, .answers([.open])), (1, .down), (1.4, .up), (1.4, .answers([.snap]))]
            ) ==
                [
                    .open,
                    .snap
                ],
            "the next touch has its own"
        )
        #expect(
            hand([(0, .down), (0.1, .up), (0.1, .answers([.start])), (9, .plays([.getOff]))]) == [.start, .getOff],
            "what matters on the way needs no touch"
        )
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
