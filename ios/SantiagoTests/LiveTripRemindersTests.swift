// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// What the phone says while the app is out of sight (tools/test_app_journey.mts, trip-reminders).
final class LiveTripRemindersTests: XCTestCase {
    private typealias T = Town
    private func at(_ e: Double, _ n: Double) -> CLLocationCoordinate2D { Town.at(e, n) }
    private let t0 = Town.noon, min = 60.0
    private func clock(_ m: Double) -> String { Guidance.clock(t0 + m * 60) }

    /// The S1 at minute 10, there at 40; the bus 8 at 50, there at 80.
    private func trip() -> Traveller {
        var m = Traveller([
            T.walk(.access, [at(-300, 0), at(0, 0)], dep: t0 + 5 * min, seconds: 240),
            T.ride("1", T.stop(1, "a", "Bern", at(0, 0), at: t0 + 10 * min, label: "7"), T.stop(5, "b", "Thun", at(20_000, 0), at: t0 + 40 * min, label: "2"), category: "S", mode: .rail),
            T.ride("8", T.stop(1, "c", "Thun", at(20_050, 0), at: t0 + 50 * min, label: "B"), T.stop(4, "d", "Seen", at(24_000, 0), at: t0 + 80 * min)),
        ], to: "Seen")
        m.now = t0
        return m
    }
    /// New live times for ride `n`: how many minutes later it gets there, and another platform.
    private func live(_ m: inout Traveller, _ n: Int, arrives: Double? = nil, platform: String? = nil, _ change: (inout Kante_V1_Trip) -> Void = { _ in }) {
        m.live(n) { t in
            for k in t.calls.indices { t.calls[k].live = true }
            if let arrives { t.calls[t.calls.count - 1].arr = UInt32(self.t0 + arrives * 60) }
            if let platform { t.calls[0].quay.label = platform }
            change(&t)
        }
    }
    private func minutes(_ o: [NoticeOrder]) -> [String] {
        o.map { switch $0 {
        case .book(let n): "\(n.id.split(separator: ">").last!) \(n.at.map { String(Int((($0 - t0) / 6).rounded())) } ?? "now")"
        case .cancel(let id): "-\(id.split(separator: ">").last!)"
        } }
    }

    func testTimeToLeave() throws {
        var m = trip(), r = TripReminders()
        XCTAssertTrue(r.offersLeave(m.f.trip, now: t0))
        XCTAssertFalse(r.offersLeave(m.f.trip, now: t0 + 3 * min), "too late to be worth it")
        guard case .book(let n)? = r.toggleLeave(m.f.trip, now: t0).first else { return XCTFail() }
        XCTAssertEqual([n.title, n.body], ["Time to leave", "Leave now for the S1 at \(clock(10)) from Bern"])
        XCTAssertEqual(n.at, t0 + 4 * min)
        XCTAssertTrue(r.isLeaveSet(m.f.trip))
        XCTAssertEqual(r.syncLeave(m.f.trip, now: t0), [])
        live(&m, 0) { $0.calls[0].dep = UInt32(self.t0 + 13 * 60) }
        guard case .book(let later)? = r.syncLeave(m.f.trip, now: t0).first else { return XCTFail() }
        XCTAssertEqual(later.at, t0 + 7 * min)
        XCTAssertEqual(r.planned(to: "Seen"), [])
        XCTAssertEqual(r.planned(to: "Bern"), [.cancel(TripReminders.leaveID)])
        XCTAssertFalse(r.isLeaveSet(m.f.trip))
        _ = r.toggleLeave(m.f.trip, now: t0)
        XCTAssertEqual(r.toggleLeave(m.f.trip, now: t0), [.cancel(TripReminders.leaveID)])
    }

