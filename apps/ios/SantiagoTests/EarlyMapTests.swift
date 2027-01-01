// LOGIC_TEST
import Foundation
import Testing
@testable import Santiago

/// The map in 3D made behind another page: for whom.
struct EarlyMapTests {
    @Test func whoNeverOpensTheMapPaysForItAFewTimes() {
        var a = EarlyMap()
        for n in 1 ... EarlyMap.unused { a.start(build: "1"); #expect(a.may(isSparing: false), "start \(n)") }
        a.start(build: "1")
        #expect(!a.may(isSparing: false))
        let looks = [a.looked(), a.looked()]
        #expect(looks == [true, false], "only the first look is news")
        a.start(build: "1")
        #expect(a.may(isSparing: false) && !a.may(isSparing: true))
    }

    /// Somebody who opens the map each time, on a phone that always ends the app over it: two times, and this build leaves it.
    @Test func twoFallsInARowAreEnough() {
        var a = EarlyMap(), tries = 0
        for _ in 0 ..< 12 {
            a.start(build: "1")
            if a.may(isSparing: false) { tries += 1; _ = a.making(true); continue }
            // The start that leaves it: the map falls asleep behind the page without 3D, …
            let slept = a.made()
            // … or is opened, and what was made for that comes to its end behind the page.
            _ = a.looked()
            _ = a.making(true)
            let left = a.made()
            #expect(!slept && !left, "that is no 3D made ahead")
            _ = a.making(false)
        }
        #expect(tries == EarlyMap.most)
        a.start(build: "2")
        #expect(a.may(isSparing: false), "another build may do better")
        // One that came to its end lies between.
        _ = a.making(true)
        a.start(build: "2")
        a.start(build: "2")
        // (at last nothing is being made)
        let news = [a.making(true), a.made(), a.made(), a.making(false), a.made()]
        #expect(news == [true, true, false, true, false])
        _ = a.making(true)
        a.start(build: "2")
        a.start(build: "2")
        #expect(a.may(isSparing: false))
    }

    /// On mobile data only who uses the map has it loaded ahead.
    @Test func whoLookedTheLastTimeIsKnown() {
        var a = EarlyMap()
        a.start(build: "1")
        #expect(!a.wasUsed, "the first start of all")
        _ = a.looked()
        a.start(build: "2")
        #expect(a.wasUsed)
        a.start(build: "2")
        #expect(!a.wasUsed)
    }

    /// The app went while it was being made: the next start leaves it, the one after that tries again.
    @MainActor @Test func aFallIsNotRepeatedAtOnce() {
        let d = UserDefaults(suiteName: "map-ahead-\(UUID())")!
        func start(_ build: String) -> EarlyMap {
            var a = EarlyMap.last(in: d); a.start(build: build); a
                .keep(in: d); return a
        }
        var a = start("1")
        let news = [a.making(true), a.making(true)]
        #expect(news == [true, false])
        a.keep(in: d)
        #expect(!start("1").may(isSparing: false))
        a = start("1")
        #expect(a.may(isSparing: false))
        _ = a.making(true)
        a.keep(in: d)
        a = start("2")
        #expect(a.may(isSparing: false), "an update ends the app, too")
        for now in [true, false] { _ = a.making(now) }
        a.keep(in: d)
        #expect(start("2").may(isSparing: false))
    }
}
