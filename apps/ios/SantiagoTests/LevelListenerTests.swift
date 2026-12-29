import CoreLocation
import XCTest
@testable import Santiago

/// How the map hears the phone's sensors at a station (docs/world-levels.md, "Which level is shown"): from where they begin, beside the 3D view of the same station, and only where they were allowed.
final class LevelListenerTests: XCTestCase {
    private final class View {}
    private let indoors = IndoorNavigator(keep: .seconds(5)), place = CLLocationCoordinate2D(
        latitude: 47.378,
        longitude: 8.54
    )
    private var allowed = true

    private func station(_ key: String = "a") -> Station3D.Model {
        .init(
            key: key,
            name: key,
            origin: SIMD2(place.longitude, place.latitude),
            levels: [.init(id: 0, z: 0, name: ""), .init(id: -1, z: -6, name: "")],
            graph: .init(nodes: [], edges: [])
        )
    }
    private func listener(_ start: @escaping () -> LevelStep.Start?) -> LevelListener {
        let m = station(), l = LevelListener(
            indoors: indoors,
            access: MotionAccess(isGiven: { [unowned self] in
                allowed
            }, ask: { XCTFail("nobody is asked on their way") }),
            model: { _ in m }
        )
        l.asks = .init(isSeen: { true }, start: start, reading: { .init() })
        return l
    }
    private func until(_ what: String, _ holds: () -> Bool) async throws {
        for _ in 0 ..< 200 where !holds() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(holds(), what)
    }

    /// On a platform nobody's steps are counted; on the walk they are.
    func testItIsStillWhileTheyWait() async throws {
        var isWaiting = true
        let l = listener { [place] in .init(
            key: isWaiting ? "wait 1" : "walk 2",
            level: -1,
            place: place,
            isWaiting: isWaiting
        ) }
        l.listen(at: "a", day: nil)
        try await until("open") { indoors.isOpen(for: l) }
        XCTAssertTrue(indoors.isStill)
        isWaiting = false
        try await until("they walk") { !indoors.isStill }
        // the map has left the station: it is kept for a while, and costs nothing
        l.listen(at: nil, day: nil)
        XCTAssertFalse(indoors.isTaken)
        XCTAssertTrue(indoors.isStill)
        XCTAssertNotNil(indoors.session)
    }

    /// The 3D view is opened on the way and closed again: the sensors are the map's again, in the session that is there and not in one that has ended.
    func testItGoesOnAfterTheStationsOwnView() async throws {
        let l = listener { [place] in .init(key: "walk 1", level: 0, place: place) }, tour = View()
        l.listen(at: "a", day: nil)
        try await until("open") { indoors.isOpen(for: l) }
        let s = await indoors.opened(station("b"), day: nil, by: tour)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertTrue(indoors.session === s, "it takes nothing from the view that is open")
        XCTAssertNil(l.level)
        indoors.closed(by: tour)
        try await until("the map's again") { indoors.isOpen(for: l) }
        XCTAssertFalse(indoors.session === s)
        l.listen(at: nil, day: nil)
    }

    /// Without the permission the walk alone says the level; given later, they are heard from then on.
    func testItAsksNobodyOnTheirWay() async throws {
        allowed = false
        let l = listener { nil }
        l.listen(at: "a", day: nil)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(indoors.isTaken)
        allowed = true
        l.listen(at: "a", day: nil)
        try await until("open") { indoors.isOpen(for: l) }
        l.listen(at: nil, day: nil)
    }
}
