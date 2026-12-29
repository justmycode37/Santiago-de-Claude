// LOGIC_TEST
import Foundation
@testable import Santiago
import Testing

/// What the pages of the watch say and when they ask (docs/watch.md): `WatchAsks`, `KeptWays`, `WaysStore`, `BoardStore`, `HeardStore`, `WatchStep`, `WatchMinutes`,
/// `WatchWords`.
@MainActor @Suite struct WatchPagesTests {
    private let now = 1_800_000_000.0
    private let bern = WatchSpot(latitude: 46.9490, longitude: 7.4390)
    private var here: WatchWhere { .at(bern) }
    private struct NoAnswer: Error {}

    private func ride(_ dep: Double, _ arr: Double, _ trouble: OutsideJourney.Ride.Trouble? = nil) -> OutsideJourney
        .Ride
    {
        OutsideJourney.Ride(
            label: "S3",
            from: "Bern",
            to: "Thun",
            dep: now + dep * 60,
            arr: now + arr * 60,
            trouble: trouble
        )
    }
    private func way(_ id: String, _ rides: [OutsideJourney.Ride], before: Double = 0,
                     after: Double = 0) -> OutsideJourney
    {
        OutsideJourney(id: id, rides: rides, before: before * 60, after: after * 60, destination: "Thun", day: "")
    }

    private func north(_ metres: Double) -> WatchSpot {
        WatchSpot(latitude: bern.latitude + metres / 111_200, longitude: bern.longitude)
    }
    private func left(_ k: KeptWays, _ t: Double? = nil) -> [String] {
        k.left(t ?? now, here).map(\.id)
    }
    private func best(_ k: KeptWays) -> OutsideJourney? {
        k.shown(.own, here, now: now).best(now)
    }
    private func hm(_ t: Double) -> String {
        OutsideClock.hm(Date(timeIntervalSince1970: t))
    }
    private func asOf(_ t: Double) -> String {
        OutsideWords.fill(OutsideWords.own.asOf, hm(t))
    }

    // MARK: When

    @Test func aBoardIsAskedForEveryHalfMinuteAndSoonerAfterAFailure() {
        func board(_ min: Double, fails: Int = 0) -> KeptBoard {
            var d = OutsideDeparture(
                dep: 0, aimed: 0, live: true, cancelled: false, category: "S", number: "3", operator: "", to: "Belp",
                platform: nil, planned: nil, kind: .platform
            )
            d.dep = UInt32(now + min * 60)
            return KeptBoard(
                departures: [d],
                at: Date(timeIntervalSince1970: now),
                tried: Date(timeIntervalSince1970: now),
                fails: fails
            )
        }
        #expect(WatchAsks.next(nil, now: now) <= now)
        #expect(WatchAsks.next(board(5), now: now) == now + 30)
        #expect(WatchAsks.next(board(45), now: now) == now + 120)
        #expect(WatchAsks.next(board(5, fails: 1), now: now) == now + 2)
        #expect(WatchAsks.next(board(5, fails: 2), now: now) == now + 6)
        #expect(WatchAsks.next(board(45, fails: 3), now: now) == now + 30)
        var unknown = board(5)
        unknown.isUnknown = true
        // (it had departures a moment ago: as after any failure. Once none of them is left it can wait)
        #expect(WatchAsks.next(unknown, now: now) == now + 30)
        #expect(WatchAsks.next(unknown, now: now + 6 * 60) == now + 6 * 3600)
        // (the clock was put back since: what was asked for "later" holds nothing up)
        #expect(WatchAsks.next(board(5), now: now - 3600) <= now - 3600)
    }

    @Test func aBoardSaysWhyThereIsNothingOnlyWhereItKnows() {
        let w = OutsideWords.own, at = Date(timeIntervalSince1970: now)
        func after(_ all: Error..., then t: Double = 0) -> String? {
            all.reduce(KeptBoard(tried: at)) { $0.after(.failure($1), now: at) }.nothing(w, now: now + t)
        }
        let offline = URLError(.notConnectedToInternet)
        // (once is not worth a word: it is asked again two seconds later. And what failed a while ago is being asked for again)
        #expect(after(NoAnswer()) == nil && after(offline) == nil)
        #expect(after(NoAnswer(), NoAnswer()) == w.failed && after(offline, offline) == w.offline)
        #expect(after(offline, offline, then: 600) == nil)
        #expect(after(OutsideBoardError.unknownStop) == w.unknown)
        #expect(after(OutsideBoardError.unknownStop, then: 7 * 3600) == nil)
        let none = KeptBoard(at: at, tried: at)
        #expect(none.nothing(w, now: now + 60) == w.noDepartures && none.nothing(w, now: now + 600) == nil)
        #expect(none.age(w, now: now + 60) == nil && none.age(w, now: now + 200) == asOf(now))
        let lost = none.after(.failure(offline), now: at).after(.failure(offline), now: at)
        #expect(lost.nothing(w, now: now) == w.offline)
        #expect(lost.age(w, now: now) == OutsideWords.fill(w.offlineAsOf, hm(now)))
        // (what is left of a stop that is not known any more has its age at once)
        #expect(none.after(.failure(OutsideBoardError.unknownStop), now: at).age(w, now: now) == asOf(now))
        #expect(KeptBoard(tried: at).after(.failure(OutsideBoardError.unknownStop), now: at).age(w, now: now) == nil)
    }

    @Test func whatWasNeverHeardOfSaysThatThereIsNoAnswer() {
        func age(_ at: Double?, isFailing: Bool = true, isOffline: Bool = false) -> String? {
            WatchAsks.age(at, isFailing: isFailing, isOffline: isOffline, failed: "failed", .own, now: now)
        }
        #expect(age(nil) == "failed" && age(nil, isOffline: true) == OutsideWords.own.offline)
        #expect(age(nil, isFailing: false) == nil && age(now) == asOf(now))
        #expect(WatchAsks.age(nil, isFailing: true, isOffline: false, .own, now: now) == nil)
    }

