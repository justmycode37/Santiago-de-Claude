// LOGIC_TEST
import CoreLocation
import Foundation
import XCTest
@testable import Santiago

/// What a link says and how it is opened (docs/shared-trips.md), and the saved journeys of apps/web/tests/test_places_storage.mts.
final class SharedJourneyTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private static func st(_ n: Int) -> String {
        "st:Parentch:1:sloid:\(n)"
    }
    private static let dep = 1_798_461_900, now = Date(timeIntervalSince1970: 1_798_400_000)
    /// The links of engine/rust/crates/share/src/tests.rs: Zürich HB → Olten → Bern → a stop, 28 December 2026.
    private static let golden = ["Jsru3aQDnx5", "RFZc5nLA2Kx5D4nM", "1fF1mzIXP0Qw9FW6LhfwYX"]
    private static let rides = [
        "\(st(3000))|\(dep)|\(st(218))|IC8",
        "\(st(218))|\(dep + 2400)|\(st(7000))|IC1",
        "\(st(7000))|\(dep + 6000)|\(st(8590))|12"
    ]
    private static func end(_ n: Int) -> JourneyEnd {
        JourneyEnd(title: "Stop \(n)", latitude: 47, longitude: 7.5, kanteID: st(n))
    }
    private let full = SharedJourney(
        from: end(3000),
        to: end(8590),
        arriveBy: false,
        at: dep - 60,
        rides: rides.joined(separator: " "),
        description: "13:45 – 16:00 · IC 8 → IC 1 → 12"
    )
    func testOnlyFreshStationSelectionsAllowReversal() throws {
        var a = full.from, b = full.to
        a.isPublicStation = true
        XCTAssertNil(a.publicStart(to: b))
        b.isPublicStation = true
        XCTAssertEqual(a.publicStart(to: b), a.kanteID)
        XCTAssertEqual(b.publicStart(to: a), b.kanteID)
        let saved = try JSONDecoder().decode(JourneyEnd.self, from: JSONEncoder().encode(a))
        XCTAssertNil(saved.publicStart(to: b))
        XCTAssertNil(b.publicStart(to: saved))
    }

    private let olten = JourneyVia(
        place: JourneyEnd(title: "Olten", latitude: 47.3519353, longitude: 7.9077161, kanteID: st(218)),
        stayS: 1800
    )

    private func with(_ s: SharedJourney, _ f: (inout SharedJourney) -> Void) -> SharedJourney {
        var s = s; f(&s); return s
    }
    private func url(_ fragment: String) -> URL {
        URL(string: SharedJourney.webApp + "#" + fragment)!
    }
    /// A station is called by its number, a point "Kramgasse 12"; what was asked for is kept.
    private actor Places {
        var asked: [Kante_V1_ReverseRequest] = []
        var error: KanteError?
        func fail(_ e: KanteError) {
            error = e
        }
        nonisolated var answer: @Sendable (Kante_V1_ReverseRequest) async throws -> Kante_V1_Place {
            { try await self.reverse($0) }
        }
        private func reverse(_ r: Kante_V1_ReverseRequest) throws -> Kante_V1_Place {
            asked.append(r)
            if let error { throw error }
            return .with {
                if r.hasStation {
                    $0.name = "Stop \(r.station.split(separator: ":").last!)"
                    $0.pos = Kante_V1_Coord(CLLocationCoordinate2D(latitude: 47, longitude: 7.5))
                } else { ($0.name, $0.distM) = ("Kramgasse 12", 4) }
            }
        }
    }

    // MARK: Links

    func testTheLinksOfTheEnginesOwnTests() async throws {
        for (n, link) in Self.golden.enumerated() {
            let last = [218, 7000, 8590][n], rides = Self.rides.prefix(n + 1)
            let s = with(full) { $0.to = Self.end(last); $0.rides = rides.joined(separator: " ") }
            let preview = try XCTUnwrap(URL(string: OwnServer.address + "/j/" + link))
            XCTAssertEqual(s.link, preview, "written without asking anybody")
            XCTAssertEqual(AppLink(preview), .journey(preview))
            XCTAssertEqual(LinkTrip(link: preview, now: Self.now), LinkTrip(link: url(link), now: Self.now))
            let trip = try XCTUnwrap(LinkTrip(link: url(link), now: Self.now)), places = Places()
            XCTAssertEqual(trip.at, Self.dep - 60)
            let read = try await trip.journey(places.answer), found = try XCTUnwrap(read)
            XCTAssertEqual([found.from, found.to], [s.from, s.to])
            // (of a line there is only a check)
            XCTAssertEqual(
                found.rideKeys.map { $0.split(separator: "|").prefix(3) },
                rides.map { $0.split(separator: "|").prefix(3) }
            )
            XCTAssertEqual(found.link, preview, "and written again as it was")
        }
    }

    func testALinkWithViasAndPoints() async throws {
        let pin = JourneyVia(place: JourneyEnd(title: "Café", latitude: 46.9481, longitude: 7.4501), stayS: 600)
        let s = with(full) {
            $0.from = JourneyEnd(title: "Home", latitude: 47.3779, longitude: 8.5402); $0.via = .chain([olten, pin])
        }
        let places = Places(), link = try XCTUnwrap(s.link)
        XCTAssertFalse(link.absoluteString.contains("Home"))
        XCTAssertEqual(link.path(), "/j/" + Self.golden[2])
        XCTAssertNotNil(link.fragment())
        let read = try await LinkTrip(link: link, now: Self.now)?.journey(places.answer), found = try XCTUnwrap(read)
        XCTAssertEqual(found.from.title, "Kramgasse 12")
        XCTAssertTrue(found.from.isNear(s.from))
        XCTAssertEqual(found.via?.all.map(\.stayS), [1800, 600])
        XCTAssertEqual(found.via?.all.map(\.place.title), ["Stop 218", "Kramgasse 12"])
        let asked = await places.asked
        XCTAssertEqual(asked.count, 4, "each place once")
        let unnamed = try await LinkTrip(link: link, now: Self.now)?.journey { r in
            if r.hasPos { throw KanteError(reason: .private) }
            return try await places.answer(r)
        }
        XCTAssertEqual(unnamed?.from.title, JourneyEnd.sharedStart)
        XCTAssertTrue(unnamed?.from.isNear(s.from) == true)
        XCTAssertEqual(unnamed?.via?.all.map(\.place.title), ["Stop 218", OwnName.pin.english])
        XCTAssertEqual(unnamed?.via?.all.map(\.stayS), [1800, 600])
    }

    func testAJourneyOnFootSaysWhenItLeaves() throws {
        let link = try XCTUnwrap(with(full) { $0.to = Self.end(218); $0.rides = "" }.link)
        let trip = try XCTUnwrap(LinkTrip(link: link, now: Self.now))
        XCTAssertEqual(trip.rides, "")
        XCTAssertEqual(trip.at, Self.dep - 60)
    }

    func testAPlaceNobodyCanNameOrReach() async throws {
        let trip = try XCTUnwrap(LinkTrip(link: url(Self.golden[0]), now: Self.now)), places = Places()
        await places.fail(KanteError(reason: .down))
        do { _ = try await trip.journey(places.answer); XCTFail("no places") } catch {
            XCTAssertEqual((error as? KanteError)?.reason, .down)
        }
        let nameless = try await trip.journey { _ in .init() }
        XCTAssertNil(nameless, "a station without a name is none")
        let far = with(full) { $0.from = JourneyEnd(title: "New York", latitude: 40.7, longitude: -74) }
        XCTAssertNil(far.link, "a link cannot say it")
    }

    func testAnOldLinkHasItsNamesAndNoRides() async throws {
        let old = "r=dtqqrk0~1549ulj~Bern+Bahnhof~Bern~Z%C3%BCrich%2C+HB~~\(Self.st(3000))"
            + "~7.439~46.949~8.54~47.378~Olten~~5k~7.9~47.35"
        let trip = try XCTUnwrap(LinkTrip(link: url(old), now: Self.now)), places = Places()
        XCTAssertNil(trip.rides)
        let read = try await trip.journey(places.answer), found = try XCTUnwrap(read), asked = await places.asked
        XCTAssertEqual([found.from.title, found.to.title, found.rides], ["Bern Bahnhof", "Zürich, HB", ""])
        XCTAssertEqual(found.via?.stayS, 200)
        XCTAssertTrue(asked.isEmpty)
    }

    func testWhatIsALinkAndWhatCannotBeRead() throws {
        for bad in ["r=", "r=d1~2", "zzzzzzzzzzzz", "Jsru3aQDnx55555"] {
            XCTAssertTrue(SharedJourney.isLink(url(bad)), "a damaged link is still one: \(bad)")
            XCTAssertNil(LinkTrip(link: url(bad), now: Self.now), bad)
        }
        for none in ["", "abc", "settings", "go=share", "hike/12", "s=Ab3dE6fG9h", "journey=x", "Zürich"] {
            XCTAssertFalse(
                SharedJourney.isLink(url(none.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed)!)),
                none
            )
        }
        XCTAssertFalse(SharedJourney.isLink(URL(string: "\(OwnServer.address)/s/Ab3dE6fG9h")!))
    }

    /// Of the timetable, whatever is known live, and without what would part the names.
    func testTheNameOfARide() {
        var j = Fx.direct("a", dep: 10, late: 3)
        XCTAssertEqual(Journey(j).ridesKey, "\(Self.st(7000))|\(Fx.at(10))|\(Self.st(3000))|IC8")
        XCTAssertEqual(j.legs[1].ride.key, Journey(j).ridesKey)
        j.legs[1].ride.line.name = "Bus 7|A"
        XCTAssertEqual(j.legs[1].ride.key.split(separator: "|").last, "Bus7A")
        j.legs[1].ride.line.name = ""
        XCTAssertEqual(j.legs[1].ride.key.split(separator: "|").last, "IC")
        XCTAssertEqual(Journey(Fx.journey("w", [Fx.walk(.direct, dep: Fx.at(0), arr: Fx.at(9))])).ridesKey, "")
    }

    func testWhatHasChangedIsTold() {
        let gone = Kante_V1_WantedChange.with { ($0.stop, $0.dep) = ("Olten", Fx.at(125)) }
        var moved = gone, other = gone
        moved.depNow = Fx.at(127)
        (other.depNow, other.lineNow) = (other.dep, "7")
        XCTAssertNil(SharedJourney.Message.changed([]))
        XCTAssertEqual(
            SharedJourney.Message.changed([gone, moved]),
            "The 14:05 from Olten no longer runs.\nNow leaves Olten at 14:07 instead of 14:05"
        )
        XCTAssertEqual(SharedJourney.Message.changed([other]), "The 14:05 from Olten is now line 7")
    }

    func testWhatIsNoJourney() {
        XCTAssertNotNil(with(full) { $0.via = olten }.validated())
        for stay in [-60, 43_260] { XCTAssertNil(with(full) { $0.via = olten; $0.via!.stayS = stay }.validated()) }
        XCTAssertNil(with(full) { $0.via = olten; $0.via!.place.title = " " }.validated())
        XCTAssertNil(with(full) { $0.to.latitude = 95 }.validated())
        XCTAssertNil(with(full) { $0.to.longitude = .nan }.validated())
        XCTAssertNil(with(full) { $0.at = -1 }.validated())
        XCTAssertNil(with(full) { $0.rides = "1.TA.91|2026-12-02|3|5" }.validated(), "named as before December 2026")
        XCTAssertNil(with(full) { $0.at = 1_000_000_000_000 }.validated(), "a time far away")
        XCTAssertEqual(Date(timeIntervalSince1970: 1e12).kanteSeconds, .max)
        XCTAssertEqual(Date(timeIntervalSince1970: -5).kanteSeconds, 0)
        XCTAssertEqual(Date(timeIntervalSince1970: .nan).kanteSeconds, 0)
    }

    func testTheTimeItIsPlannedFor() {
        let s = with(full) { $0.at = 1_796_252_380 } // 2 December 2026, 22:59:40 UTC
        XCTAssertEqual(s.query.date?.kanteSeconds, 1_796_252_340)
        let arr = with(s) { $0.arriveBy = true }.query
        XCTAssertEqual(arr.date?.kanteSeconds, 1_796_252_400)
        XCTAssertTrue(arr.arriveBy)
    }

    func testTheSendersDistancesStayWithTheSender() {
        XCTAssertEqual(
            SharedJourney.withoutDistance("Restaurant · 620 m · Spitalgasse 4, Bern"),
            "Restaurant · Spitalgasse 4, Bern"
        )
        XCTAssertEqual(SharedJourney.withoutDistance("Train · 158.8 km"), "Train")
        XCTAssertNil(SharedJourney.withoutDistance("1.2 km"))
    }

    func testYourLocationIsNotTheReaders() {
        let you = with(full) { $0.from.title = "Your location" }, stop = JourneyEnd(
            title: "Bern",
            latitude: 46.95,
            longitude: 7.44,
            kanteID: "st:1"
        )
        XCTAssertEqual(you.namedForAll(board: stop, alight: stop), with(full) { $0.from = stop })
        XCTAssertEqual(you.namedForAll().from.title, "Shared start")
        XCTAssertEqual(with(full) { $0.to.title = "Map centre" }.namedForAll().to.title, "Shared destination")
        XCTAssertEqual(full.namedForAll(board: stop, alight: stop), full)
    }

    func testAJourneyIsKeptOnTheDeviceAsItIs() throws {
        let s = with(full) { $0.via = .chain([olten, olten]) }
        XCTAssertEqual(try JSONDecoder().decode(SharedJourney.self, from: JSONEncoder().encode(s)), s)
    }

    /// A saved journey whose ride leaves at another minute by now stays the one that was saved.
    func testASavedJourneyIsRenewed() {
        var log = SavedJourneyLog()
        add(&log, "st:ic|1")
        let was = log.list(now: t0)[0]
        log.renew(was.j, SavedJourneyDraft(journey: trip("st:ic|2"), dep: was.dep + 120, arr: was.arr + 120))
        let e = log.list(now: t0)
        XCTAssertEqual(e.map(\.id), [was.id])
        XCTAssertEqual([e[0].dep, e[0].arr], [was.dep + 120, was.arr + 120])
        XCTAssertNotNil(log.find(trip("st:ic|2"), now: t0))
    }

    // MARK: Saved journeys

    private let t0 = Date(timeIntervalSince1970: 1_797_148_800) // 13 December 2026, 08:00 UTC
    private let hour = 3600
    private var s0: Int { Int(t0.timeIntervalSince1970) }
    private let bern = JourneyEnd(title: "Bern", latitude: 46.9490, longitude: 7.4391, kanteID: "st:8507000")
    private let zurich = JourneyEnd(title: "Zürich HB", latitude: 47.3779, longitude: 8.5402, kanteID: "st:8503000")
    private func trip(_ rides: String, _ dep: Int = 3600, to: JourneyEnd? = nil) -> SharedJourney {
        SharedJourney(
            from: bern,
            to: to ?? zurich,
            arriveBy: false,
            at: s0 + dep,
            rides: rides,
            description: "\(rides) · IC 8\n…"
        )
    }
    @discardableResult private func add(
        _ log: inout SavedJourneyLog,
        _ rides: String,
        _ dep: Int = 3600,
        to: JourneyEnd? = nil
    ) -> Bool {
        log.add(trip(rides, dep, to: to), dep: s0 + dep, arr: s0 + dep + hour, now: t0)
    }

    func testSavedJourneysByDepartureAndOncePerTrip() {
        var log = SavedJourneyLog()
        let basel = JourneyEnd(title: "Basel SBB", latitude: 47.5476, longitude: 7.5895)
        XCTAssertTrue(add(&log, "st:ic|1", 3 * hour) && add(&log, "st:ic|2") && add(
            &log,
            "st:ic|3",
            2 * hour,
            to: basel
        ))
        XCTAssertEqual(log.list(now: t0).map(\.j.rides), ["st:ic|2", "st:ic|3", "st:ic|1"])
        XCTAssertFalse(add(&log, "st:ic|2"), "saved already")
        XCTAssertNil(log.find(trip("st:ic|3", 2 * hour), now: t0), "another destination")
        // the same start: near it, or the same station
        XCTAssertNotNil(log.find(
            with(trip("st:ic|2")) {
                $0.from = JourneyEnd(title: "Your location", latitude: 46.94902, longitude: 7.43912)
            },
            now: t0
        ))
        let quay = with(trip("st:ic|2")) { $0.from.latitude = 46.9485; $0.from.longitude = 7.4395 }
        XCTAssertNotNil(log.find(quay, now: t0))
        XCTAssertNil(log.find(with(quay) { $0.from.kanteID = nil }, now: t0))
        log.remove(id: log.find(trip("st:ic|1", 3 * hour), now: t0)!.id, now: t0)
        XCTAssertEqual(log.list(now: t0).count, 2)
    }

    func testRenewalCannotOverwriteAnExistingBookmark() {
        var log = SavedJourneyLog()
        XCTAssertTrue(add(&log, "st:ic|1") && add(&log, "st:ic|2"))
        let original = log.items
        XCTAssertFalse(log.renew(original[0].j, SavedJourneyDraft(
            journey: original[1].j, dep: original[1].dep, arr: original[1].arr
        )))
        XCTAssertEqual(log.items, original)
        XCTAssertNil(log.find(with(original[0].j) { $0.to.longitude += 0.01 }, now: t0))
    }

    func testRemovingATripPreservesOtherBookmarksHiddenByAClockChange() {
        var log = SavedJourneyLog()
        XCTAssertTrue(add(&log, "st:ic|1") && add(&log, "st:ic|2", 3 * hour))
        let later = t0.addingTimeInterval(Double(5 * hour))
        let visible = log.list(now: later)
        XCTAssertEqual(visible.map { $0.j.rides }, ["st:ic|2"])
        guard let selected = visible.first else { return }
        log.remove(id: selected.id, now: later)
        XCTAssertEqual(log.list(now: t0).map { $0.j.rides }, ["st:ic|1"])
    }

    func testARemovedJourneyComesBackAsItWas() {
        var log = SavedJourneyLog()
        XCTAssertTrue(add(&log, "st:ic|1") && add(&log, "st:ic|2", 2 * hour))
        let before = log.list(now: t0), first = before[0]
        XCTAssertFalse(log.restore(first, now: t0), "it is there")
        log.remove(id: first.id, now: t0)
        XCTAssertFalse(log.restore(first, now: t0.addingTimeInterval(Double(6 * hour))), "over by then")
        XCTAssertTrue(log.restore(first, now: t0))
        XCTAssertEqual(log.list(now: t0), before)
        log.remove(id: first.id, now: t0)
        XCTAssertTrue(add(&log, "st:ic|1"))
        XCTAssertFalse(log.restore(first, now: t0), "saved again meanwhile")
    }

    #if !canImport(KanteEngine)
        func testUnavailableRulesLeaveTheSavedFileUntouched() {
            var log = SavedJourneyLog()
            XCTAssertTrue(add(&log, "st:ic|1") && add(&log, "st:ic|2"))
            let entries = log.items
            Rules.$isShut.withValue(true) {
                XCTAssertTrue(log.list(now: t0).isEmpty)
                XCTAssertFalse(add(&log, "st:ic|3"))
                log.remove(id: entries[0].id, now: t0)
                XCTAssertEqual(log.items, entries)
            }
        }
    #endif

    func testAnotherViaIsAnotherJourney() {
        var log = SavedJourneyLog()
        add(&log, "st:ic|2")
        let via = { (stay: Int) in self.with(self.trip("st:ic|2")) { $0.via = self.olten; $0.via!.stayS = stay } }
        XCTAssertNil(log.find(via(300), now: t0))
        XCTAssertTrue(log.add(via(300), dep: s0 + hour, arr: s0 + 2 * hour, now: t0))
        XCTAssertNotNil(log.find(with(via(300)) { $0.via!.place.latitude += 0.001 }, now: t0), "the same station")
        XCTAssertNil(log.find(via(1800), now: t0))
        XCTAssertNil(log.find(with(via(300)) { $0.via!.place.kanteID = nil }, now: t0))
        XCTAssertNil(log.find(with(via(300)) { $0.via = .chain([$0.via!, $0.via!]) }, now: t0), "by another one too")
    }

    func testSavedJourneysGoTwoHoursAfterTheyArriveAndAtMostTwentyAreKept() {
        var log = SavedJourneyLog()
        XCTAssertFalse(add(&log, "st:ic|0", -3 * hour), "over")
        XCTAssertTrue(add(&log, "st:ic|1", -hour / 2) && add(&log, "st:ic|2", -2 * hour) && add(&log, "st:ic|3"))
        XCTAssertEqual(log.list(now: t0.addingTimeInterval(3600)).map(\.j.rides), ["st:ic|1", "st:ic|3"])
        let e = log.list(now: t0)[2]
        log.extend(id: e.id, arr: e.arr + 600, now: t0)
        XCTAssertEqual(log.list(now: t0)[2].arr, e.arr + 600)
        log.extend(id: e.id, arr: e.arr, now: t0)
        XCTAssertEqual(log.list(now: t0)[2].arr, e.arr + 600, "never shorter")
        log = SavedJourneyLog()
        for i in 0 ..< SavedJourneyLog.max { add(&log, "st:ic|\(i)", hour + i * 60) }
        XCTAssertEqual(log.list(now: t0).count, 20)
        XCTAssertFalse(add(&log, "st:ic|more"))
    }

    func testWhatCannotBeReadIsLeftOut() throws {
        var log = SavedJourneyLog()
        add(&log, "st:ic|1")
        let name = "santiago.tests.\(UUID().uuidString)", d = try XCTUnwrap(UserDefaults(suiteName: name)),
            aside = Stored.damaged(SavedJourneyLog.key)
        func read(_ data: Data?) -> SavedJourneyLog {
            d.set(data, forKey: SavedJourneyLog.key)
            return .read(d)
        }
        XCTAssertEqual(read(log.data).items, log.items)
        XCTAssertTrue(read(nil).items.isEmpty)
        let good = try XCTUnwrap(String(data: JSONEncoder().encode(log.items[0]), encoding: .utf8))
        let bad = good.replacingOccurrences(of: "\"arr\":", with: "\"arr\":-")
        XCTAssertEqual(read(Data("{\"v\":1,\"items\":[\(good),\(bad),null,7,{}]}".utf8)).items.count, 1)
        let unreadablePlan = String(good.dropLast()) + ",\"plan\":{}}"
        let recovered = read(Data("{\"v\":1,\"items\":[\(unreadablePlan)]}".utf8))
        XCTAssertEqual(recovered.items, log.items)
        XCTAssertNil(recovered.items.first?.timeline)
        XCTAssertNil(d.data(forKey: aside))
        XCTAssertTrue(read(Data("nonsense".utf8)).items.isEmpty)
        XCTAssertEqual(d.data(forKey: aside), Data("nonsense".utf8), "put aside, not written over")
        XCTAssertFalse(log.add(trip(""), dep: s0, arr: s0 + 10, now: t0), "on foot only: nothing to keep")
    }

    func testTheRowOfASavedJourney() {
        let e = SavedJourney(
            id: "a",
            j: with(trip("st:ic|1")) { $0.via = olten },
            dep: s0 + hour,
            arr: s0 + 2 * hour,
            t: 1
        )
        XCTAssertEqual(e.title, "Bern → Olten → Zürich HB")
        XCTAssertEqual(e.subtitle(now: t0), "Today · Stay 30 min · st:ic|1 · IC 8")
    }
}
