// LOGIC_TEST
import CoreLocation
import Testing
@testable import Santiago

/// The camera on its way: nothing it does jumps.
struct MapDollyTests {
    private static let zoom = 16.0, rate = 1 / 60.0
    private static func at(_ east: Double, _ north: Double = 0) -> CLLocationCoordinate2D {
        LiveGeo.offset(
            .init(latitude: 46.95, longitude: 7.44),
            east: east,
            north: north
        )
    }
    private static func shot(_ east: Double, zoom: Double = zoom, heading: Double = 0) -> MapShot {
        MapShot(
            center: at(east),
            zoom: zoom,
            heading: heading,
            pitch: 0
        )
    }
    private static func metres(_ s: MapShot) -> Double {
        LiveGeo.xy(s.center, from: at(0)).x
    }
    private static func points(_ metres: Double) -> Double {
        metres / MapZoom
            .metresPerPoint(zoom: zoom, latitude: 46.95)
    }

    /// The camera east of the start, m, frame by frame, and the most it changes its pace by from one frame to the next, in points.
    private func film(_ d: inout MapDolly, from t0: Double, seconds: Double,
                      _ place: (Double) -> Double?) -> (at: [Double], jolt: Double)
    {
        var all: [Double] = [Self.metres(d.shot)], t = t0
        while t < t0 + seconds - 1e-9 {
            t += Self.rate
            d.move(to: t, place: place(t).map { Self.at($0) })
            all.append(Self.metres(d.shot))
        }
        let steps = zip(all, all.dropFirst()).map { $1 - $0 },
            jolts = zip(steps, steps.dropFirst()).map { abs($1 - $0) }
        return (all, Self.points(jolts.max() ?? 0))
    }

    @Test func aMoveComesToItsPlaceWithoutSwinging() {
        var d = MapDolly(Self.shot(0), insets: .zero, at: 0)
        d.go(to: Self.shot(200, zoom: 17, heading: 350), takes: 0.6, evenly: false)
        let f = film(&d, from: 0, seconds: 1.2) { _ in nil }
        #expect(abs(f.at.last! - 200) < 0.2 && f.at.max()! < 200.01 && d.isThere)
        #expect(abs(d.shot.zoom - 17) < 0.001 && abs(d.shot.heading - 350) < 0.05, "the short way round")
    }

    /// A train at 35 m/s: once the camera is with it, it stays with it to a hundredth of a point.
    @Test func whatIsFollowedStaysOnItsPlace() {
        var d = MapDolly(Self.shot(-150), insets: .zero, at: 0)
        d.goAlong(zoom: Self.zoom, heading: 0, pitch: 0, takes: 0.9)
        let start = film(&d, from: 0, seconds: 2) { 35 * $0 }
        #expect(start.jolt < 3)
        let f = film(&d, from: 2, seconds: 3) { 35 * $0 }
        #expect(abs(f.at.last! - 35 * 5) < 0.02 && f.jolt < 0.02)
    }

    /// An answer has it 40 m further on: the camera does not jump with it, and is there soon.
    @Test func aCorrectionEasesIn() {
        var d = MapDolly(Self.shot(0), insets: .zero, at: 0)
        d.goAlong(zoom: Self.zoom, heading: 0, pitch: 0, takes: 0.9)
        func place(_ t: Double) -> Double {
            20 * t + (t > 3 ? 40 : 0)
        }
        let f = film(&d, from: 0, seconds: 6, place)
        #expect(f.jolt < 1 && abs(f.at.last! - place(6)) < 0.05)
    }

    @Test func itHaltsSoftlyTheWayItGoes() {
        var d = MapDolly(Self.shot(0), insets: .zero, at: 0)
        d.goAlong(zoom: Self.zoom, heading: 0, pitch: 0, takes: 0.9)
        _ = film(&d, from: 0, seconds: 3) { 30 * $0 }
        d.halt()
        let f = film(&d, from: 3, seconds: 1.5) { _ in nil }
        #expect(!d.goesAlong && f.jolt < 0.2 && f.at.last! > 90 && f.at.last! < 96)
        #expect(zip(f.at, f.at.dropFirst()).allSatisfy { $0 <= $1 + 1e-9 }, "never back")
    }