    @Test func aServerThatTakesTooLongIsNoMissingConnection() {
        #expect(WatchAsks.isOffline(URLError(.notConnectedToInternet)) && !WatchAsks.isOffline(URLError(.timedOut)))
        #expect(!WatchAsks.isOffline(NoAnswer()))
    }

    @Test func aSavedJourneyIsAskedForOftenOnlyBeforeItLeaves() {
        func next(_ hours: Double, _ heard: OutsideHeard?) -> Double {
            var r = ride(hours * 60, hours * 60 + 20)
            r.ask = "t"
            return WatchAsks.next(way("a", [r]), heard, now: now)
        }
        #expect(next(1, nil) <= now)
        #expect(next(0.5, .init(tried: now)) == now + 90)
        #expect(next(3, .init(tried: now)) == now + 600)
        #expect(next(30, .init(tried: now)) == now + 3600)
        #expect(next(30, .init(tried: now, fails: 1)) == now + 2 && next(30, .init(tried: now, fails: 3)) == now + 90)
        // (it is over, or none of its rides can be asked for)
        #expect(next(-1, nil) == .infinity && WatchAsks.next(way("b", [ride(5, 9)]), nil, now: now) == .infinity)
    }

    @Test func aBoardGoesAnHourAheadAndHasAFewRowsAtASmallStopToo() {
        func board(_ mins: [Double]) -> KeptBoard {
            let all = mins.map { min in
                OutsideDeparture(
                    dep: UInt32(now + min * 60), aimed: 0, live: true, cancelled: false, category: "S", number: "3",
                    operator: "", to: "Belp", platform: nil,
                    planned: nil, kind: .platform
                )
            }
            return KeptBoard(
                departures: all,
                at: Date(timeIntervalSince1970: now),
                tried: Date(timeIntervalSince1970: now)
            )
        }
        #expect(board((0 ..< 40).map { Double($0) * 2 }).ahead(now).count == 31)
        #expect(board((0 ..< 200).map { Double($0) / 4 }).ahead(now).count == KeptBoard.mostRows)
        #expect(board([5, 65, 125, 185]).ahead(now).count == 4)
        #expect(board([-3, 5]).ahead(now).count == 1)
    }

    @Test func whatLeavesBeforeTheyAreThereStandsBack() {
        func leaves(_ min: Double) -> OutsideDeparture {
            OutsideDeparture(
                dep: UInt32(now + min * 60), aimed: 0, live: true, cancelled: false, category: "S", number: "3",
                operator: "", to: "Belp", platform: nil,
                planned: nil, kind: .platform
            )
        }
        #expect(WatchMinutes.walk(20) == 1)
        #expect(WatchMinutes.walk(400) == 7)
        // (at the stop, and in another town, nothing does)
        #expect(WatchMinutes.walkThere(40) == nil)
        #expect(WatchMinutes.walkThere(400) == 7)
        #expect(WatchMinutes.walkThere(95_000) == nil)
        #expect(leaves(6).isTooSoon(7, now))
        #expect(!leaves(7).isTooSoon(7, now))
        #expect(!leaves(0).isTooSoon(nil, now))
    }

    @Test func aBrokenTripGoesOnFromTheNextStop() {
        var a = ride(10, 30), b = ride(40, 60)
        (a.from, a.to, b.from, b.to) = ("Bern", "Olten", "Olten", "Zürich HB")
        let j = way("a", [a, b])
        typealias On = OutsideJourney.GoesOn
        #expect(j.goesOn(now) == On(stop: "Bern"))
        #expect(j.goesOn(now + 15 * 60) == On(stop: "Olten", at: now + 30 * 60, isAboard: true))
        #expect(j.goesOn(now + 35 * 60) == On(stop: "Olten"))
        #expect(j.goesOn(now + 50 * 60) == On(stop: "Zürich HB", at: now + 60 * 60, isAboard: true))
        #expect(j.goesOn(now + 90 * 60) == On(stop: "Zürich HB"))
        #expect(way("b", []).goesOn(now) == nil)
        // (they walk to the first stop: from there once they are there)
        let far = way("a", [a, b], before: 6)
        #expect(far.goesOn(now) == On(stop: "Bern", at: now + 6 * 60))
        #expect(far.goesOn(now + 5 * 60) == On(stop: "Bern", at: now + 10 * 60))
        // (what does not run took nobody along)
        a.trouble = .cancelled
        #expect(way("a", [a, b]).goesOn(now + 15 * 60) == On(stop: "Bern"))
        a.trouble = nil
        a.arr = now + 42 * 60
        #expect(way("a", [a, b]).goesOn(now + 43 * 60) == On(stop: "Olten"))
    }

    @Test func fromAStopThatIsLeftOutNobodyGoesOn() {
        typealias On = OutsideJourney.GoesOn
        var a = ride(10, 30), b = ride(40, 60)
        (a.from, a.to, b.from, b.to) = ("Bern", "Olten", "Olten", "Zürich HB")
        a.trouble = .to
        let first = way("a", [a, b])
        // (not on it yet, on board, and once the next one should have left without them)
        #expect(first.goesOn(now) == On(stop: "Bern"))
        #expect([15.0, 35, 50, 90].allSatisfy { first.goesOn(now + $0 * 60) == nil })
        a.trouble = nil
        b.trouble = .to
        let last = way("a", [a, b])
        #expect(last.goesOn(now + 15 * 60) == On(stop: "Olten", at: now + 30 * 60, isAboard: true))
        #expect(last.goesOn(now + 35 * 60) == On(stop: "Olten"))
        #expect(last.goesOn(now + 50 * 60) == nil && last.goesOn(now + 90 * 60) == nil)
    }

