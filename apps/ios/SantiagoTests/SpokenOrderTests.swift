// LOGIC_TEST
import CoreLocation
import Testing
@testable import Santiago

struct SpokenOrderTests {
    private static let hb = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
    private static func view(
        east: Double = 0,
        zoom: Double = 16,
        heading: Double = 0,
        pitch: Double = 0,
        follows: String? = nil
    ) -> SpokenOrder.View {
        SpokenOrder.View(
            center: LiveGeo.offset(hb, east: east, north: 0),
            zoom: zoom,
            heading: heading,
            pitch: pitch,
            metresPerPoint: 0.8,
            follows: follows
        )
    }

    /// Sorted for the map in the middle: a, b, c.
    private static func sorted(_ v: SpokenOrder.View = view()) -> SpokenOrder {
        var o = SpokenOrder()
        o.rests(at: v)
        #expect(o.take(["c": 90, "a": 10, "b": 50]) == ["a", "b", "c"])
        return o
    }

    @Test func thoseThatPassEachOtherKeepTheirPlaces() {
        var o = Self.sorted()
        #expect(o.take(["a": 70, "b": 40, "c": 5]) == ["a", "b", "c"])
        // (the map asked for a layout and came to rest where it was)
        o.rests(at: Self.view(east: 1))
        #expect(o.take(["a": 90, "b": 20, "c": 1]) == ["a", "b", "c"])
    }

    @Test func oneThatLeavesMovesNobodyAndNewOnesComeLast() {
        var o = Self.sorted()
        #expect(o.take(["a": 10, "c": 90]) == ["a", "c"])
        #expect(o.take(["a": 10, "c": 90, "e": 3, "d": 1]) == ["a", "c", "d", "e"])
        // back again it is a new one
        #expect(o.take(["a": 10, "b": 2, "c": 90, "d": 1, "e": 3]) == ["a", "c", "d", "e", "b"])
    }

    @Test func theMapMovedSortsAnewOnce() {
        let now = ["a": 70.0, "b": 40, "c": 5]
        for v in [Self.view(east: 40), Self.view(zoom: 17), Self.view(heading: 350), Self.view(pitch: 45)] {
            var o = Self.sorted()
            // under way it is the order it was
            #expect(o.take(now) == ["a", "b", "c"])
            o.rests(at: v)
            #expect(o.take(now) == ["c", "b", "a"])
            o.rests(at: v)
            #expect(o.take(["a": 1, "b": 2, "c": 3]) == ["c", "b", "a"])
        }
    }

    @Test func manySmallStepsAreAMoveToo() {
        var o = Self.sorted()
        for east in [3.0, 6, 9] { o.rests(at: Self.view(east: east)) }
        #expect(o.take(["a": 70, "b": 40, "c": 5]) == ["c", "b", "a"])
    }

    @Test func anEmptyListIsSortedAnew() {
        var o = Self.sorted()
        #expect(o.take([:]).isEmpty)
        #expect(o.take(["a": 70, "b": 40, "c": 5]) == ["c", "b", "a"])
    }

    @Test func glidingAlongWithSomethingIsNoMove() {
        var o = Self.sorted(Self.view(follows: "a"))
        let now = ["a": 70.0, "b": 40, "c": 5]
        for s in 1 ... 20 { o.rests(at: Self.view(
            east: Double(s) * 30,
            zoom: 16.2,
            heading: Double(s) * 4,
            follows: "a"
        )) }
        #expect(o.take(now) == ["a", "b", "c"])
        // nearer by hand, on to another one, or let go of
        for v in [Self.view(zoom: 17, follows: "a"), Self.view(follows: "b"), Self.view()] {
            var o = o
            o.rests(at: v)
            #expect(o.take(now) == ["c", "b", "a"])
        }
    }
}
