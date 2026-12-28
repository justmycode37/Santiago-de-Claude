import XCTest
@testable import Santiago

/// When the stations in memory are let go of.
final class StationMemoryTests: XCTestCase {
    private final class Released { var all: [String?] = [] }
    private let released = Released()
    private func memory(away: Duration) -> StationMemory {
        StationMemory(away: away) { [released] in
            released.all.append($0)
        }
    }
    private func post(_ name: Notification.Name) {
        NotificationCenter.default.post(name: name, object: nil)
    }
    private func wait(for n: Int) async throws {
        for _ in 0 ..< 400 where released.all.count < n { try await Task.sleep(for: .milliseconds(5)) }
    }

    func testAWarningLetsGoAtOnceButForTheStationOnScreen() async throws {
        let m = memory(away: .seconds(600))
        post(UIApplication.didReceiveMemoryWarningNotification)
        try await wait(for: 1)
        m.shown = "8507000"
        post(UIApplication.didReceiveMemoryWarningNotification)
        try await wait(for: 2)
        XCTAssertEqual(released.all, [nil, "8507000"])
    }

    func testAWhileOutOfSightLetsGo() async throws {
        let m = memory(away: .milliseconds(1))
        m.shown = "bern"
        post(UIApplication.didEnterBackgroundNotification)
        try await wait(for: 1)
        XCTAssertEqual(released.all, ["bern"])
        post(UIApplication.willEnterForegroundNotification)
    }

    func testBackSoonNothingIsLetGo() async throws {
        let m = memory(away: .milliseconds(150))
        post(UIApplication.didEnterBackgroundNotification)
        post(UIApplication.willEnterForegroundNotification)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(released.all, [])
        XCTAssertNil(m.shown)
    }
}
