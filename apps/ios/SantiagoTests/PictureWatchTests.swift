// LOGIC_TEST
import Testing
@testable import Santiago

struct PictureWatchTests {
    private typealias Tile = PictureWatch.Tile
    private enum Step { case ask(Double, Tile = a), fail(Double, Tile = a), look(Double), unseen(Double), back(Double),
                             kept(
                                 Double,
                                 Tile = a
                             ), came(Double, Tile = a)
    }
    private enum Told: Equatable { case yes, no, say, again(Double) }

    /// The screen shows a, b and c side by side; `far` is off it. `above` is the one four zooms coarser that holds them, `near` the one two coarser.
    private static let a = Tile(x: 1600, y: 1600, z: 12), b = Tile(x: 1601, y: 1600, z: 12), c = Tile(
        x: 1602,
        y: 1600,
        z: 12
    ), far = Tile(x: 1700, y: 1600, z: 12)
    private static let near = Tile(x: 400, y: 400, z: 10), above = Tile(x: 100, y: 100, z: 8)
    private static let screen: [SIMD2<Double>] = [a, b, c].map { middle($0) }
    private static func middle(_ t: Tile) -> SIMD2<Double> {
        SIMD2(Double(t.x) + 0.5, Double(t.y) + 0.5) / 4096
    }

    /// What it answers to each question: whether it is to be looked at (again), or said now.
    private func answers(_ steps: Step...) -> [Told] {
        var watch = PictureWatch(), out: [Told] = []
        func look(_ t: Double, _ isSeen: Bool) -> Told {
            switch watch.look(at: t, isSeen: isSeen, screen: isSeen ? Self.screen : []) {
            case .nothing: .no
            case .say: .say
            case .lookAgain(let s): .again((s * 10).rounded() / 10)
            }
        }
        for s in steps {
            switch s {
            case .ask(let t, let tile): out.append(watch.asked(tile, at: t) ? .yes : .no)
            case .fail(let t, let tile): out.append(watch.failed(tile, at: t) ? .yes : .no)
            case .look(let t): out.append(look(t, true))
            case .unseen(let t): out.append(look(t, false))
            case .back(let t): out.append(watch.seen(at: t) ? .yes : .no)
            case .kept(let t, let tile): watch.came(tile, at: t, fromNetwork: false)
            case .came(let t, let tile): watch.came(tile, at: t, fromNetwork: true)
            }
        }
        return out
    }

    @Test func whereNoneComesItIsSaidOnce() {
        #expect(answers(.ask(10), .ask(10, Self.b)) == [.yes, .no], "one look for all of them")
        #expect(answers(.ask(10), .look(15), .look(16.1), .look(16.2)) == [.yes, .no, .say, .no])
        #expect(
            answers(.ask(10), .look(16.1), .ask(20, Self.b), .kept(21, Self.far), .ask(30, Self.c)) == [
                .yes,
                .say,
                .no,
                .no
            ],
            "one that was kept says nothing about the network"
        )
        #expect(
            answers(.ask(10), .look(16.1), .came(30, Self.far), .ask(40, Self.b), .look(46.1)) == [
                .yes,
                .say,
                .yes,
                .say
            ],
            "it was there, and is gone again"
        )
    }

    /// Without a network each fails at once, or is waited for in vain.
    @Test func withoutANetworkItIsSaid() {
        #expect(answers(.ask(0), .fail(0.1), .ask(0, Self.b), .fail(0.1, Self.b), .look(6.1)) == [
            .yes,
            .no,
            .no,
            .no,
            .say
        ])
        #expect(answers(.fail(0), .fail(3), .look(6.1)) == [.yes, .no, .say], "failing again does not put it off")
    }

    /// What is kept is asked for from the network too, right after it has come; that goes out only when it expires.
    @Test func whatCameFromTheCacheIsThere() {
        #expect(answers(.kept(0), .ask(0), .kept(0.1, Self.b), .ask(0.1, Self.b), .look(6.2)) == [.no, .no, .no])
        #expect(answers(.ask(0), .kept(1), .ask(1), .look(6.1)) == [.yes, .no, .no])
    }

    @Test func oneThatFailsOrIsGivenUpIsNotAll() {
        #expect(
            answers(.ask(0), .ask(0, Self.b), .came(1), .fail(2, Self.b), .look(6.1)) == [.yes, .no, .no, .no],
            "the last one fails"
        )
        #expect(
            answers(.ask(0), .came(1), .look(6.1), .ask(20, Self.c), .look(26.1)) == [.yes, .no, .yes, .no],
            "MapLibre does not say when it gives one up"
        )
        #expect(answers(.ask(0, Self.far), .look(6.1)) == [.yes, .no], "one that is not on the screen any more")
    }

    /// Moved on to where nothing comes: what is there elsewhere does not count, nor a blur.
    @Test func onlyWhatIsOnTheScreenCounts() {
        #expect(answers(.kept(0, Self.far), .ask(20), .look(26.1)) == [.yes, .say])
        #expect(answers(.kept(0, Self.above), .ask(20), .look(26.1)) == [.yes, .say])
        #expect(answers(.kept(0, Self.near), .ask(20), .look(26.1)) == [.yes, .no])
    }

    @Test func whileSomeComeItWaits() {
        #expect(answers(.ask(0), .came(4, Self.far), .look(6.1), .look(10.1)) == [.yes, .again(3.9), .say])
        #expect(
            answers(.ask(0, Self.far), .ask(4), .look(6.1), .look(10.1)) == [.yes, .no, .again(3.9), .say],
            "each has its time"
        )
        #expect(answers(.ask(0), .came(4, Self.far), .look(6.1), .came(8), .look(10.1)) == [.yes, .again(3.9), .no])
    }

    /// Asked for, then another page: it is said once the map is seen again and still nothing comes, whether MapLibre asks anew or not.
    @Test func behindAnotherPageItWaits() {
        #expect(answers(.ask(0), .unseen(6.1), .back(60), .look(66.1)) == [.yes, .no, .yes, .say])
        #expect(answers(.ask(0), .unseen(6.1), .ask(60), .back(60), .look(66.1)) == [.yes, .no, .no, .yes, .say])
        #expect(
            answers(.ask(0), .unseen(6.1), .came(30), .back(60), .look(66.1)) == [.yes, .no, .no, .no],
            "they came meanwhile"
        )
        #expect(answers(.ask(0), .back(3), .look(6.1)) == [.yes, .no, .say], "only a short look elsewhere")
        #expect(answers(.ask(0), .look(6.1), .back(60)) == [.yes, .say, .no], "it was said already")
    }

    @Test func theTimeTheAppStoodStillDoesNotCount() {
        #expect(answers(.ask(0), .look(600), .look(606.1)) == [.yes, .again(6), .say])
        #expect(answers(.ask(0), .look(600), .came(601), .look(606.1)) == [.yes, .again(6), .no])
    }
}
