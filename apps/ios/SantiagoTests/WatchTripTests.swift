// LOGIC_TEST
import Foundation
import Testing
@testable import Santiago

/// The trip on the watch: whose it is, what it says without the iPhone, when it asks, and what it tells by itself.
struct WatchTripTests {
    /// Tuesday, 8 December 2026, noon in Switzerland.
    private let noon = 1_796_727_600.0, min = 60.0
    private let texts = WatchTexts()
    private func at(_ m: Double) -> Double {
        noon + m * min
    }

    private typealias Change = (inout OutsideJourney.Ride) -> Void
    private func ride(_ label: String, _ from: String, _ to: String, _ dep: Double, _ arr: Double, _ platform: String,
                      _ change: Change = { _ in }) -> OutsideJourney.Ride
    {
        var r = OutsideJourney.Ride(
            label: label, category: String(label.prefix { $0.isLetter }), number: String(label.drop { !$0.isNumber }),
            operator: "SBB",
            toward: to, from: from, to: to, dep: at(dep), arr: at(arr), platform: platform, ask: "st:\(label)|\(from)"
        )
        change(&r)
        return r
    }
    /// On foot at 12:10, S3 12:20 – 12:34 to Bern, IC 8 12:43 – 13:39 from platform 7 to Zürich, there at 13:45. Heard of at 12:00.
    private func journey(_ first: Change = { _ in }, _ second: Change = { _ in }) -> OutsideJourney {
        OutsideJourney(
            id: "a", rides: [
                ride("S3", "Münchenbuchsee", "Bern", 20, 34, "2", first),
                ride("IC 8", "Bern", "Zürich HB", 43, 99, "7", second)
            ],
            before: 10 * min, after: 6 * min, destination: "Uster", day: "Tue 8 Dec", asOf: noon
        )
    }
    /// Another trip: IC 6 13:07 – 14:04 from Olten to Basel.
    private var other: OutsideJourney {
        OutsideJourney(
            id: "b",
            rides: [ride("IC 6", "Olten", "Basel SBB", 67, 94, "11")],
            destination: "Basel SBB",
            day: "",
            asOf: noon
        )
    }
    private func followed(_ j: OutsideJourney) -> OutsideJourney {
        var j = j
        j.id = OutsideJourney.followed
        return j
    }

    /// What the iPhone says of the trip at a minute.
    private func word(
        _ m: Double,
        _ tone: TripNow.Tone = .walk,
        _ clock: TripNow.Clock? = nil,
        until: Double? = nil,
        place: String = "Said",
        of destination: String = "Uster",
        since: Double? = nil
    ) -> WatchTrip {
        var n = TripNow(
            tone: tone,
            symbol: "tram",
            title: "Said by the iPhone",
            start: Date(timeIntervalSince1970: at(10)),
            end: Date(timeIntervalSince1970: at(105)),
            arrival: "13:45"
        )
        (n.clock, n.until, n.place) = (clock, until.map { Date(timeIntervalSince1970: at($0)) }, place)
        return WatchTrip(
            at: at(m),
            now: n,
            words: WatchTripRules.words(texts, destination: destination),
            since: since.map(at)
        )
    }
    private func letter(_ m: Double, _ j: OutsideJourney? = nil, _ word: WatchTrip? = nil) -> WatchNews {
        WatchNews(at: at(m), state: .none, words: .own, journeys: j.map { [followed($0)] } ?? [], trip: word)
    }
    /// The iPhone follows the trip and has just said something.
    private func phones(_ word: WatchTrip?, _ j: OutsideJourney? = nil, m: Double) -> WatchTrips {
        var t = WatchTrips()
        _ = t.hear(letter(m, j ?? journey(), word), now: at(m))
        return t
    }
    private func own(_ j: OutsideJourney? = nil, m: Double = 0) -> WatchTrips {
        var t = WatchTrips()
        #expect(t.start(j ?? journey(), isPhoneNear: false, now: at(m)) == false)
        return t
    }
    private func now(_ t: WatchTrips, _ m: Double) -> TripNow? {
        t.shown(texts, now: at(m))?.now
    }
    private func heard(_ j: OutsideJourney, _ m: Double) -> OutsideHeard {
        OutsideHeard(
            rides: j.rides,
            at: at(m),
            tried: at(m)
        )
    }