    @Test func aTrainTheIPhoneSaysTheyMissedTakesNobodyAlong() {
        // By its times they would sit in the S3 to Bern; the iPhone knows that they stand on the platform.
        var a = ride(-2, 12), b = ride(20, 40)
        (a.from, a.to, b.from, b.to) = ("Münchenbuchsee", "Bern", "Bern", "Thun")
        let j = way("a", [a, b]), aboard = OutsideJourney.GoesOn(stop: "Bern", at: now + 25 * 60, isAboard: true)
        #expect(j.goesOn(now)?.isAboard == true && j.goesOn(now, isBroken: true) == nil)
        // What its rides show themselves is no word of where they are: they are on board until the change that does not work.
        b.trouble = .cancelled
        #expect(way("a", [a, b]).goesOn(now, isBroken: true)?.stop == "Bern")
        a.arr = now + 25 * 60
        b.trouble = nil
        #expect(way("a", [a, b]).goesOn(now, isBroken: true) == aboard)
    }

    @Test func anotherWayGoesAlongWithTheTrip() {
        let bern = bern, olten = WatchSpot(latitude: 47.352, longitude: 7.9077), zurich = north(90_000)
        var a = ride(-10, 30), b = ride(40, 60)
        (a.from, a.to, b.from, b.to) = ("Bern", "Olten", "Olten", "Zürich HB")
        b.trouble = .cancelled
        let place = WatchPlace(title: "Uster", symbol: "house", spot: north(100_000)),
            trip = BrokenTrip(journey: way("a", [a, b]), stops: ["Bern": bern, "Olten": olten, "Zürich HB": zurich])
        #expect(trip.names == ["Bern", "Olten", "Zürich HB"])
        let then = trip.place(place, now: now)
        #expect(then.from == WatchPlace.Start(name: "Olten", spot: olten, at: now + 30 * 60, isAboard: true))
        // The train gets later: they are there later, and what leaves before that is not for them.
        var late = trip.journey
        late.rides[0].arr += 6 * 60
        let by = trip.place(then, as: late, now: now + 60)
        #expect(by.from?.at == now + 36 * 60 && by.key == then.key)
        let k = KeptWays(ways: [way("33", [ride(33, 70)]), way("40", [ride(40, 80)])], from: olten, at: now, tried: now)
        func rows(_ p: WatchPlace, _ t: Double) -> [String]? {
            p.start(here: bern, now: t).map { k.left(t, .at($0.spot, when: $0.time)).map(\.id) }
        }
        #expect(rows(then, now + 60) == ["33", "40"] && rows(by, now + 60) == ["40"])
        // At the time it was to be there first they are still on board.
        let still = trip.place(then, as: late, now: now + 31 * 60)
        #expect(still.start(here: bern, now: now + 31 * 60)?.spot == olten)
        // It is not followed any more: as it was then. The iPhone says they are elsewhere, or nobody knows where the stop is: from where they are.
        #expect(trip.place(by, now: now + 60) == then)
        late.rides[1].trouble = nil
        #expect(trip.place(then, as: late, isBroken: true, now: now + 60).from == nil)
        #expect(BrokenTrip(journey: trip.journey).place(then, now: now).from == nil)
        #expect(trip.place(WatchPlace(title: "Olten", symbol: "tram", spot: olten), now: now).from == nil)
    }

    @Test func onFootFromTheNextStopIsCountedFromWhenTheyAreThere() {
        let there = WatchWhere.at(bern, when: now + 30 * 60)
        #expect(there.earliest(now) == now + 30 * 60 && there.earliest(now + 3600) == now + 3600)
        #expect(here.earliest(now) == now && WatchWhere.looking.earliest(now) == now)
        // The train is there at 40, on foot it would be 44, and 14 only for somebody who set out now.
        let k = KeptWays(
            ways: [way("walk", [], before: 14), way("train", [ride(32, 40)]), way("gone", [ride(20, 35)])],
            from: bern, at: now, tried: now
        )
        #expect(k.left(now, there).map(\.id) == ["train", "walk"] && left(k) == ["walk", "gone", "train"])
        #expect(k.shown(.own, there, now: now).best(now)?.id == "train")
        // (all that leave after they are there have left by then: it is asked again)
        let early = KeptWays(ways: [way("gone", [ride(20, 35)])], from: bern, at: now, tried: now)
        #expect(early.nextAsk(now, here: bern) == now + WatchAsks.waysS)
        #expect(early.nextAsk(now, here: bern, when: now + 30 * 60) == now + WatchAsks.leastS)
    }

    @Test func fromWhereTheyGoOn() {
        let olten = WatchSpot(latitude: 47.352, longitude: 7.9077)
        var there = WatchPlace(title: "Uster", symbol: "house", spot: north(9000))
        func start(_ here: WatchSpot?, _ t: Double = 0) -> [Double?]? {
            there.start(here: here, now: now + t).map { [$0.spot == olten ? 1 : 0, $0.time] }
        }
        #expect(start(nil) == nil && start(bern) == [0, nil])
        // (on board: where the train is now says nothing until they are there)
        there.from = .init(name: "Olten", spot: olten, at: now + 600, isAboard: true)
        #expect(start(bern) == [1, now + 600] && start(nil) == [1, now + 600])
        #expect(start(bern, 601) == [0, nil] && start(nil, 601) == [1, nil])
        there.from?.isAboard = false
        #expect(start(bern) == [0, nil] && start(nil) == [1, now + 600])
        #expect(there.key != WatchPlace(title: "Uster", symbol: "house", spot: north(9000)).key)
    }

    @Test func nobodyLooksForAWayToWhereTheyAre() {
        #expect(WatchAsks.isThere(bern, north(200)) && !WatchAsks.isThere(bern, north(300)))
        #expect(!WatchAsks.isThere(nil, bern))
    }

    @Test func keptWaysAreReadBackAsTheyWere() throws {
        let k = KeptWays(ways: [way("a", [ride(10, 30)])], chosen: "a", from: bern, at: now, tried: now)
        #expect(try JSONDecoder().decode(KeptWays.self, from: JSONEncoder().encode(k)) == k)
    }

