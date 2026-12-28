import XCTest
@testable import Santiago
// LOGIC_TEST

final class OnboardingTests: XCTestCase {
    // MARK: The film

    func testTheShotsAreAsLongAsTheFilmIs() throws {
        struct Plan: Decodable { struct Shot: Decodable { var name: String, seconds: Double }; var shots: [Shot] }
        let plan = try JSONDecoder().decode(
            Plan.self,
            from: Data(contentsOf: RepoFiles.root.appending(path: "apps/ios/scripts/tour-film.json"))
        )
        let made = Dictionary(plan.shots.map { ($0.name, $0.seconds) }) { a, _ in a }
        for scene in TourReel.scenes { XCTAssertEqual(made[scene.name], scene.seconds, scene.name) }
        for shot in TourShot.allCases where shot != .round { XCTAssertEqual(
            made[shot.rawValue],
            shot.seconds,
            shot.rawValue
        ) }
        XCTAssertLessThan(TourReel.end - TourShot.round.seconds, 30, "the trip takes less than half a minute")
    }

    /// The message to get off pushes the words down: what lies behind them comes along, and they are never on a barer picture than before.
    func testTheVeilGoesDownWithTheWords() {
        func share(_ y: Double, drop: Double, height: Double) -> Double {
            let veil = TourReel.veil(drop: drop, height: height), i = veil.lastIndex { $0.at * height <= y } ?? 0
            guard i + 1 < veil.count else { return veil[i].share }
            let (a, b) = (veil[i], veil[i + 1])
            return a.share + (b.share - a.share) * (y / height - a.at) / (b.at - a.at)
        }
        for height in [667.0, 874, 956] {
            for drop in [0.0, 30, 84, 160, 400] {
                let veil = TourReel.veil(drop: drop, height: height)
                XCTAssertEqual(veil.map(\.at), veil.map(\.at).sorted(), "\(height), \(drop)")
                XCTAssertEqual(veil.map(\.at).last, 1)
            }
            // (from the title's first line to the end of the note, on the other pages of the trip)
            for y in stride(from: 120.0, through: 240, by: 20) {
                XCTAssertGreaterThanOrEqual(
                    share(y + 84, drop: 84, height: height),
                    share(y, drop: 0, height: height) - 1e-9,
                    "\(height), \(y)"
                )
            }
            // (the clock's room, the title's two lines and the message)
            XCTAssertGreaterThan(
                share((height > 700 ? 62 : 20) + 265, drop: 84, height: height),
                0.5,
                "the note, over the roofs of Zürich"
            )
        }
        XCTAssertEqual(TourReel.veil(drop: 0, height: 874).map(\.share), [0.78, 0.6, 0.28, 0, 0, 0.55])
    }

    /// Where the words reach down over roofs, bridges and trains there is as much behind them as the brightest and the darkest frame of the film ask for (4.5 : 1 for the note, on the smallest
    /// and on the largest iPhone); under them it fades, with no edge, and the middle of the picture stays bare.
    func testTheLastOfTheWordsCanBeReadOverTheFilm() {
        for (height, top) in [(667.0, 20.0), (874, 62), (956, 62)] {
            for (isDark, needed) in [(false, 0.42), (true, 0.66)] {
                for (words, drop) in [(170.0, 0.0), (242, 0), (300, 0), (170, 84), (242, 84)] {
                    let end = top + words + drop, name = "\(height), \(isDark), \(words), \(drop)"
                    let veil = TourReel.veil(drop: drop, height: height, words: top + words, isDark: isDark)
                    XCTAssertEqual(veil.map(\.at), veil.map(\.at).sorted(), name)
                    func share(_ y: Double) -> Double {
                        let i = veil.lastIndex { $0.at * height <= y } ?? 0, (a, b) = (
                            veil[i],
                            veil[min(i + 1, veil.count - 1)]
                        )
                        return b.at > a.at ? a.share + (b.share - a.share) * (y / height - a.at) / (b.at - a.at) : b
                            .share
                    }
                    if end > height *
                        0.31
                    { for y in stride(from: height * 0.29, through: end, by: 4) { XCTAssertGreaterThanOrEqual(
                        share(y),
                        needed,
                        "\(name), \(y)"
                    ) } }
                    for y in stride(from: 0, to: height * 0.7, by: 2) { XCTAssertLessThan(
                        abs(share(y + 2) - share(y)),
                        0.02,
                        "an edge: \(name), \(y)"
                    ) }
                    if end < height * 0.5 { XCTAssertEqual(share(height * 0.7), 0, accuracy: 0.001, name) }
                }
            }
        }
    }

