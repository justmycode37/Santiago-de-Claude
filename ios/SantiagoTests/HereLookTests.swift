// LOGIC_TEST
import Testing
@testable import Santiago

/// How the Now page looks for the traveller, and what it says when there is only a rough place, or none.
struct HereLookTests {
    private let bern = LatLon(lat: 46.95, lon: 7.44)
    private func fix(_ accuracy: Double, age: Double = 0) -> HereLook.Fix { .init(at: bern, accuracy: accuracy, age: age) }

    /// The page on show for so many seconds: when it looked, and what it made of it each time.
    private func watch(_ seconds: Double, isPrecise: Bool = true, _ phone: (Double) -> (isGood: Bool, fix: HereLook.Fix?)) -> [(at: Double, place: HereLook.Place)] {
        var look = HereLook(), now = 1000.0, out: [(at: Double, place: HereLook.Place)] = []
        while now < 1000 + seconds {
            let p = phone(now - 1000), place = look.look(isGood: p.isGood, p.fix, isPrecise: isPrecise, now: now)
            out.append((now - 1000, place))
            now += HereLook.pauseS(place)
        }
        return out
    }

    @Test func inACellarItLooksEverySecondForHalfAMinuteOnlyAndThenSaysSo() {
        let looks = watch(330) { _ in (false, nil) }
        #expect(looks.filter { $0.at < 30 }.count == 30)
        #expect(looks.filter { $0.at < 30 }.allSatisfy { $0.place == .looking })
        #expect(looks.filter { $0.at >= 30 }.map(\.at) == Array(stride(from: 30.0, to: 330, by: 15)))
        #expect(looks.filter { $0.at >= 30 }.allSatisfy { $0.place == .missing })
    }

    @Test func aGoodPlaceEndsItAndTheHalfMinuteBeginsAnew() {
        var look = HereLook()
        #expect(look.look(isGood: false, nil, isPrecise: true, now: 0) == .looking)
        #expect(look.look(isGood: false, nil, isPrecise: true, now: 40) == .missing)
        #expect(look.look(isGood: true, fix(10), isPrecise: true, now: 41) == .exact)
        #expect(look.look(isGood: false, nil, isPrecise: true, now: 500) == .looking)
        #expect(look.look(isGood: false, nil, isPrecise: true, now: 530) == .missing)
        look.begin()
        #expect(look.look(isGood: false, nil, isPrecise: true, now: 531) == .looking, "back on the page")
    }

    @Test func withoutPreciseLocationARoughPlaceIsTakenAtOnce() {
        let looks = watch(300, isPrecise: false) { (false, fix(4000, age: 60 + $0)) }
        #expect(looks.allSatisfy { $0.place == .rough(bern, within: 4000) })
        #expect(looks.count == 20, "and nobody looks every second for a better one")
    }

    @Test func withItABetterOneIsWaitedForFirst() {
        let looks = watch(60) { _ in (false, fix(1500)) }
        #expect(looks.first?.place == .looking)
        #expect(looks.last?.place == .rough(bern, within: 1500))
        #expect(looks.first { $0.place != .looking }?.at == 30)
    }

    @Test func aPlaceOfHoursAgoOrAsWideAsTheCountryIsNone() {
        for f in [fix(4000, age: 3600), fix(80_000), fix(-1)] {
            var look = HereLook()
            #expect(look.look(isGood: false, f, isPrecise: false, now: 0) == .looking)
            #expect(look.look(isGood: false, f, isPrecise: false, now: 30) == .missing)
        }
    }
}
