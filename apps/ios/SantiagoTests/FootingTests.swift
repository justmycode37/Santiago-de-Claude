// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// On what the traveller's dot stands (`Footing`): a valley 30 m deep, 200 m wide, and a bridge over it from west to east.
nonisolated struct FootingTests {
    private static let west = CLLocationCoordinate2D(latitude: 46.954, longitude: 7.44)
    private static func at(_ x: Double, _ y: Double = 0) -> CLLocationCoordinate2D {
        LiveGeo.offset(
            west,
            east: x,
            north: y
        )
    }
    private static func land(_ x: Double) -> Double {
        (100 ..< 300).contains(x) ? 530 : 560
    }
    /// What there is there; the deck only within 4 m of its middle, and up to 8 m beside it for whoever goes along it.
    private static func places(_ x: Double, _ y: Double = 0, along: Bool = true,
                               _ way: WorldWay = .rail) -> [Footing.Place]
    {
        var out = [Footing.Place(on: .land, sea: land(x), at: at(x, y))]
        if (95 ..< 305).contains(x), abs(y) < (along ? 12 : 4) { out.append(.init(
            on: .deck,
            way: way,
            sea: 560.5,
            at: at(x, min(3, max(-3, y)))
        )) }
        return out
    }
    /// - Parameter y: how far beside the bridge's middle each fix is
    private static func go(
        _ xs: some Sequence<Double>,
        speed: Double,
        y: (Int) -> Double = { _ in 0 },
        way: WorldWay = .rail,
        _ change: (inout Footing.Fix, Int) -> Void = { _, _ in }
    ) -> [Footing.Place] {
        var f = Footing()
        return xs.enumerated().compactMap { i, x in
            var fix = Footing.Fix(at: at(x, y(i)), time: Double(i), speed: speed)
            change(&fix, i)
            return f.take(fix, places(x, y(i), way))
        }
    }

    @Test func aTrainGoesOverTheBridgeAndNotThroughTheValley() {
        for goes in [Footing.Goes.rides(.rail), nil] {
            let on = Self
                .go(stride(from: 0, to: 400, by: 20), speed: 20, y: { $0 % 2 == 0 ? 7 : -6 }) { f, _ in f.goes = goes }
            #expect(on.count == 20 && on.allSatisfy { $0.sea >= 560 }, "\(on.map(\.sea))")
            #expect(
                on[10].on == .deck && LiveGeo.distM(on[10].at, Self.at(200)) < 3.5,
                "and stands on it, not in the air beside it"
            )
        }
    }

    @Test func whoWalksOverABridgeIsOnItAndWhoWalksAlongTheRiverUnderIt() {
        #expect(Self.go(stride(from: 60, to: 340, by: 1.4), speed: 1.4, way: .path).allSatisfy { $0.sea >= 560 })
        // across, under it: from the south to the north
        var f = Footing()
        let under = stride(from: -60.0, to: 60, by: 1.4).enumerated().map { i, y in f.take(
            .init(at: Self.at(200, y), time: Double(i), speed: 1.4),
            Self.places(200, y, along: false, .path)
        )! }
        #expect(under.allSatisfy { $0.sea == 530 })
        // and whoever stops there does not come up after a while
        let stay = (0 ..< 120).map { i in f.take(
            .init(at: Self.at(200, i % 2 == 0 ? 1 : -2), time: 90 + Double(i), speed: 0),
            Self.places(200, 0, along: false, .path)
        )! }
        #expect(stay.allSatisfy { $0.sea == 530 })
    }

    @Test func theFirstFixGoesByWhatIsLikeliest() {
        func first(_ way: WorldWay, _ change: (inout Footing.Fix) -> Void) -> Footing.On? {
            Self.go(
                [200],
                speed: 0,
                way: way
            ) { f, _ in change(&f) }.first?.on
        }
        #expect(first(.rail) { $0.speed = 0 } == .land, "nobody stands on a railway bridge")
        #expect(first(.rail) { $0.speed = 18 } == .deck)
        #expect(first(.rail) { $0.goes = .rides(.rail) } == .deck, "a train that waits on it")
        #expect(
            first(.path) { _ in } == .land && first(.road) { _ in } == .land,
            "on foot, and nothing says how they came there: under it"
        )
        #expect(first(.path) { $0.goes = .walks(under: false) } == .deck, "their way leads over it")
        #expect(first(.road) { $0.speed = 14 } == .deck)
        #expect(first(.path) { ($0.altitude, $0.vertical) = (532, 4) } == .land)
        #expect(first(.rail) { ($0.altitude, $0.vertical) = (561, 4) } == .deck)
        #expect(first(.path) { ($0.altitude, $0.vertical) = (561, 4) } == .deck)
        #expect(
            first(.path) { ($0.altitude, $0.vertical) = (561, 40) } == .land,
            "a height that is only guessed says nothing"
        )
    }

    /// A footbridge over a brook: nobody is under it.
    @Test func overABrookOneIsOnTheBridge() {
        var f = Footing()
        #expect(f.take(
            .init(at: Self.at(200), time: 0, speed: 0),
            [.init(on: .land, sea: 557.5, at: Self.at(200)), .init(on: .deck, way: .path, sea: 560, at: Self.at(200))]
        )?.on == .deck)
    }

    /// Begun wrongly it comes right by the height, once; a height that jumps about does not make the dot jump.
    @Test func itNeverGoesToAndFro() {
        let right = Self.go((0 ..< 60).map { _ in 200 }, speed: 0, way: .path) { f, i in if i > 0 { (
            f.altitude,
            f.vertical
        ) = (560, 5) } }.map(\.sea)
        #expect(
            right.first == 530 && right.last == 560.5 && zip(right, right.dropFirst()).count { $0 != $1 } == 1,
            "\(right)"
        )
        let noisy = Self.go((0 ..< 200).map { _ in 200 }, speed: 0, way: .path) { f, i in (f.altitude, f.vertical) = (
            i % 3 == 0 ? 530 : 556,
            9
        ) }.map(\.sea)
        #expect(zip(noisy, noisy.dropFirst()).count { $0 != $1 } <= 1, "\(noisy)")
    }

    @Test func onARideItIsTheRidesOwnLine() {
        var f = Footing()
        let fix = Footing.Fix(at: Self.at(200, 14), time: 0, accuracy: 20, speed: 0, goes: .rides(.rail))
        let on = f.take(fix, Self.places(200, 14) + [.init(on: .ride, way: .rail, sea: 540, at: Self.at(200))])
        #expect(on?.on == .ride && on?.sea == 540)
        // off the train, on foot: at the height they were
        let next = f.take(
            .init(at: Self.at(200), time: 1, speed: 1, goes: .walks(under: false)),
            Self.places(200, 0, .rail) + [.init(on: .rails, way: .rail, sea: 540, at: Self.at(200))]
        )
        #expect(next?.sea == 540)
    }

    @Test func aHeightThatIsAnotherAtOnceIsGoneToSoftly() {
        var h = SteadyHeight()
        #expect(h.set(500, now: 0) == 500 && !h.isMoving(0))
        #expect(h.set(500.4, now: 0.02) == 500.4, "a slope is followed as it is")
        let up = stride(from: 0.04, through: 0.7, by: 0.02).map { h.set(530, now: $0)! }
        #expect(up.first! < 501 && up.last! == 530 && zip(up, up.dropFirst()).allSatisfy { $1 >= $0 && $1 - $0 < 2.5 })
        #expect(h.set(nil, now: 0.8) == 530, "where nothing is known it stays")
        #expect(h.set(500, isCalm: true, now: 0.9) == 500)
    }
}
