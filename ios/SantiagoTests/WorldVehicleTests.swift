// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

struct WorldVehicleTests {
    private func one(_ id: String, _ lat: Double, alpha: Double = 1) -> VehicleMoves.Posed {
        var v = WorldVehicle(id: id, place: CLLocationCoordinate2D(latitude: lat, longitude: 7))
        v.cars = [.init(rear: CLLocationCoordinate2D(latitude: lat - 0.001, longitude: 7), front: CLLocationCoordinate2D(latitude: lat + 0.001, longitude: 7))]
        (v.alpha, v.speed) = (alpha, 10)
        return VehicleMoves.Posed(v: v, ups: [SIMD2(500, 502)], up: 501)
    }

    @Test func nothingJumpsWhetherAMomentComesEarlyOrLate() throws {
        var m = VehicleMoves()
        m.next([one("a", 46)], at: 10, now: 10)
        #expect(m.share(10) == 1)
        #expect(m.spot(of: "a", at: 10)?.place.latitude == 46)
        m.next([one("a", 46.01)], at: 10.5, now: 10)
        #expect(abs(m.spot(of: "a", at: 10.25)!.place.latitude - 46.005) < 1e-9)
        // the next one, early: from where it is
        let before = try #require(m.spot(of: "a", at: 10.4)?.place)
        m.next([one("a", 46.02)], at: 11, now: 10.4)
        #expect(abs(m.spot(of: "a", at: 10.4)!.place.latitude - before.latitude) < 1e-9)
        #expect(abs(m.spot(of: "a", at: 11)!.place.latitude - 46.02) < 1e-9)
        // late: a little further straight ahead, then it waits
        let late = m.spot(of: "a", at: 11.1)!.place.latitude
        #expect(late > 46.02 && m.spot(of: "a", at: 30)!.place.latitude < 46.025)
        m.next([one("a", 46.03)], at: 11.6, now: 11.1)
        #expect(abs(m.spot(of: "a", at: 11.1)!.place.latitude - late) < 1e-9)
    }

    @Test func theyComeAndGoSoftly() throws {
        var m = VehicleMoves()
        let f = LocalFrame(CLLocationCoordinate2D(latitude: 46, longitude: 7))
        m.next([one("a", 46)], at: 1, now: 1)
        #expect(m.cars(round: f, height: 500, dark: false).solid == 1)
        m.next([one("b", 46.1)], at: 1.5, now: 1)
        var cars = m.cars(round: f, height: 500, dark: false)
        #expect(cars.all.count == 2 && cars.solid == 0)
        // a goes, b comes
        #expect(cars.all.map(\.colour.w) == [1, 0] && cars.all.map(\.more.x) == [0, 1])
        #expect(m.spot(of: "a", at: 1.2)?.place == nil && m.isMoving)
        m.next([one("b", 46.1)], at: 2, now: 1.5)
        cars = m.cars(round: f, height: 500, dark: false)
        #expect(cars.all.count == 1 && cars.solid == 1 && !m.isMoving)
        #expect(cars.all[0].ups == SIMD4(0, 2, 0, 2))
        // after a pause it is simply there
        m.next([one("c", 46.2)], at: 60, now: 59.5)
        #expect(m.from == nil && m.cars(round: f, height: 500, dark: false).solid == 1)
    }

    /// The chosen one is there twice: as it is, and for where a house hides it.
    @Test func theChosenOneIsSeenThroughHouses() {
        var m = VehicleMoves(), chosen = one("b", 46.1)
        chosen.v.isChosen = true
        m.next([one("a", 46), chosen], at: 1, now: 1)
        let cars = m.cars(round: LocalFrame(CLLocationCoordinate2D(latitude: 46, longitude: 7)), height: 500, dark: false)
        #expect(cars.all.count == 3 && cars.solid == 2 && cars.hidden == 1)
        #expect(cars.all.map { $0.more.w > 0 } == [false, false, true] && cars.all[2].rear == cars.all[1].rear)
    }

    @Test func aRailwayGoesOverADipAndNotOverAnEdge() {
        #expect(VehicleMoves.eased([500, 500, 500], along: [0, 25, 50], steepest: 0.04) == [500, 500, 500])
        #expect(VehicleMoves.eased([500, 490, 500], along: [0, 25, 50], steepest: 0.04) == [500, 499, 500])
        #expect(VehicleMoves.eased([510, 500, 500], along: [0, 25, 50], steepest: 0.04) == [510, 509, 508])
        #expect(VehicleMoves.eased([500], along: [0], steepest: 0) == [500])
    }

