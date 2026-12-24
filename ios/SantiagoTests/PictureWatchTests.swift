// LOGIC_TEST
import Testing
@testable import Santiago

struct PictureWatchTests {
    private enum Step { case ask(Double), look(Double), kept, came }

    /// What it answers to each question and each look.
    private func answers(_ steps: Step...) -> [Bool] {
        var watch = PictureWatch(), out: [Bool] = []
        for s in steps {
            switch s {
            case .ask(let t): out.append(watch.asked(at: t))
            case .look(let t): out.append(watch.isDue(at: t))
            case .kept: watch.came(fromNetwork: false)
            case .came: watch.came(fromNetwork: true)
            }
        }
        return out
    }

    @Test func whereNoneComesItIsSaidOnce() {
        #expect(answers(.ask(10), .ask(11)) == [true, false], "one look for all of them")
        #expect(answers(.ask(10), .look(15), .look(16.1), .look(16.2)) == [true, false, true, false])
        #expect(answers(.ask(10), .look(16.1), .ask(20), .kept, .ask(30)) == [true, true, false, false], "one that was kept says nothing about the network")
        #expect(answers(.ask(10), .look(16.1), .came, .ask(40), .look(46.1)) == [true, true, true, true], "it was there, and is gone again")
    }

    @Test func onePictureIsEnough() {
        #expect(answers(.ask(0), .came, .look(7)) == [true, false])
        #expect(answers(.ask(0), .came, .ask(8), .look(9), .look(14.1)) == [true, true, false, true], "the next are looked at by themselves")
    }

    @Test func theTimeTheAppWasAwayDoesNotCount() {
        #expect(answers(.ask(0), .look(600), .ask(601), .look(607.1)) == [true, false, true, true])
    }
}
