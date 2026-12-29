import XCTest
@testable import Santiago

/// Runs in the app part of mac-tests.sh. Speed is recorded separately from the deterministic fidelity gate.
final class BernGeometryTests: XCTestCase {
    func testBernOverviewAndLowerFloor() async throws {
        #if DEBUG && targetEnvironment(simulator)
            let ran = try await StationScenes.benchmark(rustFirst: false)
            XCTAssertTrue(ran, "The simulator comparison needs the engine built by mac-tests.sh")
        #else
            throw XCTSkip("Use the simulator benchmark build or the station-bern debug scene on the phone.")
        #endif
    }
}
