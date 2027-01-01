// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// What the iPhone schedules while following a trip and how live updates change those reminders.
final class LiveTripRemindersTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private typealias T = Town
    private func at(_ e: Double, _ n: Double) -> CLLocationCoordinate2D {
        Town.at(e, n)
    }
    private let t0 = Town.noon, min = 60.0
    private func clock(_ m: Double) -> String {
        Guidance.clock(t0 + m * 60)
    }

    /// The S1 at minute 10, there at 40; the bus 8 at 50, there at 80. `walk`: how many minutes it is to the S1.
    private func trip(dep: Double = 10, arr: Double = 40, walk: Double = 4, second: String = "8",
                      planned: Double? = nil) -> Traveller
    {
        let planned = planned ?? dep
        var m = Traveller([
            T.walk(.access, [at(-300, 0), at(0, 0)], dep: t0 + (dep - 1 - walk) * min, seconds: walk * min),
            T.ride(
                "1",
                T.stop(1, "a", "Bern", at(0, 0), at: t0 + planned * min, label: "7", late: (dep - planned) * min),
                T.stop(5, "b", "Thun", at(20_000, 0), at: t0 + arr * min, label: "2"),
                category: "S",
                mode: .rail
            ),
            T.ride(
                second,
                T.stop(1, "c", "Thun", at(20_050, 0), at: t0 + 50 * min, label: "B"),
                T.stop(4, "d", "Seen", at(24_000, 0), at: t0 + 80 * min)
            ),
        ], to: "Seen")
        m.now = t0
        return m
    }
    /// New live times for ride `n`: how many minutes later it gets there, and another platform.
    private func live(
        _ m: inout Traveller,
        _ n: Int,
        arrives: Double? = nil,
        platform: String? = nil,
        _ change: (inout Kante_V1_Trip) -> Void = { _ in }
    ) {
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
        XCTAssertEqual(r.toggleLeave(m.f.trip, now: t0), [.cancel(TripReminders.leaveID)])
        XCTAssertFalse(r.isLeaveSet(m.f.trip))
    }

    /// The train does not run: said at once, while there is time for another one, and once; the reminder comes back with the train.
    func testACancelledTrainIsSaidAtOnceInsteadOfTheTimeToLeave() throws {
        var m = trip(), r = TripReminders()
        func said(at now: Double? = nil) -> [String] {
            r.syncLeave(m.f.trip, now: now ?? t0).flatMap { o -> [String] in
                switch o { case .book(let n): [
                        n.title,
                        n.body,
                        n.at.map { "\(($0 - t0) / 60)" } ?? "now"
                    ]; case .cancel(let id): ["-\(id)"] }
            }
        }
        let off = "The S1 at \(clock(10)) from Bern is cancelled. Open the app for another way."
        _ = r.toggleLeave(m.f.trip, now: t0)
        live(&m, 0) { $0.cancelled = true }
        XCTAssertEqual(said(), ["-santiago.leave", "Ride cancelled", off, "now"])
        XCTAssertEqual(r.leave?.trouble, .cancelled)
        XCTAssertEqual(said(), [], "once")
        live(&m, 1) { $0.calls[0].skipped = true }
        XCTAssertEqual(said(), [], "they know that it cannot be made")
        XCTAssertTrue(r.isLeaveMoving(now: t0), "it is asked for on")
        // (kept over a restart)
        let kept = try JSONDecoder().decode(TripReminders.Leave.self, from: JSONEncoder().encode(XCTUnwrap(r.leave)))
        r = TripReminders(leave: kept)
        XCTAssertEqual(said(), [])
        live(&m, 0); live(&m, 1)
        XCTAssertEqual(
            said(),
            ["-santiago.off", "Time to leave", "Leave now for the S1 at \(clock(10)) from Bern", "4.0"],
            "it runs after all"
        )
        XCTAssertNil(r.leave?.trouble)
        XCTAssertEqual(said(), [])
        live(&m, 1) { $0.calls[0].skipped = true }
        XCTAssertEqual(
            said(),
            [
                "-santiago.leave",
                "Stop skipped",
                "The Bus 8 at \(clock(50)) from Thun no longer stops at Thun. Open the app for another way.",
                "now"
            ]
        )
        XCTAssertEqual(TripReminders(leave: r.leave).leave?.trouble, .from)
        // of a trip that is followed its own page and notices say it
        var f = TripReminders()
        live(&m, 1)
        _ = f.toggleLeave(m.f.trip, now: t0)
        live(&m, 0) { $0.cancelled = true }
        XCTAssertEqual(
            f.following(m.f.trip, journey: nil, isLive: false, wanted: true, now: t0),
            [.cancel(TripReminders.leaveID)]
        )
        live(&m, 0)
        XCTAssertEqual(f.following(m.f.trip, journey: nil, isLive: false, wanted: true, now: t0).count, 2)
        // once it was time to leave there is nothing to take the place of
        live(&m, 0) { $0.cancelled = true }
        XCTAssertEqual(f.syncLeave(m.f.trip, now: t0 + 5 * min), [])
        _ = r.syncLeave(m.f.trip, now: t0)
        // the bell stays to take it back, and is not offered anew
        XCTAssertTrue(r.offersLeave(m.f.trip, now: t0))
        XCTAssertEqual(r.toggleLeave(m.f.trip, now: t0), [.cancel(TripReminders.leaveID), .cancel(TripReminders.offID)])
        XCTAssertFalse(r.offersLeave(m.f.trip, now: t0))
        live(&m, 0)
        XCTAssertTrue(r.offersLeave(m.f.trip, now: t0))
    }

    /// After a start of the app nothing is known of the ride: that is no answer.
    func testACancelledTrainStaysOffUntilItIsHeardOf() throws {
        var m = trip(), r = TripReminders()
        _ = r.toggleLeave(m.f.trip, now: t0)
        let kept = try XCTUnwrap(r.leave?.kept)
        live(&m, 0) { $0.cancelled = true }
        XCTAssertEqual(r.syncLeave(m.f.trip, now: t0).count, 2)
        XCTAssertEqual(r.leave?.troubled, 0)
        var t = try XCTUnwrap(kept.timeline(to: "Seen"))
        XCTAssertEqual(r.syncLeave(t, now: t0), [])
        XCTAssertEqual(r.leave?.trouble, .cancelled)
        func hear(_ n: Int) {
            t.hear(
                t.toAsk(now: t0).filter { $0.ride == n }
                    .map { a in .with { ($0.tripID, $0.serviceDate) = (a.trip, a.date) } },
                at: t0
            )
        }
        hear(1)
        XCTAssertEqual(r.syncLeave(t, now: t0), [], "the other one runs")
        hear(0)
        XCTAssertEqual(r.syncLeave(t, now: t0).first, .cancel(TripReminders.offID))
        XCTAssertNil(r.leave?.trouble)
    }

    /// The second ride was off as the app ended. After the start the first round has an answer for the first ride alone, the next one for both, and it runs:
    /// the reminder is looked at only where there are news of the trip (`LiveStores`).
    func testTheReminderComesBackThoughTheRidesAreHeardOfOneByOne() throws {
        var m = trip(), r = TripReminders()
        _ = r.toggleLeave(m.f.trip, now: t0)
        live(&m, 1) { $0.cancelled = true }
        XCTAssertEqual(r.syncLeave(m.f.trip, now: t0).count, 2)
        r = TripReminders(leave: try JSONDecoder().decode(
            TripReminders.Leave.self,
            from: JSONEncoder().encode(XCTUnwrap(r.leave))
        ))
        XCTAssertEqual(r.leave?.troubled, 1)
        var own = AwaitedJourney(
            trip: r.leave!.trip,
            try XCTUnwrap(r.leave?.kept?.timeline(to: "Seen")),
            isRebuilt: true
        ), known: TripReminders.LeaveNews?
        /// A round of asking, with an answer for the first `n` rides.
        func round(answered n: Int) -> [NoticeOrder] {
            own.hear(
                own.timeline.toAsk(now: t0).filter { $0.ride < n }
                    .map { a in .with { ($0.tripID, $0.serviceDate) = (a.trip, a.date) } },
                at: t0
            )
            let news = own.isKnown ? TripReminders.LeaveNews(own.timeline) : nil
            defer { known = news }
            return news == known ? [] : r.syncLeave(own.timeline, now: t0)
        }
        XCTAssertEqual(round(answered: 0), [])
        XCTAssertEqual(round(answered: 1), [], "nothing is known of the one that was off")
        XCTAssertEqual(r.leave?.trouble, .cancelled)
        XCTAssertEqual(minutes(round(answered: 2)), ["-santiago.off", "santiago.leave 40"])
        XCTAssertNil(r.leave?.trouble)
        XCTAssertEqual(round(answered: 2), [])
    }

    /// Told that it is cancelled, and it runs when the time to leave is behind them: said while it can still be caught.
    func testATrainThatRunsAfterAllIsSaidUntilItLeaves() throws {
        func late(_ minute: Double,
                  _ change: @escaping (inout Kante_V1_Trip) -> Void = { $0.cancelled = true })
            -> (orders: [NoticeOrder], rules: TripReminders)
        {
            var m = trip(), r = TripReminders()
            _ = r.toggleLeave(m.f.trip, now: t0)
            live(&m, 0, change)
            _ = r.syncLeave(m.f.trip, now: t0)
            XCTAssertEqual(r.waiting(now: t0 + 9 * min).count, 1, "Now says it until then")
            live(&m, 0)
            return (r.syncLeave(m.f.trip, now: t0 + minute * min), r)
        }
        guard case .book(let n)? = late(8).orders.first else { return XCTFail() }
        XCTAssertEqual(
            [n.id, n.title, n.body],
            [
                TripReminders.offID,
                "Your journey works after all",
                "The S1 at \(clock(10)) from Bern is running after all."
            ]
        )
        XCTAssertNil(n.at)
        XCTAssertFalse(late(8).rules.isLeaveMoving(now: t0 + 8 * min), "that was all")
        XCTAssertEqual(minutes(late(4.5).orders), ["-santiago.off", "santiago.leave 45"], "time to leave just now")
        XCTAssertEqual(late(10).orders, [], "it has left")
        guard case .book(let stop)? = late(8, { $0.calls[$0.calls.count - 1].skipped = true }).orders.first
        else { return XCTFail() }
        XCTAssertEqual(stop.body, "The S1 at \(clock(10)) from Bern stops at Thun after all.")
    }

    /// What is kept with a reminder is the journey, with its walk through the station.
    func testTheJourneyOfAReminderIsKept() throws {
        var t = trip().f.trip
        let old = try XCTUnwrap(t.steps[0].walks.last)
        var longer = old
        longer.durationS += 120
        t.rewalked(0, longer, speed: 1.3)
        t.setWalk(longer, part: 0)
        t.applyLiveTimes(now: t0)
        XCTAssertEqual(TripReminders.leaveTime(t), t0 + 3 * min)
        var r = TripReminders()
        _ = r.toggleLeave(t, now: t0 - 60 * min)
        let l = try JSONDecoder().decode(TripReminders.Leave.self, from: JSONEncoder().encode(XCTUnwrap(r.leave)))
        XCTAssertEqual(l, r.leave)
        let again = try XCTUnwrap(l.kept?.timeline(to: "Seen"))
        XCTAssertEqual(TripReminders.leaveTime(again), t0 + 3 * min)
        XCTAssertEqual(again.end, t.end)
        XCTAssertEqual(again.journey.ridesKey, t.journey.ridesKey)
        XCTAssertTrue(l.isOf(again))
    }

    /// What was heard of a ride stays with it where the new plan has a walk less, or one more, before it.
    func testTheReminderKeepsACancellationWithAnotherWalkAtTheStart() throws {
        let walking = trip().f.trip
        var api = walking.journey.api
        api.legs.removeFirst()
        api.dep = api.legs[0].ride.from.dep
        let short = JourneyTimeline(Journey(SaidStandIn.said(api)), destination: "Seen")
        XCTAssertEqual([walking, short].map { $0.rides.map(\.leg) }, [[1, 2], [0, 1]])
        for (old, new) in [(walking, short), (short, walking)] {
            for n in 0 ... 1 {
                var own = AwaitedJourney(trip: TripReminders.tripID(old), old)
                let leg = old.rides[n].legs[0]
                own.hear(
                    [.with { ($0.tripID, $0.serviceDate, $0.cancelled) = (leg.tripID, leg.serviceDate, true) }],
                    at: t0
                )
                XCTAssertEqual(own.timeline.rides[n].trouble(), .cancelled)
                own.take(from: new)
                XCTAssertEqual(own.timeline.rides.map(\.leg), new.rides.map(\.leg), "the new plan's")
                XCTAssertEqual(own.timeline.rides.map { $0.trouble() }, n == 0 ? [.cancelled, nil] : [nil, .cancelled])
                XCTAssertEqual(own.timeline.journey.asked().said.rides.map { Int($0.lastLeg) }, new.rides.map(\.leg))
            }
        }
    }

    /// The page plans the reminder's journey anew: its walks and planned times count, and what was heard live since stays.
    func testTheReminderTakesItsJourneyFromANewPlan() throws {
        let t = trip().f.trip, later = trip(dep: 14, arr: 44, planned: 10).f.trip, longer = trip(walk: 6).f.trip
        var own = AwaitedJourney(trip: TripReminders.tripID(t), t)
        func leave() -> Double? {
            TripReminders.leaveTime(own.timeline).map { ($0 - t0) / min }
        }
        XCTAssertEqual(leave(), 5)
        own.take(from: later)
        XCTAssertEqual(leave(), 9, "nothing is heard: by the plan")
        own.take(from: longer)
        XCTAssertEqual(leave(), 3)
        func hear(dep: Double, cancelled: Bool = false, at: Double) {
            var from = t.rides[0].from
            (from.dep, from.live) = (UInt32(t0 + dep * min), true)
            let leg = t.rides[0].legs[0]
            own.hear(
                [.with { ($0.tripID, $0.serviceDate, $0.calls, $0.cancelled) = (
                    leg.tripID,
                    leg.serviceDate,
                    [from, t.rides[0].to],
                    cancelled
                ) }],
                at: at
            )
        }
        own.take(from: t)
        hear(dep: 13, at: t0)
        XCTAssertEqual(leave(), 8)
        own.take(from: longer)
        XCTAssertEqual(leave(), 6, "the longer way, to the train as late as it was heard to be")
        XCTAssertTrue(own.timeline.hasHeard(ride: 0))
        // what the page has heard later counts, what it heard before does not
        let page = own.timeline
        hear(dep: 15, at: t0 + 30)
        own.take(from: page)
        XCTAssertEqual(leave(), 8)
        hear(dep: 15, cancelled: true, at: t0 + 60)
        own.take(from: t)
        XCTAssertEqual(own.timeline.rides[0].trouble(), .cancelled)
        // other rides, or to another place: not its journey
        var elsewhere = later
        elsewhere.destination = "Wabern"
        own.take(from: elsewhere)
        own.take(from: trip(second: "9").f.trip)
        XCTAssertEqual([own.timeline.destination, own.timeline.rides[1].line.label], ["Seen", "8"])
        XCTAssertEqual(own.timeline.rides[0].trouble(), .cancelled)
    }

    /// After a start the reminder knows more than what was kept with it, also where the page shows just that.
    func testWhatWasKeptIsNoNewPlan() throws {
        let t = trip().f.trip
        var own = AwaitedJourney(trip: TripReminders.tripID(t), t, isRebuilt: true)
        own.take(from: t)
        XCTAssertFalse(own.isKnown)
        own.take(from: trip(dep: 14, arr: 44, planned: 10).f.trip)
        XCTAssertTrue(own.isKnown)
    }

    /// The destination is a dropped pin, and the app's language another one since.
    func testAReminderIsKnownInAnotherLanguage() throws {
        let t = trip().f.trip, end = JourneyEnd(title: "Seen", at: at(24_000, 0))
        var l = TripReminders.Leave(
            trip: TripReminders.tripID(t).replacingOccurrences(of: "Seen|", with: "Gesehen|"),
            at: t0,
            body: "b"
        )
        XCTAssertFalse(l.isOf(t))
        l.journey = SharedJourney(from: end, to: end, arriveBy: false, at: Int(t0), rides: "")
        XCTAssertTrue(l.isOf(t))
        XCTAssertTrue(TripReminders(leave: l).isLeaveSet(t))
        l.journey?.to.title = "Thun"
        XCTAssertFalse(l.isOf(t), "elsewhere by the same train")
    }

    /// The destination was a pin without a name yet as the bell was switched on. What is on show keeps the old name, what is planned again has the new.
    func testAReminderStaysWithItsTripOnceThePinHasItsName() throws {
        let t = trip().f.trip, pin = JourneyEnd(title: "Seen", at: at(24_000, 0)), start = JourneyEnd(
            title: "Bern",
            at: at(-300, 0)
        )
        var r = TripReminders(), new = t
        new.destination = "Seestrasse 1"
        _ = r.toggleLeave(
            t,
            journey: SharedJourney(from: start, to: pin, arriveBy: false, at: Int(t0), rides: t.journey.ridesKey),
            now: t0
        )
        r.namePins { $0 == pin ? JourneyEnd(title: "Seestrasse 1", at: at(24_000, 0)) : $0 }
        XCTAssertEqual(r.leave?.destination, "Seestrasse 1")
        XCTAssertEqual(r.leave?.journey?.from, start)
        XCTAssertTrue(r.isLeaveSet(t))
        XCTAssertTrue(r.isLeaveSet(new))
        XCTAssertEqual(r.reminder(ofTrip: TripReminders.tripID(t)), r.leave, "its notification still finds it")
        XCTAssertEqual(r.following(new, journey: nil, isLive: false, wanted: true, now: t0), [], "no second one")
        XCTAssertEqual(r.toggleLeave(new, now: t0), [.cancel(TripReminders.leaveID)], "and it can be taken back")
        XCTAssertNil(r.leave)
    }

    /// The live times are asked for as long as the reminder goes by them.
    func testTheTimeToLeaveMovesUntilItHasCome() throws {
        let t = trip().f.trip, n = try XCTUnwrap(TripReminders.leaveNotice(t, now: t0))
        var r = TripReminders()
        XCTAssertFalse(r.isLeaveMoving(now: t0))
        _ = r.toggleLeave(t, now: t0)
        XCTAssertTrue(r.isLeaveMoving(now: t0))
        XCTAssertFalse(r.isLeaveMoving(now: t0 + 4 * min), "it has come")
        _ = r.snooze(n, trip: TripReminders.tripID(t), journey: nil, now: t0 + 4 * min)
        XCTAssertFalse(r.isLeaveMoving(now: t0 + 5 * min), "put off: it comes when they said")
    }

    /// What Now shows of them, whatever trip is open or none.
    func testWhatIsSetCanBeSeenAndTakenBack() throws {
        let t = trip().f.trip, id = TripReminders.tripID(t), n = try XCTUnwrap(TripReminders.leaveNotice(t, now: t0))
        var r = TripReminders()
        XCTAssertEqual(r.waiting(now: t0), [])
        _ = r.toggleLeave(t, now: t0)
        XCTAssertEqual(r.waiting(now: t0).map(\.destination), ["Seen"])
        XCTAssertEqual(
            r.alarms,
            [try XCTUnwrap(r.leave).at - TripReminders.leaveLead],
            "awake when it comes, not only when they leave"
        )
        XCTAssertEqual(r.waiting(now: t0 + 4 * min), [], "it has come")
        // put off, beside one for another trip: the next one first
        _ = r.snooze(n, trip: id, journey: nil, now: t0 + 4 * min)
        XCTAssertEqual(r.waiting(now: t0 + 8 * min).map(\.trip), [id])
        r = TripReminders(leave: .init(trip: "Wabern|x", at: t0 + 600 * min, body: "b"))
        _ = r.snooze(n, trip: id, journey: nil, now: t0 + 4 * min)
        XCTAssertEqual(r.waiting(now: t0 + 5 * min).map(\.destination), ["Seen", "Wabern"])
        XCTAssertEqual(r.dropLeave(ofTrip: id), [.cancel(TripReminders.snoozedID)])
        XCTAssertEqual(r.dropLeave(ofTrip: "Wabern|x"), [.cancel(TripReminders.leaveID)])
        XCTAssertEqual(r.waiting(now: t0 + 5 * min), [])
        // the app's own for the trip followed is not theirs to see
        XCTAssertEqual(r.following(t, journey: nil, isLive: false, wanted: true, now: t0).count, 1)
        XCTAssertEqual(r.waiting(now: t0), [])
    }

    /// Nobody takes back the reminder of a trip whose page is closed: once it has come it is in nobody's way.
    func testOneThatHasComeHoldsNothingUp() throws {
        let t = trip().f.trip, id = TripReminders.tripID(t), n = try XCTUnwrap(TripReminders.leaveNotice(t, now: t0))
        let old = TripReminders.Leave(trip: "Wabern|x", at: t0 - min, body: "b", isAuto: true)
        var r = TripReminders(leave: old)
        XCTAssertEqual(r.snooze(n, trip: id, journey: nil, now: t0).id, TripReminders.leaveID)
        XCTAssertNil(r.leave?.isAuto)
        r = TripReminders(leave: .init(trip: "Wabern|x", at: t0 - min, body: "b"))
        XCTAssertEqual(r.following(t, journey: nil, isLive: false, wanted: true, now: t0).count, 1)
        XCTAssertTrue(r.isLeaveSet(t))
    }

    func testTheAlarmsToGetOffFollowTheLiveTimes() {
        var m = trip(), r = TripReminders()
        func sync() -> [String] {
            minutes(r.syncStops(m.f, wanted: true, now: m.now))
        }
        XCTAssertEqual(sync(), ["Thun 385", "Seen 785"], "90 seconds before each")
        XCTAssertEqual(sync(), [])
        live(&m, 0, arrives: 46)
        XCTAssertEqual(sync(), ["Thun 445"])
        live(&m, 0, arrives: 46.5)
        XCTAssertEqual(sync(), [], "half a minute: left")
        live(&m, 1) { $0.cancelled = true }
        XCTAssertEqual(sync(), ["-Seen"])
        live(&m, 1)
        XCTAssertEqual(sync(), ["Seen 785"])
        live(&m, 0, arrives: 11)
        m.now = t0 + 10.2 * min
        XCTAssertEqual(sync(), ["Thun 102"], "caught up, under 90 seconds away: now")
        m.now += 5
        live(&m, 0, arrives: 15)
        XCTAssertEqual(sync(), [], "come already: not again")
        XCTAssertEqual(minutes(r.syncStops(m.f, wanted: false, now: m.now)), ["-Seen"])
        XCTAssertEqual(sync(), ["Seen 785"])
        XCTAssertTrue(minutes(r.stop()).contains("-Seen"))
    }

    /// Two minutes before Thun the train stands on open track, and the forecast goes on by a quarter of an hour.
    func testTheAlarmComesAgainWhereTheTrainIsMuchLater() throws {
        var m = trip(), r = TripReminders()
        func sync(at minute: Double) -> [String] {
            m.now = t0 + minute * min
            return minutes(r.syncStops(m.f, wanted: true, now: m.now))
        }
        XCTAssertEqual(sync(at: 0), ["Thun 385", "Seen 785"])
        XCTAssertEqual(sync(at: 38.5), [])
        live(&m, 0, arrives: 44.9)
        XCTAssertEqual(sync(at: 39), [], "not five minutes later than it said")
        live(&m, 0, arrives: 55)
        XCTAssertEqual(sync(at: 39.5), ["Thun 535"])
        XCTAssertEqual(sync(at: 40), [], "booked")
        live(&m, 0, arrives: 50)
        XCTAssertEqual(sync(at: 41), ["Thun 485"], "it moves like any other")
        // … and once more
        XCTAssertEqual(sync(at: 48.5), [])
        live(&m, 0, arrives: 56)
        XCTAssertEqual(sync(at: 49), ["Thun 545"])
        // 90 seconds left when it is heard of: too late for another one
        XCTAssertEqual(sync(at: 54.5), [])
        live(&m, 0, arrives: 61)
        XCTAssertEqual(sync(at: 59.5), [])
    }

    /// Said by the app itself, on screen, near the stop: the alarm for the much later arrival is heard again.
    func testAnAlarmSaidOnScreenComesAgainToo() throws {
        var m = trip(), r = TripReminders()
        _ = r.syncStops(m.f, wanted: true, now: m.now)
        let thun = try XCTUnwrap(r.stopIDs.first { $0.hasSuffix(">Thun") })
        m.now = t0 + 10 * min
        m.fix(0, 0, m.now)
        while m.now < t0 + 37 * min { m.fix(20_000 * (m.now + 15 - t0 - 10 * min) / (28 * min), 0, m.now + 15) }
        XCTAssertEqual(minutes(r.alight(m.f, try XCTUnwrap(m.says), isFelt: true, now: m.now)), ["Thun now"])
        XCTAssertFalse(r.isHeardOnScreen(thun))
        live(&m, 0, arrives: 55)
        XCTAssertEqual(minutes(r.syncStops(m.f, wanted: true, now: m.now)), ["Thun 535"], "as the buzz comes")
        XCTAssertTrue(r.isHeardOnScreen(thun))
    }

    /// The time to leave comes once: they have left.
    func testTheTimeToLeaveDoesNotComeAgain() throws {
        var m = trip(), r = TripReminders()
        XCTAssertEqual(r.toggleLeave(m.f.trip, now: t0).count, 1)
        live(&m, 0) { $0.calls[0].dep = UInt32(self.t0 + 25 * 60) }
        XCTAssertEqual(r.syncLeave(m.f.trip, now: t0 + 4.5 * min), [])
    }

    /// With location off nothing moves the alarm once the phone is locked: it says what its time goes by.
    func testWithoutAPositionTheAlarmSaysWhatItsTimeGoesBy() throws {
        var m = trip(), r = TripReminders()
        func bodies(blind: Bool = true) -> [String] {
            r.syncStops(m.f, wanted: true, isBlind: blind, now: m.now).compactMap { o -> String? in
                guard case .book(let n) = o else { return nil }
                return n.body
            }
        }
        XCTAssertEqual(
            bodies(),
            ["Get off the S1 at Thun (planned \(clock(40)))", "Get off the 8 at Seen (planned \(clock(80)))"]
        )
        XCTAssertEqual(bodies(), [])
        // the app is open and hears of a delay
        m.live(0) { t in
            for k in t.calls.indices { t.calls[k].live = true }
            t.calls[t.calls.count - 1].aimedArr = UInt32(self.t0 + 40 * 60)
            t.calls[t.calls.count - 1].arr = UInt32(self.t0 + 45 * 60)
        }
        XCTAssertEqual(bodies(), ["Get off the S1 at Thun (last known: \(clock(45)))"])
        // location is switched on, and off again
        XCTAssertEqual(bodies(blind: false).first, "Get off the S1 at Thun (\(clock(45)))")
        XCTAssertEqual(bodies(blind: false), [])
        XCTAssertEqual(bodies().count, 2)
        // what has come is not said again for its wording
        m.now = t0 + 43.5 * min
        XCTAssertEqual(bodies(blind: false), ["Get off the 8 at Seen (\(clock(80)))"])
    }

    /// A train without a stop between: theirs is the next from the first minute on.
    func testOnANonstopRideTheAlarmStaysUntilTheyAreNear() throws {
        var m = trip(), r = TripReminders()
        _ = r.syncStops(m.f, wanted: true, now: m.now)
        func ride(to minute: Double) throws -> [String] {
            while m.now < t0 + minute * min { m.fix(20_000 * (m.now + 15 - t0 - 10 * min) / (28 * min), 0, m.now + 15) }
            let g = try XCTUnwrap(m.says)
            XCTAssertTrue(g.alight, "their stop is the next")
            return minutes(r.alight(m.f, g, now: m.now))
        }
        m.now = t0 + 10 * min
        m.fix(0, 0, m.now)
        XCTAssertEqual(try ride(to: 12), [], "28 minutes to go")
        XCTAssertEqual(
            minutes(r.syncStops(m.f, wanted: true, now: m.now)),
            [],
            "booked for the buzz time from the start"
        )
        XCTAssertEqual(r.stops.values.map(\.fire).min(), t0 + 38.5 * min)
        XCTAssertEqual(try ride(to: 30), [])
        XCTAssertEqual(try ride(to: 37), ["Thun now"], "ahead of the alarm")
        XCTAssertEqual(try ride(to: 37.5), [], "once")
        XCTAssertEqual(minutes(r.syncStops(m.f, wanted: true, now: m.now)), [])
    }

    /// With the app on screen: the app says it by where they are; without a position the alarm is heard.
    func testTheAlarmIsHeardOnScreenUnlessTheAppHasSaidIt() throws {
        var m = trip(), r = TripReminders()
        _ = r.syncStops(m.f, wanted: true, now: m.now)
        let thun = try XCTUnwrap(r.stopIDs.first { $0.hasSuffix(">Thun") }),
            seen = try XCTUnwrap(r.stopIDs.first { $0.hasSuffix(">Seen") })
        // a nonstop ride: their stop is the next from the start, and nothing is said of it yet
        m.now = t0 + 10 * min
        m.fix(0, 0, m.now)
        func ride(to minute: Double) {
            while m.now < t0 + minute * min
            { m.fix(
                20_000 * (m.now + 15 - t0 - 10 * min) / (28 * min),
                0,
                m.now + 15
            ) }
        }
        ride(to: 30)
        XCTAssertEqual(r.alight(m.f, try XCTUnwrap(m.says), isFelt: true, now: m.now), [])
        // a tunnel until after the alarm: it is the only one to say it
        var dark = r, inside = m
        inside.now = t0 + 38.5 * min
        let g = try XCTUnwrap(inside.says)
        XCTAssertEqual([g.kind, .estimated], [.estimated, .estimated])
        XCTAssertFalse(TripReminders.isNext(g, hasAlarms: true, now: inside.now), "no buzz")
        XCTAssertEqual(dark.alight(inside.f, g, isFelt: true, now: inside.now), [])
        XCTAssertTrue(dark.isHeardOnScreen(thun))
        // … and where no alarm may come the app buzzes at its time
        XCTAssertTrue(TripReminders.isNext(g, hasAlarms: false, now: inside.now))
        XCTAssertFalse(TripReminders.isNext(g, hasAlarms: false, now: inside.now - 30))
        // out of sight nothing was felt: the notice that goes out is heard, should the app come back just then
        ride(to: 37)
        let near = try XCTUnwrap(m.says)
        XCTAssertTrue(TripReminders.isNext(near, hasAlarms: true, now: m.now))
        var hidden = r
        XCTAssertEqual(minutes(hidden.alight(m.f, near, isFelt: false, now: m.now)), ["Thun now"])
        XCTAssertTrue(hidden.isHeardOnScreen(thun))
        // the buzz has come: the alarm is silent, that of the next ride is not
        XCTAssertEqual(minutes(r.alight(m.f, near, isFelt: true, now: m.now)), ["Thun now"])
        XCTAssertFalse(r.isHeardOnScreen(thun))
        var restored = TripFeel()
        restored.remember(m.f.trip, alarms: r, now: m.now)
        XCTAssertFalse(restored.look(near, buzz: true, now: m.now).isAlight)
        XCTAssertTrue(r.isHeardOnScreen(seen))
        XCTAssertTrue(r.hasStopAhead(now: m.now))
        XCTAssertFalse(r.hasStopAhead(now: t0 + 78.6 * min))
        // taken back, or of a trip that is over: none
        _ = r.syncStops(m.f, wanted: false, now: m.now)
        XCTAssertFalse(r.isHeardOnScreen(seen))
        _ = dark.stop()
        XCTAssertFalse(dark.isHeardOnScreen(thun))
    }

    /// Under two minutes on board: said once they are, not while they wait for it.
    func testTheAlarmOfAShortRideWaitsForItsDeparture() throws {
        var m = Traveller(
            [T.ride(
                "3",
                T.stop(1, "x", "Bern", at(0, 0), at: t0 + 10 * min),
                T.stop(2, "y", "Wabern", at(800, 0), at: t0 + 11.5 * min)
            )],
            to: "Wabern"
        ), r = TripReminders()
        m.now = t0
        XCTAssertEqual(minutes(r.syncStops(m.f, wanted: true, now: m.now)), ["Wabern 100"])
        m.now = t0 + 9.8 * min
        XCTAssertEqual(minutes(r.syncStops(m.f, wanted: true, now: m.now)), [], "on the platform")
        // following starts on board, less than two minutes before the stop: at once, and it is heard also on screen
        var late = TripReminders()
        m.now = t0 + 10.5 * min
        XCTAssertEqual(minutes(late.syncStops(m.f, wanted: true, now: m.now)), ["Wabern 105"])
        XCTAssertTrue(late.isHeardOnScreen(try XCTUnwrap(late.stopIDs.first)))
        // another language: once more, but not what has come already
        XCTAssertEqual(minutes(r.syncStops(m.f, wanted: true, isAnew: true, now: t0)), ["Wabern 100"])
        XCTAssertEqual(minutes(late.syncStops(m.f, wanted: true, isAnew: true, now: m.now + 1)), [])
    }

    func testStopsKeptByAnEarlierVersionAreRead() throws {
        let old = try JSONDecoder().decode(
            [String: TripReminders.Stop].self,
            from: Data(#"{"a":{"at":200,"fire":80,"isOff":false}}"#.utf8)
        )
        XCTAssertTrue(TripReminders(stops: old).isHeardOnScreen(TripReminders.stopPrefix + "a"))
        XCTAssertNil(old["a"]?.basis)
        let leave = try JSONDecoder().decode(
            TripReminders.Leave.self,
            from: Data(#"{"trip":"a","at":200,"body":"b"}"#.utf8)
        )
        XCTAssertNil(leave.isSnoozed)
    }

    /// "Remind me" for the way home, set on the way to work.
    func testTheReminderForAnotherTripIsLeftAlone() throws {
        let work = trip().f.trip, early = t0 - 120 * min
        let home = Traveller(
            [T.ride(
                "3",
                T.stop(1, "x", "Bern", at(0, 0), at: t0 + 600 * min),
                T.stop(2, "y", "Wabern", at(3000, 0), at: t0 + 630 * min)
            )],
            to: "Wabern"
        ).f.trip
        var r = TripReminders()
        func follow(_ t: JourneyTimeline, live: Bool = false, now: Double) -> [NoticeOrder] {
            r.following(
                t,
                journey: nil,
                isLive: live,
                wanted: true,
                now: now
            )
        }
        _ = r.toggleLeave(home, now: early)
        XCTAssertEqual(follow(work, now: early), [], "not live yet: not replaced either")
        XCTAssertEqual(follow(work, live: true, now: t0), [])
        XCTAssertEqual(r.dropLeave(of: work), [])
        XCTAssertFalse(r.stop().contains(.cancel(TripReminders.leaveID)))
        XCTAssertTrue(r.isLeaveSet(home))
        _ = r.dropLeave(of: home)
        // one the app set by itself goes with its trip: another is followed now
        XCTAssertEqual(follow(work, now: early).count, 1)
        guard case .book? = follow(home, now: early).first else { return XCTFail() }
        XCTAssertTrue(r.isLeaveSet(home))
        XCTAssertEqual(follow(work, live: true, now: t0), [.cancel(TripReminders.leaveID)])
        // theirs for the trip followed goes when another way is taken
        _ = r.toggleLeave(work, now: early)
        XCTAssertEqual(r.dropLeave(of: work), [.cancel(TripReminders.leaveID)])
    }

    func testFiveMoreMinutes() throws {
        var m = trip(), r = TripReminders()
        let t = m.f.trip, id = TripReminders.tripID(t), n = try XCTUnwrap(TripReminders.leaveNotice(t, now: t0))
        _ = r.toggleLeave(t, now: t0)
        let at = t0 + 4 * min, again = r.snooze(n, trip: id, journey: nil, now: at)
        XCTAssertEqual([again.id, again.title, again.body], [n.id, n.title, n.body])
        XCTAssertEqual(again.at, at + 5 * min)
        XCTAssertEqual(r.leave?.at, at + 5 * min, "known until it comes")
        live(&m, 0) { $0.calls[0].dep = UInt32(self.t0 + 30 * 60) }
        XCTAssertEqual(r.syncLeave(m.f.trip, now: at), [], "live times leave it")
        XCTAssertEqual(r.following(t, journey: nil, isLive: true, wanted: true, now: at), [], "they have asked for it")
        XCTAssertEqual(r.dropLeave(of: t), [.cancel(TripReminders.leaveID)])
        // known no longer (the app was started anew): known again
        _ = r.snooze(n, trip: id, journey: nil, now: at)
        XCTAssertTrue(r.isLeaveSet(t))
        // one for another trip was set meanwhile: it stays
        var other = TripReminders(leave: .init(trip: "Wabern|x", at: t0 + 600 * min, body: "b"))
        XCTAssertEqual(other.snooze(n, trip: id, journey: nil, now: at).id, TripReminders.snoozedID)
        XCTAssertEqual(other.leave?.trip, "Wabern|x")
    }

    /// "5 more minutes" beside a reminder for another trip goes with its own trip, and only with that.
    func testFiveMoreMinutesBesideAnotherReminderGoWithTheirTrip() throws {
        let t = trip().f.trip, id = TripReminders.tripID(t), n = try XCTUnwrap(TripReminders.leaveNotice(t, now: t0)),
            now = t0 + 4 * min
        let home = Traveller(
            [T.ride(
                "3",
                T.stop(1, "x", "Bern", at(0, 0), at: t0 + 600 * min),
                T.stop(2, "y", "Wabern", at(3000, 0), at: t0 + 630 * min)
            )],
            to: "Wabern"
        ).f.trip
        func beside() -> TripReminders {
            var r = TripReminders()
            _ = r.toggleLeave(home, now: t0)
            XCTAssertEqual(r.snooze(n, trip: id, journey: nil, now: now).id, TripReminders.snoozedID)
            XCTAssertEqual(r.snoozed?.at, now + 5 * min)
            XCTAssertTrue(r.isLeaveSet(t))
            XCTAssertTrue(r.isLeaveSet(home))
            return r
        }
        let own = [NoticeOrder.cancel(TripReminders.snoozedID)], others = [NoticeOrder.cancel(TripReminders.leaveID)]
        // the bell takes it back; it has started; another way is taken
        for drop in [{ $0.toggleLeave(t, now: now) }, { $0.dropSnoozed(of: t) },
                     { $0.dropLeave(of: t) }] as [(inout TripReminders) -> [NoticeOrder]]
        {
            var r = beside()
            XCTAssertEqual(drop(&r), own)
            XCTAssertNil(r.snoozed)
            XCTAssertTrue(r.isLeaveSet(home), "that one stays")
            XCTAssertEqual(drop(&r).contains(own[0]), false)
        }
        // the other trip goes: this one stays
        var r = beside()
        XCTAssertEqual(r.dropSnoozed(of: home), [], "nobody has put that one off")
        XCTAssertEqual(r.dropLeave(of: home), others)
        XCTAssertTrue(r.isLeaveSet(t))
        // it is followed: what they have asked for stays, and the other's too
        r = beside()
        XCTAssertEqual(r.following(t, journey: nil, isLive: true, wanted: true, now: now), [])
        XCTAssertEqual(r.leave?.trip, TripReminders.tripID(home))
        // put off once more, when the other one has gone: it is the one reminder again
        r = beside()
        _ = r.dropLeave(of: home)
        XCTAssertEqual(r.snooze(n, trip: id, journey: nil, now: now + 5 * min).id, TripReminders.leaveID)
        XCTAssertNil(r.snoozed)
    }

    func testAnArrivalThatIsOverIsNotBookedAgain() {
        var m = trip(), r = TripReminders()
        XCTAssertEqual(minutes(r.syncStops(m.f, wanted: true, now: m.now)), ["Thun 385", "Seen 785"])
        XCTAssertEqual(minutes(r.syncStops(m.f, wanted: false, now: m.now)).sorted(), ["-Seen", "-Thun"])
        m.now = t0 + 41 * min
        XCTAssertEqual(minutes(r.syncStops(m.f, wanted: true, now: m.now)), ["Seen 785"])
    }

    func testAlarmsOfATripFromBeforeTheAppWasEndedAreKnown() throws {
        let m = trip(), bern = Traveller(
            [T.ride(
                "3",
                T.stop(1, "x", "Bern", at(0, 0), at: t0 + 10 * min),
                T.stop(2, "y", "Wabern", at(3000, 0), at: t0 + 30 * min)
            )],
            to: "Wabern"
        )
        var before = TripReminders()
        _ = before.syncStops(m.f, wanted: true, now: m.now)
        let kept = try JSONDecoder().decode([String: TripReminders.Stop].self, from: JSONEncoder().encode(before.stops))
        var same = TripReminders(stops: kept)
        XCTAssertEqual(same.syncStops(m.f, wanted: true, now: m.now), [], "the same trip: as they are booked")
        XCTAssertEqual(same.stopIDs, before.stopIDs)
        var other = TripReminders(stops: kept)
        XCTAssertEqual(
            minutes(other.syncStops(bern.f, wanted: true, now: m.now)).sorted(),
            ["-Seen", "-Thun", "Wabern 285"]
        )
        XCTAssertEqual(other.stopIDs.count, 1)
        var over = TripReminders(stops: kept)
        XCTAssertEqual(Set(minutes(over.stop()).prefix(2)), ["-Seen", "-Thun"])
        XCTAssertEqual(over.stopIDs, [])
    }

    func testTheTimeToLeaveStaysUntilTheFollowedTripIsLive() throws {
        let m = trip(), t = m.f.trip, early = t0 - 120 * min
        var r = TripReminders()
        func follow(live: Bool = false, wanted: Bool = true, now: Double) -> [NoticeOrder] {
            r.following(
                t,
                journey: nil,
                isLive: live,
                wanted: wanted,
                now: now
            )
        }
        // set by them: kept, and not set twice
        _ = r.toggleLeave(t, now: early)
        XCTAssertEqual(follow(now: early), [])
        XCTAssertTrue(r.isLeaveSet(t))
        XCTAssertFalse(r.stop().contains(.cancel(TripReminders.leaveID)), "theirs: it stays when they stop following")
        XCTAssertEqual(follow(live: true, now: t0), [.cancel(TripReminders.leaveID)], "live: the screens say it")
        // not set: it is, and goes with the trip
        guard case .book(let n)? = follow(now: early).first else { return XCTFail() }
        XCTAssertEqual(n.at, t0 + 4 * min)
        XCTAssertEqual(follow(now: early + 1), [])
        XCTAssertTrue(r.stop().contains(.cancel(TripReminders.leaveID)))
        XCTAssertNil(r.leave)
        XCTAssertEqual(follow(wanted: false, now: early), [])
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
        XCTAssertEqual(
            said(),
            [
                "Ride cancelled",
                "\(moved) The Bus 8 at \(clock(50)) from Thun is cancelled. Open the app for another way."
            ]
        )
        live(&m, 1)
        XCTAssertEqual(said(), ["Platform changed", moved])
        XCTAssertEqual(r.shown(), [.cancel(TripReminders.changeID), .cancel(TripReminders.missedID)])
        r.hidden(m.f, now: m.now)
        live(&m, 1, platform: "C")
        XCTAssertEqual(said(), ["Platform changed", "The Bus 8 at \(clock(50)) from Thun leaves from Bay C, not B."])
        live(&m, 1, platform: "C") { $0.calls[0].skipped = true }
        XCTAssertEqual(
            said(),
            [
                "Stop skipped",
                "The Bus 8 at \(clock(50)) from Thun no longer stops at Thun. Open the app for another way."
            ]
        )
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

    /// On the way too: as planned, with our own walk 11 s longer than the engine's, nothing is lost; from too far away it is, with both trains on time.
    /// On an earlier vehicle than the planned one the stop comes long before its time: by the way still to go, once, and the booked alarm with it.
    func testGetOffComesOnAnEarlierVehicle() throws {
        for early in [10.0, 20] {
            var m = Traveller(
                [T.ride(
                    "1",
                    T.stop(1, "a", "Bern", at(0, 0), at: t0 + 60 * min),
                    T.stop(2, "b", "Zürich HB", at(40_000, 0), at: t0 + 116 * min),
                    category: "IC",
                    mode: .rail
                )],
                to: "Zürich HB"
            )
            var r = TripReminders()
            m.now = t0 + 40 * min
            _ = r.syncStops(m.f, wanted: true, now: m.now)
            let start = t0 + (60 - early) * min
            func ride(to s: Double) {
                while m.now < start + s
                { let t = max(m.now + 15, start); m.fix(
                    40_000 * (t - start) / (56 * min),
                    0,
                    t
                ) }
            }
            ride(to: 50 * min)
            XCTAssertEqual(m.says?.action, .alight)
            XCTAssertFalse(try XCTUnwrap(m.says).isSoonOff(now: m.now), "six minutes to go")
            XCTAssertEqual(r.alight(m.f, try XCTUnwrap(m.says), now: m.now).count, 0)
            ride(to: 55 * min)
            XCTAssertTrue(try XCTUnwrap(m.says).isSoonOff(now: m.now), "under 90 seconds, \(early) minutes ahead")
            XCTAssertEqual(
                r.alight(m.f, try XCTUnwrap(m.says), now: m.now).count,
                1,
                "said now, not at the booked time"
            )
            XCTAssertEqual(r.syncStops(m.f, wanted: true, now: m.now).count, 0)
            XCTAssertEqual(r.alight(m.f, try XCTUnwrap(m.says), now: m.now + 15).count, 0, "once")
        }
        // the bus before, 400 s ahead, a stop a minute
        let stops = (0 ... 5).map { T.stop(
            UInt32($0 + 1),
            "h\($0)",
            "Halt \($0)",
            at(200 * Double($0), 0),
            at: t0 + 60 * min + 60 * Double($0)
        ) }
        var m = Traveller([T.ride("10", stops[0], stops[5], via: Array(stops[1 ... 4]))], to: "Halt 5")
        var booked = TripReminders()
        XCTAssertEqual(
            minutes(booked.syncStops(m.f, wanted: true, now: t0)),
            ["Halt 5 640"],
            "not at the stop before the last hop"
        )
        for k in 0 ... 7 { m.fix(100 * Double(k), 0, t0 + 60 * min - 400 + 30 * Double(k)) }
        XCTAssertEqual(m.says?.isSoonOff(now: m.now), false)
        m.fix(850, 0, m.now + 45)
        XCTAssertEqual(m.says?.isSoonOff(now: m.now), true)
    }

    /// Without a position the clock says it: not while the vehicle stands at the stop before theirs, however near the next one is.
    func testWithoutAPositionItIsNotSaidBeforeTheLastStopIsLeft() throws {
        var stops = (0 ... 2).map { T.stop(
            UInt32($0 + 1),
            "h\($0)",
            "Halt \($0)",
            at(200 * Double($0), 0),
            at: t0 + 60 * min + 60 * Double($0)
        ) }
        (stops[1].dep, stops[1].aimedDep) = (UInt32(t0 + 61 * min + 30), UInt32(t0 + 61 * min + 30))
        var m = Traveller([T.ride("10", stops[0], stops[2], via: [stops[1]])], to: "Halt 2")
        for (s, isNext) in [(10.0, false), (29, false), (31, true)] {
            m.now = t0 + 61 * min + s
            let g = try XCTUnwrap(m.says)
            XCTAssertEqual(g.kind, .estimated)
            XCTAssertEqual(g.action, .alight, "it has arrived at the stop before: theirs is the next")
            XCTAssertEqual(TripReminders.isNext(g, hasAlarms: false, now: m.now), isNext, "\(s) s")
        }
    }

    /// Bern, a stop on the way at 3 km, theirs a minute and `hop` metres after it; planned to leave that stop at minute 65.
    private func twoStops(hop: Double, mode: Kante_V1_Mode = .rail) -> Traveller {
        var mid = T.stop(2, "b", "Mitte", at(3000, 0), at: t0 + 64 * min)
        (mid.dep, mid.aimedDep) = (UInt32(t0 + 65 * min), UInt32(t0 + 65 * min))
        return Traveller(
            [T.ride(
                "S3",
                T.stop(1, "a", "Bern", at(0, 0), at: t0 + 60 * min),
                T.stop(3, "c", "Ziel", at(3000 + hop, 0), at: t0 + 66 * min),
                via: [mid],
                category: "S",
                mode: mode
            )],
            to: "Ziel"
        )
    }
    /// On it from Bern to `m` metres, there at `end` (s after t0): it rolls until then.
    private func rolls(_ m: inout Traveller, from: Double = 300, to: Double, at end: Double, speed: Double = 12) {
        let n = Int((to - from) / speed)
        for k in 0 ... n { m.fix(to - speed * Double(n - k), 0, t0 + end - Double(n - k), speed: speed) }
    }

    /// The front of a long train stands far past the stop's point, and GPS trembles there: nobody gets up for the next stop before it has left this one.
    func testAtTheFrontOfALongTrainItWaitsUntilTheTrainHasLeft() throws {
        var m = twoStops(hop: 1100), r = TripReminders()
        rolls(&m, to: 3140, at: 64 * min)
        for k in 1 ... 70 {
            m.fix(
                3140 + [0, 18, -12, 25, -20][k % 5],
                [6, -8, 0][k % 3],
                t0 + 64 * min + Double(k),
                acc: 20,
                speed: [0, 0.4, 0.8][k % 3]
            )
            let g = try XCTUnwrap(m.says)
            XCTAssertFalse(g.isSoonOff(now: m.now), "it stands, \(k) s")
            _ = r.syncStops(m.f, wanted: true, now: m.now)
            XCTAssertEqual(r.alight(m.f, g, now: m.now), [])
            XCTAssertGreaterThan(try XCTUnwrap(r.stops.values.first).fire, m.now, "nor does the alarm come")
        }
        // it sets off: said within seconds, not only once it is 200 m away
        var said: Double?
        for k in 1 ... 12 where said == nil {
            let v = Swift.min(Double(k), 10)
            m.fix(3140 + 0.5 * v * Double(k), 0, t0 + 65 * min + 10 + Double(k), speed: v)
            if m.says?.isSoonOff(now: m.now) == true { said = Double(k) }
        }
        XCTAssertLessThanOrEqual(try XCTUnwrap(said), 9)
    }

    /// Rolling in past the stop's point is not setting off, also where the train is later than anybody says.
    func testRollingInIsNotSettingOff() throws {
        var m = twoStops(hop: 1100)
        rolls(&m, to: 2900, at: 67 * min)
        for k in 1 ... 25 {
            m.fix(2900 + 9 * Double(k), 0, t0 + 67 * min + Double(k), speed: 9)
            guard 9 * Double(k) < 290 else { break }
            XCTAssertEqual(m.says?.isSoonOff(now: m.now), false, "\(k) s")
        }
    }

    /// Two stops close to each other: it is said before theirs all the same, also by a phone that knows no speed.
    func testBetweenCloseStopsItIsStillSaid() throws {
        for (mode, hop) in [(Kante_V1_Mode.rail, 260.0), (.tram, 70), (.bus, 180)] {
            var m = twoStops(hop: hop, mode: mode)
            rolls(&m, to: 3000, at: 64 * min)
            for k in 1 ... 20 { m.fix(3000, 0, t0 + 64 * min + Double(k)) }
            XCTAssertEqual(m.says?.isSoonOff(now: m.now), false, "\(mode)")
            for k in 1 ... 8 { m.fix(3000 + hop * 0.075 * Double(k), 0, t0 + 65 * min + Double(k)) }
            XCTAssertEqual(m.says?.isSoonOff(now: m.now), true, "\(mode): 60 % of the way")
        }
    }

    /// The train is late and nobody says so: a position that has it far away counts, its times do not; as soon as there is none, they do.
    func testLateWithoutAWordItGoesByThePosition() throws {
        var m = Traveller(
            [T.ride(
                "1",
                T.stop(1, "a", "Bern", at(0, 0), at: t0),
                T.stop(2, "b", "Zürich HB", at(40_000, 0), at: t0 + 40 * min),
                category: "IC",
                mode: .rail
            )],
            to: "Zürich HB"
        ), r = TripReminders()
        rolls(&m, from: 1000, to: 20_000, at: 39 * min, speed: 16)
        _ = r.syncStops(m.f, wanted: true, now: m.now)
        for k in 1 ... 60 {
            m.fix(20_000 + 16 * Double(k), 0, t0 + 39 * min + Double(k), speed: 16)
            let g = try XCTUnwrap(m.says)
            XCTAssertFalse(g.isSoonOff(now: m.now), "20 km away")
            _ = r.syncStops(m.f, wanted: true, now: m.now)
            XCTAssertGreaterThan(try XCTUnwrap(r.stops.values.first).fire, m.now)
        }
        // a tunnel, or a rough position: the last good fix still says that it cannot be there yet
        let last = m.now, km = 20.96
        m.now = last + 16
        XCTAssertEqual(m.says?.isMeasured, false)
        XCTAssertEqual(m.says?.isSoonOff(now: m.now), false)
        m.fix(21_300, 0, last + 20, acc: 120)
        XCTAssertEqual(m.says?.isSoonOff(now: m.now), false)
        // never silent: at the time that is left to it at best
        let comes = last + 0.9 * (40 - km) * 60
        XCTAssertEqual(try XCTUnwrap(r.stops.values.first).fire, comes - 90, accuracy: 35)
        m.now = comes - 85
        XCTAssertEqual(
            TripReminders.isNext(try XCTUnwrap(m.says), hasAlarms: true, now: m.now),
            false,
            "the alarm says it"
        )
    }

    /// The IC that should be in Zürich, 40 km on, at minute 40 and is 20 km away at minute 39, 16 m/s: there 1250 s later. When it is told, by the seconds since then.
    /// - Parameters:
    ///   - end: when iOS ends the app
    ///   - hasFix: by the seconds since
    private func isHeard(closedAt end: Double = .infinity, where hasFix: (Double) -> Bool = { _ in true }) -> [Double] {
        var m = Traveller(
            [T.ride(
                "1",
                T.stop(1, "a", "Bern", at(0, 0), at: t0),
                T.stop(2, "b", "Zürich HB", at(40_000, 0), at: t0 + 40 * min),
                category: "IC",
                mode: .rail
            )],
            to: "Zürich HB"
        ), p = Pocket()
        rolls(&m, from: 1000, to: 20_000, at: 39 * min, speed: 16)
        for k in 1 ... 1240 where Double(k) <= end {
            let s = Double(k)
            if hasFix(s) { m.fix(20_000 + 16 * s, 0, t0 + 39 * min + s, speed: 16) }
            else { m.wait(until: t0 + 39 * min + s) }
            p.look(m)
        }
        p.ring(until: .infinity)
        return p.rung.map { $0.at - t0 - 39 * min }
    }

    /// Five minutes late without a word of the engine's, but the app knows the train they are in, and has its times by where it is, a few seconds to and fro each time:
    /// told once, 90 seconds before it is there, by its own time from the stop before. The same with a tunnel from 200 seconds before their stop on: as late as it was, and by the last fix it cannot be there before; the two do not add up.
    func testByTheTimesOfTheTrainTheyAreInItIsToldOnceAndAtItsTime() throws {
        for hasTunnel in [false, true] {
            var m = Traveller(
                [T.ride(
                    "1",
                    T.stop(1, "a", "Bern", at(0, 0), at: t0),
                    T.stop(6, "c", "Zürich HB", at(40_000, 0), at: t0 + 25 * min),
                    via: [T.stop(5, "b", "Olten", at(31_000, 0), at: t0 + 20 * min)],
                    category: "IC",
                    mode: .rail
                )],
                to: "Zürich HB"
            )
            var p = Pocket(), own = OwnTimes()
            rolls(&m, from: 1000, to: 25_000, at: 21 * min, speed: 25)
            // (through Olten at minute 25 instead of 20, 30 m/s)
            let olten = t0 + 25 * min, there = olten + 300
            for k in 0 ..< 500 {
                let t = olten - 200 + Double(k), metres = 31_000 + 30 * (t - olten),
                    isSeen = !hasTunnel || t < olten + 100
                guard t < there else { break }
                if isSeen { m.fix(metres, 0, t, speed: 30) } else { m.wait(until: t) }
                if k % 5 == 0 {
                    let off = Double([0, 6, -5, 3, -6][k / 5 % 5])
                    let ahead: [OwnRide.Times] =
                        (t < olten ? [.init(seq: 5, arr: olten - 20 + off, dep: olten + off)] : []) + [.init(
                            seq: 6,
                            arr: there + off,
                            dep: nil
                        )]
                    let times = own.take(ahead, of: "1")
                    m.live { $0 = OwnPlan.corrected($0, by: times, isSeen: isSeen) }
                }
                p.look(m)
                if !isSeen, let comes = m.f.trackingView(now: t)?.exits.first?.comesAt { XCTAssertEqual(
                    comes / 1000,
                    there - 10,
                    accuracy: 25,
                    "both say the same"
                ) }
            }
            let told = p.rung.map { there - $0.at }
            XCTAssertEqual(told.count, 1, "\(told)")
            XCTAssertEqual(told.first ?? 0, 90, accuracy: 10)
            XCTAssertEqual(
                own.take([.init(seq: 6, arr: there, dep: nil)], of: "2").count,
                1,
                "of another train nothing"
            )
        }
    }

    /// Twenty minutes late without a word: told once, 90 seconds before it is there, as long as the train takes for them.
    func testLateWithoutAWordItIsToldOnceAndWhenItIsNear() {
        let told = isHeard()
        XCTAssertEqual(told.count, 1, "\(told)")
        XCTAssertEqual(told.first ?? 0, 1156, accuracy: 5)
    }
    /// A tunnel after the time it should have been there: nothing is told in there, for the last fix says how far it still was.
    func testInATunnelAfterItsTimeItIsStillToldAtTheRightMoment() {
        for told in [
            isHeard { !(200 ... 440).contains($0) },
            isHeard { $0 > 1100 || $0.truncatingRemainder(dividingBy: 80) < 40 }
        ] {
            XCTAssertEqual(told.count, 1, "\(told)")
            XCTAssertEqual(told.first ?? 0, 1156, accuracy: 5)
        }
    }
    /// The tunnel goes on into the station, or iOS ends the app: told once, by the last fix, before it is there and not long before.
    func testWithoutAnotherFixItIsToldByTheLastOne() {
        for s in [10.0, 200, 600, 1000] {
            for told in [isHeard { $0 < s }, isHeard(closedAt: s)] {
                XCTAssertEqual(told.count, 1, "\(s): \(told)")
                XCTAssertLessThan(told.first ?? .infinity, 1250 - 60, "\(s)")
                // (a tenth of the way left, for what it may make up, and it is not moved for half a minute)
                XCTAssertGreaterThan(told.first ?? 0, 1250 - 90 - 35 - 0.15 * (1250 - s), "\(s)")
            }
        }
    }
    /// The app was ended five minutes before the train should have been there, and is opened again without a fix yet: what was booked by the last one does not ring at once.
    func testOpenedAgainWithoutAFixTheAlarmStaysAsItWasBooked() throws {
        func late() -> Traveller {
            Traveller(
                [T.ride(
                    "1",
                    T.stop(1, "a", "Bern", at(0, 0), at: t0),
                    T.stop(2, "b", "Zürich HB", at(40_000, 0), at: t0 + 40 * min),
                    category: "IC",
                    mode: .rail
                )],
                to: "Zürich HB"
            )
        }
        var m = late(), r = TripReminders()
        rolls(&m, from: 1000, to: 20_000, at: 35 * min, speed: 16)
        _ = r.syncStops(m.f, wanted: true, now: m.now)
        let fire = try XCTUnwrap(r.stops.values.first).fire
        XCTAssertGreaterThan(fire, t0 + 50 * min)
        var again = late()
        for s in [36.0, 39, 39.9, 41] {
            again.wait(until: t0 + s * min)
            XCTAssertEqual(r.syncStops(again.f, wanted: true, now: again.now), [], "\(s)")
        }
        XCTAssertEqual(r.stops.values.first?.fire, fire)
    }

    /// They have got off at an earlier train's stop before the alarm, and have no fix in the station: it is taken back, and not booked again.
    func testWhoeverHasGotOffIsNotToldWithoutAFix() throws {
        var m = trip(), p = Pocket()
        for k in 0 ... 100 { m.fix(20_000 * Double(k) / 100, 0, t0 + 10 * min + 12 * Double(k), speed: 16) }
        // (the app was asleep until they were out)
        for k in 0 ... 20 { m.fix(20_000 + 2.5 * Double(k), 0, t0 + 31 * min + 2 * Double(k), speed: 1.2) }
        XCTAssertGreaterThan(try XCTUnwrap(m.f.track?.i), 1)
        p.look(m)
        for k in 1 ... 540 { m.wait(until: t0 + 32 * min + Double(k)); p.look(m) }
        XCTAssertNil(m.f.track, "no fix for long")
        XCTAssertFalse(p.rung.contains { $0.stop == "Thun" }, "\(p.rung)")
        XCTAssertFalse(p.booked.values.contains { $0.stop == "Thun" })
    }

    func testAChangeAsPlannedIsNotSaidToBeMissed() throws {
        var m = Traveller([
            T.ride(
                "1",
                T.stop(1, "a", "Bern", at(0, 0), at: t0 + 10 * min, label: "7"),
                T.stop(5, "b", "Thun", at(20_000, 0), at: t0 + 40 * min, label: "2"),
                category: "S",
                mode: .rail
            ),
            T.walk(.transfer, [at(20_000, 0), at(20_150, 0)], dep: t0 + 40 * min, seconds: 180),
            T.ride(
                "8",
                T.stop(1, "c", "Thun", at(20_150, 0), at: t0 + 43 * min, label: "B"),
                T.stop(4, "d", "Seen", at(24_000, 0), at: t0 + 80 * min)
            ),
        ], to: "Seen")
        var own = try XCTUnwrap(m.f.trip.steps[1].walks.last)
        own.durationS = 191
        m.f.trip.rewalked(1, own, speed: 1.3)
        m.now = t0
        live(&m, 0); live(&m, 1)
        var r = TripReminders()
        r.hidden(m.f, now: m.now)
        func said() -> [String] {
            r.changed(m.f, isHidden: true, wanted: true, now: m.now)
                .compactMap { if case .book(let n) = $0 { n.title } else { nil } }
        }
        XCTAssertEqual(m.f.trip.spare(at: 1, now: m.now)?.seconds, -11)
        XCTAssertEqual(said(), [])
        m.now = t0 + 42 * min
        m.f.trip.steps[1].reroute = .init(eta: m.now + 4 * min, sPerM: 0.75)
        XCTAssertEqual(said(), ["Not enough time to change at Thun"])
    }

    func testAMissedChangeIsSaidOnce() {
        var m = trip(), r = TripReminders()
        live(&m, 0); live(&m, 1)
        r.hidden(m.f, now: m.now)
        live(&m, 0, arrives: 55)
        func said() -> [String] {
            r.changed(m.f, isHidden: true, wanted: true, now: m.now)
                .compactMap { if case .book(let n) = $0 { n.title } else { nil } }
        }
        XCTAssertEqual(said(), ["Not enough time to change at Thun"])
        XCTAssertEqual(said(), [])
    }

    /// The second notice, as the rules have it: which vehicle that is, and what is booked goes with the trip.
    func testGetOffNowIsBookedAndTakenBack() throws {
        var m = Traveller([Town.ride(
            "3",
            Town.stop(1, "a", "Bern", Town.at(0, 0), at: Town.noon + 600),
            Town.stop(3, "c", "Wabern", Town.at(4000, 0), at: Town.noon + 1200)
        )], to: "Wabern")
        m.f.host.alight = true
        m.wait(until: Town.noon)
        var r = TripReminders()
        let orders = r.getOff(m.takeAlarms(), m.f, now: m.now)
        guard case .book(let n) = try XCTUnwrap(orders.first) else { return XCTFail("\(orders)") }
        XCTAssertEqual([n.title, n.body], [
            "Get off now: Wabern", "The \(LiveNews.name(m.f.trip.rides[0].line)) is at your stop."
        ])
        XCTAssertEqual(try XCTUnwrap(n.at), Town.noon + 1192, accuracy: 1)
        XCTAssertEqual(r.offs, [n.id])
        XCTAssertTrue(r.stop().contains(.cancel(n.id)))
        XCTAssertTrue(r.offs.isEmpty)
    }
}
