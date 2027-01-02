// LOGIC_TEST
import CoreLocation
import SwiftProtobuf
import XCTest
@testable import Santiago

/// A journey's walks through a station with a 3D model: the model's way inside, the engine's street up to it (`routeStationWalk` and
/// `timeWalk` of apps/web/src/app/routing.ts).
final class StationWayTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    /// The made-up station as Bern: its square is 34 m south of the middle, platform 1 up some stairs.
    nonisolated static func madeUp(_ key: String) throws -> Station3D.Model {
        try RulesDoor.open()
        return try StationScriptPayload.decode(
            Station3D.Model.self,
            from: Data(Station3DFixture.script.replacingOccurrences(of: "0000001", with: "8507000").utf8)
        )
    }
    private let stations = StationWalks(load: { try StationWayTests.madeUp($0) })
    private let bern = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391)
    private func south(_ m: Double) -> CLLocationCoordinate2D {
        .init(
            latitude: bern.latitude - m / 111_195,
            longitude: bern.longitude
        )
    }
    private var options: Kante_V1_PlanOptions { .with { $0.walkSpeed = 1.3 } }

    /// Ten minutes on foot to Bern platform 1, from 300 m south, and a train at 12:10.
    private func timeline(platform: String = "1") -> JourneyTimeline {
        JourneyTimeline(Journey(Fx.journey("a", [
            Fx.walk(
                .access,
                dep: Fx.at(0),
                arr: Fx.at(9),
                metres: 340,
                geometry: Polyline.encode([south(300), bern]),
                from: south(300),
                to: bern
            ),
            Fx.ride(
                "ic",
                line: Fx.ic,
                headsign: "Zürich HB",
                from: Fx.call(1, "Bern", id: "st:Parentch:1:sloid:7000", label: platform, dep: Fx.at(10), pos: bern),
                to: Fx.call(5, "Nowhere", id: "st:Parentch:1:sloid:99999", arr: Fx.at(60), pos: south(-90_000))
            ),
        ])), destination: "Work")
    }
    private func ask(_ t: JourneyTimeline) throws -> StationAsk {
        try XCTUnwrap(JourneyStations(t).ask(forStep: 0, options: options) { .init(walkKmh: 4.7, day: $0) })
    }
    private actor Street {
        var asked: [Kante_V1_WalkRequest] = []
        func walk(_ r: Kante_V1_WalkRequest, approximate: Bool) -> Kante_V1_Walk {
            asked.append(r)
            return .with { $0.durationS = 200; $0.distanceM = 260; $0.stairsUp = 4; $0.approximate = approximate
                $0.geometry = Polyline.encode([r.from.pos.coordinate, r.to.pos.coordinate])
                $0.steps = [
                    .with { $0.kind = .depart; $0.text = "Walk 260 m"; $0.to = 1 },
                    .with { $0.kind = .arrive; $0.from = 1; $0.to = 1 }
                ]
            }
        }
    }
    private func way(_ t: JourneyTimeline, approximate: Bool = false,
                     _ street: Street = Street()) async throws -> StationWay?
    {
        await StationWay.find(try ask(t), stations: stations) { await street.walk($0, approximate: approximate) }
    }

    /// The made-up Bern is the test station with another number: the one that was opened first is not taken for it.
    func testAStationIsNotTakenForAnotherOfItsSize() async throws {
        let script = Data(Station3DFixture.script.utf8)
        let other = try StationScriptPayload.decode(Station3D.Model.self, from: script)
        XCTAssertTrue(StationRouter.prepare(other).model.stops.contains { $0.uic == "0000001" })
        let made = StationRouter.prepare(try Self.madeUp("bern"))
        XCTAssertFalse(made.model.stops.contains { $0.uic == "0000001" })
        let found = try await way(timeline())
        XCTAssertNotNil(found)
    }

    func testTheStreetToTheStationAndTheWayInside() async throws {
        let t = timeline(), street = Street(), found = try await way(t, street), way = try XCTUnwrap(found)
        let asked = await street.asked
        XCTAssertEqual(asked.count, 1, "the platform is the model's")
        XCTAssertTrue(asked[0].to.exact)
        XCTAssertFalse(asked[0].to.hasQuay)
        XCTAssertLessThan(GuidanceMath.distance(asked[0].from.pos.coordinate, south(300)), 0.1)
        XCTAssertNil(way.after)

        let old = try XCTUnwrap(t.steps[0].walks.last), w = way.walk(for: old), parts = try XCTUnwrap(WalkParts(w))
        XCTAssertEqual(Int(w.durationS), 200 + way.inside.seconds)
        XCTAssertEqual(
            [w.arr, w.dep],
            [old.arr, old.arr - UInt32(w.durationS)],
            "there in time, so off later or earlier"
        )
        XCTAssertEqual(w.levels.count, parts.coordinates.count)
        XCTAssertEqual(parts.floors.map(\.to), way.inside.floors.map(\.to))
        XCTAssertFalse(parts.floors.isEmpty)
        XCTAssertEqual(parts.directions.map(\.text), ["Walk 260 m"] + way.inside.directions.map(\.text))
        for (a, b) in zip(parts.directions.dropFirst(), way.inside.directions) {
            XCTAssertEqual(a.coordinates.count, b.coordinates.count, b.text)
            if let x = a.coordinates.first, let y = b.coordinates.first { XCTAssertLessThan(
                GuidanceMath.distance(x, y),
                0.1,
                b.text
            ) }
        }
        XCTAssertFalse(parts.isUnchecked)
        XCTAssertFalse(w.stepFree)
    }

    /// The street's part of the way has the engine's words, which are English: what is said to somebody on it is in the app's language.
    func testAChangeOfFloorOnTheStreetIsSaidInTheAppsLanguage() async throws {
        let before = AppText.shared.table
        defer { AppText.shared.table = before }
        // (without that language's strings, a sentence that was put together anew is known by its comma)
        AppText.shared.table = .init(language: try XCTUnwrap(AppLanguage.of("de")), bundle: .main)
        var t = timeline()
        let found = await StationWay.find(try ask(t), stations: stations) { r in
            .with {
                $0.durationS = 200; $0.distanceM = 260
                let a = r.from.pos.coordinate, b = r.to.pos.coordinate
                let mid = CLLocationCoordinate2D(
                    latitude: (a.latitude + b.latitude) / 2,
                    longitude: (a.longitude + b.longitude) / 2
                )
                $0.geometry = Polyline.encode([a, mid, b])
                $0.steps = [
                    .with { $0.kind = .depart; $0.text = "Walk 130 m"; $0.to = 1 },
                    .with { $0.kind = .lift; $0.text = "Take the lift up to Bahnhofplatz"; $0.from = 1; $0.to = 2
                        $0.level = -1; $0.toLevel = 0
                    },
                    .with { $0.kind = .arrive; $0.from = 2; $0.to = 2 },
                ]
            }
        }
        t.take(try XCTUnwrap(found), for: 0)
        t.lay(now: 0)
        let now = t.start
        var f = TripFollower(t, options: .init(walkKmh: 4.7))
        f.tell(fixes: [LiveFix(coordinate: south(300), accuracy: 5, time: now * 1000)], now: now)
        XCTAssertEqual(f.guidance(now: now)?.cue, "Take the lift up, to Bahnhofplatz")
    }

    func testTheJourneyTakesIt() async throws {
        var t = timeline()
        let found = try await way(t), way = try XCTUnwrap(found), before = t
        t.take(way, for: 0)
        // (the engine was asked meanwhile)
        t.answer(0, .with { ($0.durationS, $0.distanceM) = (240, 320) }, asked: before)
        t.lay(now: Double(Fx.noon))
        let seconds = Double(200 + way.inside.seconds)
        XCTAssertTrue(t.steps[0].isStations)
        XCTAssertEqual(t.steps[0].walkS, seconds)
        XCTAssertEqual(t.steps[0].t1, Double(Fx.at(9)))
        XCTAssertEqual(t.start, Double(Fx.at(9)) - seconds, "the list says when to leave by it")
        XCTAssertEqual(
            KeptJourney(t)?.timeline(to: "Work")?.steps[0].walkS,
            seconds,
            "so does one that was kept and is opened again"
        )
        XCTAssertGreaterThan(
            Polyline.decode(try XCTUnwrap(t.journey.parts[0].walk).geometry).count,
            3,
            "the map draws it"
        )
        XCTAssertNil(try XCTUnwrap(JourneyStations(t).ask(forStep: 0, options: options) { .init(day: $0) }).whole.limitS
            .nonZero)
    }

    /// From the middle of Bern's tracks, as recorded on 26 December 2026 (`Fixtures/station-starts.json`: the journey, the engine's street to the point where the web app
    /// enters the station, and the web app's walk). The walk's line begins 30 cm beside the traveller; entered from there, the engine led to the floor below the
    /// platform: the stairs were missing, and a minute.
    func testTheStationIsEnteredFromWhereTheyAre() async throws {
        struct Recorded: Decodable {
            struct Street: Decodable { var to: [Int32], walk: String }
            struct Web: Decodable { var seconds: Int, metres: Int, stairsUp: UInt32 }
            var journey: String, street: Street, web: Web
        }
        func decoded<M: Message>(_ s: String) throws
            -> M
        {
            try M(serializedBytes: try XCTUnwrap(Data(base64Encoded: s)))
        }
        let model: Station3D.Model = try StationScriptPayload.decode(
            Station3D.Model.self,
            from: RepoFiles.data("data/stations3d/bern.js")
        )
        let all: [String: Recorded] = try RepoFiles.json("apps/ios/SantiagoTests/Fixtures/station-starts.json"),
            bern = StationWalks(load: { _ in model })
        for (name, r) in all {
            let t = JourneyTimeline(Journey(try decoded(r.journey)), destination: "There"),
                street: Kante_V1_Walk = try decoded(r.street.walk)
            let asks = try [false, true].map { try XCTUnwrap(JourneyStations(t, startIsChosen: $0).ask(
                forStep: 0,
                options: options
            ) { .init(walkKmh: 4.7, day: $0) }) }
            let found = await StationWay.find(asks[0], stations: bern) { q in
                XCTAssertTrue(q.to.exact, name)
                XCTAssertEqual(
                    [q.to.pos.latE7, q.to.pos.lonE7],
                    r.street.to,
                    "\(name): where the web app enters the station"
                )
                return street
            }
            let old = try XCTUnwrap(t.steps[0].walks.last), walk = try XCTUnwrap(found, name).walk(for: old)
            XCTAssertEqual(walk.stairsUp, r.web.stairsUp, name)
            if name == "tram" {
                XCTAssertEqual(Int(walk.durationS), r.web.seconds)
                XCTAssertEqual(Int(walk.distanceM), r.web.metres)
            } else {
                // (the web app's walk ends where it comes to the platform; here it goes on to where the train stands, as the engine's does)
                XCTAssertEqual(Double(walk.durationS), Double(old.durationS), accuracy: 15)
                XCTAssertEqual(Double(walk.distanceM), Double(old.distanceM), accuracy: 15)
            }
            // a start that was chosen is where the walk's line begins, there too
            XCTAssertEqual(asks[0].from.coordinate?.latitude ?? 0, 46.949, accuracy: 1e-9)
            XCTAssertTrue(try XCTUnwrap(asks[1].from.coordinate)
                .isSame(as: try XCTUnwrap(t.steps[0].lines.first?.first)))
        }
    }

    /// The engine's walk ends at one end of the stop, the ride begins at the other: the street part leads to the ride, and not past it and back.
    func testTheStreetEndsWhereTheRideBegins() async throws {
        let t = timeline(platform: "9"), street = Street()
        var q = try ask(t)
        q.whole.to = .with { $0.pos = Kante_V1_Coord(south(90)); $0.quay = "other" }
        let found = await StationWay.find(q, stations: stations) { await street.walk($0, approximate: false) }
        XCTAssertNotNil(found)
        XCTAssertLessThan(GuidanceMath.distance(q.goal.pos.coordinate, try XCTUnwrap(q.to.coordinate)), 0.1)
        XCTAssertFalse(q.goal.hasQuay)
        let asked = await street.asked
        XCTAssertFalse(asked.contains { GuidanceMath.distance($0.to.pos.coordinate, south(90)) < 1 })
        // (one and the same place: the engine's own, with its platform)
        q.whole.to = .with { $0.pos = Kante_V1_Coord(q.to.coordinate!); $0.quay = "own" }
        XCTAssertEqual(q.goal.quay, "own")
        // (a door, a place on the map: where the engine says)
        q.toPlace = true
        q.whole.to = .with { $0.pos = Kante_V1_Coord(south(90)) }
        XCTAssertEqual(q.goal, q.whole.to)
    }

    /// With no answer for the street the engine's own walk is the better one; a street without a way is a guess, the station is not.
    func testTheStreet() async throws {
        let t = timeline(),
            none = await StationWay.find(try ask(t), stations: stations) { _ in throw KanteError(reason: .down) }
        XCTAssertNil(none)
        let found = try await way(t, approximate: true),
            parts = try XCTUnwrap(WalkParts(try XCTUnwrap(found).walk(for: t.steps[0].walks[0])))
        XCTAssertEqual(parts.approxTo, 1)
        XCTAssertFalse(parts.approximate)
        XCTAssertFalse(parts.floors.isEmpty)
    }

    /// The timetable can have two platforms at one spot: they are two questions. One the model does not have is where the timetable has it.
    func testAnotherPlatformIsAnotherWay() async throws {
        let one = timeline(), three = timeline(platform: "3")
        XCTAssertNotEqual(try ask(one), try ask(three))
        let a = try await way(one), b = try await way(three)
        XCTAssertGreaterThan(
            GuidanceMath.distance(try XCTUnwrap(a?.inside.coordinates.last), try XCTUnwrap(b?.inside.coordinates.last)),
            10
        )
        let found = try await way(timeline(platform: "9")), nine = try XCTUnwrap(found)
        XCTAssertFalse(nine.inside.endsAtPlatform)
        let end = try XCTUnwrap(Polyline.decode(nine.walk(for: one.steps[0].walks[0]).geometry).last)
        XCTAssertLessThan(GuidanceMath.distance(end, bern), 3)
    }

    /// In another language the directions are asked for again.
    func testItsWordsBelongToTheQuestion() throws {
        let now = try ask(timeline())
        var other = now
        other.words = "/fr.lproj"
        XCTAssertEqual(now, try ask(timeline()))
        XCTAssertNotEqual(now, other)
    }

    func testAStationWithoutAModel() async throws {
        let t = timeline(), off = StationWalks(load: { _ in throw KanteError(reason: .down) })
        let none = await StationWay.find(try ask(t), stations: off) { _ in .init() }
        XCTAssertNil(none)
        XCTAssertNil(JourneyStations(t).ask(forStep: 1, options: options) { .init(day: $0) }, "a ride")
    }
}

private extension Float { var nonZero: Float? { self == 0 ? nil : self } }
