// LOGIC_TEST
import Foundation
import Testing
@testable import Santiago

/// What the iPhone writes to the watch, when, what is left out of it when it is too large, and which asks of the watch still count.
struct WatchLetterTests {
    private let t0 = 1_800_000_000.0
    /// (in the app the Live Activity's pace decides)
    private static let isNews: @Sendable (TripNow, TripNow) -> Bool = { $0.title != $1.title }

    private func place(_ id: String, _ role: OutsidePlace.Role = .star, text: String = "Uster") -> OutsidePlace {
        OutsidePlace(id: id, role: role, title: text, detail: text, symbol: "star")
    }
    private func journey(_ id: String, rides: Int = 1, text: String = "Zürich HB") -> OutsideJourney {
        OutsideJourney(
            id: id,
            rides: (0 ..< rides).map { n in
                OutsideJourney.Ride(
                    label: "IC 8", category: "IC", number: "8", operator: "SBB", toward: text, from: text, to: text,
                    dep: t0 + Double(n) * 1000, arr: t0 + Double(n) * 1000 + 900, platform: "41/42",
                    ask: "st:Parentch:1:sloid:7000|2027-01-15|st:Parentch:1:sloid:3000|123456"
                )
            },
            destination: text,
            day: "Fri 15 Jan"
        )
    }
    private func trip(_ title: String = "Get off at Olten", since: Double = 5, at: Double = 0, place: String = "Olten",
                      detail: String? = nil) -> WatchTrip
    {
        var now = TripNow(
            tone: .ride, symbol: "tram", title: title, verb: "Get off", place: place, detail: detail,
            start: Date(timeIntervalSince1970: t0), end: Date(timeIntervalSince1970: t0 + 3600),
            legs: (1 ... 9).map { .init(color: 0xEB0000, dark: 0xEB0000, to: $0 * 111, ends: $0 * 400) },
            arrival: "13:27"
        )
        now.asOf = Date(timeIntervalSince1970: t0 + at)
        return WatchTrip(at: t0 + at, now: now, words: TripNowWords(
            destination: "Uster", next: "Next", end: "End", stale: "Not updated for a while", arrival: "Arrival",
            isRightToLeft: false, then: "Then", minutes: "min", leaveAt: "Leave at", leaveIn: "Leave in",
            otherWay: "Find another way"
        ), since: since)
    }
    private func news(places: [OutsidePlace] = [], journeys: [OutsideJourney] = [], stops: [OutsideStop] = [],
                      trip: WatchTrip? = nil, at: Double = 0) -> WatchNews
    {
        var state = OutsideState.none
        state.places = places
        return WatchNews(
            at: t0 + at, state: state, words: .own,
            spots: Dictionary(uniqueKeysWithValues: places.map {
                ($0.id, WatchSpot(latitude: 47.35091, longitude: 8.71792, station: "st:Parentch:1:sloid:3125"))
            }),
            journeys: journeys, stops: stops, options: Data(repeating: 7, count: 40), trip: trip
        )
    }

    // MARK: What it holds

