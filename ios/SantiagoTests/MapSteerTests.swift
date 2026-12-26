// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// The map goes with the fingers and to its places as the web's does: against what the web app's own map did with the same touches, frame by frame
/// (`scripts/build-map-tracks.mjs`).
struct MapSteerTests {
    private struct Tracks: Decodable { var width: Double, height: Double, frame: Double, tracks: [Track] }
    private struct Track: Decodable {
        var name: String, tilts: Bool, edges: [Double], ends: [Double], start: [Double], touches: [Touch], frames: [[Double]]
    }
    /// `[ms, "start" | "move" | "end", [[id, x, y], …]]`
    private struct Touch: Decodable {
        var at: Double, phase: MapHand.Phase, fingers: [MapHand.Finger]
        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            at = try c.decode(Double.self) / 1000
            phase = switch try c.decode(String.self) { case "start": .start; case "move": .move; default: .end }
            fingers = try c.decode([[Double]].self).map { .init(id: Int($0[0]), at: SIMD2($0[1], $0[2])) }
        }
    }
    private static let all = Result { try RepoFiles.json("ios/SantiagoTests/Fixtures/map-tracks.json", as: Tracks.self) }

    private static func eye(_ f: [Double], _ edges: [Double], _ size: SIMD2<Double>) -> MapEye {
        MapEye(MapShot(center: .init(latitude: f[1], longitude: f[0]), zoom: f[2], heading: f[3], pitch: f[4]), size: size, edges: SIMD4(edges))
    }

    /// The moves that were called for, not made with fingers (`SCENES` in the script).
    private static let calls: [String: (inout MapSteer, [Double]) -> Void] = [
        "north again": { s, _ in s.go(.init(heading: 0, pitch: 0), at: 0) },
        "over there, nearer": { s, _ in s.go(.init(place: at(7.452, 46.951), zoom: 16.2, edges: sheet), at: 0, takes: 0.6) },
        "nearer round a place": { s, _ in s.go(.init(zoom: 16, around: at(7.45, 46.95)), at: 0, takes: 0.35) },
        "a flight": { s, _ in s.fly(.init(place: at(7.5886, 47.5476), zoom: 14, heading: 0, pitch: 0), at: 0, speed: 1.4) },
        "a short flight": { s, _ in s.fly(.init(place: at(7.451, 46.9495), zoom: 18.5, heading: 0, pitch: 0, edges: SIMD4(60, 0, 420, 0)), at: 0, takes: 0.7) },
        "a flight on the spot": { s, _ in s.fly(.init(place: at(7.4474, 46.948), zoom: 17), at: 0, takes: 0.7) },
        "all of a way": { s, last in s.fly(.init(place: at(last[0], last[1]), zoom: last[2], heading: 0), at: 0, takes: 0.7) },
        "a finger stops the flight": { s, _ in s.fly(.init(place: at(7.5886, 47.5476), zoom: 14), at: 0, takes: 0.9) },
    ]
    private static let sheet = SIMD4<Double>(60, 0, 280, 0)
    private static func at(_ lon: Double, _ lat: Double) -> SIMD2<Double> { MapEye.square(.init(latitude: lat, longitude: lon)) }

    @Test func theCameraGoesTheWaysOfTheWebs() throws {
        let all = try Self.all.get(), size = SIMD2(all.width, all.height), frame = all.frame / 1000
        #expect(all.tracks.count > 30)
        for t in all.tracks {
            var s = MapSteer(Self.eye(t.start, t.edges, size)), k = 0
            s.allow(tilting: t.tilts, turning: true)
            Self.calls[t.name]?(&s, t.frames.last!)
            var worst = (points: 0.0, zoom: 0.0, turn: 0.0, tilt: 0.0), frames = 0
            for (n, web) in t.frames.enumerated() {
                let now = Double(n + 1) * frame
                while k < t.touches.count, t.touches[k].at <= now + 1e-9 { s.touch(t.touches[k].phase, t.touches[k].fingers, at: t.touches[k].at); k += 1 }
                s.step(to: now)
                let d = (s.eye.place - Self.at(web[0], web[1])) * MapZoom.tile * exp2(web[2]), off = (d.x * d.x + d.y * d.y).squareRoot()
                if off > 0.1, worst.points <= 0.1 { frames = n }
                worst = (max(worst.points, off), max(worst.zoom, abs(s.eye.zoom - web[2])), max(worst.turn, abs(MapEye.turned(s.eye.heading - web[3]))), max(worst.tilt, abs(s.eye.pitch - web[4])))
            }
            #expect(worst.points < 0.02 && worst.zoom < 1e-4 && worst.turn < 1e-3 && worst.tilt < 1e-3, "\(t.name): off by \(worst), first in frame \(frames)")
            #expect(!s.isMoving, "\(t.name) comes to rest")
        }
    }

    /// The app is busy as a finger flings the map: its touches wait and come all at once, one frame or two before it has gone. The map runs on as from the same
    /// fling in time, not as far as it ever could.
    @Test(arguments: [0.05, 0.1, 0.12, 0.2, 0.35]) func aFlingThatComesLateIsNoFaster(_ busy: Double) {
        let start = Self.eye([7.4474, 46.948, 17, 0, 0], [0, 0, 0, 0], SIMD2(402, 874))
        // 120 points up in 0.12 s
        let touches: [(at: Double, phase: MapHand.Phase, fingers: [MapHand.Finger])] = (0...15).map { (k: Int) in
            let phase: MapHand.Phase = k == 0 ? .start : k == 15 ? .end : .move, y = 300 - Double(k) * 8
            return (Double(k) * 0.008, phase, phase == .end ? [] : [MapHand.Finger(id: 1, at: SIMD2(200, y))])
        }
        func way(_ busy: ClosedRange<Double>?) -> Double {
            var s = MapSteer(start), k = 0
            for n in 1...240 {
                let now = Double(n) / 60
                if busy?.contains(now) == true { continue }
                while k < touches.count, touches[k].at <= now {
                    s.touch(touches[k].phase, touches[k].fingers, at: touches[k].at)
                    k += 1
                    // (they come one after the other, with frames between them)
                    if busy != nil, k % 7 == 0 { break }
                }
                s.step(to: now)
            }
            return abs(s.eye.place.y - start.place.y) * MapZoom.tile * exp2(17)
        }
        let inTime = way(nil)
        let late = way(0.02...busy)
        #expect(inTime > 120 && inTime < 180, "120 under the finger and a little of its own")
        // (measured over other frames it is not quite the same; as fast as it can be it would go 1300)
        #expect(abs(late - inTime) < 50, "a fling that comes late goes as far")
    }

    /// What is under a point lies under it, however the map lies.
    @Test func thePointOfAPlaceIsWhereThePlaceIs() {
        let eye = Self.eye([7.4474, 46.948, 15.3, 30, 45], [60, 0, 280, 0], SIMD2(402, 874))
        for p in [SIMD2(10.0, 20.0), SIMD2(390, 100), SIMD2(200, 800)] {
            let q = eye.point(of: eye.place(at: p)), d = q - p
            #expect(abs(d.x) < 1e-6 && abs(d.y) < 1e-6)
        }
    }

    /// With Reduce Motion the map stops where the finger lets go, and is where it is sent at once.
    @Test func calmItDoesNotRunOn() {
        var s = MapSteer(Self.eye([7.4474, 46.948, 15, 0, 0], [0, 0, 0, 0], SIMD2(402, 874)))
        s.isCalm = true
        s.touch(.start, [.init(id: 1, at: SIMD2(300, 600))], at: 0)
        for n in 1...8 { s.touch(.move, [.init(id: 1, at: SIMD2(300, 600 - 40 * Double(n)))], at: Double(n) / 60); s.step(to: Double(n) / 60) }
        s.touch(.end, [], at: 0.14)
        s.step(to: 0.15)
        #expect(!s.isMoving)
        s.go(.init(zoom: 12), at: 1)
        #expect(s.eye.zoom == 12 && !s.isMoving)
    }

    /// A journey from Paris to Lyon: the map has all of it while journeys may be abroad, also where it was on its way there before, and is back at home after.
    @Test func theMapGoesAbroadWithAJourney() throws {
        let size = SIMD2(402.0, 874), edges = SIMD4(60.0, 0, 300, 0), ends = [Self.at(2.3735, 48.8443), Self.at(4.8594, 45.7606)]
        let box = try #require(GeoBox(ends.map(MapEye.coordinate))), to = MapFit.camera(for: box, free: CGSize(width: size.x, height: size.y - 400), maxZoom: 14)
        func isWhole(_ e: MapEye) -> Bool { ends.map(e.point).allSatisfy { $0.x > 0 && $0.x < size.x && $0.y > 60 && $0.y < size.y - 300 } }
        for late in [false, true] {
            var s = MapSteer(Self.eye([7.4474, 46.948, 8, 0, 0], [60, 0, 300, 0], size))
            let goal = MapGlide.Goal(place: MapEye.square(to.center), zoom: to.zoom, edges: edges)
            if !late { s.set(land: MapEye.abroad) }
            s.fly(goal, at: 0, takes: 0.7)
            for n in 1...60 {
                if late, n == 20 { s.set(land: MapEye.abroad); s.aim(goal) }
                s.step(to: Double(n) / 60)
            }
            #expect(!s.isMoving && isWhole(s.eye), "late \(late): \(s.eye)")
            s.set(land: MapEye.home)
            let west = s.eye.place(at: SIMD2(0, s.eye.middle.y)).x
            #expect(!isWhole(s.eye) && west >= Self.at(MapEye.home.west, 47).x - 1e-9)
        }
        // (without a journey it ends where it did)
        var s = MapSteer(Self.eye([7.4474, 46.948, 8, 0, 0], [60, 0, 300, 0], size))
        s.fly(.init(place: MapEye.square(to.center), zoom: to.zoom), at: 0, takes: 0.7)
        s.step(to: 1)
        #expect(!isWhole(s.eye))
    }

    /// The sheet moves while the map is on its way: it goes on without a jump, and is there at the same moment, in the middle of what is free then.
    @Test func aMoveGoesOnToAnotherEnd() {
        for flies in [false, true] {
            var s = MapSteer(Self.eye([7.4474, 46.948, 15, 0, 0], [60, 0, 100, 0], SIMD2(402, 874)))
            let end = flies ? Self.at(7.5886, 47.5476) : Self.at(7.449, 46.949)
            if flies { s.fly(.init(place: end, zoom: 14), at: 0, takes: 1) } else { s.go(.init(place: end, zoom: 14), at: 0, takes: 1) }
            var before = s.eye
            for n in 1...60 {
                if n > 20, n < 50 { s.aim(.init(place: end, zoom: 14, edges: SIMD4(60, 0, 100 + 10 * Double(n - 20), 0))) }
                s.step(to: Double(n) / 60)
                if !flies { let d = s.eye.point(of: before.place) - before.middle; #expect(abs(d.x) + abs(d.y) < 60) }
                before = s.eye
            }
            let d = s.eye.point(of: end) - s.eye.middle
            #expect(!s.isMoving && s.eye.edges[2] == 390 && abs(d.x) + abs(d.y) < 0.01)
        }
    }

    /// The app is busy, and all of a short move comes between two frames: the step says what they moved, and with how many fingers, though they are gone.
    @Test func aMoveBetweenTwoFramesIsTold() {
        for n in [1, 2] {
            var s = MapSteer(Self.eye([7.4474, 46.948, 15, 0, 0], [0, 0, 0, 0], SIMD2(402, 874)))
            func all(_ y: Double) -> [MapHand.Finger] { (0..<n).map { .init(id: $0, at: SIMD2(150 + 100 * Double($0), y)) } }
            s.touch(.start, all(300), at: 0)
            s.touch(.move, all(340), at: 0.005)
            s.touch(.end, [], at: 0.01)
            #expect(s.step(to: 0.1) && s.began == [.drag] && s.dragging == n && s.moving.isEmpty)
            s.step(to: 0.12)
            #expect(s.began.isEmpty, "once")
        }
    }

    /// Two fingers pinch and go there and back meanwhile: let go, the map runs on nearer, and goes nowhere. Nor is there no telling where, however close they were.
    @Test func aPinchThatGoesNowhereStaysOnTheMap() {
        for wide in [[50.0, 70, 90, 110], [0, 0, 40, 110]] {
            var s = MapSteer(Self.eye([7.4474, 46.948, 15, 0, 0], [0, 0, 0, 0], SIMD2(402, 874)))
            for (n, x) in [200.0, 210, 220, 210].enumerated() {
                let t = Double(n) / 60
                s.touch(n == 0 ? .start : .move, [.init(id: 1, at: SIMD2(x - wide[n], 400)), .init(id: 2, at: SIMD2(x + wide[n], 400))], at: t)
                s.step(to: t + 0.001)
            }
            s.touch(.end, [], at: 0.055)
            for n in 4...900 { s.step(to: Double(n) / 60) }
            #expect(!s.isMoving && s.eye.zoom > 15.5 && s.eye.zoom.isFinite && s.eye.place.x.isFinite && s.eye.place.y.isFinite, "\(s.eye)")
        }
    }

    /// Two fingers tap with Reduce Motion on: it is a step out with the next frame, which has to be drawn.
    @Test func twoFingersTapAStepOutAtOnce() {
        var s = MapSteer(Self.eye([7.4474, 46.948, 15, 0, 0], [0, 0, 0, 0], SIMD2(402, 874)))
        s.isCalm = true
        s.touch(.start, [.init(id: 1, at: SIMD2(150, 300)), .init(id: 2, at: SIMD2(250, 300))], at: 0)
        let isOut = s.touch(.end, [], at: 0.05)
        #expect(isOut && s.isMoving)
        #expect(s.step(to: 0.06) && abs(s.eye.zoom - 14) < 1e-9 && !s.isMoving)
    }

    /// Two quick taps in one place, and no others.
    @Test func twoQuickTapsAreADoubleTap() {
        func taps(_ all: [(at: SIMD2<Double>, from: Double, to: Double, moves: Double)]) -> [Bool] {
            var d = MapDoubleTap()
            return all.map { t in
                _ = d.touch(.start, [.init(id: 1, at: t.at)], at: t.from)
                if t.moves > 0 { _ = d.touch(.move, [.init(id: 1, at: t.at + SIMD2(t.moves, 0))], at: t.from) }
                return d.touch(.end, [], at: t.to)
            }
        }
        let a = SIMD2(100.0, 100), b = SIMD2(120.0, 100), far = SIMD2(131.0, 100)
        #expect(taps([(a, 0, 0.1, 0), (b, 0.2, 0.3, 5), (a, 0.4, 0.5, 0)]) == [false, true, false])
        #expect(taps([(a, 0, 0.1, 0), (a, 0.4, 0.5, 0)]) == [false, false], "too late")
        #expect(taps([(a, 0, 0.1, 0), (far, 0.2, 0.3, 0)]) == [false, false], "elsewhere")
        #expect(taps([(a, 0, 0.1, 0), (a, 0.2, 0.3, 11)]) == [false, false], "it moved")
        #expect(taps([(a, 0, 0.31, 0), (a, 0.4, 0.5, 0)]) == [false, false], "it was held")
    }
}
