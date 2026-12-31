import SwiftUI
import Testing
@testable import Santiago

/// What the widgets and the share sheet show of what they were told.
struct OutsideViewsTests {
    private var state: OutsideState {
        var s = OutsideState.none
        s.places = [
            OutsidePlace(
                id: OutsidePlace.home,
                role: .home,
                title: "Home",
                detail: "Kramgasse 49, Bern",
                symbol: AppSymbol.house
            ),
            OutsidePlace(id: "m1", role: .star, title: "Climbing", detail: "", symbol: "dumbbell.fill")
        ]
        return s
    }

    @Test func aChosenPlaceThatIsGoneSaysSo() {
        let w = state.words
        #expect(
            PlaceShown.list(state, chosen: [], limit: 4).map(\.title) == ["Home", "Climbing"],
            "two in large; one that is set before one that is not"
        )
        #expect(PlaceShown.list(.none, chosen: [], limit: 4).map(\.title) == [w.home, w.work] && PlaceShown.list(
            state,
            chosen: [],
            limit: 1
        ).map(\.title) == ["Home"])
        let gone = PlaceShown.list(state, chosen: ["m2"], limit: 1)
        #expect(gone.map(\.title) == [w.gone] && gone.first?.isSet == false && gone.first?.link == .saved("m2"))
        #expect(PlaceShown.list(state, chosen: ["m1", "m2", OutsidePlace.home], limit: 4).map(\.title) == [
            "Climbing",
            w.gone,
            "Home"
        ])
        #expect(
            PlaceShown.list(state, chosen: [OutsidePlace.work], limit: 1).first?.link == .work,
            "not set: a tap asks for it"
        )
    }

    @Test func onlyNamesThatTellOfYouAreHidden() {
        #expect(PlaceShown.list(state, chosen: [], limit: 4).map(\.isPrivate) == [false, true])
        let bern = OutsideStop(uic: "8507000", name: "Bern")
        #expect(BoardShown(stop: bern, board: nil, words: .own, now: .now, isPrivate: true).isPrivate)
        #expect(!BoardShown(stop: nil, board: nil, words: .own, now: .now, isPrivate: true).isPrivate && !BoardShown(
            stop: bern,
            board: nil,
            words: .own,
            now: .now
        ).isPrivate)
    }

    @Test func whenToLeaveStandsWithItsPlaceAndItsAge() {
        let now = Date(timeIntervalSince1970: 1_800_000_000), t = now.timeIntervalSince1970, words = state.words
        let ways = [OutsidePlace.home: OutsideWays(
            ways: PlaceShown.sample(words, now: now).prefix(1).compactMap(\.way),
            asked: t
        )]
        func home(_ m: Double) -> PlaceShown {
            PlaceShown
                .list(state, chosen: [], limit: 1, ways: ways, now: t + m * 60)[0]
        }
        #expect(home(0).way?.ride?.stop == "Stettbach" && home(0).asOf == nil && home(6)
            .asOf == "As of \(OutsideClock.hm(now))")
        #expect(home(14).way == nil && home(14).title == "Home", "it has left: the place alone")
        #expect(home(0).spoken(words).contains("\(words.leaveAt) \(OutsideClock.hm(now.addingTimeInterval(13 * 60)))"))
        let locked = home(0).spoken(words, isLocked: true)
        #expect(locked.hasPrefix("Home, \(words.leaveAt)") && !locked.contains("Stettbach"))
        let star = PlaceShown.list(state, chosen: ["m1"], limit: 1)[0]
        #expect(star.spoken(words, isLocked: true).isEmpty && star.spoken(words) == "Climbing")
        #expect(
            PlaceShown.list(.none, chosen: [], limit: 1, ways: ways, now: t)[0].way == nil,
            "Home is not set any more"
        )
    }

    /// The age comes first, and what is only estimated has its sign where there is one line.
    @Test func aWayThatIsNotSureSaysSo() {
        let now = Date(timeIntervalSince1970: 1_800_000_000), t = now.timeIntervalSince1970, words = state.words
        let read = OutsideClock.hm(now), age = "As of \(read)"
        func home(_ m: Double, walks: Bool = false, guess: Bool? = true) -> PlaceShown {
            var way = PlaceShown.sample(words, now: now).compactMap(\.way)[0]
            way.guess = guess
            if walks { way.ride = nil }
            let ways = [OutsidePlace.home: OutsideWays(ways: [way], asked: t)]
            return PlaceShown.list(state, chosen: [], limit: 1, ways: ways, now: t + m * 60)[0]
        }
        let leaves = OutsideClock.hm(now.addingTimeInterval(13 * 60))
        #expect(home(0).foot(words) == "walk estimated · Stettbach" && home(0).isFootPrivate)
        #expect(home(6).foot(words) == "\(age) · walk estimated" && !home(6).isFootPrivate)
        #expect(home(6).foot(words, isShort: true) == age && home(6).asOfTime == read)
        #expect(home(0, guess: nil).foot(words) == "Stettbach")
        #expect(home(0).line == "Home ≈ \(leaves), S15" && home(6).line == "Home ≈ \(leaves) · \(age)")
        #expect(home(0, guess: nil).line == "Home \(leaves), S15")
        // on foot all the way
        #expect(home(0, walks: true).foot(words, isShort: true) == "walk estimated")
        #expect(home(0, walks: true, guess: nil).foot(words) == nil && home(0, walks: true).line == "Home")
        for p in [home(6), home(6, walks: true)] {
            for isLocked in [false, true] {
                let text = p.spoken(words, isLocked: isLocked)
                #expect(text.contains("walk estimated") && text.hasSuffix(age), "\(text)")
            }
            #expect(!p.spoken(words, isLocked: true).contains("Stettbach"))
        }
    }

    /// The large minutes, and the first row below them, are of the first that runs; the cancelled one stands struck out among the others.
    @Test func theMinutesAreOfTheFirstThatRuns() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func d(_ m: Double, off: Bool = false) -> OutsideDeparture {
            OutsideDeparture(
                dep: UInt32(1_800_000_000 + m * 60),
                aimed: 0,
                live: true,
                cancelled: off,
                category: "S",
                number: "15",
                operator: "SBB",
                to: "Rapperswil",
                platform: "2",
                kind: .platform
            )
        }
        let shown = BoardShown(
            stop: OutsideStop(uic: "8503125", name: "Uster"),
            board: KeptBoard(departures: [d(2, off: true), d(9), d(12)], at: now, tried: now),
            words: .own,
            now: now
        )
        #expect(shown.first == d(9) && shown.others == [d(2, off: true), d(12)] && !shown.isOld)
        #expect(d(9).spoken(.own).contains("Platform 2"), "the sign alone would be any number")
        let old = BoardShown(
            stop: OutsideStop(uic: "8503125", name: "Uster"),
            board: KeptBoard(departures: [d(40)], at: now, tried: now),
            words: .own,
            now: now.addingTimeInterval(901)
        )
        let read = OutsideClock.hm(now), leaves = d(40).time
        #expect(old.isOld && old.asOf == "As of \(read)" && old.asOfTime == read)
        #expect(shown.line == "S15 \(d(9).time) Rapperswil" && old.line == "S15 \(leaves) · As of \(read)")
        #expect(old.spoken(d(40)).hasSuffix("As of \(read)") && shown.spoken(d(9)) == d(9).spoken(.own))
    }

    /// iOS cuts a Live Activity at 160 points, on the narrow iPhones and with large text too.
    @Test(arguments: [343.0, 374]) @MainActor func noCardOfATripIsCutOff(width: Double) {
        for s in TripSample.all {
            for size in [DynamicTypeSize.large, .accessibility5] {
                let card = UIHostingController(rootView: TripLockCard(
                    now: s.now,
                    words: .own(destination: "Uster"),
                    isStale: s.isStale
                ).environment(\.dynamicTypeSize, size))
                card.safeAreaRegions = []
                let height = card.sizeThatFits(in: CGSize(width: width, height: 1000)).height
                #expect(height > 60 && height <= 160, "\(s.name) at \(size): \(height)")
            }
        }
    }

    /// The widget "Next trip" is told of a journey once, also when the one that is followed was saved, and is drawn again only for news.
    @Test func aFollowedJourneyThatWasSavedIsThereOnce() {
        let store = OutsideStore(defaults: UserDefaults(suiteName: "outside-journeys-\(UUID().uuidString)")!)
        var drawn = 0
        let outside = OutsideJourneys(store: store) { drawn += 1 }
        func ride(_ id: String, dep: Int) -> JourneyTimeline {
            JourneyTimeline(Journey(Fx.direct(id, dep: dep)), destination: "Zürich HB")
        }
        let trip = ride("a", dep: 10)
        func saved(_ id: String, _ trip: JourneyTimeline, _ dep: Int) -> SavedJourney {
            let end = JourneyEnd(HistoryPlace(
                title: "Zürich HB",
                sub: "",
                kind: "station",
                origin: "kante",
                lat: 47,
                lon: 8.5,
                kanteID: "st:z"
            ).searchResult.appPlace)
            return SavedJourney(
                id: id,
                j: SharedJourney(from: end, to: end, arriveBy: false, at: dep, rides: trip.journey.ridesKey,
                                 description: trip.description),
                dep: dep,
                arr: dep + 3600,
                t: 1,
                plan: KeptJourney(trip)
            )
        }
        let all = [saved("one", trip, Int(Fx.at(7))), saved("two", ride("b", dep: 93), Int(Fx.at(90)))]
        outside.tell(saved: all)
        #expect(store.journeys.map(\.id) == ["one", "two"] && drawn == 1)
        outside.follow(trip)
        outside.follow(trip)
        #expect(store.journeys.map(\.id) == [OutsideJourney.followed, "two"] && drawn == 2)
        // (the app starts again: what it does not know yet stays as it was)
        OutsideJourneys(store: store) {}.tell(saved: all.suffix(1))
        #expect(store.journeys.map(\.id) == [OutsideJourney.followed, "two"])
        outside.follow(nil)
        #expect(store.journeys.map(\.id) == ["one", "two"] && drawn == 3)
        outside.tell(saved: [])
        #expect(store.journeys.isEmpty && drawn == 4)
    }

    /// iOS has up to 60 pictures of a widget drawn at once and throws them all away after a minute: then it stays empty. (The wide board once took 25 times as long as the small one:
    /// it drew every number of rows to find the one that fits.)
    @MainActor @Test func noWidgetTakesLongToDraw() {
        let now = Date(timeIntervalSince1970: 1_800_000_000), t = now.timeIntervalSince1970, words = state.words,
            board = BoardShown.sample(
                now: now,
                words: words
            ), places = PlaceShown.sample(words, now: now)
        let trip = TripShown([.sample(now: t)], words: words, now: t)
        func s(_ width: CGFloat, _ height: CGFloat, _ view: some View) -> Double {
            (0 ..< 6).map { _ in
                let start = ContinuousClock.now
                #expect(ImageRenderer(content: view.widgetInk(at: now).frame(width: width, height: height))
                    .cgImage != nil)
                return start.duration(to: .now) / .seconds(1)
            }.min() ?? 0
        }
        let small = s(138, 138, BoardSmall(shown: board))
        let all = [
            ("medium board", s(332, 138, BoardWide(shown: board, most: BoardShown.mostRows))),
            ("large board", s(332, 350, BoardWide(shown: board, most: BoardShown.mostRows))),
            ("small trip", s(138, 138, NextTripSmall(shown: trip))),
            ("medium trip", s(332, 138, NextTripWide(shown: trip))),
            ("places", s(332, 138, PlacesWide(places: places, words: words)))
        ]
        for (name, one) in all { #expect(one < small * 8, "\(name): \(one) s, the small board \(small) s") }
    }

    /// The card is the opened island: black and in its colours by day too.
    @Test @MainActor func theCardOfATripIsTheSameByDayAndByNight() throws {
        let s = try #require(TripSample.all.first { $0.name == "hours" }) // (nothing in it moves)
        func picture(_ look: ColorScheme) throws -> Data {
            let r = ImageRenderer(content: TripLockCard(now: s.now, words: .own(destination: "Uster"), isStale: false)
                .frame(width: 370).background(TripGround.color).environment(
                    \.colorScheme,
                    look
                ))
            return try #require(r.uiImage?.pngData())
        }
        #expect(try picture(.light) == picture(.dark))
    }

    private func share() -> (ShareModel, OutsideStore) {
        let store = OutsideStore(defaults: UserDefaults(suiteName: "outside-share-\(UUID().uuidString)")!)
        return (ShareModel(store: store) {}, store)
    }

    @Test func noMoreOfASharedTextIsKeptThanIsRead() {
        let (m, store) = share()
        m.found(.init(title: "Kunsthaus", text: "Kramgasse 49, 3011 Bern\n" + String(repeating: "a", count: 20000)))
        m.plan()
        let kept = store.takeWaiting(now: .now)
        #expect(kept?.text?.count == SharedPlace.maxField && kept?.title == "Kunsthaus" && kept?.url == nil)
    }

    @Test func itDoesNotReadForEver() {
        let (m, _) = share()
        m.giveUp()
        #expect(m.phase == .nothing)
        m.found(.init(text: "Kramgasse 49, 3011 Bern"))
        guard case .place = m.phase else { Issue.record("a late place is shown"); return }
        m.giveUp()
        #expect(m.phase != .nothing)
    }
}