    @Test func noTwoWordsLieOverEachOther() {
        func label(_ id: String, _ x: Double, _ y: Double, first: Bool = false, over: String = "") -> VehicleWords.Label { .init(id: id, box: CGRect(x: x, y: y, width: 30, height: 18), isFirst: first, over: over) }
        let badges = [label("a", 0, 0), label("b", 20, 8), label("c", 100, 0)], signs = [label("sign a", 0, -20, over: "a"), label("sign c", 100, -20, over: "c")]
        #expect(VehicleWords.free(badges, signs, shown: [], allBadges: false) == ["b", "c", "sign c"], "the nearer one, and no sign without its badge")
        #expect(VehicleWords.free(badges, signs, shown: ["a"], allBadges: false).contains("a"), "what is seen stays")
        #expect(VehicleWords.free([label("a", 0, 0, first: true)] + badges.dropFirst(), signs, shown: ["b"], allBadges: false) == ["a", "sign a", "c", "sign c"], "the chosen one is seen")
        let own = [CGRect(x: 10, y: 5, width: 14, height: 10)]
        #expect(VehicleWords.free(badges, signs, shown: ["a", "b"], allBadges: false, taken: own) == ["c", "sign c"], "the map's own signs go first")
        #expect(VehicleWords.free([label("a", 0, 0, first: true)], [], shown: [], allBadges: false, taken: own) == ["a"], "but for the chosen one")
        #expect(VehicleWords.free(badges, signs, shown: [], allBadges: true) == ["a", "b", "c", "sign a", "sign c"])
        // (one that comes needs more room than one that is there)
        let close = [label("a", 0, 0), label("b", 34, 0)]
        #expect(VehicleWords.free(close, [], shown: ["a"], allBadges: false) == ["a"])
        #expect(VehicleWords.free(close, [], shown: ["a", "b"], allBadges: false) == ["a", "b"])
    }

    @Test func aSlowMapNeedsFewPictures() {
        #expect(VehicleMoves.pause(pace: 0) == nil)
        #expect(VehicleMoves.pause(pace: 1) == 0.25)
        #expect(VehicleMoves.pause(pace: 10) == 0.06)
        #expect(VehicleMoves.pause(pace: 1000) == 1.0 / 30)
    }

    /// On the flat map only the vehicles are drawn, and the world asks for pictures at their pace.
    @MainActor @Test func theyAreDrawnOnTheFlatMap() async throws {
        let feed = TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "world-vehicles-test")), part = VehiclePart(), town = TownVehicles(TownVehicles.bern)
        guard let p = await WorldPicture(feed: feed, { $0.add(part) }) else { return }
        #expect(p.renderer.troubles == [])
        let c = p.camera(46.94795, 7.4418, 17, 0)
        await p.draw(c)
        #expect(p.colour(CGPoint(x: 201, y: 437)) == SIMD3(1, 0, 1), "nobody knows any vehicles")
        town.start = 1e12
        part.source = town
        for _ in 0..<100 where part.place(of: "t9") == nil { await p.draw(c); try await Task.sleep(for: .milliseconds(10)) }
        var asks = 0
        p.renderer.wantsFrame = { asks += 1 }
        try await Task.sleep(for: .milliseconds(600))
        #expect((await p.draw(c)).error == nil)
        let seen = p.colour(CGPoint(x: 201 - 18, y: 437))
        #expect(seen.x < 0.7 && seen.y < 0.6 && seen.z > 0.5 && seen.z < 0.8, "the tram's colour: \(seen)")
        try badge(p, part)
        // they all stand: hardly any picture is asked for
        asks = 0
        try await Task.sleep(for: .milliseconds(400))
        #expect(asks <= 2)
        town.isOn = false
        await p.draw(c)
        #expect(p.colour(CGPoint(x: 201 - 18, y: 437)) == SIMD3(1, 0, 1))
    }

    /// A badge is where `labels` says: the map keeps its names away from there.
    @MainActor private func badge(_ p: WorldPicture, _ part: VehiclePart) throws {
        let purple = try #require(part.labels.first { p.colour(CGPoint(x: $0.minX + 3.5, y: $0.midY)).z > 0.5 && p.colour(CGPoint(x: $0.minX + 3.5, y: $0.midY)).y < 0.4 }, "\(part.labels)")
        // (its white edge, a point inside the box, softened where it lies between pixels: the badge is 0.29 there)
        for q in [CGPoint(x: purple.midX, y: purple.minY + 1), CGPoint(x: purple.midX, y: purple.maxY - 1)] { #expect(p.colour(q).y > 0.6, "\(q)") }
    }

    /// Tilted, over ground that has a height.
    @MainActor @Test func theirWordsAreKnownOnTheTiltedMapToo() async throws {
        let at = CLLocationCoordinate2D(latitude: 46.94795, longitude: 7.4418), feed = TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "world-vehicles-test"))
        let part = VehiclePart(), town = TownVehicles(TownVehicles.bern.filter { $0.id == "t9" }), ground = GridPart(at, height: 540)
        guard let p = await WorldPicture(feed: feed, { $0.add(ground); $0.add(part) }) else { return }
        town.start = 1e12
        part.source = town
        let c = p.camera(46.94795, 7.4418, 17.4, 55)
        for _ in 0..<150 where part.labels.isEmpty || p.renderer.blend < 1 { await p.draw(c); try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(600))
        await p.draw(c)
        #expect(part.labels.count == 2, "the badge and where it goes")
        try badge(p, part)
        town.alpha = 0
        await p.draw(c)
        #expect(part.labels.isEmpty)
    }
}