    /// The sheet goes up while a vehicle is followed: its place on the screen moves softly, and it stays on it.
    @Test func theSheetMovesThePlaceSoftly() {
        var d = MapDolly(Self.shot(0), insets: SIMD4(60, 0, 100, 0), at: 0)
        d.goAlong(zoom: Self.zoom, heading: 0, pitch: 0, takes: 0.9)
        _ = film(&d, from: 0, seconds: 3) { 20 * $0 }
        d.set(insets: SIMD4(60, 0, 450, 0))
        var feet = [d.insets[2]], t = 3.0
        for _ in 0 ..< 60 { t += Self.rate; d.move(to: t, place: Self.at(20 * t)); feet.append(d.insets[2]) }
        #expect(feet[0] == 100 && abs(feet.last! - 450) < 0.2 && zip(feet, feet.dropFirst())
            .allSatisfy { $1 >= $0 && $1 - $0 < 30 })
        #expect(abs(Self.metres(d.shot) - 20 * t) < 0.05)
    }

    /// The sheet's page takes a while to be made: the frame after it is no jump, and the vehicle is on its place in it.
    @Test func aLongFrameIsNoJump() {
        var d = MapDolly(Self.shot(0), insets: SIMD4(60, 0, 100, 0), at: 0)
        d.goAlong(zoom: Self.zoom, heading: 0, pitch: 0, takes: 0.9)
        _ = film(&d, from: 0, seconds: 3) { 20 * $0 }
        d.set(insets: SIMD4(60, 0, 450, 0))
        d.move(to: 3.4, place: Self.at(68))
        #expect(d.insets[2] < 140 && abs(Self.metres(d.shot) - 68) < 0.05)
    }

    /// What follows the traveller sends it on again and again: an even pace, there in time.
    @Test func evenMovesGoOnFromOneToTheNext() {
        var d = MapDolly(Self.shot(0), insets: .zero, at: 0), all: [Double] = [0]
        for k in 1 ... 8 {
            d.go(to: Self.shot(10 * Double(k)), takes: 1, evenly: true)
            all += film(&d, from: Double(k - 1), seconds: 1) { _ in nil }.at.dropFirst()
            #expect(abs(all.last! - 10 * Double(k)) < 0.1)
        }
        let steps = zip(all, all.dropFirst()).map { $1 - $0 }
        #expect(steps.dropFirst(60).allSatisfy { abs($0 - 10.0 / 60) < 0.01 })
    }

    @Test func withReduceMotionNothingGlidesThere() {
        var d = MapDolly(Self.shot(-100), insets: .zero, at: 0)
        d.isCalm = true
        d.goAlong(zoom: 17, heading: 0, pitch: 0, takes: 0.9)
        d.move(to: 0.02, place: Self.at(5))
        #expect(abs(Self.metres(d.shot) - 5) < 0.01 && d.shot.zoom == 17)
        d.set(insets: SIMD4(0, 0, 300, 0))
        #expect(d.insets[2] == 300)
    }

    /// Seen again, and nobody knows yet where the vehicle is: once somebody does the camera is there in one frame, however far that is.
    @Test func whoWaitedForThePlaceIsThereAtOnce() {
        var d = MapDolly(Self.shot(0), insets: .zero, at: 0)
        d.isCalm = true
        d.goAlong(zoom: Self.zoom, heading: 0, pitch: 0, takes: 0.9)
        d.move(to: 0.02)
        d.move(to: 0.04)
        #expect(abs(Self.metres(d.shot)) < 0.01)
        d.move(to: 0.06, place: Self.at(5000))
        #expect(abs(Self.metres(d.shot) - 5000) < 0.1)
    }

    /// Out of the way of a mountain and back: softly, without a word to the zoom that was chosen, and counted by nobody who asks whether it is with the vehicle. Let go there, it stays there.
    @Test func itGoesOutOfTheWayAndComesBack() {
        var d = MapDolly(Self.shot(0), insets: .zero, at: 0), t = 0.0
        d.goAlong(zoom: Self.zoom, heading: 0, pitch: 45, takes: 0.9)
        func run(_ seconds: Double) -> [Double] {
            (0 ..< Int(seconds * 60)).map { _ in t += Self.rate; d.move(
                to: t,
                place: Self.at(20 * t)
            ); return d.shot.zoom }
        }
        _ = run(2)
        d.set(lift: 1.2, takes: 1.5)
        let out = run(3), steps = zip(out, out.dropFirst()).map { $0 - $1 }
        #expect(steps
            .allSatisfy { $0 > -1e-9 && $0 < 0.04 } && abs(out.last! - Self.zoom + 1.2) < 0.001 && abs(d.lift - 1.2) <
            0.001)
        #expect(abs(d.pace.x - 20) < 0.1 && abs(d.pace.y) < 0.1)
        d.set(lift: 0, takes: 1.5)
        #expect(d.isBeside && !d.isThere)
        #expect(abs(run(3).last! - Self.zoom) < 0.001)
        // (a finger had it meanwhile: a new one goes on from what is seen)
        #expect(abs(MapDolly(Self.shot(0, zoom: 15), insets: .zero, lift: 1, at: 0).shot.zoom - 15) < 1e-9)
        d.set(lift: 1, takes: 0)
        #expect(abs(d.shot.zoom - Self.zoom + 1) < 0.001)
        d.halt()
        #expect(abs(run(2).last! - Self.zoom + 1) < 0.001 && d.lift == 0)
    }

    /// The app was away for a while.
    @Test func afterAPauseItIsWhereItBelongs() {
        var d = MapDolly(Self.shot(0), insets: .zero, at: 0)
        d.goAlong(zoom: Self.zoom, heading: 0, pitch: 0, takes: 0.9)
        _ = film(&d, from: 0, seconds: 1) { 30 * $0 }
        d.move(to: 60, place: Self.at(1800))
        #expect(abs(Self.metres(d.shot) - 1800) < 0.01)
    }
}