    func testTheAlarmsToGetOffFollowTheLiveTimes() {
        var m = trip(), r = TripReminders()
        func sync() -> [String] { minutes(r.syncStops(m.f, wanted: true, now: m.now)) }
        XCTAssertEqual(sync(), ["Thun 380", "Seen 780"], "two minutes before each")
        XCTAssertEqual(sync(), [])
        live(&m, 0, arrives: 46)
        XCTAssertEqual(sync(), ["Thun 440"])
        live(&m, 0, arrives: 46.5)
        XCTAssertEqual(sync(), [], "half a minute: left")
        live(&m, 1) { $0.cancelled = true }
        XCTAssertEqual(sync(), ["-Seen"])
        live(&m, 1)
        XCTAssertEqual(sync(), ["Seen 780"])
        live(&m, 0, arrives: 11)
        m.now = t0 + 9.5 * min
        XCTAssertEqual(sync(), ["Thun 95"], "caught up, under two minutes away: now")
        m.now += 5
        live(&m, 0, arrives: 40)
        XCTAssertEqual(sync(), [], "come already: not again")
        XCTAssertEqual(minutes(r.syncStops(m.f, wanted: false, now: m.now)), ["-Seen"])
        XCTAssertEqual(sync(), ["Seen 780"])
        XCTAssertTrue(minutes(r.stop()).contains("-Seen"))
    }

    func testTheirStopIsSaidAtOnceWhenThePositionHasThemThere() {
        var m = trip(), r = TripReminders()
        _ = r.syncStops(m.f, wanted: true, now: m.now)
        m.now = t0 + 30 * min
        XCTAssertEqual(minutes(r.alight(m.f, ride: 0, now: m.now)), ["Thun now"])
        XCTAssertEqual(r.alight(m.f, ride: 0, now: m.now), [], "once")
        XCTAssertEqual(r.syncStops(m.f, wanted: true, now: m.now + 5), [])
    }

    func testWhatChangesOutOfSightIsSaidInOneNotice() throws {
        var m = trip(), r = TripReminders(), hidden = true, wanted = true
        func said() -> [String] {
            r.changed(m.f, isHidden: hidden, wanted: wanted, now: m.now).flatMap { o -> [String] in
                switch o { case .book(let n): [n.title, n.body]; case .cancel(let id): ["-\(id)"] }
            }
        }
        live(&m, 0); live(&m, 1)
        r.hidden(m.f, now: m.now)
        XCTAssertEqual(said(), [])
        live(&m, 0, platform: "")
        XCTAssertEqual(said(), [], "not known is no change")
        live(&m, 0, platform: "12")
        let moved = "The S1 at \(clock(10)) from Bern leaves from Platform 12, not 7."
        XCTAssertEqual(said(), ["Platform changed", moved])
        XCTAssertEqual(said(), [])
        live(&m, 1) { $0.cancelled = true }
        XCTAssertEqual(said(), ["Ride cancelled", "\(moved) The 8 at \(clock(50)) from Thun is cancelled. Open the app for another way."])
        live(&m, 1)
        XCTAssertEqual(said(), ["Platform changed", moved])
        XCTAssertEqual(r.shown(), [.cancel(TripReminders.changeID), .cancel(TripReminders.missedID)])
        r.hidden(m.f, now: m.now)
        live(&m, 1, platform: "C")
        XCTAssertEqual(said(), ["Platform changed", "The 8 at \(clock(50)) from Thun leaves from Bay C, not B."])
        live(&m, 1, platform: "C") { $0.calls[0].skipped = true }
        XCTAssertEqual(said(), ["Stop skipped", "The 8 at \(clock(50)) from Thun no longer stops at Thun. Open the app for another way."])
        wanted = false
        live(&m, 0, platform: "13")
        XCTAssertEqual(said(), [])
        (wanted, hidden) = (true, false)
        live(&m, 0, platform: "14")
        XCTAssertEqual(said(), [], "in sight, the screen says it")
        hidden = true
        r.hidden(m.f, now: m.now)
        m.now = t0 + 13 * min
        live(&m, 0, platform: "15")
        XCTAssertEqual(said(), [], "it left without news")
        live(&m, 0, platform: "15") { $0.calls[1].skipped = true }
        XCTAssertEqual(said().first, "Stop skipped", "where they get off matters while they ride")
    }

    func testAMissedChangeIsSaidOnce() {
        var m = trip(), r = TripReminders()
        live(&m, 0); live(&m, 1)
        r.hidden(m.f, now: m.now)
        live(&m, 0, arrives: 55)
        func said() -> [String] { r.changed(m.f, isHidden: true, wanted: true, now: m.now).compactMap { if case .book(let n) = $0 { n.title } else { nil } } }
        XCTAssertEqual(said(), ["Not enough time to change at Thun"])
        XCTAssertEqual(said(), [])
    }
}