    /// The words of the next page end elsewhere, and the message pushes them down: the shade goes along little by little, and never jumps.
    func testTheShadeNeverJumps() {
        func share(_ veil: [(at: Double, share: Double)], _ at: Double) -> Double {
            let i = veil.lastIndex { $0.at <= at } ?? 0, (a, b) = (veil[i], veil[min(i + 1, veil.count - 1)])
            return b.at > a.at ? a.share + (b.share - a.share) * (at - a.at) / (b.at - a.at) : b.share
        }
        let heights = stride(from: 0.0, to: 1, by: 0.01).map(\.self)
        for height in [667.0, 874, 956] {
            for isDark in [false, true] {
                func look(_ words: Double, _ drop: Double) -> [Double] {
                    let veil = TourReel.veil(drop: drop, height: height, words: words, isDark: isDark)
                    return heights.map { share(veil, $0) }
                }
                func most(_ a: [Double], _ b: [Double]) -> Double {
                    zip(a, b).map { abs($0 - $1) }.max() ?? 0
                }
                for drop in [0.0, 30, 84] {
                    var last = look(0, drop)
                    for words in stride(from: 0.5, through: height * 0.75, by: 0.5) {
                        let now = look(words, drop)
                        if most(last, now) > 0.03 { return XCTFail("\(height), \(isDark), \(drop): at \(words)") }
                        last = now
                    }
                }
                for words in [0.0, 170, 242, 300, 420] {
                    var last = look(words, 0)
                    for drop in stride(from: 0.5, through: 120, by: 0.5) {
                        let now = look(words, drop)
                        if most(last, now) > 0.03 { return XCTFail("\(height), \(isDark), \(words): at drop \(drop)") }
                        last = now
                    }
                }
            }
        }
        // (with the usual letters it is not asked for)
        XCTAssertFalse(TourReel.asksForMore(.large))
        XCTAssertTrue(TourReel.asksForMore(.xLarge))
    }

    /// Each place of the first page is seen for a while, and not only on its way into the next one.
    func testThePlacesOfTheFirstPageHaveTheirTime() {
        XCTAssertGreaterThanOrEqual(TourReel.scenes.count, 3)
        for scene in TourReel.scenes { XCTAssertGreaterThan(scene.seconds - 2 * TourReel.change, 2, scene.name) }
        XCTAssertTrue(TourReel.isRound(.hello))
        XCTAssertEqual(TourPage.allCases.filter(TourReel.isRound), [.hello])
    }

    func testThePagesOfTheTripPlayAllOfTheFilm() {
        var end = 0.0
        for page in TourPage.allCases {
            guard let span = TourReel.span(of: page) else { continue }
            XCTAssertEqual(span.lowerBound, end, accuracy: 0.001, "\(page) goes on where the one before it was")
            XCTAssertEqual(
                TourPhoto(TourReel.shot(at: span.upperBound - 0.05)),
                TourReel.rest(of: page),
                "it stays on its last picture"
            )
            XCTAssertNil(TourReel.ground(of: page), "nothing lies over the film")
            end = span.upperBound
        }
        XCTAssertEqual(end, TourReel.end, accuracy: 0.001)
        XCTAssertEqual(TourReel.shot(at: TourReel.end + 5), .arrival)
        // (what lies under a page out of focus is what the page beside it shows: it is seen while one swipes)
        for (page, next) in zip(TourPage.allCases, TourPage.allCases.dropFirst()) {
            if TourReel.ground(of: page) == nil, TourReel.ground(of: next) != nil { XCTAssertEqual(
                TourReel.rest(of: page),
                TourReel.rest(of: next),
                "\(page) → \(next)"
            ) }
            if TourReel.ground(of: page) != nil, TourReel.ground(of: next) == nil { XCTAssertEqual(
                TourReel.rest(of: page),
                TourReel.rest(of: next),
                "\(page) → \(next)"
            ) }
        }
    }

    func testEveryPictureOfTheTourIsThere() throws {
        var pictures: [Data: String] = [:]
        for photo in TourPhoto.allCases {
            for look in ["light", "dark"] {
                let file = RepoFiles.root
                    .appending(path: "apps/ios/Santiago/Resources/Tour/tour-\(photo.rawValue)-\(look).heic")
                let same = pictures.updateValue(file.lastPathComponent, forKey: try Data(contentsOf: file))
                XCTAssertNil(same, "\(file.lastPathComponent) shows another place: it is the same picture")
            }
        }
    }

