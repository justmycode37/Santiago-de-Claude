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
        #expect(m.place(of: "a", at: 10)?.latitude == 46)
        m.next([one("a", 46.01)], at: 10.5, now: 10)
        #expect(abs(m.place(of: "a", at: 10.25)!.latitude - 46.005) < 1e-9)
        // the next one, early: from where it is
        let before = try #require(m.place(of: "a", at: 10.4))
        m.next([one("a", 46.02)], at: 11, now: 10.4)
        #expect(abs(m.place(of: "a", at: 10.4)!.latitude - before.latitude) < 1e-9)
        #expect(abs(m.place(of: "a", at: 11)!.latitude - 46.02) < 1e-9)
        // late: a little further straight ahead, then it waits
        let late = m.place(of: "a", at: 11.1)!.latitude
        #expect(late > 46.02 && m.place(of: "a", at: 30)!.latitude < 46.025)
        m.next([one("a", 46.03)], at: 11.6, now: 11.1)
        #expect(abs(m.place(of: "a", at: 11.1)!.latitude - late) < 1e-9)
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
        #expect(m.place(of: "a", at: 1.2) == nil && m.isMoving)
        m.next([one("b", 46.1)], at: 2, now: 1.5)
        cars = m.cars(round: f, height: 500, dark: false)
        #expect(cars.all.count == 1 && cars.solid == 1 && !m.isMoving)
        #expect(cars.all[0].ups == SIMD4(0, 2, 0, 2))
        // after a pause it is simply there
        m.next([one("c", 46.2)], at: 60, now: 59.5)
        #expect(m.from == nil && m.cars(round: f, height: 500, dark: false).solid == 1)
    }

    @Test func aRailwayGoesOverADipAndNotOverAnEdge() {
        #expect(VehicleMoves.eased([500, 500, 500], along: [0, 25, 50], steepest: 0.04) == [500, 500, 500])
        #expect(VehicleMoves.eased([500, 490, 500], along: [0, 25, 50], steepest: 0.04) == [500, 499, 500])
        #expect(VehicleMoves.eased([510, 500, 500], along: [0, 25, 50], steepest: 0.04) == [510, 509, 508])
        #expect(VehicleMoves.eased([500], along: [0], steepest: 0) == [500])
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
        // they all stand: hardly any picture is asked for
        asks = 0
        try await Task.sleep(for: .milliseconds(400))
        #expect(asks <= 2)
        town.isOn = false
        await p.draw(c)
        #expect(p.colour(CGPoint(x: 201 - 18, y: 437)) == SIMD3(1, 0, 1))
    }
}
