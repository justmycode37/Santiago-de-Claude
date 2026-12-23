// LOGIC_TEST
import XCTest
@testable import Santiago

/// The engine's walking directions, taken apart and put together again. (Without the app's strings files each part is its
/// English, so a sentence that is understood comes back as it was.)
final class WalkWordsTests: XCTestCase {
    /// Shapes as the engine writes them.
    private let said = [
        "Head north-east", "Start on level −1, heading west", "Walk 9 m along the platform", "Walk 1.2 km along Rue de l'Hôpital",
        "Walk 16 m across the square", "Walk 25 m through Christoffelunterführung", "Walk 30 m under the arcades along Marktgasse",
        "Turn right and walk 110 m along Schanzenstrasse", "Turn sharp left and walk 12 m through the underpass", "Bear left and continue for 300 m",
        "Turn left and cross the street", "Bear right and cross Bubenbergplatz at the traffic lights", "Cross Laupenstrasse at the zebra crossing",
        "Take the stairs up to level 1 (24 steps)", "Turn sharp right and take the stairs down to level −2 (40 steps)", "Take the stairs (3 steps)",
        "Take the escalator up to ground level", "Take the ramp down to level −0.5 (20 m)", "Take the ramp up to ground level", "Take the lift",
        "Take the lift down to level −2", "Go up to level −1 (stairs or lift not mapped)", "Turn right and go through the entrance into the building",
        "Bear left and exit the building",
    ]

    func testEverySentenceOfTheEngineIsUnderstood() {
        for s in said {
            XCTAssertEqual(WalkWords.translated(s), s)
        }
        // (said with other words, as "Start" and "Walk 5 min" are texts of the app that mean something else)
        XCTAssertEqual(WalkWords.translated("Start"), "Start here")
        XCTAssertEqual(WalkWords.translated("Turn left and walk 40 m"), "Turn left and go 40 m on foot")
    }

    func testASentenceThatIsNotUnderstoodStaysAsItIs() {
        for s in ["Jump over the fence", "Turn left and jump", "Walk 40 m along the river", "Cross the railway", "Take the stairs (closed)", "Head up"] {
            XCTAssertNil(WalkWords.translated(s), s)
            XCTAssertEqual(WalkWords.local(s), s)
        }
    }
}