    @Test func waysAreAskedForAgainOnceTheyHaveGoneOrSomebodyHasWalkedOn() {
        let k = KeptWays().after(.success(.init(ways: [way("a", [ride(5, 30)])])), to: "Thun", from: bern, now: now)
        var on = bern
        on.latitude += 0.003 // (330 m)
        #expect(KeptWays().nextAsk(now, here: bern) <= now)
        #expect(k.nextAsk(now, here: bern) == now + 90)
        #expect(k.nextAsk(now, here: on) == now + 15)
        #expect(k.nextAsk(now + 6 * 60, here: bern) == now + 15)
        #expect(k.nextAsk(now - 3600, here: bern) <= now - 3600)
        #expect(k.after(.failure(NoAnswer()), to: "Thun", from: bern, now: now).nextAsk(now, here: bern) == now + 2)
    }

    // MARK: Which

    @Test func theFirstToArriveIsOnTopAndWhatDoesNotGoIsNeverThatOne() {
        let k = KeptWays(
            ways: [
                way("off", [ride(2, 20, .cancelled)]),
                way("slow", [ride(4, 60)]),
                way("best", [ride(9, 40)]),
                way("later", [ride(30, 70)]),
                way("gone", [ride(-3, 20)])
            ],
            from: bern, at: now, tried: now
        )
        #expect(left(k) == ["best", "off", "slow", "later"])
        #expect(best(k)?.id == "best")
        #expect(best(KeptWays(ways: [way("off", [ride(2, 20, .cancelled)])], at: now)) == nil)
    }