    @Test func onlyAStationIsPlannedToByItsID() {
        func spot(_ id: String?) -> WatchSpot {
            WatchSpot(latitude: 46.949, longitude: 7.439, id: id)
        }
        #expect(spot("st:Parentch:1:sloid:7000") == WatchSpot(latitude: 46.949, longitude: 7.439,
                                                              station: "st:Parentch:1:sloid:7000"))
        #expect(spot("poi:12").station == nil && spot(nil).station == nil)
    }

    @Test func theStopOpenedLastComesFirstAndNoneTwice() {
        let bern = OutsideStop(uic: "8507000", name: "Bern"), uster = OutsideStop(uic: "8503125", name: "Uster")
        #expect(WatchNews.stops(last: uster, starred: [bern, uster, bern]) == [uster, bern])
        #expect(WatchNews.stops(last: nil, starred: [bern]) == [bern] && WatchNews.stops(last: nil, starred: [])
            .isEmpty)
        let many = (0 ..< 40).map { OutsideStop(uic: "85070\(10 + $0)", name: "x") }
        #expect(WatchNews.stops(last: uster, starred: many) == [uster] + many.prefix(WatchNews.maxStops - 1))
    }

    @Test func itArrivesAsItWasWritten() throws {
        let all = news(places: [place("home", .home), place("a1")], journeys: [journey("followed"), journey("j")],
                       stops: [OutsideStop(uic: "8507000", name: "Bern")], trip: trip())
        let parcel = WatchParcel.pack(all, as: WatchParcel.news)
        #expect(WatchParcel.open(parcel, WatchParcel.news) == all)
        #expect(WatchParcel.open(parcel, WatchParcel.trip, as: WatchTrip.self) == nil)
        // (only what the system can send)
        #expect(PropertyListSerialization.propertyList(parcel, isValidFor: .binary))
    }

    @Test func aRemovedPlaceIsInNoPartOfIt() throws {
        let with = news(places: [place("home", .home), place("away-1", text: "Kramgasse 49")]),
            without = news(places: [place("home", .home)], at: 60)
        var pace = WatchPace(isNews: Self.isNews)
        pace.told(with, now: 0)
        #expect(pace.wait(without, now: 60) == 0)
        let text = String(decoding: try JSONEncoder().encode(without), as: UTF8.self)
        #expect(!text.contains("away-1") && !text.contains("Kramgasse"))
    }

    // MARK: How large

    /// As much as the app keeps: Home, Work and 30 starred places (`SavedLog.maxFavs`) with the longest names (`maxName`), six journeys of five rides, twelve stops, a trip.
    private func largest(_ letter: String) -> WatchNews {
        let long = String(repeating: letter, count: 60), stops = (0 ..< 40).map { OutsideStop(
            uic: "85070\(10 + $0)",
            name: long
        ) }
        return news(
            places: [place("home", .home, text: long), place("work", .work, text: long)]
                + (0 ..< 30).map { place("place-\($0)", text: long) },
            journeys: (0 ..< OutsideStore.maxJourneys).map { journey("j\($0)", rides: 5, text: long) },
            stops: WatchNews.stops(last: stops[0], starred: stops), trip: trip()
        )
    }
    @Test func theLargestThereCanBeFitsIntoAMessage() throws {
        let typical = news(
            places: [place("home", .home), place("work", .work), place("a1"), place("a2")],
            journeys: [journey("followed", rides: 3), journey("a", rides: 2)],
            stops: [OutsideStop(uic: "8507000", name: "Bern")], trip: trip()
        )
        let latin = largest("ü"), other = largest("駅")
        print(
            "WATCH LETTER: usual \(typical.size) B, largest \(latin.size) B, in Japanese \(other.size) B, a trip alone",
            (try? JSONEncoder().encode(trip()).count) ?? 0,
            "B"
        )
        #expect(typical.size < 16_000 && latin.size < WatchNews.messageMost)
        #expect(latin.fitted(WatchNews.messageMost) == latin)
        // (as the system has it: with its envelope, and also where something had to be left out)
        for n in [latin, other] {
            let parcel = WatchParcel.pack(n.fitted(WatchNews.messageMost), as: WatchParcel.news)
            #expect(try PropertyListSerialization.data(fromPropertyList: parcel, format: .binary, options: 0)
                .count < 65_536)
        }
        #expect(other.size < WatchNews.contextMost && largest("👩‍👩‍👧‍👦").fitted(WatchNews.messageMost).size <= WatchNews
            .messageMost)
    }

    @Test func whatIsMissedLeastIsLeftOutFirst() {
        let all = news(
            places: [place("home", .home), place("work", .work), place("a1"), place("a2")],
            journeys: ["followed", "j1", "j2", "j3"].map { journey($0) },
            stops: ["8507000", "8503125"].map { OutsideStop(uic: $0, name: "x") }, trip: trip()
        )
        #expect(all.fitted(.max) == all)
        let first = all.fitted(all.size - 1)
        #expect(first.journeys.map(\.id) == ["followed", "j1", "j2"] && first.state.places.count == 4)
        var seen = [all]
        while let last = seen.last, last.size > 0 {
            let next = last.fitted(last.size - 1)
            guard next != last else { break }
            #expect(next.size < last.size && Set(next.spots.keys) == Set(next.state.places.map(\.id)))
            seen.append(next)
        }
        // (then the starred places, the stops but the one opened last, the other journeys, the line)
        #expect(seen
            .map { [$0.journeys.count, $0.state.places.count, $0.stops.count, $0.trip?.now.legs?.count ?? 0] } == [
                [4, 4, 2, 9],
                [3, 4, 2, 9],
                [2, 4, 2, 9],
                [2, 3, 2, 9],
                [2, 2, 2, 9],
                [2, 2, 1, 9],
                [1, 2, 1, 9],
                [1, 2, 1, 0]
            ])
        let least = seen[seen.count - 1]
        #expect(least.state.places.map(\.id) == ["home", "work"] && least.journeys.map(\.id) == ["followed"])
        #expect(least.trip?.now.title == all.trip?.now.title && least.state.words == all.state.words)
        #expect(all.fitted(0) == least, "it ends, also where nothing fits")
    }

    // MARK: When

    @Test func nothingIsSentTwice() {
        var pace = WatchPace(isNews: Self.isNews)
        let one = news(places: [place("a")], trip: trip())
        #expect(pace.wait(one, now: 0) == 0)
        pace.told(one, now: 0)
        var later = one
        later.at += 500
        #expect(pace.wait(later, now: 500) == nil)
        // (when the live times were heard last goes with the next letter, and is none by itself)
        later.heard = later.at
        #expect(pace.wait(later, now: 500) == nil)
        // (what an earlier start of the app has sent is known too)
        var next = WatchPace(isNews: Self.isNews)
        next.found(one)
        #expect(next.wait(later, now: 0) == nil && next.wait(news(), now: 0) == 0)
    }

    @Test func aChangeWaitsForTheOnesAfterIt() {
        var pace = WatchPace(isNews: Self.isNews)
        pace.told(news(), now: 100)
        let changed = news(places: [place("a")], at: 1)
        #expect(pace.wait(changed, now: 101) == WatchPace.leastS - 1 && pace.wait(changed, now: 106) == 0)
        for other in [news(journeys: [journey("j")]), news(stops: [OutsideStop(uic: "8507000", name: "Bern")])] {
            #expect(pace.wait(other, now: 200) == 0)
        }
    }

    @Test func aTripsBeginAndEndAreSaidAtOnceAndItsStepsNotAll() {
        var pace = WatchPace(isNews: Self.isNews)
        pace.told(news(), now: 0)
        #expect(pace.wait(news(trip: trip()), now: 0.1) == 0)
        pace.told(news(trip: trip()), now: 1)
        #expect(pace.wait(news(), now: 1.1) == 0 && pace.wait(news(trip: trip(since: 9)), now: 1.1) == 0)
        // (another thing to do; a number that has changed; only looked at again)
        #expect(pace.wait(news(trip: trip("Change at Olten")), now: 11) == WatchPace.tripS - 10)
        #expect(pace.wait(news(trip: trip(detail: "2 stops")), now: 11) == WatchPace.againS - 10)
        #expect(pace.wait(news(trip: trip(at: 10)), now: 11) == WatchPace.againS - 10)
        #expect(WatchPace.againS < WatchTripRules.oldS, "or it would count as old on the watch")
    }

    /// The watch keeps what has the later time.
    @Test func aClockThatWasSetBackHoldsNothingUp() {
        var pace = WatchPace(isNews: Self.isNews)
        // (also after a word of the trip, which is no letter)
        let stamps = [0, 9, -86_400, -86_400, 60].map { pace.stamp(t0 + $0) }
        #expect(stamps[0] == t0 && stamps[1] == t0 + 9 && stamps[4] == t0 + 60)
        #expect(stamps[2] > stamps[1] && stamps[3] > stamps[2] && stamps[3] < t0 + 10)
        // (of what an earlier start of the app has sent the last letter is known, also once everything is told anew)
        var again = WatchPace(isNews: Self.isNews)
        again.found(news(at: 100))
        again.forget()
        let next = again.stamp(t0)
        #expect(next > t0 + 100 && again.wait(news(at: 200), now: 0) == 0)
    }

    // MARK: What the watch asks

    @Test func anOldEndEndsNoLaterTrip() {
        var f = WatchFollowing(nil)
        #expect(f.isOn == nil && f.isMeant(at: 1), "nothing is followed: only what was left off is dropped")
        f.follow("a b", now: 100)
        #expect(f.isMeant(at: 100) && f.isMeant(at: 120) && !f.isMeant(at: 99) && !f.isMeant(at: 0))
        f.follow("a c", now: 200)
        #expect(f.followed == WatchFollowed(since: 100, rides: "a c"), "another way is the same trip")
        f.follow(nil, now: 300)
        f.follow("x", now: 400)
        #expect(!f.isMeant(at: 350) && f.isMeant(at: 450))
    }

    @Test func aTripIsKnownAgainAfterTheAppWasEnded() {
        var f = WatchFollowing(nil)
        f.follow("a", now: 100)
        // (iOS has started the app for the ask itself)
        var again = WatchFollowing(f.followed)
        #expect(again.isOn == nil && again.isMeant(at: 110) && !again.isMeant(at: 90))
        again.follow("a", now: 900)
        #expect(again.followed?.since == 100 && again.isOn == true)
        var other = WatchFollowing(f.followed)
        other.follow("b", now: 900)
        #expect(other.followed?.since == 900 && !other.isMeant(at: 800))
    }

    /// "End" that waits is not taken back because something is to be opened.
    @Test func ofTwoAsksOfAKindTheLaterOneCounts() {
        #expect(WatchAsk.open(.home).isSameKind(as: .open(.work)) && WatchAsk.end.isSameKind(as: .end))
        #expect(!WatchAsk.end.isSameKind(as: .open(.home)) && !WatchAsk.news.isSameKind(as: .end))
    }

    @Test func onlyWhatWasJustAskedForIsOpened() {
        let parcel = WatchParcel.pack(WatchAsk.open(.saved("a1")), as: WatchParcel.ask)
        #expect(WatchParcel.open(parcel, WatchParcel.ask) == WatchAsk.open(.saved("a1")))
        #expect(!WatchAsk.isOld(at: 1000, now: 1060) && WatchAsk.isOld(at: 1000, now: 4600))
    }

    @Test func aLinkIsCalledWhatItOpens() {
        let all = news(places: [place("home", .home, text: "Zuhause"), place("a1", text: "Klettern")],
                       journeys: [journey("followed", text: "Uster")], stops: [OutsideStop(
                           uic: "8507000",
                           name: "Bern"
                       )])
        let names = [OutsideLink.home, .saved("a1"), .board("8507000"), .journey("followed"), .search("Thun")]
            .map(all.name(of:))
        #expect(names == ["Zuhause", "Klettern", "Bern", "Uster", "Thun"])
        #expect(all.name(of: .board("8503000")) == nil && all.name(of: .saved("x")) == nil)
        #expect(all.name(of: .work) == all.state.words.work)
    }
}
