// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// The 3D stations' own ways on a trip that is followed already (`refineStep` of src/app/routing.ts), on the made-up station of `StationWayTests`.
final class LiveStationWalkTests: XCTestCase {
    private let stations = StationWalks(load: { try StationWayTests.madeUp($0) })
    private let bern = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391)
    private func south(_ m: Double) -> CLLocationCoordinate2D { .init(latitude: bern.latitude - m / 111_195, longitude: bern.longitude) }
    private let prefs: (String?) -> StationRouter.Prefs = { .init(walkKmh: 4.7, day: $0) }
    private typealias Found = (step: Int, ask: StationAsk, way: StationWay)

    /// Nine minutes on foot from 300 m south to platform 1, and a train at 12:10.
    private func traveller() -> Traveller {
        Traveller([
            Fx.walk(.access, dep: Fx.at(0), arr: Fx.at(9), metres: 340, geometry: Polyline.encode([south(300), bern]), from: south(300), to: bern),
            Fx.ride("ic", line: Fx.ic, headsign: "Zürich HB", from: Fx.call(1, "Bern", id: "st:Parentch:1:sloid:7000", label: "1", dep: Fx.at(10), pos: bern),
                    to: Fx.call(5, "Nowhere", id: "st:Parentch:1:sloid:99999", arr: Fx.at(60), pos: south(-90_000))),
        ], to: "Work")
    }
    /// What the model says for the first walk, with a street of 200 s to it.
    private func find(_ f: TripFollower) async throws -> Found {
        let ask = try XCTUnwrap(f.stationAsk(0, prefs: prefs))
        let way = await StationWay.find(ask, stations: stations) { r in
            .with { $0.durationS = 200; $0.distanceM = 260; $0.geometry = Polyline.encode([r.from.pos.coordinate, r.to.pos.coordinate]) }
        }
        return (0, ask, try XCTUnwrap(way))
    }
    /// The train leaves from another platform, as the engine tells it.
    private func move(_ m: inout Traveller, to label: String, _ p: CLLocationCoordinate2D) {
        m.live { t in (t.calls[0].quay.label, t.calls[0].quay.pos) = (label, Kante_V1_Coord(p)) }
    }

    func testAWayFoundAfterTheStartIsTheirs() async throws {
        var m = traveller()
        m.fix(south(290), Double(Fx.at(0)))
        XCTAssertEqual(m.f.track?.i, 0)
        let found = try await find(m.f), before = m.f.trip.start, version = m.f.version, seconds = Double(200 + found.way.inside.seconds)
        XCTAssertEqual(m.f.took([found], prefs: prefs, watch: &m.watch, now: m.now), [0])
        XCTAssertTrue(m.f.trip.steps[0].isStations)
        XCTAssertEqual(m.f.trip.steps[0].walkS, seconds)
        XCTAssertGreaterThan(m.f.version, version, "it is drawn anew")
        XCTAssertNotEqual(m.f.trip.start, before)
        XCTAssertEqual(m.f.trip.start, Double(Fx.at(9)) - seconds, "they have to leave by the station's way")
        XCTAssertEqual(m.watch.due(m.f.trip), [], "there is nothing to ask the engine")
        // they go on along it
        m.fix(south(280), Double(Fx.at(0)) + 10)
        XCTAssertEqual(m.f.track?.i, 0)
        XCTAssertEqual(m.f.track?.off, false)
    }

    func testAMovedPlatformHasAWayOfItsOwn() async throws {
        var m = traveller()
        m.now = Double(Fx.at(0))
        let first = try await find(m.f)
        m.f.took([first], prefs: prefs, watch: &m.watch, now: m.now)
        let old = try await find(m.f)
        move(&m, to: "3", south(11))
        XCTAssertFalse(m.f.trip.steps[0].isStations, "until it is known again")
        XCTAssertEqual(m.f.took([old], prefs: prefs, watch: &m.watch, now: m.now), [], "the way to the platform it was")
        let new = try await find(m.f)
        XCTAssertNotEqual(new.ask, old.ask)
        XCTAssertEqual(m.f.took([new], prefs: prefs, watch: &m.watch, now: m.now), [0])
        XCTAssertTrue(m.f.trip.steps[0].isStations)
        XCTAssertEqual(m.f.trip.steps[0].walkS, Double(200 + new.way.inside.seconds))
    }

    func testAWalkFromWhereTheyAreStays() async throws {
        var m = traveller()
        m.now = Double(Fx.at(0))
        let found = try await find(m.f), before = m.f
        m.f.trip.steps[0].reroute = .init(eta: Double(Fx.at(5)), sPerM: 0.8)
        XCTAssertNil(m.f.stationAsk(0, prefs: prefs))
        XCTAssertEqual(m.f.took([found], prefs: prefs, watch: &m.watch, now: m.now), [])
        XCTAssertFalse(m.f.trip.steps[0].isStations)
        // nor is an answer of the engine for the walk before
        XCTAssertFalse(m.f.isSameWalk(0, as: before))
        XCTAssertTrue(before.isSameWalk(0, as: before))
    }

    /// Where they are on the station's way moves them along it, and nothing is drawn anew; by another way they go on from where they are, with its steps, metres and time. Behind them stays
    /// where they really went (StationProgress.swift).
    func testInTheStationTheWayBeginsAtThem() async throws {
        var m = traveller()
        m.fix(south(290), Double(Fx.at(0)))
        let found = try await find(m.f)
        XCTAssertEqual(m.f.took([found], prefs: prefs, watch: &m.watch, now: m.now), [0])
        let planned = m.f.trip, from = m.f.trip.steps[0].stationFromKm, version = m.f.version, now = m.now
        XCTAssertGreaterThan(from, 0.2, "the street comes first")
        m.f.stationAlong(6, step: 0, now: now)
        XCTAssertEqual(try XCTUnwrap(m.f.track?.kmIn), from + 0.006, accuracy: 1e-6)
        XCTAssertEqual(m.f.version, version, "the same way")
        // (a fix far beside it takes them nowhere meanwhile)
        XCTAssertTrue(m.f.isStationMatched(0, now: now + 2))
        XCTAssertFalse(m.f.isStationMatched(0, now: now + 4))
        XCTAssertFalse(m.f.isStationMatched(1, now: now))

        // (as far as the way's second point they kept to it)
        let old = found.way.inside.coordinates, kept = OutsideModel.distanceM(old[0], old[1]), own = OutsideModel.distanceM(old[1], south(20))
        let walk = StationWalk(coordinates: [south(20), south(8), bern], levels: [-1, -1, 0], length: 20, seconds: 41, directions: [
            .init(kind: .walk, text: "Walk 12 m", coordinates: [south(20), south(8)]),
            .init(kind: .stairsUp, text: "Take the stairs up", coordinates: [south(8), bern], connector: "stairs", from: -1, to: 0),
        ], floors: [.init(at: south(8), from: -1, to: 0, connector: "stairs")], startsAtPlatform: false, endsAtPlatform: true)
        m.f.stationWay(.init(walk: walk, past: .init(coordinates: [old[1], south(20)], levels: [0, -1]), joined: kept), step: 0, now: now)
        m.watch.took(0, in: m.f.trip)
        let st = m.f.trip.steps[0], t = try XCTUnwrap(m.f.track)
        XCTAssertGreaterThan(m.f.version, version)
        XCTAssertTrue(st.isStations)
        XCTAssertEqual(try XCTUnwrap(st.reroute?.eta), now + 41, accuracy: 0.5)
        XCTAssertEqual(st.stationFromKm, 0)
        XCTAssertLessThan(OutsideModel.distanceM(try XCTUnwrap(st.lines.first?.first), south(20)), 0.2, "it begins at them")
        XCTAssertEqual(st.walks.first?.steps.map(\.text).filter { $0.contains("stairs") }, ["Take the stairs up"])
        // behind them: the street, the old way as far as they kept to it, and then their own, with its levels
        let behind = try XCTUnwrap(m.f.walked[0]), km = behind.reduce(0) { $0 + $1.lengthKm }
        XCTAssertEqual(behind.last?.levels, [0, -1])
        XCTAssertEqual(km, from + (kept + own) / 1000, accuracy: 0.002)
        XCTAssertEqual(try XCTUnwrap(st.walkS), (km * 1000 / 1.3) + 41, accuracy: 3, "all of it, as after any other way")
        XCTAssertEqual(t.kmIn, km, accuracy: 1e-6, "they stand where the new way begins")
        XCTAssertEqual(m.f.mapWays(planned: planned).values.first.map { Array($0.pastLevels.suffix(2)) }, [0, -1])
        // and on along that one
        m.f.stationAlong(10, step: 0, now: now + 8)
        XCTAssertEqual(try XCTUnwrap(m.f.track?.kmIn), km + 0.010, accuracy: 1e-6)
        XCTAssertLessThan(try XCTUnwrap(m.f.trip.steps[0].reroute?.eta), now + 41, "they were quicker")
        XCTAssertEqual(m.watch.due(m.f.trip), [], "there is nothing to ask the engine")
    }
}
