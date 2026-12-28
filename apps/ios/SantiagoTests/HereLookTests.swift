// LOGIC_TEST
import Testing
@testable import Santiago

/// How the Now page looks for the traveller, and what it says when there is only a rough place, or none.
struct HereLookTests {
    private let bern = LatLon(lat: 46.95, lon: 7.44)
    private func fix(_ accuracy: Double, age: Double = 0) -> HereLook
        .Fix
    {
        .init(at: bern, accuracy: accuracy, age: age)
    }

    /// The page on show for so many seconds: when it looked, and what it made of it each time.
    private func watch(
        _ seconds: Double,
        isPrecise: Bool = true,
        _ phone: (Double) -> (isGood: Bool, fix: HereLook.Fix?)
    ) -> [(at: Double, place: HereLook.Place)] {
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

    /// The rough place is too old one day, or "Precise Location" is switched on: it is looked for first, before it is said that there is none.
    @Test func afterARoughPlaceTheHalfMinuteBeginsAnew() {
        for isPrecise in [false, true] {
            var look = HereLook()
            for t in stride(from: 0.0, through: 1200, by: 15) { #expect(look.look(
                isGood: false,
                fix(4000, age: 0),
                isPrecise: false,
                now: t
            ).isRough) }
            #expect(look.look(isGood: false, nil, isPrecise: isPrecise, now: 1215) == .looking)
            #expect(look.look(isGood: false, nil, isPrecise: isPrecise, now: 1245) == .missing)
        }
    }

    /// "Precise Location" was only just switched off: the exact place of a moment ago is one to look for stops around, not within ten metres of.
    @Test func theLastExactPlaceIsARoughOneThen() {
        var look = HereLook()
        #expect(look.look(isGood: false, fix(10, age: 20), isPrecise: false, now: 0) == .rough(bern, within: 1000))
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

    /// Cards without a time never stand there without a reason: it is said above them, or at "From here" below, never twice.
    @Test func whatIsMissingIsSaidOnce() {
        func note(
            _ place: HereLook.Place,
            isKnown: Bool = false,
            rough: Bool = false,
            sought: Bool = false,
            isOnline: Bool = true
        ) -> HereNote? {
            .of(isKnown: isKnown, place, stopsAreRough: rough, stopsAreSought: sought, isOnline: isOnline)
        }
        let circle = HereLook.Place.rough(bern, within: 800)
        #expect(note(circle) == .rough, "the stops are still those of the exact place before")
        #expect(note(circle, rough: true) == nil)
        #expect(note(.missing) == .missing)
        #expect(note(.missing, sought: true) == nil)
        #expect(note(.looking, sought: true) == .finding)
        #expect(note(.looking, isOnline: false) == nil)
        #expect(note(circle, isKnown: true) == nil)
        #expect(note(.exact) == nil)
    }
}
