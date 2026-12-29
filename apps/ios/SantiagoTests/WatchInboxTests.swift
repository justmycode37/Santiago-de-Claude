// LOGIC_TEST
import Foundation
import Testing
@testable import Santiago

/// What the watch makes of what the iPhone says: also of another version, late, out of order, with a clock that was set back, and before it is unlocked. And what is
/// gone on the iPhone is gone from it.
struct WatchInboxTests {
    private let t0 = 1_800_000_000.0
    private let bern = OutsideStop(uic: "8507000", name: "Bern"), uster = OutsideStop(uic: "8503125", name: "Uster")

    private nonisolated final class Lock: KeptLock, @unchecked Sendable {
        var state: KeptState
        let isReal = true
        var left = 0
        init(_ s: KeptState) {
            state = s
        }
        func leave() {
            left += 1
        }
    }
    /// (what `#expect` looks at must not change by itself: so the values are held)
    private final class Heard {
        private(set) var all = WatchHeard()
        var news: WatchNews? { all.news }
        @discardableResult func hear(_ n: WatchNews, asked: Int? = nil) -> Bool {
            all.hear(n, asked: asked)
        }
        @discardableResult func hear(_ w: WatchTripWord) -> Bool {
            all.hear(w)
        }
    }
    private final class Inbox {
        private(set) var all: WatchInbox
        var news: WatchNews? { all.heard.news }
        init(_ i: WatchInbox) {
            all = i
        }
        @discardableResult func open() -> Bool? {
            all.open()
        }
        @discardableResult func take(_ n: WatchNews) -> Bool? {
            all.take(n)
        }
        @discardableResult func take(_ w: WatchTripWord) -> Bool {
            all.take(w)
        }
    }
    private func defaults() -> UserDefaults {
        let name = "watch-inbox-\(UUID().uuidString)", d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }
    /// One that was opened, with the two defaults it writes to.
    private func inbox(_ store: UserDefaults, _ own: UserDefaults, lock: Lock? = nil) -> Inbox {
        let i = Inbox(WatchInbox(store: OutsideStore(defaults: store, lock: lock), own: own))
        i.open()
        return i
    }

    private func place(_ id: String, _ role: OutsidePlace.Role = .star) -> OutsidePlace {
        OutsidePlace(id: id, role: role, title: id, detail: "", symbol: "star")
    }
    private func journey(_ id: String) -> OutsideJourney {
        OutsideJourney(id: id, rides: [.init(label: "IC 8", from: "Bern", to: "Uster", dep: t0 + 600, arr: t0 + 3600)],
                       destination: "Uster", day: "Fri 15 Jan")
    }
    private func trip(_ at: Double, _ title: String = "Get on", since: Double? = 0, rides: String? = nil) -> WatchTrip {
        WatchTrip(at: t0 + at, now: TripNow(
            tone: .ride, symbol: "tram", title: title, until: Date(timeIntervalSince1970: t0 + 600), clock: .departure,
            haste: .tight, start: Date(timeIntervalSince1970: t0), end: Date(timeIntervalSince1970: t0 + 3600),
            arrival: "13:27"
        ), words: TripNowWords(destination: "Uster", next: "Next", end: "End", stale: "Old", arrival: "Arrival"),
        since: since.map { t0 + $0 }, rides: rides)
    }
    private func word(_ at: Double, _ trip: WatchTrip? = nil) -> WatchTripWord {
        WatchTripWord(at: t0 + at, trip: trip)
    }
    private func news(_ at: Double, places: [OutsidePlace] = [], journeys: [String] = [], stops: [OutsideStop] = [],
                      last: OutsideStop? = nil, trip: WatchTrip? = nil) -> WatchNews
    {
        var state = OutsideState.none
        state.places = places
        return WatchNews(
            at: t0 + at, state: state, words: .own,
            spots: Dictionary(uniqueKeysWithValues: places.map { ($0.id, WatchSpot(latitude: 47, longitude: 8)) }),
            journeys: journeys.map(journey), stops: stops, last: last, trip: trip
        )
    }

    // MARK: Of another version

