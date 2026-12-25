// LOGIC_TEST
import CoreGraphics
import CoreLocation
import Foundation
import os
import simd
import Testing
@testable import Santiago

/// The core of the world: where things land on the screen, what is loaded when, and when detail gives way.
struct WorldFrameTests {
    /// On a map that lies flat what is higher still is so for the graphics chip, by a hundredth; on the screen all of it lies in the plane.
    @Test func heightsKeepTheirOrderOnAFlatMap() {
        let at = LocalFrame(zurich), flat = WorldFrame(camera(pitch: 0, bearing: 0), anchor: at, shift: 408), tilted = WorldFrame(camera(pitch: 60, bearing: 0), anchor: at, shift: 408)
        let low = flat.place(at, height: 408), high = flat.place(at, height: 508)
        #expect(flat.rise == 0 && flat.up(508) == 0 && low.rise == Float(WorldFrame.least) && abs(high.offset.z - low.offset.z - 1) < 1e-3)
        #expect(tilted.order == tilted.rise && tilted.place(at, height: 408).rise == Float(tilted.rise))
    }

    private let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402), size = CGSize(width: 402, height: 874)

    private func camera(pitch: Double, bearing: Double, zoom: Double = 16) -> MapCamera { MapCamera(middle: zurich, zoom: zoom, pitch: pitch, bearing: bearing, size: size) }

    /// The map's own way of putting a place on the screen.
    private func map(_ c: MapCamera, _ p: CLLocationCoordinate2D, height: Double = 0) -> CGPoint {
        let w = 512 * pow(2, c.zoom), at = c.projection * SIMD4(LocalFrame.x(p.longitude) * w, LocalFrame.y(p.latitude) * w, height, 1)
        return CGPoint(x: (at.x / at.w + 1) / 2 * size.width, y: (1 - at.y / at.w) / 2 * size.height)
    }

    @Test(arguments: [(0.0, 0.0), (30, 120), (60, 250), (60, 0)]) func aPlaceIsWhereTheMapHasIt(pitch: Double, bearing: Double) throws {
        let c = camera(pitch: pitch, bearing: bearing)
        // The anchor lies somewhere else, and the land under the middle is 408 m high: neither moves anything on the screen.
        let anchor = LocalFrame(CLLocationCoordinate2D(latitude: 47.39, longitude: 8.52)), f = WorldFrame(c, anchor: anchor, shift: 408, rise: 1)
        for (east, north) in [(0.0, 0.0), (150, 60), (-90, 140), (40, -110)] {
            let p = LocalFrame(zurich).place(SIMD2(east, north)), a = map(c, p), b = try #require(f.point(f.metres(p, height: 408)))
            #expect(hypot(a.x - b.x, a.y - b.y) < 0.05, "\(east), \(north)")
        }
        // (the map measures heights at its middle's latitude, the world at the anchor's)
        let top = map(c, zurich, height: 50), mine = try #require(f.point(f.metres(zurich, height: 458)))
        #expect(hypot(top.x - mine.x, top.y - mine.y) < 0.1)
    }

    @Test func theGraphicsChipGetsTheSame() throws {
        let f = WorldFrame(camera(pitch: 60, bearing: 33), anchor: LocalFrame(CLLocationCoordinate2D(latitude: 47.35, longitude: 8.5)), shift: 408, rise: 1)
        let tile = LocalFrame(CLLocationCoordinate2D(latitude: 47.379, longitude: 8.542)), at = f.place(tile, height: 400)
        let local = SIMD3<Float>(35, -20, 27)
        let c = f.clip * SIMD4(SIMD3(local.x * at.scale, local.y * at.scale, local.z) + at.offset, 1)
        let p = CGPoint(x: Double(c.x / c.w + 1) / 2 * size.width, y: Double(1 - c.y / c.w) / 2 * size.height)
        let q = try #require(f.point(f.metres(tile.place(SIMD2(35, -20)), height: 427)))
        #expect(hypot(p.x - q.x, p.y - q.y) < 0.02)
        // The depth: 1 a metre away, less the further.
        #expect(abs(c.z / c.w - Float(WorldFrame.near) / c.w) < 1e-6 && c.w > 100)
    }

    @Test func theEyeIsWhereItLooksFrom() {
        let f = WorldFrame(camera(pitch: 60, bearing: 90), anchor: LocalFrame(zurich), shift: 0), away = simd_length(f.eye)
        // (437 points of half a screen at 18.4°, 1.62 m each at zoom 16 … a point is 0.81 m wide here)
        #expect(abs(away - 437 / tan(18.43494882 * .pi / 180) / MapCamera.pointsPerMetre(zurich.latitude, 16)) < 0.5)
        #expect(f.eye.x < 0 && abs(f.eye.y) < 0.01 && abs(f.eye.z / away - 0.5) < 1e-6)
        #expect(simd_length(simd_normalize(-f.eye) - f.look) < 1e-6)
        let r = f.ray(CGPoint(x: size.width / 2, y: size.height / 2))
        #expect(simd_length(r - f.look) < 1e-6)
    }

    @Test func whatIsNotOnTheScreenIsLeftOut() {
        let f = WorldFrame(camera(pitch: 60, bearing: 0), anchor: LocalFrame(zurich), shift: 0)
        func sees(_ x: Double, _ y: Double) -> Bool { f.sees(low: SIMD3(x - 10, y - 10, 0), high: SIMD3(x + 10, y + 10, 20)) }
        #expect(sees(0, 0) && sees(0, 1000))
        #expect(!sees(600, 0) && !sees(-600, 0) && !sees(0, -900) && !sees(0, -3000))
        #expect(f.sees(low: SIMD3(-5000, -5000, 0), high: SIMD3(5000, 5000, 10)))
        // A small box at the middle is wholly inside; a box straddling the frustum edge is seen but not fullySeen.
        #expect(f.fullySees(low: SIMD3(-10, -10, 0), high: SIMD3(10, 10, 20)))
        #expect(!f.fullySees(low: SIMD3(-5000, -5000, 0), high: SIMD3(5000, 5000, 10)))
        #expect(!f.fullySees(low: SIMD3(590, -10, 0), high: SIMD3(610, 10, 20)))
        // `withRaised` matches constructing a lifted `WorldFrame` directly without repeating the matrix inverse.
        let lifted = f.withRaised(25), direct = WorldFrame(camera(pitch: 60, bearing: 0), anchor: LocalFrame(zurich), shift: 0, raised: 25)
        #expect(lifted.eye == direct.eye && lifted.look == direct.look)
        #expect(lifted.sees(low: SIMD3(-10, -10, 0), high: SIMD3(10, 10, 20)) == direct.sees(low: SIMD3(-10, -10, 0), high: SIMD3(10, 10, 20)))
        #expect(lifted.sees(low: SIMD3(600, 0, 0), high: SIMD3(620, 20, 20)) == direct.sees(low: SIMD3(600, 0, 0), high: SIMD3(620, 20, 20)))
    }

    @Test func mountainHorizonCullsOnlyWhatLiesBehindIt() {
        let cam = MapCamera(middle: zurich, zoom: 14.2, pitch: 60, bearing: 0, size: size)
        let f = WorldFrame(cam, anchor: LocalFrame(zurich), shift: 500)
        var h = HorizonCull()
        #expect(!h.isActive)
        // Wide foreground valley floor reaching under camera connects with bottom edge (`y = -1`).
        h.insertQuad(f, west: -3000, north: 500, wide: 6000, tall: 2000, zLow: 0, maxAway: 2200)
        // Tall mountain ridge 1–2 km north rising 800 m above valley floor, seamlessly connected.
        h.insertQuad(f, west: -3000, north: 2000, wide: 6000, tall: 1500, zLow: 800, maxAway: 3600)
        #expect(h.isActive)

        // Low village 5 km north (behind the 800 m ridge): provably hidden.
        let hiddenLow = SIMD3(-200.0, 5000.0, 0.0), hiddenHigh = SIMD3(200.0, 5400.0, 150.0)
        let hiddenAway = simd_distance(simd_clamp(f.eye, hiddenLow, hiddenHigh), f.eye)
        #expect(h.isHidden(f, low: hiddenLow, high: hiddenHigh, minAway: hiddenAway))

        // High summit 5 km north rising well above the foreground ridge: must stay visible.
        let peakHigh = SIMD3(200.0, 5400.0, 3200.0)
        #expect(!h.isHidden(f, low: hiddenLow, high: peakHigh, minAway: hiddenAway))

        // House standing in the foreground valley IN FRONT of the ridge: must stay visible.
        let frontLow = SIMD3(-50.0, 100.0, 0.0), frontHigh = SIMD3(50.0, 200.0, 30.0)
        let frontAway = simd_distance(simd_clamp(f.eye, frontLow, frontHigh), f.eye)
        #expect(!h.isHidden(f, low: frontLow, high: frontHigh, minAway: frontAway))

        // A floating quad with a gap below it cannot raise the horizon from `-1`.
        var disconnected = HorizonCull()
        disconnected.insertQuad(f, west: -500, north: 4000, wide: 1000, tall: 200, zLow: 1500, maxAway: 4500)
        #expect(!disconnected.isActive)
    }

    @Test func heightsGrowWithTheTilt() {
        func up(_ pitch: Double) -> Double { WorldFrame(camera(pitch: pitch, bearing: 0), anchor: LocalFrame(zurich), shift: 400).up(1400) }
        #expect(up(0) == 0 && up(2) == 0 && up(15) == 1000 && up(60) == 1000)
        #expect(up(5) > 50 && up(5) < up(8) && up(8) < 600)
    }

    /// A slope that climbs to the north, one in two, from 400 m under the middle.
    private func slope(_ p: CLLocationCoordinate2D) -> Double? { 400 + max(0, LocalFrame(zurich).metres(p).y) / 2 }

    @Test func thePlaneStandsStillWhileTheMapMoves() {
        var a = WorldAnchor(), c = camera(pitch: 45, bearing: 0)
        _ = a.frame(for: c, scale: 3, time: 0, step: 0, land: slope)
        c.middle = LocalFrame(zurich).place(SIMD2(0, 600))
        let moved = a.frame(for: c, scale: 3, time: 0.1, step: 0.1, land: slope).0
        #expect(moved.shift == 400)
        // Flat again, it goes along.
        c.pitch = 0
        let flat = a.frame(for: c, scale: 3, time: 0.2, step: 0.1, land: slope).0
        #expect(abs(flat.shift - 700) < 0.5)
    }

    /// At rest the land in the middle of the screen becomes the map's middle, and nothing on the screen moves.
    @Test(arguments: [(30.0, 0.0), (55, 0), (55, 140), (10, 300)]) func restKeepsThePicture(pitch: Double, bearing: Double) throws {
        var a = WorldAnchor(), c = camera(pitch: pitch, bearing: bearing)
        _ = a.frame(for: c, scale: 3, time: 0, step: 0, land: slope)
        c = MapCamera(middle: LocalFrame(zurich).place(SIMD2(80, 500)), zoom: 16, pitch: pitch, bearing: bearing, size: size)
        let before = a.frame(for: c, scale: 3, time: 0, step: 0, land: slope).0
        let r = a.rest(c, land: slope), rest = try #require(r)
        let after = a.frame(for: MapCamera(middle: rest.middle, zoom: rest.zoom, pitch: pitch, bearing: bearing, size: size), scale: 3, time: 0, step: 0, land: slope).0
        #expect(after.shift > 450 && abs(after.shift - slope(rest.middle)!) < 0.05)
        for (east, north) in [(0.0, 500.0), (100, 700), (-60, 420), (30, 900)] {
            let p = LocalFrame(zurich).place(SIMD2(east, north)), h = slope(p)!
            guard let x = before.point(before.metres(p, height: h)), let y = after.point(after.metres(p, height: h)) else { continue }
            #expect(hypot(x.x - y.x, x.y - y.y) < 0.5, "\(east), \(north): \(x) \(y)")
        }
        // Once is enough.
        let again = a.rest(MapCamera(middle: rest.middle, zoom: rest.zoom, pitch: pitch, bearing: bearing, size: size), land: slope)
        #expect(again == nil)
    }

    @Test func aRayMeetsTheLandWhereItIsSeen() throws {
        let f = WorldFrame(camera(pitch: 58, bearing: 20), anchor: LocalFrame(zurich), shift: 400)
        for p in [CGPoint(x: 201, y: 437), CGPoint(x: 60, y: 700), CGPoint(x: 330, y: 300)] {
            let hit = try #require(f.meet(p, land: slope)), back = try #require(f.point(f.metres(hit.place, height: hit.height)))
            #expect(hypot(back.x - p.x, back.y - p.y) < 0.1)
        }
        let flat = WorldFrame(camera(pitch: 60, bearing: 0), anchor: LocalFrame(zurich), shift: 0)
        #expect(flat.meet(CGPoint(x: 200, y: -400)) { _ in 0 } == nil)
    }

    /// Behind the camera a wall of rock: the map tilts only as far as the eye clears it.
    @Test func theTiltEndsWhereTheEyeWouldBeInTheRock() {
        func rock(_ p: CLLocationCoordinate2D) -> Double? { LocalFrame(zurich).metres(p).y < -500 ? 1100 : 400 }
        var a = WorldAnchor(), c = camera(pitch: 30, bearing: 0)
        _ = a.frame(for: c, scale: 3, time: 0, step: 0, land: rock)
        let most = a.highest(c, land: rock)
        #expect(most >= 45 && most < 48)
        let free = a.highest(c) { _ in 400 }
        #expect(free == 60)
        // Beyond it, the eye is not in the rock either.
        c = camera(pitch: 60, bearing: 0)
        let f = a.frame(for: c, scale: 3, time: 0, step: 0, land: rock).0
        #expect(f.eye.z > f.up(1100) + 1)
        for i in 1...60 { _ = a.frame(for: c, scale: 3, time: Double(i) / 60, step: 1 / 60, land: rock) }
        let last = a.frame(for: c, scale: 3, time: 1, step: 1 / 60, land: rock)
        #expect(last.settled && last.0.eye.z > last.0.up(1100) + WorldAnchor.clearance - 0.1)
    }

    @Test func aFlightTakesOneCurve() {
        var a = WorldAnchor(), c = camera(pitch: 45, bearing: 0), last = 400.0
        _ = a.frame(for: c, scale: 3, time: 0, step: 0, land: slope)
        a.fly(to: 900, at: 0, takes: 2)
        for i in 1...20 {
            c.middle = LocalFrame(zurich).place(SIMD2(0, Double(i) * 50))
            // (land far from the curve, and below the eye: that one would be lifted out of it)
            let (f, settled) = a.frame(for: c, scale: 3, time: Double(i) / 10, step: 0.1) { _ in 100 }
            #expect(f.shift >= last && settled == (i == 20))
            last = f.shift
        }
        #expect(last == 900)
    }

    /// Zürich's coarsest land is 770 m too high: a plane fixed there would throw the map elsewhere as soon as finer land comes.
    @Test func thePlaneWaitsForTheLandToBeClear() {
        var a = WorldAnchor()
        let c = camera(pitch: 45, bearing: 0)
        let coarse = a.frame(for: c, scale: 3, time: 0, step: 0, isClear: false, isShown: false) { _ in 1180 }
        #expect(coarse.0.shift == 1180 && a.isLoose)
        #expect(a.rest(c) { _ in 1180 } == nil)
        let fine = a.frame(for: c, scale: 3, time: 0.1, step: 0.1, isClear: true, isShown: false) { _ in 408 }
        #expect(fine.0.shift == 408 && !a.isLoose)
        // From then on it stands still, whatever is under it.
        let later = a.frame(for: c, scale: 3, time: 0.2, step: 0.1) { _ in 430 }
        #expect(later.0.shift == 408)
    }

    @Test func afterAFlightThePlaneFollowsFinerLandSoftly() {
        var a = WorldAnchor()
        let c = camera(pitch: 45, bearing: 0)
        _ = a.frame(for: c, scale: 3, time: 0, step: 0) { _ in 400 }
        a.fly(to: 900, at: 0, takes: 1)
        _ = a.frame(for: c, scale: 3, time: 1, step: 0.1, isClear: false) { _ in 900 }
        var last = 900.0
        for i in 1...60 {
            let (f, settled) = a.frame(for: c, scale: 3, time: 1 + Double(i) / 30, step: 1.0 / 30) { _ in 500 }
            #expect(f.shift <= last && last - f.shift < 150)
            last = f.shift
            if i == 1 { #expect(!settled) }
        }
        #expect(abs(last - 500) < 0.1 && !a.isLoose)
    }

    /// The camera is there at once, 500 m higher: so is the plane, in the same frame. And one that follows goes up evenly.
    @Test func aJumpTakesThePlaneAlong() {
        var a = WorldAnchor()
        let c = camera(pitch: 45, bearing: 0)
        for i in 0..<3 { _ = a.frame(for: c, scale: 3, time: Double(i), step: 0.1) { _ in 400 } }
        #expect(!a.isLoose)
        a.fly(to: 900, at: 3, takes: 0)
        let (f, settled) = a.frame(for: c, scale: 3, time: 3, step: 0.02) { _ in 900 }
        #expect(f.shift == 900 && settled)
        a.fly(to: 1000, at: 4, takes: 1, evenly: true)
        for i in 1...3 { #expect(abs(a.frame(for: c, scale: 3, time: 4 + Double(i) / 4, step: 0.25) { _ in 1000 }.0.shift - 900 - Double(i) * 25) < 1e-6) }
    }

    /// Somebody looked at a town, the map was flat since, and now it tilts over a mountain, in one move with a flight there: the land comes up where it
    /// is, not kilometres off, and goes along with the finer land that comes meanwhile.
    @Test func aFlightNobodySawBeginStartsAtItsEnd() {
        var a = WorldAnchor(), c = camera(pitch: 45, bearing: 0)
        let there = c.middle
        for i in 0..<3 { _ = a.frame(for: c, scale: 3, time: Double(i), step: 0.1) { _ in 500 } }
        #expect(!a.isLoose)
        func land(_ fine: Bool) -> (CLLocationCoordinate2D) -> Double? { { simd_length(LocalFrame(there).metres($0)) < 100 ? (fine ? 3466 : 3440) : 2000 } }
        a.fly(to: 3440, at: 10, takes: 1, isShown: false, over: there)
        c.middle = LocalFrame(there).place(SIMD2(0, -3000))
        c.pitch = 5
        #expect(a.frame(for: c, scale: 3, time: 10, step: 0, isShown: false, land: land(false)).0.shift == 3440)
        c.middle = LocalFrame(there).place(SIMD2(0, -1000))
        c.pitch = 30
        #expect(a.frame(for: c, scale: 3, time: 10.5, step: 0.1, land: land(false)).0.shift == 3440)
        c.middle = there
        var last = 3440.0
        for i in 1...20 { let s = a.frame(for: c, scale: 3, time: 10.5 + Double(i) / 10, step: 0.1, land: land(true)).0.shift; #expect(s >= last && s <= 3466); last = s }
        #expect(last > 3465.9)
    }

    /// The same without a flight: by two fingers.
    @Test func whatNobodySeesDoesNotKeepItsHeight() {
        var a = WorldAnchor()
        let c = camera(pitch: 45, bearing: 0)
        for i in 0..<3 { _ = a.frame(for: c, scale: 3, time: Double(i), step: 0.1) { _ in 500 } }
        #expect(a.frame(for: c, scale: 3, time: 9, step: 0, isShown: false) { _ in 1800 }.0.shift == 1800)
        // How high it is where the camera goes is not known: no flight goes on, and what comes counts.
        a.fly(to: 900, at: 9, takes: 1)
        a.lose()
        for i in 1...20 { _ = a.frame(for: c, scale: 3, time: 9 + Double(i) / 10, step: 0.1) { _ in 1700 } }
        #expect(abs(a.shift - 1700) < 0.1)
    }

    /// A finger comes down in the middle of a flight: the land stays where it is, and once the finger is off the picture is put right without a jump.
    @Test func aFlightThatIsBrokenOffLeavesTheLand() throws {
        var a = WorldAnchor()
        let c = camera(pitch: 45, bearing: 0)
        _ = a.frame(for: c, scale: 3, time: 0, step: 0) { _ in 400 }
        a.fly(to: 900, at: 0, takes: 1)
        let half = a.frame(for: c, scale: 3, time: 0.5, step: 0.1) { _ in 400 }.0.shift
        #expect(half == 650)
        a.stop()
        for i in 1...30 { #expect(a.frame(for: c, scale: 3, time: 0.5 + Double(i) / 30, step: 1.0 / 30) { _ in 400 }.0.shift == half) }
        let rest = try #require(a.rest(c) { _ in 400 })
        #expect(rest.shift == 400)
        // Without a flight it does nothing.
        a.stop()
        #expect(a.frame?.x != nil)
    }

    @Test func theAnchorGoesAlong() {
        var a = WorldAnchor()
        _ = a.frame(for: camera(pitch: 45, bearing: 0), scale: 3, time: 0, step: 0) { _ in nil }
        let first = a.frame
        var near = camera(pitch: 45, bearing: 0); near.middle.longitude += 0.02
        let second = a.frame(for: near, scale: 3, time: 0, step: 0) { _ in nil }.0.anchor
        near.middle.longitude += 0.06
        let third = a.frame(for: near, scale: 3, time: 0, step: 0) { _ in nil }.0.anchor
        #expect(second == first && third != first)
    }
}

struct WorldBudgetTests {
    private func run(_ b: inout Budget, _ n: Int, _ interval: Double) { for _ in 0..<n { b.frame(interval: interval, due: 1 / 120) } }

    @Test func detailGivesWayAndComesBackSlowly() {
        var b = Budget()
        run(&b, 600, 1 / 120)
        #expect(b.quality == Budget.steps[0])
        run(&b, 4, 1 / 50)
        #expect(b.step == 1 && b.quality.resolution == 0.85)
        run(&b, 240, 1 / 120)
        #expect(b.step == 1)
        run(&b, 260, 1 / 120)
        #expect(b.step == 0)
        // It was too much again at once: it waits longer the next time.
        run(&b, 4, 1 / 50)
        run(&b, 600, 1 / 120)
        #expect(b.step == 1)
        run(&b, 500, 1 / 120)
        #expect(b.step == 0)
    }

    @Test func oneLateFrameChangesNothing() {
        var b = Budget()
        for _ in 0..<50 { run(&b, 1, 1 / 40); run(&b, 40, 1 / 120) }
        #expect(b.step == 0)
        // Nor does a pause.
        run(&b, 20, 0.5)
        #expect(b.step == 0)
    }

    /// The land gets lighter before the picture gets coarse, and long before houses go: no step takes more than one thing, and none gives one back.
    @Test func lighterLandComesBeforeFewerHouses() {
        let steps = Budget.steps, light = steps.firstIndex { $0.isLight }, fewer = steps.firstIndex { $0.radius < 1 }
        #expect(light == 2 && fewer == 4 && steps[2].resolution == steps[1].resolution)
        for (a, b) in zip(steps, steps.dropFirst()) { #expect(a.resolution >= b.resolution && a.radius >= b.radius && a.error <= b.error && (b.isLight || !a.isLight)) }
        #expect(Budget.light.land < Budget.triangles.land && Budget.light.trees < Budget.triangles.trees)
    }

    /// A phone nobody has measured begins with few draws, and gets more only for frames that were full of them and had time to spare.
    @Test func moreIsDrawnOnlyWhereThereIsTime() {
        func run(_ b: inout Budget, _ n: Int, _ interval: Double = 1 / 60, draws: Int, gpu: Double = 0.004) { for _ in 0..<n { b.frame(interval: interval, due: 1 / 60, gpu: gpu, draws: draws) } }
        var b = Budget(room: 0)
        #expect(b.quality.calls == 450 && b.step == 0)
        run(&b, 2000, draws: 150)
        #expect(b.room == 450, "frames with little in them say nothing about more")
        run(&b, 2000, draws: 440, gpu: 0.012)
        #expect(b.room == 450, "just in time is no room")
        run(&b, 200, draws: 440)
        #expect(b.quality.calls == 600)
        // Too much: back to what went well, with all else as it is, and long until the next try.
        run(&b, 4, 1 / 25, draws: 590)
        #expect(b.quality.calls == 450 && b.step == 0)
        run(&b, 600, draws: 440)
        #expect(b.room == 450)
        run(&b, 200, draws: 440)
        #expect(b.room == 600)
        // (late with few: other things give way)
        run(&b, 4, 1 / 25, draws: 100)
        #expect(b.room == 600 && b.step == 1)
        b.strain = .some
        #expect(b.quality.calls == 450)
        var all = Budget(room: 900)
        run(&all, 2000, draws: 890)
        #expect(all.quality.calls == Budget.calls)
    }

    @Test func itEndsSomewhere() {
        var b = Budget()
        run(&b, 1000, 1 / 20)
        #expect(b.step == Budget.steps.count - 1)
    }

    @Test func atRestItComesBackWithinSeconds() {
        var b = Budget()
        for _ in 0..<3 { run(&b, 4, 1 / 50) }
        #expect(b.step == 3 && b.isLow)
        var t = 0.0
        while b.isLow, t < 60 { b.rest(0.3); t += 0.3 }
        #expect(b.step == 0 && t < 4)
        // One that never keeps up with it is not shown all of it at every stop.
        for _ in 0..<5 { run(&b, 4, 1 / 50); while b.isLow { b.rest(0.3) } }
        run(&b, 4, 1 / 50)
        b.rest(3)
        #expect(b.isLow)
        // Nor does a warm phone get more than it may.
        b.strain = .much
        b.rest(1000)
        #expect(b.step == 3 && !b.isLow)
    }

    @Test func aFrameThatIsLateForItsTilesDoesNotCount() {
        var b = Budget()
        for _ in 0..<100 { b.frame(interval: 1 / 30, due: 1 / 60, gpu: 0.004, loads: true) }
        #expect(b.step == 0)
        for _ in 0..<4 { b.frame(interval: 1 / 30, due: 1 / 60, gpu: 0.03, loads: true) }
        #expect(b.step == 1)
        // Nor does it count as one that was on time: nothing comes back for it, and a late one before it is not forgotten.
        for _ in 0..<1000 { b.frame(interval: 1 / 30, due: 1 / 60, gpu: 0.004, loads: true) }
        #expect(b.step == 1)
        for _ in 0..<4 { b.frame(interval: 1 / 30, due: 1 / 60, gpu: 0.004); b.frame(interval: 1 / 30, due: 1 / 60, gpu: 0.004, loads: true) }
        #expect(b.step == 2)
    }

    /// On a screen of 120 that is held to 60 every frame is on time.
    @Test func itGoesByTheRateThereIs() {
        var b = Budget()
        for _ in 0..<1000 { b.frame(interval: 1 / 60, due: 1 / 60) }
        #expect(b.step == 0)
        for _ in 0..<8 { b.frame(interval: 1 / 60, due: 1 / 120) }
        #expect(b.step > 0)
    }

    @Test func aWarmPhoneStartsFurtherDown() {
        var b = Budget()
        b.strain = .some
        #expect(b.step == 2 && b.rate == 60)
        for _ in 0..<5000 { b.frame(interval: 1 / 60, due: 1 / 60) }
        #expect(b.step == 2)
        b.strain = .none
        for _ in 0..<5000 { b.frame(interval: 1 / 60, due: 1 / 60) }
        #expect(b.step == 0)
    }
}

struct WorldTileTests {
    @Test func aBlockIsHandedOutAndTakenBack() throws {
        var a = RangeAllocator(size: 4096)
        var held: [Range<Int>] = []
        for n in [100, 300, 1000, 256] { let r = a.take(n); held.append(try #require(r)) }
        #expect(held.map(\.count) == [256, 512, 1024, 256] && a.used == 2048)
        let none = a.take(3000)
        a.give(held[1])
        let again = a.take(512)
        #expect(none == nil && again == held[1])
        for r in [held[2], held[0], held[3], held[1]] { a.give(r) }
        let used = a.used, all = a.take(4096)
        #expect(used == 0 && all == 0..<4096)
    }

    /// Whatever is taken and given back: nothing is handed out twice, nothing is lost.
    @Test func nothingIsHandedOutTwice() {
        var a = RangeAllocator(size: 1 << 16), held: [Range<Int>] = [], random = SystemRandomNumberGenerator()
        for _ in 0..<3000 {
            if Bool.random(using: &random), let r = a.take(Int.random(in: 1...6000, using: &random)) {
                #expect(!held.contains { $0.overlaps(r) })
                held.append(r)
            } else if !held.isEmpty { a.give(held.remove(at: Int.random(in: 0..<held.count, using: &random))) }
        }
        held.forEach { a.give($0) }
        let all = a.take(1 << 16)
        #expect(all != nil)
    }

    @Test func aTileIsReadAsItWasWritten() throws {
        var w = TileBlob.Writer()
        w.add([Int16](arrayLiteral: 1, -2, 3)); w.add([UInt32]()); w.add(value: SIMD2<Float>(1.5, 2)); w.add([UInt8](repeating: 7, count: 33))
        let b = try w.blob(), again = try TileBlob(b.data)
        #expect(again.array(0, as: Int16.self) == [1, -2, 3] && again.array(1, as: UInt32.self).isEmpty)
        #expect(again.value(2, as: SIMD2<Float>.self) == SIMD2(1.5, 2) && again.size(3) == 33 && again.array(9, as: UInt8.self).isEmpty)
        #expect(throws: (any Error).self) { try TileBlob(b.data.dropLast(8)) }
        var bad = b.data; bad[20] = 0xff; bad[22] = 0xff
        #expect(throws: (any Error).self) { try TileBlob(bad) }
    }

    @Test func theNearestAreLoadedFirst() {
        var q = TileQueue(); q.most = 3
        func key(_ x: Int) -> TileKey { TileKey(11, x, 0) }
        q.want(0, (0..<5).map { .init(key: key($0), rank: Float(10 - $0)) })
        q.want(1, [.init(key: key(9), rank: 7.5)])
        let first = q.start(now: 0), more = q.start(now: 0)
        #expect(first == [.init(source: 0, key: key(4)), .init(source: 0, key: key(3)), .init(source: 1, key: key(9))] && more.isEmpty)
        // One is no longer wanted, one is there, one fails and waits.
        q.want(0, [.init(key: key(3), rank: 1), .init(key: key(0), rank: 9)])
        #expect(q.unwanted == [.init(source: 0, key: key(4))])
        q.cancelled(.init(source: 0, key: key(4)))
        let there = q.finish(.init(source: 1, key: key(9)), .tile, now: 1), not = q.finish(.init(source: 0, key: key(3)), .failed, now: 1)
        #expect(there && !not)
        let next = q.start(now: 1.5), retry = q.nextTry, later = q.start(now: 3.1)
        #expect(next == [.init(source: 0, key: key(0))] && retry == 3 && later == [.init(source: 0, key: key(3))])
        _ = q.finish(.init(source: 0, key: key(3)), .failed, now: 4)
        #expect(q.nextTry == 8)
        q.again()
        let now = q.start(now: 4)
        #expect(now == [.init(source: 0, key: key(3))])
    }

    /// Fifty houses near the eye are wanted, and one picture of the ground far away: it has a place all the same, and houses never take all of them.
    @Test func slowTilesLeaveRoomForTheOthers() {
        var q = TileQueue(); q.slow = [1]
        q.want(1, (0..<50).map { .init(key: TileKey(15, $0, 0), rank: Float($0)) })
        #expect(q.start(now: 0).count == 5 && q.start(now: 0).isEmpty)
        q.want(0, [.init(key: TileKey(15, 0, 0), rank: 1000)])
        #expect(q.start(now: 0) == [.init(source: 0, key: TileKey(15, 0, 0))])
        q.finish(.init(source: 1, key: TileKey(15, 0, 0)), .tile, now: 1)
        #expect(q.start(now: 1) == [.init(source: 1, key: TileKey(15, 5, 0))])
    }

    /// Tiles that take long to decode, as those of the houses.
    private struct Houses: TileSource {
        let name = "houses", version = 1, isSlow = true, isOpen: OSAllocatedUnfairLock<Bool>
        func url(_ k: TileKey) async throws -> URL? { URL(string: "test:/\(k.x)") }
        func decode(_ data: Data, _ k: TileKey) throws -> TileBlob? { while !isOpen.withLock({ $0 }) { usleep(2000) }; return nil }
    }
    /// While houses are decoded, what the land and its picture lack comes in.
    @Test func whatIsQuickDoesNotWaitForHouses() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "world-\(UUID().uuidString)"), isOpen = OSAllocatedUnfairLock(initialState: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = TileFeed(folder: folder, fetch: { (Data($0.path.utf8), 200) })
        var got = 0
        let houses = feed.add(Houses(isOpen: isOpen)) { _, _ in }, land = feed.add(Numbers()) { _, _ in got += 1 }
        feed.want(houses, (0..<50).map { .init(key: TileKey(0, $0, 0), rank: Float($0)) })
        try await Task.sleep(for: .milliseconds(100))
        feed.want(land, (0..<8).map { .init(key: TileKey(0, $0, 0), rank: 100) })
        for _ in 0..<400 where got < 8 { try await Task.sleep(for: .milliseconds(5)); feed.deliver() }
        isOpen.withLock { $0 = true }
        #expect(got == 8)
        feed.rest()
    }

    /// The network was away for minutes: the gap in the picture closes half a minute later at most.
    @Test func whatKeepsFailingIsTriedEveryHalfMinute() {
        var q = TileQueue(), now = 0.0
        let k = TileKey(16, 1, 1)
        q.want(0, [.init(key: k, rank: 1)])
        for _ in 0..<12 {
            #expect(q.start(now: now).count == 1)
            _ = q.finish(.init(source: 0, key: k), .failed, now: now)
            let next = q.nextTry ?? .infinity
            #expect(next > now && next <= now + 30)
            now = next
        }
    }

    private struct Numbers: TileSource {
        let name = "numbers", version = 1
        func url(_ k: TileKey) async throws -> URL? { URL(string: "test:/\(k.x)") }
        func decode(_ data: Data, _ k: TileKey) throws -> TileBlob? { var w = TileBlob.Writer(); w.add([UInt8](data)); return try w.blob() }
    }

    /// The service has too much to do: nothing is asked of it for as long as it says, whatever is wanted; other services go on.
    @Test func aBusyServiceIsLeftAlone() {
        var q = TileQueue()
        q.want(0, (0..<30).map { .init(key: TileKey(0, $0, 0), rank: Float($0)) })
        q.want(1, [.init(key: TileKey(0, 0, 0), rank: 99)])
        let first = q.start(now: 0)
        #expect(first.count == 10 && first.map(\.key.x) == Array(0..<10))
        let isDone = q.finish(first[0], .busy(40), now: 0)
        #expect(!isDone)
        #expect(q.start(now: 1) == [.init(source: 1, key: TileKey(0, 0, 0))])
        for j in first.dropFirst() { q.finish(j, .tile, now: 1) }
        #expect(q.start(now: 39).isEmpty && q.nextTry == 40)
        // (the network coming back does not change what the service asked for)
        q.again()
        #expect(q.start(now: 39).isEmpty)
        #expect(q.start(now: 40).first?.key.x == 0)
        #expect(TileFeed.pause(200, "5") == nil && TileFeed.pause(429, nil) == 30 && TileFeed.pause(429, " 7") == 7 && TileFeed.pause(503, nil) == nil && TileFeed.pause(503, "Wed, 21 Oct 2026 07:28:00 GMT") == 30)
    }

    /// Without a network a map that stands still is told when the last try is over: what waited for it goes on without. And a flat map loads nothing more.
    @Test func theEndIsToldAlsoWithoutANetwork() async throws {
        let feed = TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "world-\(UUID().uuidString)"), fetch: { _ in throw URLError(.notConnectedToInternet) })
        var isOver = false
        feed.arrived = { isOver = isOver || !feed.isBusy }
        let n = feed.add(Numbers()) { _, _ in Issue.record("there is none") }
        feed.want(n, (0..<20).map { .init(key: TileKey(0, $0, 0), rank: Float($0)) })
        for _ in 0..<4000 where !isOver { try await Task.sleep(for: .milliseconds(5)) }
        #expect(isOver && !feed.isBusy && feed.counts.failed >= 10)
        feed.rest()
        let failed = feed.counts.failed
        feed.again()
        try await Task.sleep(for: .milliseconds(50))
        #expect(feed.counts.failed == failed)
    }

    @Test func aTileIsFetchedOnceAndKept() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "world-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        for round in 0..<2 {
            // (the second time there is no network)
            let feed = TileFeed(folder: folder, fetch: { url in
                if round == 1 { throw URLError(.notConnectedToInternet) }
                return url.path == "/2" ? (Data(), 403) : (Data(url.path.utf8), 200)
            })
            var got: [Int32: [UInt8]?] = [:]
            let n = feed.add(Numbers()) { got[$0.x] = .some($1?.array(0)) }
            feed.want(n, (0..<4).map { .init(key: TileKey(0, $0, 0), rank: Float($0)) })
            for _ in 0..<400 where got.count < 4 { try await Task.sleep(for: .milliseconds(5)); feed.deliver(1) }
            #expect(got.count == 4 && got[2] == .some(nil) && got[3] == .some(Array("/3".utf8)))
            #expect(round == 0 ? feed.counts.network == 3 && feed.counts.disk == 0 : feed.counts.disk == 3 && feed.counts.failed == 0)
        }
    }

    /// Two parts that read the same service: a tile both want is loaded once, and goes on when one of them does not want it any more.
    @Test func whatTwoPartsWantIsLoadedOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "world-\(UUID().uuidString)"), asked = OSAllocatedUnfairLock(initialState: 0), opens = OSAllocatedUnfairLock(initialState: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = TileFeed(folder: folder, fetch: { url in
            asked.withLock { $0 += 1 }
            while !opens.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(2)) }
            return (Data(url.path.utf8), 200)
        })
        var got: [[Int32]] = [[], [], []]
        let parts = (0..<3).map { i in feed.add(Numbers()) { k, blob in #expect(blob != nil); got[i].append(k.x) } }
        for n in parts { feed.want(n, [.init(key: TileKey(0, 1, 0), rank: 0)]) }
        for _ in 0..<400 where asked.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(5)) }
        feed.want(parts[0], [])
        opens.withLock { $0 = true }
        for _ in 0..<400 where got[2].isEmpty { try await Task.sleep(for: .milliseconds(5)); feed.deliver() }
        #expect(got == [[], [1], [1]] && asked.withLock { $0 } == 1 && feed.counts.network == 1 && !feed.isBusy)
        // Nobody wants it any more: it is given up, and begun anew when somebody does.
        opens.withLock { $0 = false }
        for n in parts.prefix(2) { feed.want(n, [.init(key: TileKey(0, 2, 0), rank: 0)]) }
        for _ in 0..<400 where asked.withLock({ $0 }) == 1 { try await Task.sleep(for: .milliseconds(5)) }
        for n in parts.prefix(2) { feed.want(n, []) }
        #expect(!feed.isBusy)
        opens.withLock { $0 = true }
        feed.want(parts[0], [.init(key: TileKey(0, 2, 0), rank: 0)])
        for _ in 0..<400 where got[0].isEmpty { try await Task.sleep(for: .milliseconds(5)); feed.deliver() }
        #expect(got[0] == [2] && got[1] == [1])
    }

    /// One that cannot be read is left out for a day, not loaded again every half minute; and a service that does not answer is told of.
    @Test func whatCannotBeReadIsNotLoadedOverAndOver() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "world-\(UUID().uuidString)"), asked = OSAllocatedUnfairLock(initialState: 0), refused = OSAllocatedUnfairLock(initialState: 0)
        defer { try? FileManager.default.removeItem(at: folder) }
        for _ in 0..<2 {
            let feed = TileFeed(folder: folder, fetch: { url in
                if url.path == "/proof" { return (Data(), 403) }
                asked.withLock { $0 += 1 }
                return url.path == "/1" ? (Data(), 403) : (Data("no".utf8), 200)
            })
            var got: [Int32] = []
            let n = feed.add(Unreadable(refused: refused)) { k, blob in #expect(blob == nil); got.append(k.x) }
            feed.want(n, [.init(key: TileKey(0, 0, 0), rank: 0)])
            for _ in 0..<400 where got.isEmpty { try await Task.sleep(for: .milliseconds(5)); feed.deliver() }
            #expect(got == [0])
            #expect(asked.withLock { $0 } == 1)
        }
        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 403) }), n = feed.add(Unreadable(refused: refused)) { _, _ in Issue.record("it is not known whether it is there") }
        feed.want(n, [.init(key: TileKey(0, 1, 0), rank: 0)])
        for _ in 0..<400 where refused.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(refused.withLock { $0 } == 1)
    }

    private struct Unreadable: TileSource {
        let name = "unreadable", version = 1, refused: OSAllocatedUnfairLock<Int>
        func url(_ k: TileKey) async throws -> URL? { URL(string: "test:/\(k.x)") }
        func proof(_ k: TileKey) -> URL? { URL(string: "test:/proof") }
        func refused(_ k: TileKey) { refused.withLock { $0 += 1 } }
        func decode(_ data: Data, _ k: TileKey) throws -> TileBlob? { throw BuildingFile.Failure.damaged }
    }
}
