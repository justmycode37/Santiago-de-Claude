import XCTest
@testable import Santiago

/// Which station the phone's position is followed in, as views open and close.
final class IndoorNavigatorTests: XCTestCase {
    private final class View {}
    private func station(_ key: String) -> Station3D.Model {
        .init(key: key, name: key, levels: [.init(id: 0, z: 0, name: "")], graph: .init(nodes: [], edges: []))
    }

    /// Opened again within the time it is kept: no earlier closing ends it, however often it was closed.
    func testAnOpenStationIsNotEndedByAnEarlierClosing() async throws {
        let n = IndoorNavigator(keep: .milliseconds(60)), a = View(), b = View()
        let s = await n.opened(station("a"), day: nil, by: a)
        n.closed(by: a)
        n.closed(by: a)
        let again = await n.opened(station("a"), day: nil, by: b)
        XCTAssertTrue(again === s, "as it was left")
        n.closed(by: a) // (the first view goes only now)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(n.session === s)
        n.closed(by: b)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(n.session)
    }

    /// Out of sight it takes no reading; back again it goes on in the same station.
    func testItRestsOutOfSight() async {
        let n = IndoorNavigator(), a = View(), center = NotificationCenter.default
        let s = await n.opened(station("a"), day: nil, by: a)
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertTrue(n.isResting)
        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        XCTAssertFalse(n.isResting)
        XCTAssertTrue(n.session === s)
    }

    /// Closed while it was still being made ready: the sensors do not go on for it, and the station that is kept ends as it would have.
    func testAViewThatClosedBeforeItWasReadyOpensNothing() async throws {
        let n = IndoorNavigator(keep: .milliseconds(60)), a = View(), b = View()
        _ = await n.opened(station("a"), day: nil, by: a)
        n.closed(by: a)
        let late = Task { await n.opened(station("a"), day: nil, by: b) }
        late.cancel()
        let s = await late.value
        XCTAssertNil(s)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(n.session)
    }

    /// Two stations opened one after the other: the last one counts, whichever is ready first.
    func testTheStationOpenedLastIsTheOne() async {
        let n = IndoorNavigator(), a = View(), b = View()
        let first = Task { await n.opened(station("a"), day: nil, by: a) }
        await Task.yield()
        let s = await n.opened(station("b"), day: nil, by: b), old = await first.value
        XCTAssertFalse(old === s)
        XCTAssertTrue(n.session === s)
    }

    /// Another station opened, or the view closed, while the new session hears the signs that were read before: it is not the one that goes on.
    func testAStationLeftWhileItHearsTheSignsIsNotFollowed() async {
        for turns in 0..<40 {
            let n = IndoorNavigator(), a = View(), b = View()
            n.sign("Gleis 1")
            // (what an opening answers with is open at that moment)
            let first = Task { let s = await n.opened(station("a"), day: nil, by: a); return s == nil || n.session === s }
            for _ in 0..<turns { await Task.yield() }
            let s = await n.opened(station("b"), day: nil, by: b), wasOpen = await first.value
            XCTAssertTrue(wasOpen, "after \(turns) turns")
            XCTAssertTrue(n.session === s)

            let m = IndoorNavigator()
            var began = false
            m.sign("Gleis 1")
            let late = Task { began = true; return await m.opened(station("a"), day: nil, by: a) }
            for _ in 0..<turns { await Task.yield() }
            // (closed before it was opened at all: that was not its closing)
            let isOpen = m.session != nil || !began
            m.closed(by: a)
            let left = await late.value
            XCTAssertEqual(left != nil, isOpen, "after \(turns) turns")
        }
    }
}