    /// The letter as another version would write it.
    private func read(_ n: WatchNews, _ change: (inout [String: Any]) throws -> Void) throws -> WatchNews {
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(n)) as? [String: Any])
        try change(&json)
        return try JSONDecoder().decode(WatchNews.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func whatIsNotThereYetOrNoLongerIsLeftOut() throws {
        var all = news(1, places: [place("home", .home)], journeys: ["j"], stops: [bern], last: bern, trip: trip(1))
        all.heard = t0
        all.trip?.rides = "a b"
        let less = try read(all) {
            var words = try #require($0["words"] as? [String: Any]),
                state = try #require($0["state"] as? [String: Any]),
                said = try #require(state["words"] as? [String: Any])
            (words["nearby"], words["later"], words["search"], words["new"]) = (nil, "?", "Suchen", ["a": 1])
            (said["home"], said["new"]) = ("Zuhause", 5)
            state["words"] = said
            ($0["words"], $0["state"], $0["new"]) = (words, state, 1)
            for key in ["spots", "journeys", "heard", "stops", "last", "options", "trip"] { $0[key] = nil }
        }
        #expect(less.words.nearby == WatchWords.own.nearby && less.words.search == "Suchen")
        #expect(less.state.words.home == "Zuhause" && less.state.places == all.state.places && less.at == all.at)
        #expect(less.spots.isEmpty && less.journeys.isEmpty && less.stops.isEmpty && less.last == nil && less
            .trip == nil)
        #expect(less.heard == nil && all.heard != nil)
        // (one that says it in another way)
        let other = try read(all) {
            var trip = try #require($0["trip"] as? [String: Any])
            trip["rides"] = nil
            ($0["heard"], $0["trip"]) = ("12:00", trip)
        }
        #expect(other.heard == nil && other.trip?.rides == nil && other.trip?.since == t0 && other.journeys.count == 1)
        #expect(try read(all) { $0["words"] = nil }.words == .own)
        #expect(try read(all) { _ in } == all)
    }

    @Test func oneEntryThatCannotBeReadTakesNoOtherWithIt() throws {
        let all = news(1, places: [place("home", .home), place("a"), place("b")], journeys: ["j", "k", "l"],
                       stops: [bern, uster], last: uster, trip: trip(1))
        let read = try read(all) {
            var state = try #require($0["state"] as? [String: Any]), places = try #require(state["places"] as? [Any])
            places[1] = ["id": "a", "role": "star"]
            state["places"] = places
            $0["state"] = state
            var journeys = try #require($0["journeys"] as? [Any]), stops = try #require($0["stops"] as? [Any])
            (journeys[0], journeys[1], stops[0]) = (["id": 3], NSNull(), "8507000")
            ($0["journeys"], $0["stops"], $0["trip"]) = (journeys, stops, ["at": 3])
            var spots = try #require($0["spots"] as? [String: Any])
            spots["b"] = ["latitude": "north"]
            $0["spots"] = spots
        }
        #expect(read.state.places.map(\.id) == ["home", "b"] && read.journeys.map(\.id) == ["l"] && read
            .stops == [uster])
        // (where a place is that nobody can name is not kept either)
        #expect(Set(read.spots.keys) == ["home"] && read.trip == nil && read.last == uster)
    }

    @Test func aCaseThatIsNotKnownHereIsReadAsAnother() throws {
        let read = try read(news(1, places: [place("a")], journeys: ["j"], trip: trip(1))) {
            var state = try #require($0["state"] as? [String: Any]),
                places = try #require(state["places"] as? [[String: Any]]),
                journeys = try #require($0["journeys"] as? [[String: Any]]),
                rides = try #require(journeys[0]["rides"] as? [[String: Any]]),
                trip = try #require($0["trip"] as? [String: Any]), now = try #require(trip["now"] as? [String: Any])
            places[0]["role"] = "school"
            state["places"] = places
            (rides[0]["kind"], rides[0]["trouble"]) = ("gate", "crowded")
            journeys[0]["rides"] = rides
            for key in ["tone", "clock", "haste", "warningLevel"] { now[key] = "new" }
            trip["now"] = now
            ($0["state"], $0["journeys"], $0["trip"]) = (state, journeys, trip)
        }
        #expect(read.state.places.map(\.role) == [.star] && read.spots["a"] != nil)
        let ride = try #require(read.journeys.first?.rides.first), now = try #require(read.trip?.now)
        #expect(ride.kind == .platform && ride.trouble == nil && ride.label == "IC 8")
        #expect(now.tone == .ride && now.clock == nil && now.haste == nil && now.warningLevel == .late && now
            .title == "Get on")
    }

    @Test func noMoreIsReadThanThereIsRoomFor() throws {
        let many = (10 ..< 60).map { OutsideStop(uic: "85070\($0)", name: "x") }
        let read = try read(news(1, journeys: (0 ..< 30).map { "j\($0)" }, stops: many)) { _ in }
        #expect(read.journeys.map(\.id) == (0 ..< OutsideStore.maxJourneys).map { "j\($0)" })
        #expect(read.stops == Array(many.prefix(WatchNews.maxStops)))
    }

    /// After an update of the watch's own app too.
    @Test func whatIsKeptIsStillReadByTheNextVersion() throws {
        let store = defaults(), own = defaults()
        let one = inbox(store, own)
        one.take(news(1, places: [place("home", .home)], last: bern))
        let data = try #require(own.data(forKey: WatchNews.key))
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        (json["words"], json["trip"]) = (["nearby": "In der Nähe"], "?")
        own.set(try JSONSerialization.data(withJSONObject: json), forKey: WatchNews.key)
        let kept = try #require(inbox(store, own).news)
        #expect(kept.state.places.map(\.id) == ["home"] && kept.spots["home"] != nil && kept.last == bern)
        #expect(kept.words.nearby == "In der Nähe" && kept.words.search == WatchWords.own.search)
    }

    // MARK: What counts

    @Test func anOlderLetterDoesNotCount() {
        let h = Heard()
        #expect(h.hear(news(10, places: [place("a")])) && !h.hear(news(9)))
        #expect(h.all.letter?.at == t0 + 10)
        #expect(h.hear(news(11)) && h.news?.state.places.isEmpty == true)
    }

    @Test func aNewerWordOfTheTripStaysWhenAnOlderLetterComes() {
        let h = Heard()
        h.hear(news(0))
        #expect(h.hear(word(110, trip(110, "Get off"))) && h.news?.trip?.now.title == "Get off")
        // (written before that, without a trip or with an earlier word of it)
        #expect(h.hear(news(105, places: [place("a")])) && h.news?.trip?.now.title == "Get off" && h.news?.state.places
            .count == 1)
        #expect(h.hear(news(106, trip: trip(106))) && h.news?.trip?.at == t0 + 110)
        #expect(!h.hear(word(109, trip(109))) && !h.hear(word(109)))
        #expect(h.hear(news(120, trip: trip(118))) && h.news?.trip?.at == t0 + 118 && h.all.word == nil)
    }

    @Test func thatATripIsOverCanBeSaidAndStays() throws {
        let h = Heard()
        h.hear(news(100, journeys: [OutsideJourney.followed, "j"], trip: trip(100)))
        #expect(h.hear(word(110)) && h.news?.trip == nil && h.news?.journeys.map(\.id) == ["j"])
        // (a letter from before the end, and a word of it)
        #expect(h.hear(news(105, journeys: [OutsideJourney.followed], trip: trip(105))))
        #expect(h.news?.trip == nil && h.news?.journeys.isEmpty == true && !h.hear(word(109, trip(109))))
        // (the next one)
        #expect(h.hear(word(200, trip(200))) && h.news?.trip != nil)
        // (as it is sent; one that cannot be read is not an end)
        let sent = WatchParcel.pack(word(110), as: WatchParcel.trip)
        #expect(WatchParcel.open(sent, WatchParcel.trip) == word(110))
        #expect(WatchParcel.open([WatchParcel.trip: Data(#"{"at": 3, "trip": {"now": 1}}"#.utf8)], WatchParcel.trip,
                                 as: WatchTripWord.self) == nil)
    }

    /// To the same place, half an hour later: the word is there before the letter with the new trains.
    @Test func theTrainsOfAnotherTripGoWithItsFirstWord() {
        func after(_ first: WatchTrip, _ then: WatchTrip) -> [String]? {
            let h = Heard()
            h.hear(news(100, journeys: [OutsideJourney.followed, "j"], trip: first))
            #expect(h.hear(word(then.at - t0, then)))
            return h.news?.journeys.map(\.id)
        }
        #expect(after(trip(100), trip(110)) == [OutsideJourney.followed, "j"], "the same trip")
        #expect(after(trip(100), trip(110, since: 105)) == ["j"], "begun after it")
        #expect(after(trip(100, rides: "a b"), trip(110, rides: "a b")) == [OutsideJourney.followed, "j"])
        #expect(after(trip(100, rides: "a b"), trip(110, rides: "a c")) == ["j"], "another way on the same trip")
        // (an app that does not say it is taken at its word)
        #expect(after(trip(100, since: nil), trip(110, since: 105, rides: "a c")) == [OutsideJourney.followed, "j"])
        // (nobody knew of one before)
        let h = Heard()
        h.hear(news(100, journeys: ["j"]))
        #expect(h.hear(word(110, trip(110))) && h.news?.journeys.map(\.id) == ["j"])
    }

    /// The trip's own rules hear the same: an end by itself takes the trip away.
    @Test func theTripGoesWithTheWordThatItIsOver() throws {
        let h = Heard()
        var trips = WatchTrips()
        h.hear(news(0, journeys: [OutsideJourney.followed], trip: trip(0)))
        _ = trips.hear(try #require(h.news), now: t0)
        #expect(trips.phones != nil)
        h.hear(word(5))
        _ = trips.hear(try #require(h.news), now: t0 + 5)
        #expect(trips.phones == nil && trips.followed(now: t0 + 5) == nil)
    }

    /// The iPhone's clock was an hour ahead, or its app was installed anew.
    @Test func anAnswerCountsWhateverItsTimeSays() {
        let h = Heard()
        h.hear(news(3600))
        h.hear(word(3700, trip(3700)))
        #expect(!h.hear(news(10)), "nobody knows which is newer")
        let asked = h.all.count
        #expect(h.hear(news(11, places: [place("a")]), asked: asked) && h.news?.at == t0 + 11 && h.news?.trip == nil)
        // (from there on it goes by the new time)
        #expect(h.hear(news(12)) && h.hear(word(13, trip(13))))
        // (something came between the ask and its answer: that may be the newer one)
        let late = h.all.count
        h.hear(word(20))
        #expect(!h.hear(news(11.5, trip: trip(11.5)), asked: late) && h.news?.trip == nil)
        #expect(h.hear(news(19, trip: trip(19)), asked: late) && h.news?.trip == nil)
    }

    @Test func theWordOfTheTripIsThereAtTheNextStart() {
        let store = defaults(), own = defaults()
        let one = inbox(store, own)
        one.take(news(0, journeys: [OutsideJourney.followed], trip: trip(0)))
        #expect(one.take(word(50, trip(50, "Get off"))))
        #expect(inbox(store, own).news?.trip?.now.title == "Get off")
        #expect(one.take(word(60)))
        #expect(inbox(store, own).news?.trip == nil && inbox(store, own).news?.journeys.isEmpty == true)
        one.take(news(70))
        #expect(inbox(store, own).all.heard.word == nil)
    }

    // MARK: What is gone

    @Test func aClearedHistoryLeavesNoStopAndNoBoard() {
        let d = defaults(), store = OutsideStore(defaults: d)
        let i = inbox(d, defaults())
        #expect(i.take(news(0, stops: [uster, bern], last: uster)) == true && store.lastStop == uster)
        store.keep(KeptBoard(tried: .now), of: uster.uic)
        store.keep(KeptBoard(tried: .now), of: "8507100")
        // (the starred one does not take its place)
        #expect(i.take(news(1, stops: [bern])) == true)
        #expect(store.lastStop == nil && store.board(of: uster.uic) == nil && store.board(of: "8507100") == nil)
        #expect(i.news?.stops == [bern])
        // (once: a board that a complication has had since then stays, and it is not drawn again for nothing)
        store.keep(KeptBoard(tried: .now), of: bern.uic)
        #expect(i.take(news(2, stops: [bern])) == false && store.board(of: bern.uic) != nil)
    }

    @Test func aRemovedPlaceAndAStarLeaveNothing() throws {
        let d = defaults(), own = defaults(), store = OutsideStore(defaults: d)
        let i = inbox(d, own)
        i.take(news(0, places: [place("home", .home), place("Kramgasse")], stops: [uster, bern], last: uster))
        for s in [uster, bern] { store.keep(KeptBoard(tried: .now), of: s.uic) }
        // (the star of Bern is taken away, and the place)
        #expect(i.take(news(1, places: [place("home", .home)], stops: [uster], last: uster)) == true)
        #expect(store.board(of: bern.uic) == nil && store.board(of: uster.uic) != nil && store.lastStop == uster)
        #expect(store.state.places.map(\.id) == ["home"])
        for all in [d, own] {
            for (key, value) in all.dictionaryRepresentation() {
                guard let data = value as? Data else { continue }
                let text = String(decoding: data, as: UTF8.self)
                #expect(!text.contains("Kramgasse") && (key.contains("state") || !text.contains("Bern")), "\(key)")
            }
        }
    }

    @Test func theComplicationsAreToldTheStopsAndTheWords() {
        let d = defaults(), store = OutsideStore(defaults: d), i = inbox(d, defaults())
        var first = news(0, stops: [uster, bern], last: uster)
        first.words.arrived = "Angekommen"
        i.take(first)
        #expect(store.starredStops == [uster, bern] && store.faceTexts.watch.arrived == "Angekommen")
        // (what they offer is asked anew once)
        #expect(store.takeNewFaces() && !store.takeNewFaces())
        i.take(news(1, stops: [uster, bern], last: uster))
        #expect(!store.takeNewFaces())
        store.tell(stopPins: [uster, bern].map { WatchStopPin(stop: $0, latitude: 47, longitude: 8) })
        i.take(news(2, stops: [uster], last: uster))
        #expect(store.starredStops == [uster] && store.stopPins.map(\.stop) == [uster] && store.takeNewFaces())
    }

    @Test func aStopThatIsNoLongerNamedIsForgottenAlsoWhereItWasOnlyLookedAtHere() {
        let d = defaults(), store = OutsideStore(defaults: d), i = inbox(d, defaults())
        let olten = OutsideStop(uic: "8500218", name: "Olten")
        i.take(news(0, stops: [uster, bern], last: uster))
        for stop in [bern, olten] { store.rememberKnown(stop) }
        // The star of Bern is taken away; Olten was looked at on the watch, and there is a history.
        i.take(news(1, stops: [uster], last: uster))
        #expect(store.knownStop(uic: bern.uic) == nil && store.knownStop(uic: olten.uic) == olten)
        // Without one nothing stays but what is starred, however often it is said.
        for at in [2.0, 3] {
            store.rememberKnown(olten)
            store.keep(KeptBoard(tried: .now), of: olten.uic)
            i.take(news(at, stops: [uster]))
            #expect(store.knownStop(uic: olten.uic) == nil && store.board(of: olten.uic) == nil)
            #expect(store.knownStop(uic: uster.uic) == uster)
        }
    }

    // MARK: Before the unlock

    @Test func whatComesBeforeTheUnlockIsNotLostAndTakesNothingAway() {
        let d = defaults(), own = defaults(), open = OutsideStore(defaults: d)
        let before = inbox(d, own)
        before.take(news(0, places: [place("home", .home)], stops: [bern], last: bern, trip: trip(0)))
        // (the watch was restarted, and the app started for a letter)
        let lock = Lock(.locked)
        let i = inbox(d, own, lock: lock)
        #expect(!i.all.isRead && i.news == nil && lock.left == 0)
        #expect(i.take(news(10, places: [place("a")], stops: [uster], last: uster)) == nil)
        #expect(!i.take(word(20)))
        #expect(open.lastStop == bern && open.state.places.map(\.id) == ["home"])
        #expect(inbox(d, own).news?.at == t0)
        lock.state = .open
        #expect(i.open() == true && i.all.isRead && lock.left == 1 && i.open() == nil)
        #expect(open.lastStop == uster && open.state.places.map(\.id) == ["a"])
        #expect(i.news?.at == t0 + 10 && i.news?.trip == nil && inbox(d, own).news == i.news)
    }

    @Test func nothingIsSaidToBeToldWhileItIsLocked() {
        let lock = Lock(.locked), store = OutsideStore(defaults: defaults(), lock: lock)
        #expect(!store.tell(OutsideState.none))
        lock.state = .open
        #expect(store.tell(OutsideState.none) && !store.tell(OutsideState.none))
    }
}
