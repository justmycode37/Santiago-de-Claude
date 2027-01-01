// LOGIC_TEST
import Testing
@testable import Santiago

struct MapRestTests {
    /// Frames 1/60 s apart from 0 to `end`; → when the map was taken for resting.
    private func rests(until end: Double, glides: Bool) -> [Double] {
        var out: [Double] = [], rest: MapRest?, t = 0.0
        while t < end + 1 {
            if t <= end { if rest == nil { rest = MapRest(began: t, lastMoved: t) } else { rest!.lastMoved = t } }
            if let r = rest,
               r.wait(now: t, glides: glides && t <= end) <= 0 { out.append(t); rest = nil }
            t += 1.0 / 60
        }
        return out
    }

    @Test func fingersMoveItAsLongAsTheyLike() {
        let r = rests(until: 5, glides: false)
        #expect(r.count == 1 && abs(r[0] - 5.06) < 0.03)
    }

    @Test func alongWithSomebodyItIsAskedForOnceASecond() {
        let r = rests(until: 5, glides: true)
        #expect((5 ... 6).contains(r.count))
        #expect(zip(r, r.dropFirst()).dropLast().allSatisfy { abs($1 - $0 - 1) < 0.04 })
        #expect(abs(r.last! - 5.06) < 0.03, "and once at the end")
    }
}
