#if DEBUG
    import CoreLocation
    import SwiftUI

    /// What a picture has in place of what the iPhone, the engine and the watch's position say.
    struct WatchMade {
        var trip: TripPage?
        var position: Position.State?
        /// The page opens at its end, the trip at its steps.
        var isDown = false
        var isAtEnd = false
        /// Home is shown though there is a trip.
        var staysHome = false
        /// It asks whether to end the trip.
        var isAsking = false
        /// watchOS may not show notifications.
        var isSilent = false
        /// Start asks whether to end the other trip.
        var isReplacing = false
        /// As the display that is always on draws it, with the wrist down.
        var isDimmed = false
    }

    /// `SANTIAGO_SCENE` takes the app to a page with made-up news, for `scripts/watch.sh shot <scene> out.png`. Everything of it is counted from now, and nothing
    /// is asked for.
    enum WatchScene {
        static let names = [
            "home", "home-trip", "home-down", "home-first", "home-refused", "home-old", "home-waits",
            "trip-before", "trip-walk", "trip-tight", "trip-wait", "trip-ride", "trip-now", "trip-change", "trip-moved",
            "trip-last", "trip-long",
            "trip-old", "trip-cancelled", "trip-missed", "trip-skipped", "trip-arrived", "trip-none", "trip-steps",
            "trip-end",
            "trip-ask",
            "trip-change-dim", "trip-ride-dim", "trip-own", "trip-silent",
            "board", "board-walk", "board-late", "board-bus", "board-old", "board-waits", "board-empty", "board-failed",
            "board-down",
            "ways", "ways-off", "ways-old", "ways-waits", "ways-none", "ways-offline", "ways-refused", "ways-foot",
            "ways-failed", "ways-missing", "ways-moved", "ways-from",
            "way", "way-down", "way-instead", "way-left", "way-old", "way-day",
            "search", "search-found", "search-nothing",
        ]

        private static var asked: String? { ProcessInfo.processInfo.environment["SANTIAGO_SCENE"] }
        /// (a scene knows nothing of the one before it, and leaves nothing behind)
        static func model() -> WatchModel {
            guard asked != nil, let own = UserDefaults(suiteName: "scene") else { return WatchModel() }
            own.removePersistentDomain(forName: "scene")
            return WatchModel(store: OutsideStore(defaults: own, isShared: false), own: own)
        }

        static func run(_ model: WatchModel) {
            guard let scene = asked else { return }
            if scene.hasPrefix("faces:") { return FaceScenes.show(String(scene.dropFirst(6))) }
            let now = Date.now.timeIntervalSince1970, words = model.words
            let parts = scene.split(separator: "-").map(String.init), page = parts[0],
                state = parts.dropFirst().first ?? ""
            model.made.isDimmed = parts.contains("dim")
            model.made.isAsking = state == "ask"
            model.made.staysHome = page == "home"
            model.made.isDown = ["down", "steps", "end", "ask"].contains(state)
            model.made.isAtEnd = state != "steps"
            model.made.position = .at(CLLocationCoordinate2D(latitude: 46.9490, longitude: 7.4390), metres: 8)
            if scene != "home-first" { model.take(.sample(now: now)) }
            model.near.make(state == "refused" ? [] : NearStop.sample)
            model.ways.make(ways(state, now: now))
            model.boards.make(boards(state, now: now, words: words))
            model.heard.isMadeUp = true
            if state == "refused" { model.made.position = .refused }
            if state == "missing" { model.made.position = .missing }
            if scene == "board-walk" { model.made.position = .at(
                CLLocationCoordinate2D(latitude: 46.9474, longitude: 7.4435),
                metres: 8
            ) }
            model.made.isSilent = state == "silent"
            // (as it is once Start was tapped here, all of it by the store)
            if state == "own" || state == "silent" { model.trip.start(.sample(now: now)) } else if page == "trip",
                                                                                                   state !=
                                                                                                   "none"
            {
                model.made
                    .trip = .sample(
                        state.isEmpty ? "walk" : state,
                        now: now,
                        words,
                        model.watchWords
                    )
            }
            if scene == "home-trip" { model.made.trip = .sample("change", now: now, words, model.watchWords) }

            if state == "instead" { (model.made.trip, model.made.isReplacing) = (
                .sample("ride", now: now, words, model.watchWords),
                true
            ) }

            let home = model.place(OutsidePlace.home), bern = OutsideStop(uic: "8507000", name: "Bern")
            switch page {
            case "trip": model.path = [.trip]
            case "board": model.path = [.board(state == "bus" ? OutsideStop(
                    uic: "8590001",
                    name: "Bern, Schweizerische Nationalbank"
                ) : bern)]
            case "ways":
                var there = home
                if state == "from" { there?.from = olten(now) }
                model.path = there.map { [.ways($0)] } ?? []
            case "way": model.path = [way(state, now: now, home)]
            case "search":
                model.typed = state == "found" ? "zürich" : state == "nothing" ? "xyzzy" : ""
                model.path = [.search]
            default: break
            }
        }

        /// Where the train gets to in half an hour.
        private static func olten(_ now: Double) -> WatchPlace.Start {
            .init(
                name: "Olten",
                spot: WatchSpot(latitude: 47.3520, longitude: 7.9077),
                at: now + 32 * 60,
                isAboard: true
            )
        }
        /// One of the ways home, or a saved journey: under way by now, heard of a while ago, or tomorrow's.
        private static func way(_ state: String, now: Double, _ home: WatchPlace?) -> WatchPage {
            let ahead: [String: Double] = ["left": -20, "day": 25 * 60]
            guard state != "instead"
            else { return .way(.wayHome(now: now, ahead: 12 * 60, id: "h"), to: home) }
            // (with an id that is none of the saved ones', or it would be shown as that one is known)
            var j = OutsideJourney.sample(now: now, ahead: (ahead[state] ?? 12) * 60, id: "way")
            if state == "old" { j.asOf = now - 14 * 60 }
            return .way(j, to: ["left", "old", "day"].contains(state) ? nil : home)
        }

        /// The ways home and to work.
        private static func ways(_ state: String, now: Double) -> [WatchPlace.Key: KeptWays] {
            guard state != "waits", state != "missing" else { return [:] }
            let here = WatchSpot(latitude: 46.9490, longitude: 7.4390), news = WatchNews.sample(now: now)
            var home = [12.0, 27, 42, 57].enumerated().map { OutsideJourney.wayHome(
                now: now,
                ahead: $1 * 60,
                id: "h\($0)"
            ) }
            var kept = KeptWays(from: here, at: now, tried: now)
            switch state {
            case "off":
                home[0].rides[1].trouble = .cancelled
                home[1].rides[0].lateArr = 4
            case "foot": home.insert(
                    OutsideJourney(id: "foot", rides: [], before: 14 * 60, destination: "Uster", day: ""),
                    at: 0
                )
            case "old": (kept.at, kept.fails, kept.isOffline) = (now - 14 * 60, 2, true)
            case "none": home = []
            case "offline": (home, kept.at, kept.fails, kept.isOffline) = ([], nil, 2, true)
            case "failed": (home, kept.at, kept.fails) = ([], nil, 2)
            case "moved": kept.from?.latitude += 0.003 // (330 m)
            case "from":
                kept.from = olten(now).spot
                home = [38.0, 53, 68].enumerated().map { OutsideJourney.wayHome(
                    now: now,
                    ahead: $1 * 60,
                    id: "o\($0)",
                    isDirect: true
                ) }
            case "refused": return [:]
            default: break
            }
            kept.ways = home
            var work = KeptWays(from: here, at: kept.at, tried: now, fails: kept.fails, isOffline: kept.isOffline)
            work.ways = [.wayHome(now: now, ahead: 31 * 60, id: "w", isDirect: true)]
            return [
                WatchPlace.Key(to: news.spots["home"]!, from: state == "from" ? olten(now).spot : nil): kept,
                WatchPlace.Key(to: news.spots["work"]!): work,
            ]
        }

        private static func boards(_ state: String, now: Double, words: OutsideWords) -> [String: KeptBoard] {
            guard state != "waits" else { return [:] }
            var b = KeptBoard(departures: OutsideDeparture.sample(now: now), at: .now, tried: .now)
            switch state {
            case "bus": b.departures = OutsideDeparture.busses(now: now)
            case "late": b.departures = Array(b.departures.dropFirst(1))
            case "old": (b.at, b.fails, b.isOffline) = (.now.addingTimeInterval(-14 * 60), 3, true)
            case "empty": b.departures = []
            case "failed": b = KeptBoard(tried: .now, fails: 3, isOffline: true)
            default: break
            }
            return ["8507000": b, "8590001": b]
        }
    }

    extension WatchNews {
        static func sample(now: Double) -> WatchNews {
            var state = OutsideState.none
            state.places = [
                OutsidePlace(
                    id: "home",
                    role: .home,
                    title: state.words.home,
                    detail: "Uster",
                    symbol: AppSymbol.house
                ),
                OutsidePlace(id: "work", role: .work, title: state.words.work, detail: "Bern", symbol: "briefcase"),
            ]
            return WatchNews(
                at: now,
                state: state,
                words: .own,
                spots: [
                    "home": WatchSpot(latitude: 47.3509, longitude: 8.7179),
                    "work": WatchSpot(latitude: 47.3780, longitude: 8.5400),
                ],
                journeys: [.sample(now: now)],
                stops: [OutsideStop(uic: "8503125", name: "Uster"), OutsideStop(uic: "8503000", name: "Zürich HB")],
                last: OutsideStop(uic: "8503125", name: "Uster")
            )
        }
    }

    extension NearStop {
        static let sample = [
            NearStop(stop: OutsideStop(uic: "8507000", name: "Bern"), mode: .train, metres: 118),
            NearStop(stop: OutsideStop(uic: "8590003", name: "Bern, Hirschengraben"), mode: .tram, metres: 214),
            NearStop(stop: OutsideStop(uic: "8590004", name: "Bern, Kocherpark"), mode: .bus, metres: 342),
        ]
    }

    extension OutsideDeparture {
        private static func one(
            _ now: Double, _ min: Double, _ cat: String, _ n: String, _ op: String, _ to: String, _ p: String?,
            late: Double = 0, planned: String? = nil,
            off: Bool = false, kind: Kind = .platform
        ) -> OutsideDeparture {
            let t = ((now / 60).rounded(.down) + min) * 60
            return OutsideDeparture(
                dep: UInt32(t), aimed: UInt32(t - late * 60), live: true, cancelled: off, category: cat, number: n,
                operator: op, to: to, platform: p,
                planned: planned, kind: kind
            )
        }
        static func sample(now: Double) -> [OutsideDeparture] {
            let bls = "BLS AG (bls)", sbb = "Schweizerische Bundesbahnen SBB"
            return [
                one(now, 2, "S", "3", bls, "Belp", "2"), one(now, 6, "IC", "8", sbb, "Romanshorn", "7", late: 3),
                one(now, 9, "S", "1", bls, "Thun", "4", planned: "5"), one(
                    now,
                    11,
                    "IR",
                    "15",
                    sbb,
                    "Genève-Aéroport",
                    "5",
                    off: true
                ),
                one(now, 14, "RE", "1", bls, "La Chaux-de-Fonds", "12"), one(
                    now,
                    21,
                    "S",
                    "6",
                    bls,
                    "Schwarzenburg",
                    "13"
                ),
                one(now, 34, "IC", "61", sbb, "Interlaken Ost", "6"), one(now, 75, "S", "3", bls, "Belp", "2"),
            ]
        }
        static func busses(now: Double) -> [OutsideDeparture] {
            let op = "Städtische Verkehrsbetriebe Bern"
            return [
                one(now, 0, "T", "9", op, "Wabern, Tram-Endstation", "A", kind: .bay), one(
                    now,
                    3,
                    "B",
                    "12",
                    op,
                    "Bern, Zentrum Paul Klee",
                    "B",
                    late: 2,
                    kind: .bay
                ),
                one(now, 5, "T", "10", op, "Ostermundigen, Rüti", "A", kind: .bay), one(
                    now,
                    8,
                    "B",
                    "101",
                    op,
                    "Hinterkappelen, Schlossmatt",
                    nil,
                    kind: .bay
                ),
            ]
        }
    }

    extension OutsideJourney {
        /// From Bern to Uster, or with one train.
        static func wayHome(now: Double, ahead: Double, id: String, isDirect: Bool = false) -> OutsideJourney {
            var j = sample(now: now, ahead: ahead, id: id)
            let shift = j.rides[1].dep - j.rides[0].dep
            j.rides.removeFirst()
            for i in j.rides.indices { j.rides[i].dep -= shift; j.rides[i].arr -= shift }
            if isDirect { j.rides.removeLast(); j.destination = "Zürich HB" }
            return j
        }
    }

    extension TripPage {
        /// A morning from Münchenbuchsee to Uster, as the iPhone says it on the way.
        static func sample(_ state: String, now: Double, _ w: OutsideWords, _ watch: WatchWords) -> TripPage {
            /// Minutes since setting out.
            let at: [String: Double] = [
                "before": -24, "walk": 3.3, "tight": 7.2, "wait": 9.3, "ride": 48, "now": 88.8, "change": 92.5,
                "moved": 93.5, "last": 107, "long": 107, "old": 48,
                "cancelled": 5, "missed": 92, "skipped": 48, "arrived": 123.5, "steps": 48, "end": 48, "ask": 48,
            ]
            var j = OutsideJourney.sample(now: now, ahead: -(at[state] ?? 3.3) * 60)
            switch state {
            case "wait": (j.rides[0].late, j.rides[0].lateArr) = (3, 3)
            case "steps", "end", "ask": (j.rides[1].late, j.rides[1].lateArr) = (2, 2); j.rides[2].planned = "43/44"
            case "cancelled": j.rides[1].trouble = .cancelled
            case "missed": j.rides[1].arr = j.rides[2].dep + 120; j.rides[1].lateArr = 14
            case "skipped": j.rides[1].trouble = .to
            default: break
            }
            var n = j.said(w, now: now), isStale = false
            func to(_ sign: String, _ i: Int, _ verb: String, _ how: String?) {
                (n.tone, n.symbol, n.verb, n.how) = (.walk, "figure.walk", verb, how)
                (n.place, n.sign, n.detail) = (w.platform, sign, OutsideWords.fill(w.to, j.rides[i].toward))
            }
            switch state {
            case "before": n.how = "800 m"
            case "walk": to("2", 0, w.walk, "350 m")
            case "tight":
                to("2", 0, w.walk, "250 m")
                (n.haste, n.warning, n.warningLevel) = (.tight, OutsideWords.fill(w.noTime, "Bern"), .tight)
                n.warning = String(localized: "Hurry: less than 1 min to spare")
            case "wait": to("2", 0, w.getOn, nil); (n.tone, n.symbol) = (.ride, "tram.fill")
            case "ride", "old": (n.symbol, n.how, isStale) = (
                    "tram.fill",
                    String(localized: "\(2) stops"),
                    state == "old"
                )
            case "now":
                (n.tone, n.symbol, n.verb, n.verbShort, n.isNow) = (
                    .getOff,
                    "figure.walk.departure",
                    String(localized: "Get off now"),
                    w.getOff,
                    true
                )
            case "change": to("41/42", 2, w.change, "240 m")
            case "moved": to("43/44", 2, w.change, "180 m"); n.warning = String(localized: "Changed, was \("41/42")")
            case "last": (n.symbol, n.how) = ("tram.fill", String(localized: "Next stop"))
            case "long": (n.symbol, n.place, n.how) = (
                    "bus.fill",
                    "Bern, Bümpliz Unterführung",
                    String(localized: "\(4) stops")
                )
            case "arrived":
                (n.tone, n.symbol, n.verb, n.place) = (
                    .arrived,
                    "flag.checkered",
                    String(localized: "You have arrived"),
                    j.destination
                )
                (n.until, n.untilText) = (nil, nil)
            default: break
            }
            if isStale { n.asOf = Date(timeIntervalSince1970: now - 420); n.asOfText = OutsideWords.fill(
                w.asOf,
                OutsideClock.hm(n.asOf ?? .now)
            ) }
            return TripPage(now: n, words: .own(w, watch, destination: j.destination), journey: j, isStale: isStale)
        }
    }

    /// What of a scene is about how a page is drawn: the display with the wrist down, a page at its end, and the size of the letters (`SANTIAGO_TEXT`:
    /// "xxxLarge", "accessibility3" …; a watch in the simulator cannot be told it from outside).
    private struct SceneLooks: ViewModifier {
        @Environment(WatchModel.self) private var model
        private static let letters = DynamicTypeSize.allCases
            .first { "\($0)" == ProcessInfo.processInfo.environment["SANTIAGO_TEXT"] }

        func body(content: Content) -> some View {
            looks(content).transformEnvironment(\.dynamicTypeSize) { $0 = Self.letters ?? $0 }
        }

        @ViewBuilder private func looks(_ content: Content) -> some View {
            if model.made.isDimmed { content.environment(\.isLuminanceReduced, true) } else if model.made.isDown,
                                                                                               model.made.isAtEnd
            {
                ScrollViewReader { scroll in
                    content.task {
                        try? await Task.sleep(for: .seconds(0.8))
                        scroll.scrollTo("end", anchor: .bottom)
                        scroll.scrollTo("8503125", anchor: .bottom)
                    }
                }
            } else { content }
        }
    }
    extension View { func sceneLooks() -> some View {
        modifier(SceneLooks())
    } }
#else
    import SwiftUI
    extension View { func sceneLooks() -> some View {
        self
    } }
#endif
