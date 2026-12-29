// LOGIC_TEST
import XCTest
@testable import Santiago

/// "Update route" and "Replan" share a name (`TrackingStore`): the later one wins.
final class LiveOneByOneTests: XCTestCase {
    private var done: [String] = []
    private func work(_ word: String, _ gate: AsyncStream<Void>) -> () async -> Void {
        { [self] in
            for await _ in gate { break }
            done.append(Task.isCancelled ? "\(word) given up" : word)
        }
    }
    private func until(_ n: Int) async {
        for _ in 0 ..< 500 where done.count < n { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func testTheLaterOneWins() async {
        let tasks = OneByOne(), (gate, open) = AsyncStream<Void>.makeStream()
        tasks.run("way", isLater: true, work("take", gate))
        tasks.run("way", isLater: true, work("replan", AsyncStream { $0.finish() }))
        await until(2)
        XCTAssertEqual(done.sorted(), ["replan", "take given up"])
        XCTAssertFalse(tasks.isRunning("way"))
        open.finish()
    }

    func testAPollUnderWayIsNotStartedTwice() async {
        let tasks = OneByOne(), (gate, open) = AsyncStream<Void>.makeStream()
        tasks.run("trips", work("first", gate))
        tasks.run("trips", work("second", gate))
        XCTAssertTrue(tasks.isRunning("trips"))
        open.finish()
        await until(1)
        XCTAssertEqual(done, ["first"])
        for _ in 0 ..< 100 where tasks.isRunning("trips") { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(tasks.isRunning("trips"))
        let (never, _) = AsyncStream<Void>.makeStream()
        tasks.run("trips", work("third", never))
        tasks.cancelAll()
        await until(2)
        XCTAssertEqual(done.last, "third given up")
    }
}
