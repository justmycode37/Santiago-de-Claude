// LOGIC_TEST
import Testing
@testable import Santiago

struct PictureWatchTests {
    private enum Step { case ask(Double), look(Double), unseen(Double), back(Double), kept, came }
    private enum Told { case yes, no, say }

    /// What it answers to each question: whether it is to be looked at later, or said now.
    private func answers(_ steps: Step...) -> [Told] {
        var watch = PictureWatch(), out: [Told] = []
        func told(_ a: PictureWatch.Answer) -> Told { a == .say ? .say : a == .lookAgain ? .yes : .no }
        for s in steps {
            switch s {
            case .ask(let t): out.append(watch.asked(at: t) ? .yes : .no)
            case .look(let t): out.append(told(watch.look(at: t, isSeen: true)))
            case .unseen(let t): out.append(told(watch.look(at: t, isSeen: false)))
            case .back(let t): out.append(watch.seen(at: t) ? .yes : .no)
            case .kept: watch.came(fromNetwork: false)
            case .came: watch.came(fromNetwork: true)
            }
        }
        return out
    }

    @Test func whereNoneComesItIsSaidOnce() {
        #expect(answers(.ask(10), .ask(11)) == [.yes, .no], "one look for all of them")
        #expect(answers(.ask(10), .look(15), .look(16.1), .look(16.2)) == [.yes, .no, .say, .no])
        #expect(answers(.ask(10), .look(16.1), .ask(20), .kept, .ask(30)) == [.yes, .say, .no, .no], "one that was kept says nothing about the network")
        #expect(answers(.ask(10), .look(16.1), .came, .ask(40), .look(46.1)) == [.yes, .say, .yes, .say], "it was there, and is gone again")
    }

    @Test func onePictureIsEnough() {
        #expect(answers(.ask(0), .came, .look(7)) == [.yes, .no])
        #expect(answers(.ask(0), .came, .ask(8), .look(9), .look(14.1)) == [.yes, .yes, .no, .say], "the next are looked at by themselves")
    }

    /// Asked for, then another page: it is said once the map is seen again and still nothing comes, whether MapLibre asks anew or not.
    @Test func behindAnotherPageItWaits() {
        #expect(answers(.ask(0), .unseen(6.1), .back(60), .look(66.1)) == [.yes, .no, .yes, .say])
        #expect(answers(.ask(0), .unseen(6.1), .ask(60), .back(60), .look(66.1)) == [.yes, .no, .yes, .no, .say])
        #expect(answers(.ask(0), .unseen(6.1), .came, .back(60), .look(66.1)) == [.yes, .no, .no, .no], "they came meanwhile")
        #expect(answers(.ask(0), .back(3), .look(6.1)) == [.yes, .no, .say], "only a short look elsewhere")
        #expect(answers(.ask(0), .look(6.1), .back(60)) == [.yes, .say, .no], "it was said already")
    }

    @Test func theTimeTheAppStoodStillDoesNotCount() {
        #expect(answers(.ask(0), .look(600), .look(606.1)) == [.yes, .yes, .say])
        #expect(answers(.ask(0), .look(600), .came, .look(606.1)) == [.yes, .yes, .no])
    }
}