    func testTheGuideCountsDownToThePlatform() {
        let walk = TourReel.span(of: .walk)!, times = Array(stride(
            from: walk.lowerBound,
            to: walk.upperBound,
            by: 1.0 / 30
        )), metres = times.map(TourReel.metres)
        XCTAssertEqual(metres.first, 170)
        XCTAssertEqual(metres.last, 0)
        XCTAssertEqual(metres, metres.sorted(by: >), "never back")
        XCTAssertTrue(metres.allSatisfy { $0.truncatingRemainder(dividingBy: 10) == 0 })
        XCTAssertEqual(
            times.filter { TourReel.card(at: $0) == .way }.map(TourReel.metres).min(),
            30,
            "nearer than that one is there, as on a real way"
        )
        XCTAssertEqual(
            times.map(TourReel.card).reduce(into: [TourCard]()) { if $0.last != $1 { $0.append($1) } },
            TourCard.allCases
        )
    }

    // MARK: Which pages, and when

    func testWhatIsAnsweredIsNotAskedAgain() {
        XCTAssertEqual(TourPlan.pages(asksLocation: true, hasHome: false, hasWork: false), TourPage.allCases)
        XCTAssertEqual(
            TourPlan.pages(asksLocation: false, hasHome: true, hasWork: true),
            [.hello, .search, .leave, .walk, .ride, .arrived, .pace, .ticket, .look]
        )
        XCTAssertTrue(
            TourPlan.pages(asksLocation: false, hasHome: true, hasWork: false).contains(.places),
            "work is still to be said"
        )
        XCTAssertEqual(
            TourPlan.pages(asksLocation: true, hasHome: true, hasWork: true).last,
            .location,
            "the question comes last"
        )
    }

    func testItComesByItselfOnTheVeryFirstStartOnly() {
        XCTAssertTrue(TourPlan.comesByItself(isUsed: false, asksLocation: true, isOpenedFor: false))
        XCTAssertFalse(
            TourPlan.comesByItself(isUsed: true, asksLocation: true, isOpenedFor: false),
            "who has the app already"
        )
        XCTAssertFalse(
            TourPlan.comesByItself(isUsed: false, asksLocation: false, isOpenedFor: false),
            "the system's question has its answer"
        )
        XCTAssertFalse(TourPlan.comesByItself(isUsed: false, asksLocation: true, isOpenedFor: true), "a link opened it")
    }

    // MARK: Its journeys

    private func at(_ s: String) -> Date {
        ISO8601DateFormatter().date(from: s)!
    }

    private func clock(_ d: Date) -> String {
        SwissTime.clock(d)
    }

    func testTheTrainsAreNeverInThePast() {
        for now in [
            "2026-12-28T00:10:00+01:00",
            "2026-12-28T06:50:00+01:00",
            "2026-12-28T11:58:00+01:00",
            "2026-12-28T18:58:00+01:00",
            "2027-03-28T01:30:00+01:00",
            "2027-07-01T23:59:00+02:00"
        ].map(at) {
            let found = TourTrips.next(after: now)
            XCTAssertEqual(found.count, 3)
            XCTAssertEqual(found.map(\.leaves), found.map(\.leaves).sorted())
            for t in found {
                for kmh in Settings.speedPresets.map(\.kmh) { XCTAssertGreaterThan(
                    TourTrips.leave(for: t, kmh: kmh),
                    now,
                    "there is time to walk to it"
                ) }
                let c = SwissDate.calendar.dateComponents([.hour, .minute], from: t.leaves)
                XCTAssertTrue(TourTrips.timetable.contains { $0.hour == c.hour && $0.minute == c.minute })
            }
        }
        XCTAssertEqual(
            TourTrips.next(after: at("2026-12-28T19:40:00+01:00")).first?.leaves,
            at("2026-12-28T20:02:00+01:00")
        )
        // (at night: tomorrow's first ones)
        XCTAssertEqual(
            TourTrips.next(after: at("2026-12-28T23:40:00+01:00")).first?.leaves,
            at("2026-12-29T05:29:00+01:00")
        )
    }