    @Test func theEnginesChoiceIsOnTopUntilItHasGone() {
        let k = KeptWays(ways: [way("a", [ride(2, 20)]), way("b", [ride(8, 30)])], chosen: "b", at: now)
        #expect(best(k)?.id == "b" && left(k) == ["b", "a"])
        #expect(best(KeptWays(ways: [way("a", [ride(2, 20)]), way("b", [ride(-8, 30)])], chosen: "b", at: now))?
            .id == "a")
    }

    @Test func theSameRidesAsTheyWereHeardOfLast() {
        var early = way("a", [ride(5, 30)]), late = way("x", [ride(8, 33)])
        early.rides[0].ask = "t1"
        late.rides[0].ask = "t1"
        let k = KeptWays(ways: [way("b", [ride(9, 40)]), late], at: now)
        #expect(k.latest(early)?.id == "x")
        #expect(k.latest(way("a", [ride(5, 30)])) == nil)
        // (the newest answer has it no more: it stays as it was heard of last, with that time)
        let last = WayHeard(journey: way("a", [ride(5, 30)]), at: now - 90)
        #expect(k.heard(last) == last && k.heard(.init(journey: early)) == WayHeard(journey: late, at: now))
        #expect(k.age(last, here, .own, now: now) == asOf(now - 90))
        #expect(k.age(k.heard(.init(journey: early)), here, .own, now: now) == nil)
    }

    @Test func whatHasLeftIsNotStarted() {
        var j = way("a", [ride(5, 30)], before: 3)
        #expect(j.goesAt == now + 120 && !j.hasLeft(now + 150) && j.hasLeft(now + 151))
        // (by the time to the second, not the minute that is shown)
        j.exact = now + 170
        #expect(j.goesAt == now + 170 && !j.hasLeft(now + 200) && j.hasLeft(now + 201))
        #expect(left(KeptWays(ways: [j], at: now), now + 190) == ["a"])
        // (its rides were heard of anew: the train is later)
        j.rides[0].dep += 300
        #expect(j.goesAt == now + 420)
        #expect(!way("walk", [], before: 14).hasLeft(now + 7200))
    }

    @Test func anotherDayIsSaid() {
        // (nine in the morning in Switzerland)
        func day(_ hours: Double) -> String? {
            var j = way("a", [ride(hours * 60, hours * 60 + 30)])
            j.day = "Sun 17 Jan"
            return j.otherDay(.own, now)
        }
        #expect(day(0.5) == nil && day(14) == nil && day(16) == OutsideWords.own.tomorrow && day(40) == "Sun 17 Jan")
        #expect(way("walk", [], before: 14).otherDay(.own, now) == nil)
    }

    @Test func whereTheEngineWouldWalkThatIsOnTop() {
        let walk = OutsidePlan.Walk(leave: now, arrive: now + 14 * 60, metres: 1100), bus = way("bus", [ride(3, 12)])
        let foot = KeptWays().after(.success(.init(ways: [bus], walk: walk)), to: "Thun", from: bern, now: now)
        #expect(left(foot) == [KeptWays.walk, "bus"])
        #expect(best(foot)?.end(now) == now + 14 * 60 && best(foot)?.destination == "Thun")
        let ride = KeptWays().after(
            .success(.init(ways: [bus], walk: walk, best: "bus")),
            to: "Thun",
            from: bern,
            now: now
        )
        #expect(left(ride) == ["bus", KeptWays.walk])
        // (no way at all: it is asked again, but not every few seconds)
        let none = KeptWays().after(.success(.init()), to: "Thun", from: bern, now: now)
        #expect(left(none).isEmpty && none.nextAsk(now, here: bern) == now + WatchAsks.waysS)
    }

    @Test func ofTwoThatArriveTogetherTheLaterStart() {
        let k = KeptWays(ways: [way("early", [ride(2, 40)]), way("late", [ride(12, 40)])], at: now)
        #expect(best(k)?.id == "late")
    }

    @Test func onFootOneLeavesWhenever() {
        let k = KeptWays(ways: [way("walk", [], before: 14), way("bus", [ride(3, 20)])], at: now)
        #expect(best(k)?.id == "walk")
        #expect(best(k)?.end(now) == now + 14 * 60)
        #expect(left(k, now + 3600) == ["walk"])
        // (from where, nobody knows)
        #expect(k.left(now, .looking).map(\.id) == ["bus"] && k.left(now, .missing).map(\.id) == ["bus"])
    }

    @Test func farFromWhereTheyWereAskedNothingIsLeft() {
        let k = KeptWays(ways: [way("a", [ride(5, 30)])], from: bern, at: now, tried: now)
        #expect(left(k) == ["a"] && k.left(now, .at(north(2000))).isEmpty)
        #expect(k.shown(.own, .at(north(2000)), now: now) == WaysShown(why: .asking))
    }

    @Test func aBitFurtherOnTheyArePaleAndSayTheirAge() {
        let k = KeptWays(ways: [way("a", [ride(5, 30)])], from: bern, at: now, tried: now),
            near = k.shown(.own, .at(north(150)), now: now), on = k.shown(.own, .at(north(330)), now: now)
        #expect(near.age == nil && !near.isPale)
        #expect(on.age == asOf(now) && on.isPale && on.best(now)?.id == "a")
    }

    @Test func afterThreeHoursNoneIsLeft() {
        let k = KeptWays(
            ways: [way("a", [ride(300, 330)]), way("walk", [], before: 14)],
            from: bern,
            at: now,
            tried: now
        )
        #expect(left(k, now + 3 * 3600 - 1).count == 2 && left(k, now + 3 * 3600).isEmpty)
        #expect(k.shown(.own, here, now: now + 3 * 3600).why == .asking)
    }

    @Test func withoutTheirPositionNothingOfBeforeIsShown() {
        let k = KeptWays(ways: [way("a", [ride(5, 30)])], from: bern, at: now, tried: now)
        #expect(k.shown(.own, .refused, now: now) == WaysShown(why: .refused))
        #expect(k.shown(.own, .looking, now: now).best(now)?.id == "a")
    }

    @Test func thereIsNoWayOnlyWhereTheLastAnswerSaysSo() {
        func why(_ k: KeptWays, _ at: WatchWhere? = nil, _ t: Double = 0) -> WaysShown.Why? {
            k.shown(.own, at ?? here, now: now + t).why
        }
        func after(_ e: Error, _ n: Int, _ k: KeptWays = KeptWays()) -> KeptWays {
            (0 ..< n).reduce(k) { k, _ in k.after(.failure(e), to: "Thun", from: bern, now: now) }
        }
        let none = KeptWays().after(.success(.init()), to: "Thun", from: bern, now: now),
            offline = URLError(.notConnectedToInternet)
        #expect(why(KeptWays()) == .asking && why(KeptWays(), .looking) == .locating)
        #expect(why(KeptWays(), .missing) == .missing)
        #expect(why(none) == .noWay && why(none, .at(north(400))) == .asking && why(none, nil, 600) == .asking)
        #expect(why(after(NoAnswer(), 1)) == .asking && why(after(NoAnswer(), 2)) == .failed)
        #expect(why(after(offline, 2)) == .offline && why(after(URLError(.timedOut), 2)) == .failed)
        #expect(why(after(NoAnswer(), 2, none)) == .failed && why(after(offline, 2), nil, 600) == .asking)
        // (all of them have gone: the next ones are being asked for)
        #expect(why(KeptWays(ways: [way("a", [ride(-9, 30)])], from: bern, at: now, tried: now)) == .asking)
    }

    @Test func aFailureKeepsWhatWasKnownAndSaysItsAge() {
        let w = OutsideWords.own, offline = URLError(.notConnectedToInternet)
        let k = KeptWays().after(.success(.init(ways: [way("a", [ride(25, 50)])])), to: "Thun", from: bern, now: now)
        func age(_ k: KeptWays, _ t: Double) -> String? {
            k.shown(w, here, now: now + t).age
        }
        #expect(age(k, 0) == nil && age(k, 200) == asOf(now))
        let once = k.after(.failure(offline), to: "Thun", from: bern, now: now + 10),
            twice = once.after(.failure(offline), to: "Thun", from: bern, now: now + 12)
        #expect(once.ways.count == 1 && age(once, 10) == nil)
        #expect(age(twice, 12) == OutsideWords.fill(w.offlineAsOf, hm(now)))
        // (a while later that says nothing of now any more: only how old they are)
        #expect(age(twice, 600) == asOf(now))
        let server = k.after(.failure(NoAnswer()), to: "Thun", from: bern, now: now + 10)
            .after(.failure(NoAnswer()), to: "Thun", from: bern, now: now + 12)
        #expect(age(server, 12) == asOf(now))
    }

    @Test func theyAreSaidToBeByTheTimetableWhereThereIsNoLiveData() {
        let foot = OutsidePlan.Walk(leave: now, arrive: now + 900, metres: 1000)
        func shown(_ a: OutsidePlan.Answer) -> WaysShown {
            KeptWays().after(.success(a), to: "Thun", from: bern, now: now).shown(.own, here, now: now)
        }
        let one = way("a", [ride(25, 50)])
        #expect(shown(.init(ways: [one], isLive: false)).isPlan && !shown(.init(ways: [one])).isPlan)
        // (a walk needs no live data)
        #expect(!shown(.init(walk: foot, isLive: false)).isPlan)
        // One that is on show by itself, until the next answer has it with live data, or no longer has it.
        let k = KeptWays().after(.success(.init(ways: [one], isLive: false)), to: "Thun", from: bern, now: now)
        #expect(k.isPlan(WayHeard(journey: one, at: now)) && !k.isPlan(WayHeard(journey: one, at: now - 90)))
        #expect(k.after(.failure(NoAnswer()), to: "Thun", from: bern, now: now + 90).isPlan == true)
        #expect(k.after(.success(.init(ways: [one])), to: "Thun", from: bern, now: now + 90).isPlan == nil)
    }

    @Test func aWayIsReadOutWithWhatItsTimesAre() {
        let w = OutsideWords.own, j = way("a", [ride(10, 30), ride(40, 60)], before: 6)
        #expect(j.spoken(w, now: now, start: now) == [
            "\(w.leaveAt) \(hm(now + 240))", "\(w.mode(j.rides[0].line.mode)) S3", "\(w.mode(j.rides[1].line.mode)) S3",
            "\(w.arrival) \(hm(now + 3600))"
        ].joined(separator: ", "))
        var late = j
        late.rides[1].lateArr = 4
        #expect(late.spoken(w, now: now, start: now).hasSuffix("\(w.arrival) \(hm(now + 3600)), +4"))
        let off = way("b", [ride(10, 30, .cancelled)])
        #expect(off.spoken(w, now: now, start: now).hasSuffix(off.said(w, now: now).title))
        #expect(way("c", [], before: 14).spoken(w, now: now, start: now + 600)
            == "\(w.walk) 14 \(w.minutes), \(w.arrival) \(hm(now + 24 * 60))")
    }

    @Test func theStopsOfATripAreKnownByTheirIDs() {
        var j = way("a", [ride(10, 30), ride(40, 60)])
        (j.rides[0].ask, j.rides[1].ask) = (nil, "st:1|1430|st:2|S3")
        (j.rides[0].from, j.rides[0].to, j.rides[1].from) = ("Olten", "Bern", "Bern")
        #expect(j.station(of: "Bern") == "st:1" && j.station(of: "Thun") == "st:2" && j.station(of: "Olten") == nil)
        j.rides[1].ask = "a trip"
        #expect(j.station(of: "Bern") == nil)
    }

    // MARK: The stores

    /// In place of the line to the engine: it says that there is no way and no such stop, or nothing at all.
    private final class Line {
        private(set) var asks = 0
        var takesS = 0.05
        var error: Error?
        /// It says this instead.
        var says: PbWriter?
        private(set) var last = Data()
        func send(_ r: URLRequest) async throws -> (Data, URLResponse) {
            asks += 1
            last = r.httpBody ?? Data()
            try await Task.sleep(for: .seconds(takesS))
            if let error { throw error }
            let url = try #require(r.url), status = says == nil ? "3" : "0",
                head = ["Content-Type": "application/grpc-web+proto", "grpc-status": status]
            func frame(_ flag: UInt8, _ bytes: [UInt8]) -> [UInt8] {
                [flag] + withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { Array($0) } + bytes
            }
            let body = says.map { Data(frame(0, $0.bytes) + frame(0x80, Array("grpc-status: 0\r\n".utf8))) }
            return (body ?? Data(), try #require(HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: head
            )))
        }
    }
    private func withDefaults(_ body: (UserDefaults) async throws -> Void) async throws {
        let name = "watch-pages-\(UUID().uuidString)", d = try #require(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        try await body(d)
    }
    private func ways(_ d: UserDefaults, _ line: Line) -> WaysStore {
        let s = WaysStore(store: OutsideStore(defaults: d, isShared: false), own: d)
        s.send = { try await line.send($0) }
        return s
    }
    private func until(_ isSo: () -> Bool) async throws {
        while !isSo() { try await Task.sleep(for: .milliseconds(5)) }
    }
    private var thun: WatchPlace { WatchPlace(title: "Thun", symbol: "house", spot: north(-20000)) }
    private var how: WaysStore.Ask { WaysStore.Ask(from: bern, engine: "https://engine.example") }

    @Test(.timeLimit(.minutes(1))) func twoPagesOfOnePlaceAskOnce() async throws {
        try await withDefaults { d in
            let line = Line(), store = ways(d, line), place = thun, how = how
            let pages = (0 ..< 2).map { _ in Task { await store.keep(place) { how } } }
            try await until { store.kept[place.key]?.at != nil }
            // (whoever came second does not ask for what has just come)
            try await Task.sleep(for: .seconds(0.8))
            pages.forEach { $0.cancel() }
            for p in pages { await p.value }
            #expect(line.asks == 1 && store.kept[place.key]?.fails == 0)
        }
    }

    @Test(.timeLimit(.minutes(1))) func theOtherPageAsksWhereTheFirstHasGone() async throws {
        try await withDefaults { d in
            let line = Line(), store = ways(d, line), place = thun, how = how
            line.takesS = 0.3
            let first = Task { await store.keep(place) { how } }
            try await until { line.asks == 1 }
            let second = Task { await store.keep(place) { how } }
            first.cancel()
            try await until { store.kept[place.key]?.at != nil }
            second.cancel()
            #expect(line.asks == 2 && store.kept[place.key]?.fails == 0)
        }
    }

    @Test(.timeLimit(.minutes(1))) func aPullWaitsForWhatIsBeingAskedFor() async throws {
        try await withDefaults { d in
            let line = Line(), store = ways(d, line), place = thun, how = how
            line.takesS = 0.3
            let page = Task { await store.keep(place) { how } }
            try await until { line.asks == 1 }
            await store.ask(place, how)
            #expect(line.asks == 1 && store.kept[place.key]?.at != nil)
            await store.ask(place, how)
            #expect(line.asks == 2)
            page.cancel()
        }
    }

    @Test(.timeLimit(.minutes(1))) func whatIsKeptGoesWithItsPlaceAndWithThePosition() async throws {
        try await withDefaults { d in
            let line = Line(), store = ways(d, line), place = thun, how = how
            var on = place
            on.from = .init(name: "Olten", spot: north(9000))
            store.take(saved: [place.spot])
            await store.ask(place, how)
            await store.ask(on, how)
            #expect(store.kept.count == 2 && ways(d, line).kept.keys.map(\.to) == [place.spot])
            // (one that is on show stays there, but not on the watch)
            store.take(saved: [], onShow: place.spot)
            #expect(store.kept.count == 2 && ways(d, line).kept.isEmpty)
            store.take(saved: [place.spot])
            await store.ask(place, how)
            // (the app starts anew, and the place has been removed meanwhile)
            let next = ways(d, line)
            #expect(next.kept.count == 1)
            next.take(saved: [])
            #expect(next.kept.isEmpty && ways(d, line).kept.isEmpty)
            store.forget()
            #expect(store.kept.keys.map(\.from) == [on.from?.spot] && ways(d, line).kept.isEmpty)
        }
    }

    @Test(.timeLimit(.minutes(1))) func whatWasAskedForBeforeThePositionWentIsNotKept() async throws {
        try await withDefaults { d in
            let line = Line(), store = ways(d, line), place = thun, how = how
            line.takesS = 0.2
            store.take(saved: [place.spot])
            let pull = Task { await store.ask(place, how) }
            try await until { line.asks == 1 }
            store.forget()
            await pull.value
            #expect(store.kept.isEmpty && ways(d, line).kept.isEmpty)
        }
    }

    @Test(.timeLimit(.minutes(1))) func allOfItIsByTheTimetablesClock() async throws {
        try await withDefaults { d in
            let line = Line(), store = ways(d, line), place = thun
            OutsideStore(defaults: d, isShared: false).tell(clockError: 600)
            await store.ask(place, how)
            let at = try #require(store.kept[place.key]?.at)
            #expect(abs(at - Date.now.timeIntervalSince1970 - 600) < 60)
        }
    }

    @Test(.timeLimit(.minutes(1))) func aBoardIsAskedForOnceByTwo() async throws {
        try await withDefaults { d in
            let line = Line(), store = BoardStore(store: OutsideStore(defaults: d, isShared: false)),
                bern = OutsideStop(uic: "8507000", name: "Bern"), engine = how.engine
            store.send = { try await line.send($0) }
            let pages = (0 ..< 2).map { _ in Task { await store.keep(bern, engine: engine) } }
            try await until { store.boards[bern.uic] != nil }
            try await Task.sleep(for: .seconds(0.8))
            pages.forEach { $0.cancel() }
            // (each of the ids it may have)
            #expect(line.asks == bern.stations.count && store.boards[bern.uic]?.isUnknown == true)
            line.error = URLError(.timedOut)
            await store.ask(bern, engine: engine)
            #expect(store.boards[bern.uic]?.isOffline == false && store.boards[bern.uic]?.fails == 2)
        }
    }

    @Test(.timeLimit(.minutes(1))) func aBoardSaysWhetherThereIsLiveData() async throws {
        try await withDefaults { d in
            let line = Line(), store = BoardStore(store: OutsideStore(defaults: d, isShared: false)),
                bern = OutsideStop(uic: "8507000", name: "Bern")
            store.send = { try await line.send($0) }
            var said = PbWriter()
            line.says = said
            await store.ask(bern, engine: how.engine)
            #expect(store.boards[bern.uic]?.isPlan == true && store.boards[bern.uic]?.at != nil)
            said.varint(4, 1)
            line.says = said
            await store.ask(bern, engine: how.engine)
            #expect(store.boards[bern.uic]?.isPlan == nil && store.boards[bern.uic]?.fails == 0)
        }
    }

    /// A stop that is no part of a station has another id with the engine: it is asked for by where it is, and only then there is no way.
    @Test(.timeLimit(.minutes(1))) func aStopThatIsNotKnownByItsIDIsAskedForByItsPlace() async throws {
        let line = Line(), place = WatchSpot(latitude: 46.95, longitude: 7.45, station: "st:Parentch:1:sloid:7000")
        func ask(_ to: WatchSpot) async throws -> OutsidePlan.Answer {
            try await OutsidePlan.load(from: bern, to: to, name: "", options: Data(), engine: how.engine, now: { now },
                                       send: { try await line.send($0) })
        }
        #expect(try await ask(place).isEmpty && line.asks == 2)
        #expect([UInt8](line.last.dropFirst(5))
            == OutsidePlan.request(from: bern, to: place.withoutStation, options: Data()).bytes)
        #expect(try await ask(place.withoutStation).isEmpty && line.asks == 3)
        line.says = PbWriter()
        #expect(try await ask(place).isEmpty && line.asks == 4)
    }

    @Test(.timeLimit(.minutes(1))) func aSavedJourneyOfWhichNothingLiveIsKnownSaysSo() async throws {
        try await withDefaults { d in
            let line = Line(), store = HeardStore(store: OutsideStore(defaults: d, isShared: false)),
                t = Date.now.timeIntervalSince1970, engine = how.engine
            var j = way("a", [ride(0, 0)])
            (j.rides[0].dep, j.rides[0].arr, j.rides[0].ask) = (t + 1200, t + 2400, "t")
            #expect(!store.isPlan(j, now: t))
            store.send = { try await line.send($0) }
            let journey = j, page = Task { await store.keep(journey, engine: engine) }
            try await until { store.heard["a"] != nil }
            page.cancel()
            #expect(store.isPlan(j, now: t) && !store.isPlan(j, now: t - 7200))
            j.asOf = t - 60
            #expect(!store.isPlan(j, now: t))
        }
    }

    @Test(.timeLimit(.minutes(1))) func aSavedJourneyIsShownWithWhatIsKnownOfIt() async throws {
        try await withDefaults { d in
            let shared = OutsideStore(defaults: d, isShared: false), line = Line(), store = HeardStore(store: shared),
                t = Date.now.timeIntervalSince1970, w = OutsideWords.own
            var j = way("a", [ride(0, 0)])
            (j.rides[0].dep, j.rides[0].arr, j.rides[0].ask, j.asOf) = (t + 1200, t + 2400, "t", t - 900)
            var later = j.rides[0]
            later.dep += 180
            shared.tell([j])
            shared.keep(OutsideHeard(rides: [later], at: t - 600, tried: t - 600), of: "a")
            #expect(store.latest(j) == j && store.age(j, w, failed: "", now: t) == asOf(t - 900))
            store.look("a")
            #expect(store.latest(j).rides[0].dep == t + 1380)
            #expect(store.age(store.latest(j), w, failed: "", now: t) == asOf(t - 600))
            // (tomorrow's has the timetable's times, and needs none)
            #expect(store.age(j, w, failed: "", now: t - 86_400) == nil)
            store.send = { try await line.send($0) }
            let journey = j, engine = how.engine, page = Task { await store.keep(journey, engine: engine) }
            try await until { (store.heard["a"]?.tried ?? 0) >= t }
            page.cancel()
            // (the engine knows nothing of it: what was heard before stays, and is as old as it was)
            #expect(line.asks == 1 && store.heard["a"]?.fails == 0 && store.heard["a"]?.at == t - 600)
        }
    }

    @Test(.timeLimit(.minutes(1))) func aRideThatDoesNotRunStaysRememberedWhenThePageAsks() async throws {
        try await withDefaults { d in
            let shared = OutsideStore(defaults: d, isShared: false), line = Line(), store = HeardStore(store: shared),
                t = Date.now.timeIntervalSince1970, engine = how.engine
            store.send = { try await line.send($0) }
            @MainActor func trip(_ id: String, _ trouble: OutsideJourney.Ride.Trouble?) -> OutsideJourney {
                var j = way(id, [ride(0, 0, trouble)])
                (j.rides[0].dep, j.rides[0].arr, j.rides[0].ask, j.asOf) = (t - 300, t + 2400, id, t - 900)
                return j
            }
            @MainActor func ask(_ j: OutsideJourney) async throws {
                let page = Task { await store.keep(j, engine: engine) }
                try await until { (store.heard[j.id]?.tried ?? 0) >= t }
                page.cancel()
            }
            // The complication knew it before it should have left, and remembered it after the page had looked.
            let a = trip("a", nil), b = trip("b", .cancelled)
            shared.tell([a, b])
            var heard = OutsideHeard(rides: trip("a", .cancelled).rides, at: t - 200, tried: t - 200)
            shared.keep(heard, of: "a")
            store.look("a")
            heard.lost = "a"
            shared.keep(heard, of: "a")
            try await ask(store.latest(a))
            #expect(shared.heard["a"]?.lost == "a")
            // The iPhone had said it.
            try await ask(b)
            #expect(shared.heard["b"]?.lost == "b")
        }
    }

    // MARK: The steps

    @Test func theStepsOfAJourneyAndTheOneSomebodyIsOn() {
        let j = way("a", [ride(10, 30), ride(40, 60)], before: 6, after: 4)
        func kinds(_ m: Double) -> [WatchStep] {
            WatchStep.all(j, now: now + m * 60)
        }
        let all = kinds(20)
        #expect(all.map(\.kind) == [
            .walk(6),
            .ride(j.rides[0]),
            .change(10, isMissed: false, at: "Bern"),
            .ride(j.rides[1]),
            .walk(4),
            .there("Thun")
        ])
        #expect(all.map(\.isNow) == [false, true, false, false, false, false])
        #expect(all[0].when == .done && all[1].when == .now(0.5) && all[2].when == .ahead)
        #expect(WatchStep.current(kinds(0)) == 0 && WatchStep.current(kinds(35)) == 2 && WatchStep
            .current(kinds(62)) == 4)
        #expect(WatchStep.all(way("b", [ride(1, 9)]), now: now).count == 1)
    }

    @Test func aChangeWithoutTimeIsMissed() {
        let all = WatchStep.all(way("a", [ride(10, 42), ride(40, 60)]), now: now)
        #expect(all[1].kind == .change(0, isMissed: true, at: "Bern"))
        #expect(all[1].from <= all[1].to)
    }

    @Test func aWalkAloneHasItsMinutesAndItsEnd() {
        #expect(WatchStep.all(way("a", [], before: 14), now: now).map(\.kind) == [.walk(14), .there("Thun")])
    }

    // MARK: The words

    @Test func minutesStepWithTheClock() {
        let t = (now / 60).rounded(.down) * 60
        #expect(WatchMinutes.left(t + 300, t) == 5 && WatchMinutes.left(t + 300, t + 59) == 5 && WatchMinutes.left(
            t + 300,
            t + 60
        ) == 4)
        #expect(WatchMinutes.left(t - 60, t) == 0)
        #expect(WatchMinutes.counts(t + 59 * 60, t) && !WatchMinutes.counts(t + 3600, t))
    }

    @Test func aPlatformInTheDetailIsASign() {
        #expect(TripNow.parts("Platform 41/42 · 14:40 · level −3") == [
            .sign("41/42", "Platform"),
            .words("14:40"),
            .words("level −3")
        ])
        #expect(TripNow.parts("Gleis 11 → 41/42") == [.sign("41/42", "Gleis")])
        #expect(TripNow.parts("Voie 5") == [.sign("5", "Voie")] && TripNow.parts("Kante B") == [.sign("B", "Kante")])
        #expect(TripNow.parts("Platform 7AB") == [.sign("7AB", "Platform")])
        #expect(TripNow.parts("to Belp") == [.words("to Belp")] && TripNow.parts("nach Thun") == [.words("nach Thun")])
        #expect(TripNow.parts("350 m") == [.words("350 m")])
    }

    @Test func theTownIsLeftOutBesideWhereTheyAre() {
        func short(_ s: String) -> String {
            NearStop(stop: OutsideStop(uic: "8500001", name: s), mode: .bus, metres: 1)
                .shortName
        }
        #expect(short("Bern, Hirschengraben") == "Hirschengraben" && short("Bern") == "Bern" && short("Uster, A") ==
            "Uster, A")
    }

    @Test func wordsOfAnEarlierVersionAreFilledWithTheWatchsOwn() throws {
        var old = try #require(try JSONSerialization
            .jsonObject(with: JSONEncoder().encode(WatchWords.own)) as? [String: String])
        old["noTrip"] = nil
        old["start"] = "Los"
        let read = try JSONDecoder().decode(WatchWords.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(read.start == "Los" && read.noTrip == WatchWords.own.noTrip)
    }
}
