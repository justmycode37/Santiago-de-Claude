// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// "The last way home" of apps/web/tests/test_app_journey.mts, and the reminder that only the iPhone has.
final class LastWayTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private let here = LatLon(lat: 46.95, lon: 7.44), home = LatLon(lat: 46.75, lon: 7.63)
    private var key: LastWayAsks.Key { .init(date: "2027-01-13", home: home, options: .init()) }

    /// Of the evening of 13 January.
    private func at(_ time: String, _ s: Double = 0) -> Double {
        SwissTime.moment(date: time < "04" ? "2027-01-14" : "2027-01-13", time: time)!.timeIntervalSince1970 + s
    }
    /// A 10 min walk to its stop.
    private func way(_ ride: String, from: LatLon? = nil, asked: Double = 0) -> LastWay {
        LastWay(leave: at(ride) - 600, ride: at(ride), from: from ?? here, asked: asked, line: "S3", stop: "Bern")
    }

    func testWarnedOnceAgainWhenSoonerOrGoneAndAskedEveryMinuteFromTheWarningOn() {
        var now = at("23:00"), last = way("00:11"), asks = LastWayAsks(), told = LastWayTold(), n = 0,
            said: [LastWayTold.News] = []
        func until(_ time: String) {
            while now < at(time) {
                if let turn = asks.ask(from: here, key: key, now: now) { n += 1; asks.answered(turn, .found(last)) }
                if let news = told.news(asks.last, now: now) { said.append(news) }
                now += 10
            }
        }
        until("23:29")
        XCTAssertEqual(asks.last?.says(now: now), .leaveBy(at("00:01")))
        XCTAssertEqual(said, [])
        XCTAssertEqual(n, 3, "every 10 min")
        until("23:35")
        XCTAssertEqual(said, [.leaveBy(at("00:01"))])
        XCTAssertEqual(n, 8, "every minute from the warning on")
        last = way("23:56")
        until("23:37")
        XCTAssertEqual(said.dropFirst(), [.leaveBy(at("23:46"))], "cancelled: the one before, within a minute or so")
        until("23:57")
        last = way("00:06")
        until("23:59")
        XCTAssertEqual(said.count, 2, "only delayed, known after its old time")
        XCTAssertEqual(asks.last?.says(now: now), .leaveNow)
        last = way("23:26")
        until("00:01")
        XCTAssertEqual(asks.last?.says(now: now), .left(at("23:26")))
        XCTAssertEqual(
            said.dropFirst(2),
            [.hasLeft(at("23:26"))],
            "that one too, on the walk to its stop and after its old time"
        )
        until("00:05")
        XCTAssertEqual(said.count, 3, "said once")
    }

    func testTheMinutesAreThoseOfTheCards() {
        let l = way("00:11")
        XCTAssertEqual(l.says(now: at("23:30")), .leaveBy(at("00:01")), "31 min before")
        XCTAssertEqual(l.says(now: at("23:31")), .leaveIn(30))
        XCTAssertEqual(l.says(now: at("23:31", 1)), .leaveIn(29), "nobody is told a minute they do not have")
        XCTAssertEqual(l.says(now: at("00:00", 30)), .leaveNow)
        XCTAssertEqual(l.says(now: at("00:10")), .leaveNow, "until its ride leaves")
        XCTAssertEqual(l.says(now: at("00:11")), .left(at("00:11")))
    }

    func testAskedAnewFromAnotherPlaceOrForAnotherHome() {
        var asks = LastWayAsks()
        let now = at("22:00"), near = LatLon(lat: 46.953, lon: 7.44), far = LatLon(lat: 46.96, lon: 7.44)
        asks.answered(asks.ask(from: here, key: key, now: now)!, .found(way("00:11")))
        XCTAssertNil(asks.ask(from: near, key: key, now: now + 60), "some streets on")
        let turn = asks.ask(from: far, key: key, now: now + 60)
        XCTAssertNotNil(turn)
        XCTAssertNotNil(asks.last, "stays until the answer is there")
        asks.answered(turn!, .failed(isDown: false))
        XCTAssertNil(asks.last, "what is known is not for this place")
        asks.answered(asks.ask(from: far, key: key, now: now + 700)!, .found(way("00:11", from: far)))
        var other = key
        other.home = far
        XCTAssertNotNil(asks.ask(from: far, key: other, now: now + 710))
        XCTAssertNil(asks.last, "to another Home: nothing is known")
    }

    func testWhatHadNoAnswerIsAskedAgainWhenTheEngineOpens() {
        var asks = LastWayAsks()
        let now = at("22:00")
        asks.answered(asks.ask(from: here, key: key, now: now)!, .found(way("00:11")))
        asks.engineOpened()
        XCTAssertNil(asks.ask(from: here, key: key, now: now + 10), "it had one")
        let turn = asks.ask(from: here, key: key, now: now + 700)!
        asks.engineOpened()
        XCTAssertNil(asks.ask(from: here, key: key, now: now + 701), "still being asked")
        asks.answered(turn, .failed(isDown: true))
        XCTAssertNil(asks.ask(from: here, key: key, now: now + 702))
        asks.engineOpened()
        XCTAssertNotNil(asks.last, "stays until the answer is there")
        XCTAssertNotNil(asks.ask(from: here, key: key, now: now + 703))
    }

    func testThatThereIsNoneIsKnownForHereOnly() {
        var asks = LastWayAsks()
        let now = at("22:00"), far = LatLon(lat: 46.96, lon: 7.44)
        XCTAssertNil(asks.none, "nothing is known yet")
        asks.answered(asks.ask(from: here, key: key, now: now)!, .found(nil))
        XCTAssertEqual(asks.none, .nothingGoes)
        let turn = asks.ask(from: far, key: key, now: now + 60)!
        XCTAssertNil(asks.none, "of another place nothing is known")
        asks.answered(turn, .failed(isDown: true))
        XCTAssertNil(asks.none, "no answer is not that there is none")
        asks.answered(asks.ask(from: far, key: key, now: now + 120)!, .found(way("00:11", from: far)))
        XCTAssertNil(asks.none)
        asks.answered(asks.ask(from: far, key: key, now: now + 720)!, .walk)
        XCTAssertEqual(asks.none, .walk, "near enough to walk is something else")
        XCTAssertNil(asks.last)
    }

    func testWhatIsKnownOfAnotherPlaceIsNotForThisOne() {
        var asks = LastWayAsks()
        let now = at("22:00"), near = LatLon(lat: 46.953, lon: 7.44), far = LatLon(lat: 46.96, lon: 7.44)
        asks.answered(asks.ask(from: here, key: key, now: now)!, .found(way("00:11")))
        XCTAssertEqual(asks.last(from: near), way("00:11"))
        let turn = asks.ask(from: far, key: key, now: now + 60)!
        XCTAssertNil(asks.last(from: far), "it is only being asked for")
        asks.answered(turn, .found(way("23:41", from: far)))
        XCTAssertEqual(asks.last(from: far), way("23:41", from: far))
    }

    func testAnAnswerThatComesTooLateAndOneGivenUp() {
        var asks = LastWayAsks()
        let now = at("22:00"), first = asks.ask(from: here, key: key, now: now)!, second = asks.ask(
            from: here,
            key: key,
            now: now + 600
        )!
        XCTAssertFalse(asks.answered(first, .found(way("23:56"))))
        XCTAssertNil(asks.last)
        asks.gaveUp(second)
        let third = asks.ask(from: here, key: key, now: now + 601)
        XCTAssertNotNil(third, "at once")
        asks.forget()
        XCTAssertFalse(asks.answered(third!, .found(way("23:56"))))
    }

    func testAskedAgainInAMinuteWhereTheEngineWasDown() {
        var asks = LastWayAsks()
        let now = at("20:00")
        asks.answered(asks.ask(from: here, key: key, now: now)!, .failed(isDown: true))
        XCTAssertNil(asks.ask(from: here, key: key, now: now + 59))
        asks.answered(asks.ask(from: here, key: key, now: now + 60)!, .failed(isDown: false))
        XCTAssertNil(asks.ask(from: here, key: key, now: now + 120), "refused: the same again in ten minutes")
    }

    func testNothingToSay() {
        func isQuiet(_ at: LatLon? = nil, to: LatLon? = nil, isUnderWay: Bool = false, speed: Double? = nil) -> Bool {
            LastWay.isQuiet(here: at ?? here, home: home, destination: to, isUnderWay: isUnderWay, speed: speed)
        }
        let cinema = LatLon(lat: 46.94, lon: 7.45)
        XCTAssertFalse(isQuiet())
        XCTAssertTrue(isQuiet(LatLon(lat: 46.752, lon: 7.63)), "near home")
        XCTAssertTrue(isQuiet(speed: 6), "on board")
        XCTAssertFalse(isQuiet(speed: 1.4), "on foot")
        XCTAssertTrue(isQuiet(to: home), "on the way home")
        XCTAssertTrue(isQuiet(to: cinema, isUnderWay: true), "asked for from there, on the journey's page")
        XCTAssertFalse(isQuiet(to: cinema), "only planned")
    }

    func testTheSpeedIsThatOfThePositions() throws {
        let t = at("22:00")
        // (a tram at a stop: 10 m/s until now, and the phone says 0)
        let fixes = (0 ..< 10).map { LiveFix(
            coordinate: .init(latitude: 46.95 + Double($0) * 0.0009, longitude: 7.44),
            accuracy: 5,
            time: (t - 90 + Double($0) * 10) * 1000,
            speed: 0
        ) }
        XCTAssertGreaterThan(try XCTUnwrap(LastWay.speed(fixes, now: t)), LastWay.ridingMps)
        XCTAssertNil(LastWay.speed(fixes, now: t + 200), "of a while ago")
    }

    func testPlannedAsMuchEarlierAsTheyHaveGoneOn() {
        let l = way("00:11"), on = LatLon(lat: 46.9527, lon: 7.44) // 300 m
        XCTAssertEqual(l.departure(from: here, now: at("23:00"))?.timeIntervalSince1970, l.leave)
        XCTAssertEqual(l.departure(from: nil, now: at("23:00"))?.timeIntervalSince1970, l.leave)
        XCTAssertEqual(
            try XCTUnwrap(l.departure(from: on, now: at("23:00"))).timeIntervalSince1970,
            l.leave - 300,
            accuracy: 2
        )
        XCTAssertNil(l.departure(from: on, now: at("23:58")), "now")
    }

    // MARK: The reminder

    func testTheReminderSaysFromWhereAndAsOfWhen() {
        let n = LastWayReminder(way: way("00:11", asked: at("22:40"))).notice
        XCTAssertEqual(n.at, at("23:31"))
        XCTAssertEqual(n.kind, .home)
        XCTAssertEqual(n.body, "Leave by 00:01 for the S3 at 00:11 from Bern. As of 22:40.")
    }

    func testTheReminderMovesWithWhatIsHeard() {
        let now = at("22:40"), was = LastWayReminder(way: way("00:11", asked: now))
        let same = was.moved(to: way("00:11", asked: now), now: now + 60)
        XCTAssertEqual(same.orders, [])
        let sooner = was.moved(to: way("23:41", asked: now + 600), now: now + 600)
        XCTAssertEqual(sooner.orders, [.book(LastWayReminder(way: way("23:41", asked: now + 600)).notice)])
        let near = was.moved(to: way("23:26", asked: now + 600), now: now + 600)
        XCTAssertNil(near.reminder, "the app says it itself")
        XCTAssertEqual(near.orders, [.cancel(LastWayReminder.id)])
        let come = was.moved(to: way("23:56", asked: at("23:32")), now: at("23:32"))
        XCTAssertEqual(come.reminder, was)
        XCTAssertEqual(come.orders, [])
    }

    func testWhatTheReminderHasSaidIsNotSaidAgain() {
        var told = LastWayTold()
        let r = LastWayReminder(way: way("00:11"))
        for s in 0 ..< 3 {
            told.hasCome(r)
            XCTAssertNil(told.news(way("00:13"), now: at("23:31", Double(s) * 10)))
        }
        told.hasCome(r)
        XCTAssertEqual(told.news(way("23:56"), now: at("23:32")), .leaveBy(at("23:46")), "much sooner now")
        told.hasCome(r)
        XCTAssertNil(told.news(way("23:56"), now: at("23:33")), "once")
    }

    /// Its train is cancelled before the reminder has come, and it is too late for another reminder: the app says how it is, once.
    func testWhoCountsOnTheReminderHearsThatItIsTooLate() {
        let r = way("00:15"), now = at("23:30")
        var gone = LastWayTold()
        XCTAssertNil(gone.news(r, now: now - 60, booked: r), "the notification says it")
        XCTAssertEqual(gone.news(way("23:26"), now: now, booked: r), .hasLeft(at("23:26")))
        XCTAssertNil(gone.news(way("23:26"), now: now + 10))
        var fresh = LastWayTold()
        XCTAssertEqual(
            fresh.news(way("23:26"), now: now, booked: r),
            .hasLeft(at("23:26")),
            "just opened: only the reminder knows of the other one"
        )
        var late = LastWayTold()
        XCTAssertEqual(late.news(way("23:38"), now: now, booked: r), .leaveBy(at("23:28")), "to be caught in a hurry")
        XCTAssertNil(late.news(way("23:38"), now: now + 10))
        XCTAssertNil(late.news(way("23:38"), now: at("23:39")), "said once")
        var sooner = LastWayTold()
        XCTAssertEqual(
            sooner.news(way("00:09"), now: now, booked: r),
            .leaveBy(at("23:59")),
            "within the half hour by now"
        )
        var none = LastWayTold()
        XCTAssertNil(none.news(way("23:26"), now: now), "nobody counted on it")
    }

    func testTheReminderIsOfferedWhileThereIsTime() {
        XCTAssertTrue(LastWayReminder.isOffered(way("00:11"), now: at("23:27")))
        XCTAssertFalse(LastWayReminder.isOffered(way("00:11"), now: at("23:28")))
    }
}
