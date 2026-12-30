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

    func testRetainedStationChecksElapsedTimeEvenIfTheTimerHasNotFired() async {
        var clock = ContinuousClock.Instant.now
        let n = IndoorNavigator(clock: { clock }), a = View()
        let first = await n.opened(station("a"), day: "2026-12-08", by: a)
        n.closed(by: a)
        clock = clock.advanced(by: .milliseconds(StartupPolicy.indoorRetentionMs - 1))
        let same = await n.opened(station("a"), day: "2026-12-08", by: a)
        XCTAssertTrue(first === same)
        n.closed(by: a)
        clock = clock.advanced(by: .milliseconds(StartupPolicy.indoorRetentionMs))
        XCTAssertNil(n.session)
        let after = await n.opened(station("a"), day: "2026-12-08", by: a)
        XCTAssertFalse(after === first)
        n.closed(by: a)
        let nextDay = await n.opened(station("a"), day: "2026-12-09", by: a)
        XCTAssertFalse(after === nextDay)
        n.closed(by: a)
        clock = clock.advanced(by: .milliseconds(-1))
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
        for turns in 0 ..< 40 {
            let n = IndoorNavigator(), a = View(), b = View()
            n.sign("Gleis 1")
            var began = false, wasOpen = false
            let first = Task {
                began = true
                let s = await n.opened(station("a"), day: nil, by: a)
                wasOpen = s == nil || n.session === s // (what an opening answers with is open at that moment)
            }
            // (asked for first in any case; only how far it has come by the time of the second differs)
            while !began { await Task.yield() }
            for _ in 0 ..< turns { await Task.yield() }
            let s = await n.opened(station("b"), day: nil, by: b)
            await first.value
            XCTAssertTrue(wasOpen, "after \(turns) turns")
            XCTAssertNotNil(s, "after \(turns) turns")
            XCTAssertTrue(n.session === s, "after \(turns) turns")

            let m = IndoorNavigator()
            began = false
            m.sign("Gleis 1")
            let late = Task { began = true; return await m.opened(station("a"), day: nil, by: a) }
            while !began { await Task.yield() }
            for _ in 0 ..< turns { await Task.yield() }
            let isOpen = m.session != nil
            m.closed(by: a)
            let left = await late.value
            XCTAssertEqual(left != nil, isOpen, "after \(turns) turns")
        }
    }
}