    // MARK: Whose trip

    @Test func theOneStartedLastCounts() {
        var t = own(m: 5)
        // The iPhone began another one before: it is ended there, and the watch's stays.
        #expect(t.hear(letter(6, other, word(6, of: "Basel SBB", since: 2)), now: at(6)) == true)
        #expect(t.own != nil && t.phones == nil)
        // It does not know yet, and is told again; but once.
        #expect(t.hear(letter(5, other, word(5, of: "Basel SBB", since: 2)), now: at(6)) == false)
        #expect(t.hear(letter(7, other, word(7, of: "Basel SBB", since: 2)), now: at(7)) == true)
        // Begun there after that: now it is the iPhone's.
        #expect(t.hear(letter(9, other, word(9, of: "Basel SBB", since: 8)), now: at(9)) == false)
        #expect(t.own == nil && t.phones?.destination == "Basel SBB" && t.followed(now: at(9))?
            .destination == "Basel SBB")
        // And the watch's again: the iPhone is to end its own.
        #expect(t.start(journey(), isPhoneNear: true, now: at(10)) == true)
        #expect(t.own?.journey.id == OutsideJourney.followed && t.phones == nil)
    }

    @Test func theSameTripIsTheIPhonesAsSoonAsItIsHeardAgain() {
        // Near the iPhone nothing is begun a second time: it would be told twice.
        var t = phones(word(1, .walk, .leave, until: 10), m: 1)
        #expect(t.start(journey(), isPhoneNear: true, now: at(2)) == false)
        #expect(t.own == nil && t.shown(texts, now: at(2))?.isPhones == true)
        // Without it, its notifications do not come to the wrist: the watch takes over.
        #expect(t.start(journey(), isPhoneNear: false, now: at(2)) == false)
        #expect(t.own != nil)
        let booked = t.sync(texts, now: at(2))
        #expect(booked.count == 3)
        // What was written before that changes nothing.
        #expect(t.hear(letter(1, journey(), word(1, .walk, .leave, until: 10)), now: at(3)) == false)
        #expect(t.own != nil)
        // Back beside it: the iPhone knows better, and tells.
        #expect(t.hear(letter(6, journey(), word(6, .walk, .leave, until: 10)), now: at(6)) == false)
        #expect(t.own == nil && t.shown(texts, now: at(6))?.isPhones == true)
        #expect(t.sync(texts, now: at(6)) == [.cancel("trip.leave"), .cancel("trip.off.0"), .cancel("trip.off.1")])
    }

    @Test func endedOnTheWatchItStaysEnded() {
        var t = phones(word(12, .walk, since: 5), m: 12)
        #expect(t.end(now: at(13)) == true)
        #expect(t.shown(texts, now: at(13)) == nil && t.followed(now: at(13)) == nil)
        // A letter from before that is no reason to show it again; one from after says that the iPhone has not heard.
        #expect(t.hear(letter(12.5, journey(), word(12.5, since: 5)), now: at(13)) == false)
        #expect(t.hear(letter(40, journey(), word(40, since: 5)), now: at(40)) == true)
        #expect(t.shown(texts, now: at(40)) == nil)
        // Now it has, and begins the same trip again.
        #expect(t.hear(letter(41), now: at(41)) == false)
        #expect(t.ended == nil)
        #expect(t.hear(letter(42, journey(), word(42, since: 42)), now: at(42)) == false)
        #expect(t.shown(texts, now: at(42)) != nil)
        // Ended there: gone here.
        #expect(t.hear(letter(43), now: at(43)) == false)
        #expect(t.shown(texts, now: at(43)) == nil)
        // One that was started here is nobody else's affair.
        var mine = own()
        #expect(mine.end(now: at(5)) == false)
        #expect(mine.shown(texts, now: at(5)) == nil)
    }

    // MARK: The iPhone's word

    @Test func itsWordHoldsAsLongAsItCanBeTrue() {
        func holds(_ w: WatchTrip) -> Double {
            (WatchTripRules.holds(w.now, from: w.at) - noon) / min
        }
        #expect(holds(word(0, .walk, .leave, until: 10)) == 4)
        #expect(holds(word(8, .walk, .leave, until: 10)) == 10) // to set out: something else is to be done at once
        #expect(holds(word(12, .walk, .departure, until: 20)) == 14) // on foot
        #expect(holds(word(19, .ride, .departure, until: 20)) == 20.5) // the train has left
        #expect(holds(word(22, .ride, .arrival, until: 34)) == 26) // on board
        #expect(holds(word(33, .getOff, .arrival, until: 34)) == 34.5)
        #expect(holds(word(100, .walk, .arrival, until: 105)) == 102)
        #expect(holds(word(105, .arrived)) == 115)
        #expect(holds(word(30, .trouble)) == .infinity)
    }

    @Test func afterItsWordTheTimesGoOnAndNotBack() throws {
        // (minute of the word, tone, clock, until) → a moment after it, and where it stands by then
        let cases: [(Double, TripNow.Tone, TripNow.Clock, Double, Double, String, Double)] = [
            (3, .walk, .leave, 10, 8, "Münchenbuchsee", 10), // before the trip
            (11, .walk, .departure, 20, 15, "Münchenbuchsee", 20), // on the way to the platform
            (6, .ride, .departure, 20, 9, "Münchenbuchsee",
             20), // there already, before it was time to leave: not "Walk" again
            (22, .ride, .arrival, 34, 27, "Bern", 34), // on board
            (15, .ride, .arrival, 34, 19.5, "Bern", 34), // on an earlier train, before the planned one has left
            (30, .walk, .departure, 43, 32.2, "Platform", 43), // got off early, by the times still on board
            (50, .ride, .arrival, 99, 60, "Zürich HB", 99),
            (95, .walk, .arrival, 105, 98, "Uster", 105)
        ]
        for (m, tone, clock, until, later, place, to) in cases {
            let t = phones(word(m, tone, clock, until: until), m: m)
            let first = try #require(t.shown(texts, now: at(m + 1)))
            #expect(first.isPhones && !first.isStale && first.now.place == "Said", "\(m)")
            let then = try #require(t.shown(texts, now: at(later)))
            #expect(!then.isPhones && then.now.place == place, "\(m): \(then.now.place ?? "")")
            #expect(then.now.until == Date(timeIntervalSince1970: at(to)), "\(m)")
        }
    }

    @Test func thatItNoLongerWorksStaysSaid() throws {
        let t = phones(word(36, .trouble), m: 36)
        let soon = try #require(t.shown(texts, now: at(38))), later = try #require(t.shown(texts, now: at(80)))
        #expect(soon.isPhones && !soon.isStale)
        #expect(later.now.tone == .trouble && later.isStale)
        #expect(t.shown(texts, now: at(200)) == nil)
    }

    @Test func arrivedIsSaidForAWhile() {
        let t = phones(word(103, .arrived), m: 103)
        #expect(now(t, 112)?.tone == .arrived)
        #expect(now(t, 114) == nil)
    }

    @Test func aWordOfATripWhoseRidesAreNotHereYet() throws {
        var t = phones(word(1, .walk, .leave, until: 10), m: 1)
        var news = letter(1, journey(), word(2, .walk, .departure, until: 30, place: "Olten", of: "Basel SBB"))
        _ = t.hear(news, now: at(2))
        let s = try #require(t.shown(texts, now: at(2)))
        #expect(s.now.place == "Olten" && s.journey == nil && s.words.destination == "Basel SBB")
        #expect(t.shown(texts, now: at(10))?.isStale == true)
        news = letter(3, other, news.trip)
        _ = t.hear(news, now: at(3))
        #expect(t.shown(texts, now: at(3))?.journey?.destination == "Basel SBB")
    }

    @Test func aWordFromTheFutureIsNotNewerThanNow() {
        // The iPhone's clock is ten minutes ahead.
        var t = WatchTrips()
        _ = t.hear(letter(22, journey(), word(22, .ride, .arrival, until: 34)), now: at(12))
        #expect(t.phones?.from == at(12))
        #expect(t.shown(texts, now: at(13))?.isPhones == true && t.shown(texts, now: at(17))?.isPhones == false)
        // The app is started again, and reads the letter it kept.
        _ = t.hear(letter(22, journey(), word(22, .ride, .arrival, until: 34)), now: at(23))
        #expect(t.shown(texts, now: at(23))?.isPhones == false)
    }

    // MARK: By the times

    @Test func itSaysEachStepAndGoesByItself() throws {
        let t = own()
        #expect(now(t, 5)?.clock == .leave && now(t, 12)?.verb == texts.words.getOn)
        #expect(now(t, 25)?.place == "Bern" && now(t, 25)?.isNow == nil)
        let off = try #require(now(t, 32.5))
        #expect(off.tone == .getOff && off.isNow == true && off.verb == texts.watch.getOffNow && off.verbShort == texts
            .words.getOff)
        #expect(off.place == "Bern" && off.isThen == true)
        #expect(now(t, 32.4)?.tone == .ride)
        #expect(now(t, 36)?.verb == texts.words.change && now(t, 36)?.sign == "7")
        #expect(now(t, 101)?.place == "Uster" && now(t, 101)?.tone == .walk)
        let there = try #require(now(t, 106))
        #expect(there.tone == .arrived && there.place == "Uster" && there.until == nil && there.untilText == nil)
        // Heard of at 12:00 last, the IC may be late: it waits half an hour.
        #expect(now(t, 134) != nil && now(t, 136) == nil)
        var heardOf = t
        #expect(heardOf.took(heard(journey(), 98)) == true)
        #expect(now(heardOf, 114)?.tone == .arrived && now(heardOf, 115) == nil)
        heardOf.tidy(now: at(116))
        #expect(heardOf.own == nil)
    }

    @Test func itTurnsWhenItSaysSomethingElse() throws {
        let t = own()
        var m = at(0), turns = 0
        // From one turn to the next nothing changes.
        while let next = t.turn(after: m), turns < 200 {
            let s = t.shown(texts, now: m + 0.01), last = t.shown(texts, now: next - 0.01)
            let isSame = s == last
            #expect(isSame, "\((m - noon) / 60) to \((next - noon) / 60)")
            (m, turns) = (next, turns + 1)
        }
        #expect(turns > 15 && turns < 60)
        #expect(t.shown(texts, now: m) == nil)
    }

    @Test func overMidnight() throws {
        // To leave at 0:10, looked at from 23:00 on.
        let day = 12 * 60.0
        var j = journey()
        for i in j.rides.indices { j.rides[i].dep += day * min; j.rides[i].arr += day * min }
        j.asOf = at(day - 60)
        let t = own(j, m: day - 60)
        #expect(now(t, day - 60)?.day == texts.words.tomorrow && now(t, day + 1)?.day == nil)
        #expect(try #require(t.turn(after: at(day - 1))) <= at(day))
        #expect(t.notices(texts, now: at(day - 60)).first?.at == at(day + 9))
        #expect(t.notices(texts, now: at(day - 60)).first?.body.contains("00:20") == true)
    }

    // MARK: Late, cancelled, missed

    @Test func aLateTrainMovesWhatIsTold() throws {
        var t = own()
        _ = t.sync(texts, now: at(0))
        let late = journey({ $0.arr += 3 * 60; $0.lateArr = 3 })
        #expect(t.took(heard(late, 21)) == true)
        let orders = t.sync(texts, now: at(21))
        #expect(orders.count == 1)
        guard case .book(let n)? = orders.first else { Issue.record("not booked"); return }
        #expect(n.id == "trip.off.0" && n.at == at(35.5) && n.title.contains("Bern"))
        #expect(now(t, 33)?.tone == .ride && now(t, 36)?.isNow == true)
        #expect(t.sync(texts, now: at(21)) == [])
        // An older answer that comes after it, and one of another trip, change nothing.
        #expect(t.took(heard(journey(), 20)) == false)
        #expect(t.took(heard(other, 25)) == false)
        #expect(t.own?.journey.rides[0].lateArr == 3)
    }

    @Test func whatHasComeComesAgainOnlyWhenItIsMuchLater() {
        var t = own()
        _ = t.sync(texts, now: at(0))
        t.took(heard(journey({ $0.arr += 3 * 60 }), 33)) // told at 12:32:30, and now 12:37
        #expect(t.sync(texts, now: at(33)) == [])
        t.took(heard(journey({ $0.arr += 7 * 60 }), 34))
        let again = t.sync(texts, now: at(34))
        #expect(again
            .contains { if case .book(let n) = $0 { n.id == "trip.off.0" && n.at == at(39.5) } else { false } })
        // Earlier than was thought: at once, not never.
        var early = own()
        _ = early.sync(texts, now: at(0))
        early.took(heard(journey({ $0.arr -= 3 * 60 }), 30))
        let sooner = early.sync(texts, now: at(30))
        #expect(sooner.contains { if case .book(let n) = $0 { n.id == "trip.off.0" && n.at == at(30) } else { false } })
        #expect(early.sync(texts, now: at(30.1)) == [])
    }

    @Test func aCancelledTrain() throws {
        var t = own()
        _ = t.sync(texts, now: at(0))
        t.took(heard(journey({ _ in }, { $0.trouble = .cancelled }), 5))
        let orders = t.sync(texts, now: at(5))
        #expect(orders.contains(.cancel("trip.leave")) && orders.contains(.cancel("trip.off.1")))
        let told = orders.compactMap { if case .book(let n) = $0 { n } else { nil } }
        let bad = try #require(told.first { $0.kind == .trouble })
        #expect(bad.title == OutsideWords.fill(texts.words.isOff, "IC 8") && bad.body == "12:43 · Bern" && bad
            .wait(at(5)) == 0)
        // Whoever goes all the same still gets off in Bern, but changes to nothing.
        #expect(told.first { $0.id == "trip.off.0" }?.kind == .off)
        #expect(t.sync(texts, now: at(6)) == []) // once
        // Long after it should have left nobody is on it.
        #expect(now(t, 30)?.tone == .trouble && now(t, 60)?.tone == .trouble)
        #expect(now(t, 60)?.title == bad.title)
        // It runs after all: the notice goes, and the others come back.
        t.took(heard(journey(), 7))
        let back = t.sync(texts, now: at(7))
        #expect(back.contains(.cancel("trip.trouble")) && back
            .contains { if case .book(let n) = $0 { n.id == "trip.leave" } else { false } })
        #expect(now(t, 60)?.place == "Zürich HB")
        // Cancelled further on, once it has taken them along: they are on it.
        t.took(heard(journey({ _ in }, { $0.trouble = .cancelled }), 50))
        #expect(now(t, 60)?.place == "Zürich HB")
    }

    @Test func aStopLeftOut() {
        var t = own()
        t.took(heard(journey({ $0.trouble = .to }), 25))
        #expect(t.notices(texts, now: at(25)).map(\.kind) == [.trouble])
        #expect(now(t, 25)?.tone == .trouble && now(t, 50)?.tone == .trouble)
    }

    @Test func aMissedChange() {
        var t = own()
        t.took(heard(journey({ $0.arr += 12 * 60; $0.lateArr = 12 }), 22)) // 12:46 in Bern, the IC leaves at 12:43
        for m in [22.0, 40, 44, 60] {
            #expect(now(t, m)?.title == OutsideWords.fill(texts.words.noTime, "Bern"), "\(m)")
        }
        let all = t.notices(texts, now: at(22))
        #expect(all.map(\.kind) == [.trouble, .off] && all[1].at == at(44.5))
        // The iPhone saw them on it all the same: it waited.
        var j = journey({ $0.arr += 12 * 60 })
        j.asOf = at(50)
        #expect(now(phones(word(50, .ride, .arrival, until: 99), j, m: 50), 60)?.place == "Zürich HB")
    }

    // MARK: Being told

    @Test func whatIsToldAndWhen() {
        let t = own(), all = t.notices(texts, now: at(0))
        #expect(all.map(\.id) == ["trip.leave", "trip.off.0", "trip.off.1"])
        #expect(all.map(\.at) == [at(9), at(32.5), at(97.5)])
        #expect(all[0].title == texts.watch.timeToLeave && all[0]
            .body == "S3 · 12:20 · Münchenbuchsee · \(texts.words.platform) 2")
        #expect(all[1].title == OutsideWords.fill(texts.watch.changeAt, "Bern") && all[1]
            .body == "IC 8 · \(texts.words.platform) 7 · 12:43")
        #expect(all[2].title == OutsideWords.fill(texts.watch.getOffAt, "Zürich HB") && all[2].body == "IC 8 · 13:39")
        // Without a walk it is the ride that leaves; on a hop of a minute not before it has left.
        var hop = other
        hop.rides[0].arr = hop.rides[0].dep + 60
        let short = own(hop).notices(texts, now: at(0))
        #expect(short[0].title == texts.watch.rideSoon && short[0].at == at(66) && short[1].at == at(67))
    }

    @Test func onlyWhatIsStillToComeAndOnlyItsOwn() {
        // Started on the train: what is past is not told.
        var t = own(m: 25)
        let mine = t.sync(texts, now: at(25))
        #expect(mine.compactMap { if case .book(let n) = $0 { n.id } else { nil } } == ["trip.off.0", "trip.off.1"])
        #expect(t.due(after: at(32), by: at(33)).map(\.id) == ["trip.off.0"] && t.due(after: at(33), by: at(34))
            .isEmpty)
        #expect(t.ahead(now: at(33)).map(\.id) == ["trip.off.1"])
        // Ended: all of it is taken back, also what has come.
        _ = t.end(now: at(33))
        #expect(t.sync(texts, now: at(33)) == [.cancel("trip.off.0"), .cancel("trip.off.1")])
        // The iPhone tells its own.
        var p = phones(word(1, .walk, .leave, until: 10), m: 1)
        #expect(p.sync(texts, now: at(1)) == [])
        // Another trip begins with nothing of the one before.
        var next = own()
        _ = next.sync(texts, now: at(0))
        _ = next.start(other, isPhoneNear: false, now: at(40))
        let orders = next.sync(texts, now: at(40))
        #expect(orders.prefix(3).allSatisfy { if case .cancel = $0 { true } else { false } })
        #expect(orders.dropFirst(3).count == 2)
    }

    @Test func aWatchWhoseClockIsOff() throws {
        // It is four minutes behind the timetable: known until somebody sets it.
        let clock = PhoneClock(error: 240, wall: at(0) - 240, steady: 1000)
        let wall = at(5) - 240, time = wall + clock.error(wall: wall, steady: 1300)
        #expect(time == at(5))
        let t = own(), leave = try #require(t.notices(texts, now: time).first)
        #expect(leave.wait(time) == 4 * 60)
        let n = try #require(t.shown(texts, now: time)?.now)
        #expect(n.onPhone(ahead: 240).until == Date(timeIntervalSince1970: at(10) - 240) && n.untilText == "12:10")
        // Found out from an answer of the engine's.
        let date = "Tue, 08 Dec 2026 11:05:00 GMT"
        #expect(WatchTripRules.clockError(date: date, sent: wall - 1, received: wall, was: 0) == 240)
        #expect(WatchTripRules.clockError(date: date, sent: wall - 1, received: wall, was: 238) == 238)
        #expect(WatchTripRules.clockError(date: date, sent: at(5) + 11, received: at(5) + 12, was: 240) == 0)
        #expect(WatchTripRules.clockError(date: date, sent: wall - 9, received: wall, was: 0) == nil)
        #expect(WatchTripRules.clockError(date: nil, sent: wall, received: wall, was: 0) == nil)
    }

    // MARK: Asking

    @Test func howOftenItAsks() {
        func every(_ m: Double, _ sight: WatchTrips.Sight = .front) -> Double? {
            var j = journey()
            j.asOf = at(m)
            return own(j, m: m).nextAsk(.init(last: at(m)), sight, now: at(m)).map { $0 - at(m) }
        }
        #expect(every(-400) == 3600 && every(-120) == 900 && every(-30) == 60)
        #expect(every(17) == 30 && every(25) == 60 && every(60, .dimmed) == 120)
        #expect(every(60, .away) == nil)
        let t = own()
        // To the front: at once, but not twice in a moment.
        #expect(t.nextAsk(.init(last: at(24.9), isHasty: true), .front, now: at(25)) == at(24.9) + 20)
        #expect(t.nextAsk(.init(last: at(24), fails: 5, isHasty: true), .front, now: at(25)) == at(25))
        // After failures with growing pauses.
        let pauses = (1 ... 8).map { t.nextAsk(.init(last: at(25), fails: $0), .front, now: at(25))! - at(25) }
        #expect(pauses == [15, 30, 60, 120, 240, 300, 300, 300])
    }

    @Test func theFreshWordOfTheIPhoneMakesItNeedless() {
        let t = phones(word(22, .ride, .arrival, until: 34), m: 22)
        #expect(t.nextAsk(.init(isHasty: true), .front, now: at(23)) == at(26))
        #expect(t.nextAsk(.init(isHasty: true), .front, now: at(27)) == at(27))
        #expect(!t.asksPhone(last: 0, now: at(25)) && t.asksPhone(last: 0, now: at(25.8)) && !t.asksPhone(
            last: at(25.7),
            now: at(25.8)
        ))
        #expect(phones(word(22, .trouble), m: 22).nextAsk(.init(), .front, now: at(23)) == at(26))
    }

    @Test func whatIsAskedFor() {
        var t = own()
        #expect(t.asking(now: at(5))?.rides.compactMap(\.ask).count == 2)
        // The first ride is over and was heard of; later the second may be late still, for half an hour.
        t.took(heard(journey(), 33))
        #expect(t.asking(now: at(40))?.rides.compactMap(\.ask) == ["st:IC 8|Bern"])
        #expect(t.asking(now: at(110)) != nil && t.asking(now: at(136)) == nil)
        // A ride that was not asked for keeps its times.
        var h = heard(journey({ _ in }, { $0.arr += 60 }), 41)
        h.rides[0] = nil
        #expect(t.took(h) == true)
        #expect(t.own?.journey.rides[0].arr == at(34) && t.own?.journey.rides[1].arr == at(100))
        t.took(heard(journey(), 98))
        #expect(t.asking(now: at(110)) == nil)
    }

    @Test func outOfSight() {
        var t = own(m: -200)
        _ = t.sync(texts, now: at(-200))
        #expect(t.nextRefresh(now: at(-200)) == at(-50))
        #expect(t.nextRefresh(now: at(-50)) == at(-35))
        #expect(t.nextRefresh(now: at(-10)) == at(5)) // four minutes before the time to leave is 12:05
        #expect(t.nextRefresh(now: at(10)) == at(28.5)) // rather this than 12:25
        #expect(t.nextRefresh(now: at(50)) == at(65))
        #expect(phones(word(12), m: 12).nextRefresh(now: at(12)) == nil)
    }

    @Test func oldNewsIsSaidToBeOld() {
        var t = own()
        #expect(t.shown(texts, now: at(3))?.isStale == false && t.shown(texts, now: at(12))?.isStale == true)
        t.took(heard(journey(), 12))
        #expect(t.shown(texts, now: at(12))?.isStale == false && t.shown(texts, now: at(17))?.isStale == true)
        #expect(now(t, 17)?.asOfText == OutsideWords.fill(texts.words.asOf, "12:12"))
        // A day before nobody minds, and what is not live is never old.
        var plain = journey({ $0.ask = nil }, { $0.ask = nil })
        plain.asOf = nil
        #expect(own(m: -300).shown(texts, now: at(-200))?.isStale == false)
        #expect(own(plain).shown(texts, now: at(30))?.isStale == false)
    }

    // MARK: Kept

    @Test func itIsKeptAndReadByOtherVersions() throws {
        var t = own()
        _ = t.sync(texts, now: at(0))
        let name = "watch-trip-tests", store = OutsideStore(defaults: try #require(UserDefaults(suiteName: name)))
        defer { store.defaults.removePersistentDomain(forName: name) }
        #expect(store.watchTrips == WatchTrips())
        store.keep(t)
        #expect(store.watchTrips == t)
        // A letter from an iPhone that has not all of the watch's words yet, or whose words are all there.
        let all = try JSONEncoder().encode(WatchWords.own)
        var some = try #require(JSONSerialization.jsonObject(with: all) as? [String: String])
        for k in some.keys { some[k] = "iPhone: \(k)" }
        let read = try JSONDecoder().decode(WatchWords.self, from: JSONSerialization.data(withJSONObject: some))
        #expect(try JSONSerialization.jsonObject(with: JSONEncoder().encode(read)) as? [String: String] == some)
        some["arrived"] = nil
        let old = try JSONDecoder().decode(WatchWords.self, from: JSONSerialization.data(withJSONObject: some))
        #expect(old.arrived == WatchWords.own.arrived && old.end == "iPhone: end")
    }
}
