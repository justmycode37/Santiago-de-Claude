// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Changes of real journeys (the engine's answers for 25 and 28 December 2026, `Fixtures/change-walks.json`) in the real stations: as long as it is not known where the traveller
/// is, the journey is one line (the engine adds the last steps to the track, up to 9 m). In Lucerne the walk was the 30 m between the nearest ends of the two platforms, 200 m from where the trains' lines ended.
final class ChangeWalkTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private struct Change { var name: String, station: String, from: String, to: String, model: String }
    private static let changes = [
        Change(name: "Luzern 5 6", station: "Luzern", from: "5", to: "6", model: "luzern"), Change(
            name: "Bern 5 8",
            station: "Bern",
            from: "5",
            to: "8",
            model: "bern"
        ),
        Change(name: "Zürich HB 33 7", station: "Zürich HB", from: "33", to: "7", model: "zurich"), Change(
            name: "Basel SBB 20 5",
            station: "Basel SBB",
            from: "20",
            to: "5",
            model: "basel"
        ),
    ]
    nonisolated private static func model(_ key: String) throws -> Station3D.Model {
        try StationScriptPayload.decode(Station3D.Model.self, from: RepoFiles.data("data/stations3d/\(key).js"))
    }
    private func timeline(_ c: Change) throws -> (t: JourneyTimeline, step: Int) {
        let all: [String: String] = try RepoFiles.json("apps/ios/SantiagoTests/Fixtures/change-walks.json")
        let j = try Kante_V1_Journey(serializedBytes: try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(all[c.name]))))
        let t = JourneyTimeline(Journey(j), destination: "There")
        let i = try XCTUnwrap(
            t.steps
                .firstIndex { s in
                    s.kind == .change && s.from
                        .map { t.rides[$0].to.stopName == c.station && t.rides[$0].to.quay.label == c.from } ?? false
                },
            c.name
        )
        XCTAssertEqual(t.rides[try XCTUnwrap(t.steps[i].next)].from.quay.label, c.to, c.name)
        return (t, i)
    }
    private func ask(_ t: JourneyTimeline, _ i: Int) throws -> StationAsk {
        try XCTUnwrap(JourneyStations(t).ask(forStep: i, options: .with { $0.walkSpeed = 1.3 }) { .init(
            walkKmh: 4.7,
            day: $0
        ) })
    }
    private func inside(_ t: JourneyTimeline, _ i: Int, _ c: Change) async throws -> StationWay {
        let model = try Self.model(c.model), ask = try ask(t, i)
        let way = await StationWay
            .find(ask, stations: StationWalks(load: { _ in model })) { _ in throw KanteError(reason: .down) }
        return try XCTUnwrap(way, c.name)
    }

    func testTheWalkGoesFromTrainToTrain() async throws {
        for c in Self.changes {
            let (t, i) = try timeline(c), way = try await inside(t, i, c), line = way.inside.coordinates,
                st = t.steps[i], engine = try XCTUnwrap(st.walks.last)
            // (a platform's edge is a few metres from where the timetable has it)
            XCTAssertLessThan(
                GuidanceMath.distance(try XCTUnwrap(line.first), try XCTUnwrap(st.off)),
                4,
                "\(c.name): where the first train stands"
            )
            XCTAssertLessThan(
                GuidanceMath.distance(try XCTUnwrap(line.last), try XCTUnwrap(st.on)),
                4,
                "\(c.name): where the next train stands"
            )
            // the metres are those of the line, and the time fits what the journey was planned with
            let metres = zip(line, line.dropFirst()).reduce(0) { $0 + GuidanceMath.distance($1.0, $1.1) }
            XCTAssertEqual(Double(way.walk(for: engine).distanceM), metres, accuracy: metres * 0.15 + 8, c.name)
            XCTAssertEqual(Double(way.inside.seconds), Double(engine.durationS), accuracy: 45, c.name)
        }
    }

    /// As the map draws it, with the trains on the tracks of their platforms: planned with the station's way, and followed before its model was there.
    func testTheJourneyIsOneLineOnTheMap() async throws {
        let net =
            TrackNet(try XCTUnwrap(RailTracks(try RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/rails.bin"))))
        for c in Self.changes { for isLater in [false, true] {
            var (t, i) = try timeline(c), rerouted: [Int: JourneyMapParts.Moved] = [:], fromTraveller = Set<Int>()
            let way = try await inside(t, i, c)
            if isLater {
                let prefs = { (day: String?) in StationRouter.Prefs(walkKmh: 4.7, day: day) }
                var f = TripFollower(t, options: .init(plan: .with { $0.walkSpeed = 1.3 })), watch = WalkWatch(t)
                let ask = try XCTUnwrap(f.stationAsk(i, prefs: prefs))
                XCTAssertEqual(f.took([(i, ask, way)], prefs: prefs, watch: &watch, now: t.start), [i], c.name)
                (rerouted, fromTraveller) = (f.mapWays(planned: t), f.mapFromTraveller)
                XCTAssertEqual(rerouted.count, 1, c.name)
                t = f.trip
            } else { t.takeStationWay(way, for: i, speed: 1.3) }
            let p = try XCTUnwrap(JourneyStations.part(ofStep: i, in: t)),
                before = try XCTUnwrap(t.journey.parts[p - 1].ride), after = try XCTUnwrap(t.journey.parts[p + 1].ride)
            var drawing = JourneyMapDrawing()
            drawing.show(t.journey, rerouted: rerouted, fromTraveller: fromTraveller)
            let rides = drawing.takeNew(),
                ways = [p - 1: before, p + 1: after]
                .compactMapValues { r in JourneyGeometry.rideStops(r).flatMap { net.lay(
                    JourneyGeometry.ridePath(r),
                    stops: $0
                ) } }
            _ = drawing.lay(ways, of: rides)
            let lines = try XCTUnwrap(drawing.parts).lines, walk = lines.filter { $0.step == p }
            var ends = walk.compactMap { l in l.coordinates.first.flatMap { a in l.coordinates.last.map { (a, $0) } } }
            // from the end of the first train's line to the beginning of the next one's, piece by piece
            var at = try XCTUnwrap(lines.first { $0.step == p - 1 }?.coordinates.last)
            let goal = try XCTUnwrap(lines.first { $0.step == p + 1 }?.coordinates.first)
            while let k = ends
                .firstIndex(where: { GuidanceMath.distance($0.0, at) < 9 }) { at = ends.remove(at: k).1 }
            XCTAssertTrue(ends.isEmpty, "\(c.name), later: \(isLater): \(ends.count) pieces lie somewhere else")
            XCTAssertLessThan(
                GuidanceMath.distance(at, goal),
                9,
                "\(c.name), later: \(isLater): there is a gap before the next train"
            )
        } }
    }

    /// Of a platform it may be known only where its station is: that is no place on it.
    func testTheStationsOwnPositionIsNoSpotOnAPlatform() throws {
        for precision in [Kante_V1_QuayPrecision.edgeAtStation, .station, .unspecified] {
            let (t, i) = try timeline(Self.changes[0]),
                next = try XCTUnwrap(t.steps[i].next.flatMap { t.rides[$0].legs.first })
            var j = t.journey.api
            let leg = try XCTUnwrap(j.legs
                .firstIndex { $0.ride.tripID == next.tripID && $0.ride.from.quay == next.from.quay })
            j.legs[leg].ride.from.quay.precision = precision
            let moved = JourneyTimeline(Journey(j), destination: "There"), ask = try ask(moved, i)
            XCTAssertTrue(ask.from.isSpot)
            XCTAssertFalse(ask.to.isSpot, "\(precision)")
            // (with that alone the platform's name is not taken for one either)
            XCTAssertEqual(ask.to.ref, precision == .edgeAtStation ? "6" : nil)
        }
    }

    /// The 3D view has the walk's ends of the journey, and which coach is best is asked for the platform as a whole, as before.
    func testTheStationViewHasTheSameWay() throws {
        for c in Self.changes {
            let (t, i) = try timeline(c), r = try XCTUnwrap(JourneyStations(t).request(forStep: i)), ask = try ask(t, i)
            XCTAssertEqual([r.from, r.to], [ask.from, ask.to], c.name)
            XCTAssertTrue(ask.from.isSpot && ask.to.isSpot, c.name)
            XCTAssertEqual(r.board?.board.walk?.isSpot, false, c.name)
            XCTAssertEqual(r.alight?.alight.walk?.isSpot, false, c.name)
        }
    }

    /// Without the order of the coaches the nearest door is looked for where the walk comes to the platform, not round the spot where the train's middle is: that is
    /// further along, and who boards there has walked past doors. In Bern it was 122 s to that door instead of 49 s.
    func testTheNearestDoorIsWhereTheyComeToThePlatform() async throws {
        let prefs = StationRouter.Prefs(walkKmh: 4.7, day: "2026-12-28")
        for (c, metres) in zip(Self.changes, [25.0, 120, 10, 90]) {
            let (t, i) = try timeline(c), r = try XCTUnwrap(JourneyStations(t).request(forStep: i)),
                model = try Self.model(c.model)
            let end = try XCTUnwrap(r.platformEnd(in: model, prefs: prefs), c.name),
                spot = model.toLocal(try XCTUnwrap(r.to?.coordinate))
            XCTAssertGreaterThan(hypot(end.x - spot.x, end.y - spot.y), metres, c.name)
            // (Basel's model has no sectors there: no door is guessed)
            if c.model == "basel" { continue }
            var train = try XCTUnwrap(r.board)
            (train.board.walk, train.board.via, train.chain) = (r.from, nil, [])
            let planner = CoachPlanner(formation: { _ in .init(formation: nil) }, loadModel: { _ in model })
            func seconds(_ at: Station3D.XY) async -> Int? {
                await planner.nearestDoor(
                    train,
                    .init(travelClass: 2, prefs: prefs),
                    sectors: [],
                    around: at
                )?.board?.seconds
            }
            let near = await seconds(end), far = await seconds(spot)
            XCTAssertLessThan(try XCTUnwrap(near, c.name), try XCTUnwrap(far, c.name), c.name)
        }
    }

    /// Where the walk comes to the platform is worked out once, also where there is no way there; for another way of walking it is another question.
    func testWhereTheWalkEndsIsLookedForOnce() async {
        actor Looks { var count = 0; func look() -> Station3D.XY? {
            count += 1; return nil
        } }
        let looks = Looks(), ends = PlatformEnds()
        for _ in 1 ... 3 {
            let end = await ends.end(.init(walkKmh: 4.7)) { await looks.look() }
            XCTAssertNil(end)
        }
        var count = await looks.count
        XCTAssertEqual(count, 1)
        _ = await ends.end(.init(stepFree: true, walkKmh: 4.7)) { await looks.look() }
        count = await looks.count
        XCTAssertEqual(count, 2)
    }

    /// Of a platform whose sectors are known the train's place in them counts, and the way still says which they are.
    func testASpotKeepsItsSectors() throws {
        let bern = try Self.model("bern"),
            five = try XCTUnwrap(try timeline(Self.changes[1])).t.steps.compactMap(\.arrAt)
            .first { $0.edge?.ref == "5" }
        var to = Station3DPoint.platform(uic: "8507000", ref: "5A-C", at: try XCTUnwrap(five).coordinate)
        let from = Station3DPoint.platform(uic: "8507000", ref: "8")
        let whole = try XCTUnwrap(StationRouter.route(bern, from: from.endpoint(in: bern), to: to.endpoint(in: bern)))
        to.isSpot = true
        let spot = try XCTUnwrap(StationRouter.route(bern, from: from.endpoint(in: bern), to: to.endpoint(in: bern)))
        XCTAssertTrue(spot.toAt)
        XCTAssertEqual(spot.toSectors, whole.toSectors)
        XCTAssertEqual(spot.toSectors, ["A", "B", "C"])
    }
}