    /// As the timetable has them (transport.opendata.ch, Monday 28 December 2026).
    func testTheTrainsAreTheTimetables() {
        let day = TourTrips.next(after: at("2026-12-28T04:00:00+01:00"), count: TourTrips.timetable.count)
        func said(_ t: TourTrips
            .Train)
            -> String
        {
            "\(clock(t.leaves)) \(t.platform) \(t.line) \(t.toward) \(clock(TourTrips.arrives(t))) \(t.platformThere)"
        }
        XCTAssertEqual(day.prefix(7).map(said),
                       [
                           "05:29 6 IC1 St. Gallen 06:28 33",
                           "06:02 7 IC8 Romanshorn 07:01 34",
                           "06:31 8 IC1 St. Gallen 07:28 33",
                           "07:02 4 IC8 Romanshorn 07:58 34",
                           "07:31 6 IC1 St. Gallen 08:28 33",
                           "08:02 4 IC81 Romanshorn 08:58 34",
                           "08:31 7 IC1 St. Gallen 09:28 33"
                       ])
        XCTAssertEqual(day.suffix(9).map(said),
                       [
                           "19:31 8 IC1 St. Gallen 20:28 33",
                           "20:02 4 IC8 Zürich HB 20:58 9",
                           "20:31 8 IC1 St. Gallen 21:28 33",
                           "21:02 4 IC81 Romanshorn 21:58 33",
                           "21:31 8 IC1 St. Gallen 22:31 34",
                           "22:02 4 IC8 Romanshorn 23:01 34",
                           "22:31 10 IC1 Zürich HB 23:31 12",
                           "23:02 6 IC8 Zürich HB 00:01 11",
                           "23:31 10 IC1 Zürich HB 00:40 7"
                       ])
        XCTAssertEqual(
            day.filter { $0.line == "IC1" && (7 ... 19).contains(SwissDate.calendar.component(.hour, from: $0.leaves)) }
                .map(\.platform),
            ["6", "7", "8", "8", "8", "8", "7", "8", "8", "8", "8", "8", "8"]
        )
    }

    /// One train on all pages: the one to walk to, to get off and to arrive with is the first of those to choose from.
    func testTheTripIsMadeWithOneTrain() {
        for (now, leaves) in [
            ("04:00", "28 06:31"),
            ("07:00", "28 09:31"),
            ("09:05", "28 09:31"),
            ("09:25", "28 10:31"),
            ("12:40", "28 14:31"),
            ("17:49", "28 18:31"),
            ("19:20", "28 20:31"),
            ("21:20", "29 06:31"),
            ("23:59", "29 06:31")
        ] {
            let now = at("2026-12-28T\(now):00+01:00"), trip = TourTrips.trip(after: now)
            XCTAssertEqual("\(SwissDate.calendar.component(.day, from: trip.leaves)) \(clock(trip.leaves))", leaves)
            XCTAssertEqual([trip.line, trip.platform], ["IC1", TourTrips.platform], "the film walks to that platform")
            for kmh in Settings.speedPresets.map(\.kmh) {
                XCTAssertGreaterThan(TourTrips.leave(for: trip, kmh: kmh), now, "there is time to walk to it")
                let rides = TourTrips.journeys(with: trip, kmh: kmh).map(\.api.legs[1].ride)
                XCTAssertEqual(rides.count, 3)
                XCTAssertEqual(
                    [rides[0].from.dep, rides[0].to.arr],
                    [trip.leaves.kanteSeconds, TourTrips.arrives(trip).kanteSeconds]
                )
            }
        }
    }

    func testThePriceIsSaidAsTheAppSaysIt() throws {
        try XCTSkipUnless(Rules.isThere)
        let said = ([nil] + Travelcard.allCases).map { FareQuote.shown(TourTrips.fare, last: nil, card: $0)?.price }
        XCTAssertEqual(said, ["CHF 56", "CHF 56", "CHF 28", "GA"])
    }

    func testTheWalkIsIncluded() throws {
        let now = at("2026-12-28T09:05:00+01:00"), j = try XCTUnwrap(TourTrips.journeys(
            with: TourTrips.trip(after: now),
            kmh: 4.7
        ).first)
        XCTAssertEqual(j.api.legs.count, 2)
        let walk = j.api.legs[0].walk, ride = j.api.legs[1].ride
        XCTAssertEqual([ride.from, ride.to].map(\.quay.stationName), ["Bern", "Zürich HB"])
        XCTAssertEqual(ride.from.dep - walk.arr, 60, "a minute on the platform")
        XCTAssertEqual([j.api.dep, walk.arr - walk.dep], [walk.dep, 8 * 60])
        XCTAssertEqual(j.api.arr - j.api.dep, UInt32(j.api.durationS))
        let row = JourneyTimeline(j, destination: TourTrips.there.name, via: nil, extraMin: 0)
            .row(SheetContext(now: now.timeIntervalSince1970))
        XCTAssertEqual(
            [row.leave, row.arrive, row.state, row.boards, row.board?.platform.label],
            ["09:22", "10:28", "Leave in 17 min", "09:31", "8"]
        )
        // (who walks faster leaves later)
        XCTAssertEqual([3.0, 4.7, 6.5].map { TourTrips.walk(kmh: $0) }, [12, 8, 6])
    }

    func testTheSearchFindsTheStationFirst() {
        XCTAssertEqual(TourFinds.finds(for: ""), [])
        for n in 1 ... TourTrips.there.name.count { XCTAssertEqual(
            TourFinds.finds(for: String(TourTrips.there.name.prefix(n))).first?.name,
            TourTrips.there.name
        ) }
    }
}
