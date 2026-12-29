// LOGIC_TEST
import Testing
@testable import Santiago

struct SignGroundTests {
    /// Lucerne: the coarse land is 28 m too high.
    @Test func goesSoftlyToWhereTheFinerLandIs() throws {
        var g = SignGround(sea: 462)
        #expect(g.seen(at: 5) == 462 && !g.isMoving(at: 5))
        g.set(sea: 434, softly: true, at: 10)
        #expect(g.seen(at: 10) == 462 && g.isMoving(at: 10))
        var last = 462.0
        for k in 1 ... 18 {
            let now = try #require(g.seen(at: 10 + Double(k) / 60))
            #expect(now <= last && last - now < 3, "no step in any frame")
            last = now
        }
        #expect(g.seen(at: 10.31) == 434 && !g.isMoving(at: 10.31))
    }

    /// Finer land still comes while it is on its way: it goes on from where it is.
    @Test func goesOnFromWhereItIs() throws {
        var g = SignGround(sea: 462)
        g.set(sea: 434, softly: true, at: 0)
        let half = try #require(g.seen(at: 0.15))
        g.set(sea: 436, softly: true, at: 0.15)
        #expect(abs(try #require(g.seen(at: 0.15)) - half) < 0.001 && g.seen(at: 0.5) == 436)
    }

    /// Tiles go on coming in with the same height here: it does not begin anew with each.
    @Test func theSameHeightAgainChangesNothing() throws {
        var g = SignGround(sea: 462), alone = g
        g.set(sea: 434, softly: true, at: 0)
        alone.set(sea: 434, softly: true, at: 0)
        for k in 1 ... 29 {
            let now = Double(k) / 100
            g.set(sea: 434, softly: true, at: now)
            #expect(g.seen(at: now) == alone.seen(at: now) && g.isMoving(at: now))
        }
        #expect(g.seen(at: 0.3) == 434 && !g.isMoving(at: 0.3))
    }

    @Test func isThereAtOnceWhereNothingIsToMove() {
        var g = SignGround(sea: 462)
        g.set(sea: 434, softly: false, at: 0)
        #expect(g.seen(at: 0) == 434 && !g.isMoving(at: 0))
        g.set(sea: nil, softly: true, at: 1)
        #expect(g.seen(at: 1) == nil)
        g.set(sea: 500, softly: true, at: 2)
        #expect(g.seen(at: 2) == 500 && !g.isMoving(at: 2))
    }
}
