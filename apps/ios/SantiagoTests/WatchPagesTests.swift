// LOGIC_TEST
import Foundation
@testable import Santiago
import Testing

/// What the pages of the watch say and when they ask (docs/watch.md): `WatchAsks`, `KeptWays`, `WatchStep`, `WatchMinutes`, `WatchWords`.
@Suite struct WatchPagesTests {
    private let now = 1_800_000_000.0
    private let bern = WatchSpot(latitude: 46.9490, longitude: 7.4390)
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
        #expect(WatchAsks.next(unknown, now: now) == .infinity)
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
        #expect(j.nextStop(now) == "Bern")
        #expect(j.nextStop(now + 15 * 60) == "Olten")
        #expect(j.nextStop(now + 35 * 60) == "Olten")
        #expect(j.nextStop(now + 50 * 60) == "Zürich HB")
        #expect(j.nextStop(now + 90 * 60) == "Zürich HB")
        #expect(way("b", []).nextStop(now) == nil)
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
        #expect(k.left(now).map(\.id) == ["best", "off", "slow", "later"])
        #expect(k.best(now)?.id == "best")
        #expect(KeptWays(ways: [way("off", [ride(2, 20, .cancelled)])], at: now).best(now) == nil)
    }

    @Test func theEnginesChoiceIsOnTopUntilItHasGone() {
        let k = KeptWays(ways: [way("a", [ride(2, 20)]), way("b", [ride(8, 30)])], chosen: "b", at: now)
        #expect(k.best(now)?.id == "b" && k.left(now).map(\.id) == ["b", "a"])
        #expect(KeptWays(ways: [way("a", [ride(2, 20)]), way("b", [ride(-8, 30)])], chosen: "b", at: now).best(now)?
            .id == "a")
    }

    @Test func theSameRidesAsTheyWereHeardOfLast() {
        var early = way("a", [ride(5, 30)]), late = way("x", [ride(8, 33)])
        early.rides[0].ask = "t1"
        late.rides[0].ask = "t1"
        let k = KeptWays(ways: [way("b", [ride(9, 40)]), late], at: now)
        #expect(k.latest(early)?.id == "x")
        #expect(k.latest(way("a", [ride(5, 30)])) == nil)
    }

    @Test func whereTheEngineWouldWalkThatIsOnTop() {
        let walk = OutsidePlan.Walk(leave: now, arrive: now + 14 * 60, metres: 1100), bus = way("bus", [ride(3, 12)])
        let foot = KeptWays().after(.success(.init(ways: [bus], walk: walk)), to: "Thun", from: bern, now: now)
        #expect(foot.left(now).map(\.id) == [KeptWays.walk, "bus"])
        #expect(foot.best(now)?.end(now) == now + 14 * 60 && foot.best(now)?.destination == "Thun")
        let ride = KeptWays().after(
            .success(.init(ways: [bus], walk: walk, best: "bus")),
            to: "Thun",
            from: bern,
            now: now
        )
        #expect(ride.left(now).map(\.id) == ["bus", KeptWays.walk])
        // (no way at all: it is asked again, but not every few seconds)
        let none = KeptWays().after(.success(.init()), to: "Thun", from: bern, now: now)
        #expect(none.left(now).isEmpty && none.nextAsk(now, here: bern) == now + WatchAsks.waysS)
    }

    @Test func ofTwoThatArriveTogetherTheLaterStart() {
        let k = KeptWays(ways: [way("early", [ride(2, 40)]), way("late", [ride(12, 40)])], at: now)
        #expect(k.best(now)?.id == "late")
    }

    @Test func onFootOneLeavesWhenever() {
        let k = KeptWays(ways: [way("walk", [], before: 14), way("bus", [ride(3, 20)])], at: now)
        #expect(k.best(now)?.id == "walk")
        #expect(k.best(now)?.end(now) == now + 14 * 60)
        #expect(k.left(now + 3600).map(\.id) == ["walk"])
    }

    @Test func farFromWhereTheyWereAskedNothingIsLeft() {
        let k = KeptWays(ways: [way("a", [ride(5, 30)])], from: bern, at: now, tried: now)
        #expect(!k.left(now, here: bern).isEmpty)
        #expect(k.left(now, here: WatchSpot(latitude: 46.97, longitude: 7.439)).isEmpty)
    }

    @Test func aFailureKeepsWhatWasKnownAndSaysItsAge() {
        let w = OutsideWords.own
        var k = KeptWays().after(.success(.init(ways: [way("a", [ride(25, 50)])])), to: "Thun", from: bern, now: now)
        #expect(k.status(w, now: now) == nil)
        #expect(k.status(w, now: now + 200) == OutsideWords.fill(
            w.asOf,
            OutsideClock.hm(Date(timeIntervalSince1970: now))
        ))
        k = k.after(.failure(URLError(.notConnectedToInternet)), to: "Thun", from: bern, now: now + 10)
        #expect(k.ways.count == 1 && k.status(w, now: now + 10) == nil)
        k = k.after(.failure(URLError(.notConnectedToInternet)), to: "Thun", from: bern, now: now + 12)
        #expect(k.status(w, now: now + 12) == OutsideWords.fill(
            w.offlineAsOf,
            OutsideClock.hm(Date(timeIntervalSince1970: now))
        ))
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
