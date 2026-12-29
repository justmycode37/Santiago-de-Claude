import Foundation

/// A journey's steps as the watch lists them, with where on them somebody is by the times: walks, rides, changes, and that they are there.
nonisolated struct WatchStep: Hashable, Identifiable, Sendable {
    enum Kind: Hashable, Sendable {
        /// Minutes on foot, to the first ride or from the last one.
        case walk(Int)
        case ride(OutsideJourney.Ride)
        /// Minutes between two rides, and where the next one leaves; without enough of them it is missed.
        case change(Int, isMissed: Bool, at: String)
        case there(String)
    }
    enum When: Hashable, Sendable {
        case done
        /// How much of it is behind them, 0…1.
        case now(Double)
        case ahead
    }
    var id: Int
    var kind: Kind
    var from: Double
    var to: Double
    var when: When

    var isNow: Bool { if case .now = when { true } else { false } }

    static func all(_ j: OutsideJourney, now: Double) -> [WatchStep] {
        var out: [WatchStep] = []
        func add(_ kind: Kind, _ from: Double, _ to: Double) {
            let when: When = now >= to ? .done : now < from ? .ahead : .now((now - from) / max(1, to - from))
            out.append(WatchStep(id: out.count, kind: kind, from: from, to: to, when: when))
        }
        func minutes(_ s: Double) -> Int {
            Int((s / 60).rounded())
        }
        guard let first = j.rides.first, let last = j.rides.last else {
            let s = j.before + j.after
            return [
                WatchStep(id: 0, kind: .walk(max(1, minutes(s))), from: now, to: now + s, when: .ahead),
                WatchStep(id: 1, kind: .there(j.destination), from: now + s, to: now + s, when: .ahead),
            ]
        }
        if j.before > 0 { add(.walk(max(1, minutes(j.before))), j.leave, first.dep) }
        for (i, r) in j.rides.enumerated() {
            if i > 0 {
                let before = j.rides[i - 1].arr
                add(
                    .change(max(0, minutes(r.dep - before)), isMissed: j.isMissed(i, now: now), at: r.from),
                    min(before, r.dep),
                    r.dep
                )
            }
            add(.ride(r), r.dep, r.arr)
        }
        if j.after > 0 { add(.walk(max(1, minutes(j.after))), last.arr, j.arrive) }
        // (where they get off is not said twice)
        if j.after > 0 { add(.there(j.destination), j.arrive, .infinity) }
        return out
    }

    /// The one to look at: the present one, else the next one to come.
    static func current(_ all: [WatchStep]) -> Int? {
        (all.first(where: \.isNow) ?? all.first { $0.when == .ahead } ?? all.last)?.id
    }
}

nonisolated extension TripNow {
    /// A part of `detail` as the watch draws it.
    enum Part: Hashable, Sendable {
        /// The platform to go to, and its word for VoiceOver: "41/42" of "Platform 11 → 41/42".
        case sign(String, String)
        case words(String)
    }
    /// "Platform 41/42 · 14:40 · level −3" in its parts. The iPhone sends it as one text in its language; a platform is a word and what is on its sign.
    static func parts(_ detail: String) -> [Part] {
        detail.components(separatedBy: " · ").map { s in
            guard let m = s.wholeMatch(of: #/(\p{L}+) (?:\S+ → )?(\d{1,3}[A-Z]{0,2}(?:[\/-]\d{0,3}[A-Z]?)?|[A-Z])/#)
            else { return .words(s) }
            return .sign(String(m.2), String(m.1))
        }
    }
}
