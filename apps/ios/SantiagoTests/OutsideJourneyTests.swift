// LOGIC_TEST
import Foundation
import SwiftProtobuf
import Testing
@testable import Santiago

/// The widget "Next trip": its own reader of a trip against the app's, which journey it shows, what it says at each moment, and when it asks again. And when to
/// leave for Home and Work, as the Now page had it last.
struct OutsideJourneyTests {
    private let noon = Double(Fx.noon), min = 60.0
    private let w = OutsideWords.own

    private func ride(
        _ label: String,
        _ from: String,
        _ to: String,
        _ dep: Double,
        _ arr: Double,
        _ change: (inout OutsideJourney.Ride) -> Void = { _ in }
    ) -> OutsideJourney.Ride {
        var r = OutsideJourney.Ride(
            label: label,
            category: String(label.prefix { $0.isLetter }),
            number: String(label.drop { !$0.isNumber }),
            operator: "SBB",
            toward: "Rapperswil",
            from: from,
            to: to,
            dep: noon + dep * min,
            arr: noon + arr * min,
            platform: "2",
            ask: "st:\(label)"
        )
        change(&r)
        return r
    }
    /// 12:10 on foot, S3 12:20 – 12:34, IC 8 12:43 – 13:39 from platform 7, there at 13:45.
    private func journey(
        _ id: String = "a",
        by later: Double = 0,
        first: (inout OutsideJourney.Ride) -> Void = { _ in },
        second: (inout OutsideJourney.Ride) -> Void = { _ in }
    ) -> OutsideJourney {
        OutsideJourney(
            id: id,
            rides: [
                ride("S3", "Münchenbuchsee", "Bern", 20 + later, 34 + later, first),
                ride("IC 8", "Bern", "Zürich HB", 43 + later, 99 + later) { $0.platform = "7"; second(&$0) }
            ],
            before: 10 * min,
            after: 6 * min,
            destination: "Uster",
            day: "Tue 8 Dec"
        )
    }
    private func at(_ m: Double) -> Double {
        noon + m * min
    }

    // MARK: The engine's answer

    private func body(_ message: Data) -> Data {
        func frame(_ flag: UInt8,
                   _ d: Data) -> Data
        {
            Data([flag]) + withUnsafeBytes(of: UInt32(d.count).bigEndian) { Data($0) } + d
        }
        return frame(0, message) + frame(0x80, Data("grpc-status: 0\r\n".utf8))
    }
    private let ok = HTTPURLResponse(
        url: URL(string: OwnServer.address)!,
        statusCode: 200,
        httpVersion: nil,
        headerFields: ["Content-Type": "application/grpc-web+proto"]
    )!

    @Test func itReadsATripAsTheAppDoes() throws {
        let lines = [
            Fx.line("S3", category: "S", mode: .rail),
            Fx.line("IC8", category: "IC", mode: .rail),
            Fx.line("10", category: "B", mode: .bus),
            Fx.line("9", category: "T", mode: .tram),
            Fx.line("3", category: "BAT", mode: .boat),
            Fx.line("", category: "IC", mode: .rail),
            Fx.line("M2", category: "M", mode: .metro),
            Fx.line("5", category: "XY", mode: .onDemand)
        ]
        let mine = "st:be|1|st:us|S3"
        for (n, line) in lines.enumerated() {
            for state in 0 ..< 6 {
                let trip = Kante_V1_Trip.with { t in
                    (t.line, t.headsign, t.cancelled) = (line, "Nach \(n) Zürich", state == 1)
                    var a = Fx.call(
                        2,
                        "Bern",
                        label: ["7", "7AB", "Kante H", ""][n % 4],
                        dep: Fx.at(20, state * 40),
                        aimedDep: Fx.at(20),
                        live: state != 4,
                        planned: state == 5 ? "3" : nil
                    )
                    var b = Fx.call(
                        4,
                        "Uster",
                        label: "1",
                        arr: Fx.at(50, state * 70),
                        aimedArr: Fx.at(50),
                        live: state != 4
                    )
                    (a.skipped, b.skipped) = (state == 2, state == 3)
                    (t.fromSeq, t.toSeq) = (2, 4)
                    t.calls = [
                        Fx.call(1, "Thun", dep: Fx.at(1)),
                        a,
                        Fx.call(3, "Olten", arr: Fx.at(30), dep: Fx.at(31)),
                        b
                    ]
                }
                let leg = Fx.ride("t", line: line, headsign: trip.headsign, from: trip.calls[1],
                                  to: trip.calls[3], cancelled: trip.cancelled)
                let t = JourneyTimeline(Journey(Fx.journey("t", [leg])), destination: "Uster")
                let app = SavedRide(t.rides[0], in: t), m = try #require(try OutsideTrip.ride(
                    [UInt8](trip.serializedData())[...],
                    mine
                ))
                #expect(
                    [m.label, m.from, m.to, m.category] == [app.label, app.from, app.to, app.category],
                    "\(n) \(state)"
                )
                let late = t.rides[0].from.lateMinutes(arrival: false)
                #expect([m.dep, m.arr, Double(m.late)] == [app.dep, app.arr, Double(late)], "\(n) \(state)")
                #expect(
                    [m.platform, m.planned, m.trouble?.rawValue] == [
                        app.quay?.label,
                        app.quay?.planned,
                        t.rides[0].trouble()?.rawValue
                    ],
                    "\(n) \(state)"
                )
                #expect(app.quay == nil || m.kind.rawValue == app.quay?.kind.rawValue, "\(n) \(state)")
                #expect(m.line == ShownLine(line, to: trip.headsign) && m.ask == mine)
            }
        }
        let without = Kante_V1_Trip.with {
            ($0.fromSeq, $0.toSeq) = (2, 4)
            $0.calls = [Fx.call(2, "Bern", dep: Fx.at(1))]
        }
        #expect(
            try OutsideTrip.ride([UInt8](without.serializedData())[...], mine) == nil,
            "it does not make the two stops"
        )
    }

    @Test func itAsksForTheRidesOneByOne() async throws {
        let trip = Kante_V1_Trip.with { t in
            (t.line, t.headsign) = (Fx.line("S3", category: "S", mode: .rail), "Belp")
            (t.fromSeq, t.toSeq) = (1, 5)
            t.calls = [
                Fx.call(1, "Münchenbuchsee", dep: Fx.at(22), aimedDep: Fx.at(20), live: true),
                Fx.call(5, "Bern", arr: Fx.at(36), aimedArr: Fx.at(34), live: true)
            ]
        }
        nonisolated(unsafe) var asked: [String] = []
        let answer = body(try trip.serializedData()), ok = ok
        let unknown = HTTPURLResponse(
            url: ok.url!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["grpc-status": "5"]
        )!
        let got = try await OutsideTrip.load(journey(), engine: OwnServer.address) { q in
            #expect(q.url?.absoluteString == "\(OwnServer.address)/kante.v1.Engine/GetTrip")
            let t = try Kante_V1_TripRequest(serializedBytes: q.httpBody!.dropFirst(5))
            asked.append(t.id)
            return t.id == "st:S3" ? (answer, ok) : (Data(), unknown)
        }
        #expect(asked == ["st:S3", "st:IC 8"])
        #expect(got.count == 2 && got[0]?.late == 2 && got[1] == nil)
        // It keeps the names it was saved with, and what the engine does not know as it was.
        let j = journey().with(OutsideHeard(rides: got, at: at(5), tried: at(5)))
        #expect(j.rides[0].dep == at(22) && j.rides[0].late == 2)
        #expect(j.rides[1] == journey().rides[1] && j.asOf == at(5))
        #expect(
            journey().with(OutsideHeard(rides: [nil], at: at(5), tried: at(5))) == journey(),
            "another journey's by now"
        )
        var newer = journey()
        newer.asOf = at(6)
        #expect(newer.with(OutsideHeard(rides: got, at: at(5), tried: at(5))) == newer, "the app knew it later")
    }

    private func store()
        -> OutsideStore
    {
        OutsideStore(defaults: UserDefaults(suiteName: "outside-tests-\(UUID().uuidString)")!)
    }

    /// Without a network it goes on with what it has, asks again soon, and a second widget does not ask at once for the same.
    @Test func whatFailedLeavesWhatWasKnown() async throws {
        let s = store(),
            gone: (URLRequest) async throws -> (Data, URLResponse) = { _ in throw URLError(.notConnectedToInternet) }
        #expect(s.tell([journey()]) && !s.tell([journey()]))
        s.keep(OutsideHeard(rides: [journey(by: 3).rides[0], nil], at: at(-20), tried: at(-20)), of: "a")
        let heard = await OutsideTrip.ask(s, now: at(0), send: gone)
        let h = try #require(heard["a"])
        #expect(h.fails == 1 && h.at == at(-20) && h.tried == at(0))
        #expect(h.rides.first??.dep == at(23))
        #expect(OutsideJourney.nextAsk(of: s.journeys, heard: heard, now: at(0)) == at(5))
        #expect(OutsideJourney.due(of: s.journeys, heard: heard, now: at(1)).isEmpty)
        #expect(OutsideJourney.due(of: s.journeys, heard: heard, now: at(5)).map(\.id) == ["a"])
        // removed: nothing of it stays
        s.tell([])
        #expect(s.journeys.isEmpty && s.heard.isEmpty)
        s.keep(OutsideHeard(tried: at(1)), of: "a")
        #expect(s.heard.isEmpty)
    }

    // MARK: Which one

    @Test func theFollowedOneComesFirstThenTheNextToLeaveFor() {
        let a = journey("a"), b = journey("b", by: 100), c = journey(OutsideJourney.followed, by: 300)
        func id(_ all: [OutsideJourney], _ m: Double) -> String? {
            OutsideJourney.next(of: all, now: at(m))?.id
        }
        #expect(id([b, a], 0) == "a" && id([b, a, c], 0) == OutsideJourney.followed && id([], 0) == nil)
        #expect(id([a, b], 60) == "a", "under way")
        #expect(id([a, b], 85) == "b", "soon to leave for, while nobody knows whether they are on the other")
        #expect(id([a, b], 111) == "b" && id([a], 111) == nil, "it is over")
    }

    // MARK: What it says

    private func says(_ m: Double, _ j: OutsideJourney? = nil) -> TripNow {
        (j ?? journey()).said(w, now: at(m))
    }

    @Test func itSaysWhatToDoAtEachMoment() {
        let ahead = says(0)
        #expect(ahead.clock == .leave && ahead.day == nil)
        #expect([ahead.untilText, ahead.place, ahead.badge?.label, ahead.detail] == [
            "12:10",
            "Münchenbuchsee",
            "S3",
            "12:20 · Platform 2"
        ])
        #expect(ahead.arrival == "13:45" && ahead.legs?.count == 5)
        let there = says(12)
        #expect(there.clock == .departure && [there.verb, there.untilText, there.detail] == [
            "Get on",
            "12:20",
            "Platform 2"
        ])
        let on = says(25)
        #expect(on.isThen == true && [on.verb, on.place, on.untilText, on.badge?.label, on.detail] == [
            "Get off",
            "Bern",
            "12:34",
            "IC 8",
            "Platform 7 · 12:43"
        ])
        let change = says(36)
        #expect([change.verb, change.place, change.sign, change.untilText, change.badge?.label] == [
            "Transfer",
            "Platform",
            "7",
            "12:43",
            "IC 8"
        ])
        let last = says(60), home = says(100)
        #expect(last.isThen != true && [last.place, last.detail] == ["Zürich HB", "to Rapperswil"])
        #expect([home.verb, home.place, home.untilText] == ["Walk", "Uster", "13:45"])
        #expect([says(-24 * 60).day, says(-3 * 24 * 60).day] == ["Tomorrow", "Tue 8 Dec"])
    }

    @Test func itsStopHasTheSignOfThePlatformToGoTo() {
        func stop(_ m: Double) -> OutsideJourney.Stop {
            journey().stop(now: at(m))
        }
        let wanted: [OutsideJourney.Stop] = [
            .init(name: "Münchenbuchsee", sign: "2"),
            .init(name: "Bern", sign: "7", isThen: true),
            .init(name: "Bern", sign: "7"),
            .init(name: "Zürich HB", isThen: true),
            .init(name: "Uster")
        ]
        #expect([0, 25, 36, 60, 100].map(stop) == wanted)
        #expect(journey(first: { ($0.platform, $0.planned) = ("4", "2") }).stop(now: at(0)) == .init(
            name: "Münchenbuchsee",
            sign: "4",
            isChanged: true
        ))
    }

    @Test func whatIsOffIsSaid() {
        #expect(says(0, journey(second: { $0.trouble = .cancelled })).title == "IC 8 is cancelled")
        #expect(
            says(0, journey(first: { $0.label = "10"; $0.category = "B"; $0.trouble = .cancelled })).title ==
                "Bus 10 is cancelled"
        )
        #expect(says(0, journey(first: { $0.trouble = .cancelled })).tone == .trouble)
        #expect(says(25, journey(first: { $0.trouble = .from })).title == "S3 no longer stops at Münchenbuchsee")
        #expect(says(25, journey(first: { $0.trouble = .to })).title == "S3 no longer stops at Bern")
        #expect(says(0, journey(first: { $0.arr += 10 * 60 })).title == "Not enough time to change at Bern")
        #expect(says(0, journey(first: { ($0.platform, $0.planned) = ("4", "2") })).warning == "Platform 4, not 2")
        #expect(says(12, journey(first: { $0.late = 3 })).untilLate == "+3")
    }

    /// Nobody is told to get off a train that does not run: it is off until it should have arrived, whenever that was heard.
    @Test func aCancelledRideIsOffUntilItShouldHaveArrived() {
        for heard in [0.0, 19, 21, 30] {
            var j = journey(first: { $0.trouble = .cancelled })
            j.asOf = at(heard)
            for m in [heard, 20.4, 21, 25, 33.9] where m >= heard {
                #expect(says(m, j).tone == .trouble && says(m, j).title == "S3 is cancelled", "\(heard) \(m)")
                #expect(says(m, j).verb == nil && says(m, j).until == nil, "\(heard) \(m)")
            }
        }
        let second = journey(second: { $0.trouble = .cancelled })
        for m in [0.0, 25, 36, 44, 98] { #expect(says(m, second).title == "IC 8 is cancelled", "\(m)") }
        #expect(says(99, second).tone != .trouble)
    }

    /// Without its first ride there is no second one to change to, also once the first should have arrived; unless they were seen on one of them.
    @Test func withoutItsFirstRideTheJourneyStaysOff() {
        for why in [OutsideJourney.Ride.Trouble.cancelled, .from] {
            let off = journey(first: { $0.trouble = why })
            for m in [34.0, 34.1, 36, 50, 100] {
                #expect(says(m, off).tone == .trouble && says(m, off).verb == nil, "\(why) \(m)")
                #expect(says(m, off).title == says(0, off).title, "\(why) \(m)")
            }
            #expect(says(34.1, journey(first: { ($0.trouble, $0.isAboard) = (why, true) })).verb == "Transfer")
            let other = journey(first: { $0.trouble = why }, second: { $0.isAboard = true })
            #expect(says(50, other).verb == "Get off")
        }
        // (it took them past their stop: what comes then nobody knows)
        #expect(says(34.1, journey(first: { $0.trouble = .to })).verb == "Transfer")
    }

    /// Seen aboard, a ride that leaves out both of their stops still does not stop where they get off.
    @Test func bothStopsLeftOutAreKept() throws {
        let trip = Kante_V1_Trip.with { t in
            (t.line, t.headsign) = (Fx.line("S3", category: "S", mode: .rail), "Belp")
            (t.fromSeq, t.toSeq) = (1, 5)
            t.calls = [Fx.call(1, "Münchenbuchsee", dep: Fx.at(20)), Fx.call(5, "Bern", arr: Fx.at(34))]
            for i in t.calls.indices { t.calls[i].skipped = true }
        }
        let read = try #require(try OutsideTrip.ride([UInt8](trip.serializedData())[...], "st:S3"))
        #expect(read.trouble == .from && read.skipsBoth == true && read.off == .from)
        let heard = OutsideHeard(rides: [read, nil], at: at(22), tried: at(22))
        #expect(says(25, journey().with(heard)).title == "S3 no longer stops at Münchenbuchsee")
        let aboard = journey(first: { $0.isAboard = true }).with(heard)
        #expect(says(25, aboard).title == "S3 no longer stops at Bern" && says(25, aboard).verb == nil)
        // the app's own
        var from = Fx.call(1, "Bern", dep: Fx.at(7)), to = Fx.call(2, "Zürich HB", arr: Fx.at(62))
        (from.skipped, to.skipped) = (true, true)
        let t = JourneyTimeline(Journey(Fx.journey("both", [
            Fx.ride("ic", line: Fx.ic, headsign: "Zürich HB", from: from, to: to)
        ])), destination: "Zürich HB")
        let waiting = try #require(OutsideJourney(followed: t))
        let on = try #require(OutsideJourney(followed: t, aboard: [0]))
        #expect(waiting.rides[0].trouble == .from && waiting.rides[0].skipsBoth == true)
        #expect(on.rides[0].off == .to)
    }

    /// An answer with the timetable alone says nothing about a ride that was off, nor is anything newer for it; one with live data does.
    @Test func onlyLiveDataTakesACancellationAway() async throws {
        func answer(_ state: Kante_V1_LiveState?, _ dep: Int, _ arr: Int) throws -> Data {
            body(try Kante_V1_Trip.with { t in
                (t.line, t.headsign) = (Fx.line("S3", category: "S", mode: .rail), "Belp")
                (t.fromSeq, t.toSeq) = (1, 5)
                t.calls = [
                    Fx.call(1, "Münchenbuchsee", dep: Fx.at(dep), aimedDep: Fx.at(dep)),
                    Fx.call(5, "Bern", arr: Fx.at(arr), aimedArr: Fx.at(arr))
                ]
                if let state { t.liveInfo.state = state }
            }.serializedData())
        }
        let off = journey(first: { $0.trouble = .cancelled }), ok = ok
        let states: [(Kante_V1_LiveState?, Bool)] = [
            (nil, false), (.timetable, false), (.stale, false), (.observed, true), (.predicted, true)
        ]
        for (state, runs) in states {
            let first = try answer(state, 20, 34), second = try answer(state, 43, 99)
            // the widget had heard it, or the app had
            for isApps in [false, true] {
                let s = store()
                var told = isApps ? off : journey()
                if isApps { told.asOf = at(-10) }
                s.tell([told])
                if !isApps { s.keep(OutsideHeard(rides: off.rides, at: at(-10), tried: at(-10)), of: "a") }
                let heard = await OutsideTrip.ask(s, now: at(5)) { q in
                    let t = try Kante_V1_TripRequest(serializedBytes: q.httpBody!.dropFirst(5))
                    return (t.id == "st:S3" ? first : second, ok)
                }
                let j = told.with(heard["a"])
                #expect((says(6, j).tone == .trouble) == !runs, "\(String(describing: state)) \(isApps)")
                #expect(j.asOf == (runs ? at(5) : at(-10)), "\(String(describing: state)) \(isApps)")
            }
        }
        // the app heard it only after the widget had asked, and wrote it down as older
        var app = off
        app.asOf = at(2)
        let plain = app.with(OutsideHeard(rides: journey().rides, at: at(5), tried: at(5)))
        #expect(says(6, plain).tone == .trouble && plain.asOf == at(2))
        // nothing was wrong with it: the timetable will do
        #expect(journey().filled(journey().rides)?.count == 2 && journey().isWhole(journey().rides, now: at(0)))
    }

    /// Where the live data has stopped the timetable takes no delay and no other platform away either: they stay, and are as old as they were.
    @Test func onlyLiveDataTakesADelayAway() {
        let plan = journey().rides
        var live = plan
        live[0].isLive = true
        let all = [
            journey(first: { $0.late = 5 }), journey(first: { $0.lateArr = 5 }), journey(first: { $0.isLive = true }),
            journey(first: { ($0.platform, $0.planned) = ("7", "2") })
        ]
        for known in all {
            var j = known
            j.asOf = at(-10)
            #expect(j.filled(plan)?[0] == known.rides[0] && !j.isWhole(plan, now: at(0)))
            let after = j.with(OutsideHeard(rides: plan, at: at(5), tried: at(5)))
            #expect(after.rides[0] == known.rides[0] && after.asOf == at(-10))
            #expect(j.filled(live)?[0] == live[0] && j.isWhole(live, now: at(0)))
        }
        // (what the engine still has of it, though not live any more, is news)
        let less = journey(first: { $0.late = 3 }).rides
        #expect(journey(first: { $0.late = 5 }).filled(less)?[0]?.late == 3)
    }

    /// A delay of a stop without the word "live" says nothing of the platform: it counts, and they are not sent to the old one again.
    @Test func aDelayLeavesTheOtherPlatform() throws {
        let moved = journey(first: { ($0.platform, $0.planned) = ("7", "2") })
        let all: [(Int, OutsideJourney.Ride.Trouble?)] = [(3, nil), (0, .to)]
        for (new, off) in all {
            let late = journey(first: { ($0.platform, $0.late, $0.trouble) = ("2", new, off) }).rides
            let j = moved.with(OutsideHeard(rides: late, at: at(5), tried: at(5)))
            for r in [try #require(moved.filled(late)?[0]), j.rides[0]] {
                #expect(r.late == new && r.trouble == off && r.platform == "7" && r.planned == "2")
            }
            #expect(moved.isWhole(late, now: at(5)) && j.asOf == at(5))
        }
        // live data knows better
        let back = journey(first: { ($0.platform, $0.isLive) = ("2", true) }).rides
        let j = moved.with(OutsideHeard(rides: back, at: at(5), tried: at(5)))
        #expect(j.rides[0].platform == "2" && j.rides[0].planned == nil)
    }

    /// What the engine says of a change counts until the ride before is there: then they are making it.
    @Test func theEnginesWordOnAChangeEndsWithTheRideBefore() {
        let j = journey(second: { $0.isMissed = true })
        #expect(j.off(at(0)) == .missed(1) && j.off(at(33.9)) == .missed(1))
        #expect(j.off(at(34)) == nil && !j.isMissed(1, now: at(34)) && says(35, j).tone != .trouble)
        #expect(j.turns.contains(at(34)))
        // (by the times it cannot be made as long as they say so)
        let late = journey(first: { $0.arr = at(50) }, second: { $0.isMissed = true })
        #expect(late.off(at(42)) == .missed(1) && late.isMissed(1, now: at(51)))
    }

    /// It stays missed until there is as much more time for it as it was short of.
    @Test func aChangeCanBeMadeOnceThereIsEnoughMoreTime() {
        func after(_ lacksS: Double?, arr: Double = 34, dep: Double = 43) -> OutsideJourney.Ride {
            let known = journey(second: { ($0.isMissed, $0.lacksS) = (true, lacksS) })
            let heard = journey(first: { $0.arr = at(arr) }, second: { $0.dep = at(dep) })
            return known.with(OutsideHeard(rides: heard.rides, at: at(5), tried: at(5))).rides[1]
        }
        #expect(after(180).isMissed == true && after(180).lacksS == 180)
        #expect(after(180, dep: 44).isMissed == true && after(180, dep: 44).lacksS == 120)
        #expect(after(180, dep: 45.9).isMissed == true && after(180, arr: 33, dep: 45).isMissed == nil)
        #expect(after(180, dep: 46).isMissed == nil)
        // (the app tells full minutes, the engine's answer has the seconds too: these alone are no more or less time)
        #expect(after(30, arr: 34.8, dep: 43.9).isMissed == true && after(30, arr: 34.8, dep: 44.1).isMissed == nil)
        // (it does not say how much is missing: only the engine takes that back)
        #expect(after(nil, dep: 60).isMissed == true)
    }

    /// What the widget has kept of a ride has the app's word of then in it: what the app says now counts.
    @Test func onlyTheAppSaysThatAChangeIsMissed() throws {
        let missed = journey(second: { ($0.isMissed, $0.lacksS) = (true, 60) }),
            live = journey(first: { $0.isLive = true })
        let kept = try #require(missed.filled([live.rides[0], nil]))
        #expect(kept[1]?.isMissed == true)
        let heard = OutsideHeard(rides: kept, at: at(5), tried: at(5), isPart: true)
        var now = journey()
        now.asOf = at(0)
        #expect(now.with(heard).rides.map(\.isMissed) == [nil, nil] && now.with(heard).rides[0].isLive == true)
        #expect(now.with(heard).rides[1].lacksS == nil && missed.with(heard).rides[1].isMissed == true)
    }

    /// A ride that nothing new was heard of keeps its age, and gives it to the whole only while it is ahead.
    @Test func whatIsOverAgesNothing() {
        var known = journey(first: { $0.isLive = true })
        known.asOf = at(-10)
        func asOf(_ m: Double, since: Double? = nil) -> Double? {
            known.with(OutsideHeard(rides: journey().rides, at: at(m), tried: at(m), isPart: since == nil ? nil : true,
                                    since: since.map(at))).asOf
        }
        #expect(asOf(20) == at(-10), "still on the way")
        #expect(asOf(36) == at(36), "there")
        #expect(
            asOf(20, since: 5) == at(5) && asOf(20, since: -20) == at(-10),
            "never older than what was heard before"
        )
    }

    /// Where they were to get on is left out: it did not take them along, unless the app has seen them on it. The widget's own ask does not know that.
    @Test func aRideThatLeavesOutTheirStopTookNobodyUnlessSeenAboard() {
        let skips = journey(first: { $0.trouble = .from })
        for m in [0.0, 19, 21, 33.9] { #expect(says(m, skips).tone == .trouble && says(m, skips).verb == nil, "\(m)") }
        #expect(says(25, journey(first: { ($0.trouble, $0.isAboard) = (.from, true) })).verb == "Get off")
        let aboard = journey(first: { $0.isAboard = true })
        #expect(says(25, aboard.with(OutsideHeard(rides: skips.rides, at: at(22), tried: at(22)))).verb == "Get off")
        #expect(says(25, journey().with(OutsideHeard(rides: skips.rides, at: at(22), tried: at(22)))).tone == .trouble)
        let off = journey(first: { ($0.trouble, $0.isAboard) = (.cancelled, true) })
        #expect(says(25, off).title == "S3 is cancelled", "aboard or not")
    }

    @Test func theAppTellsWhichRidesTheyWereSeenOn() throws {
        var from = Fx.call(1, "Bern", dep: Fx.at(7))
        from.skipped = true
        let t = JourneyTimeline(Journey(Fx.journey("skips", [
            Fx.ride("ic", line: Fx.ic, headsign: "Zürich HB", from: from, to: Fx.call(2, "Zürich HB", arr: Fx.at(62)))
        ])), destination: "Zürich HB")
        let waiting = try #require(OutsideJourney(followed: t)), on = try #require(OutsideJourney(
            followed: t,
            aboard: [0]
        ))
        #expect(waiting.rides[0].trouble == .from && waiting.rides[0].isAboard == nil)
        #expect(on.rides[0].trouble == nil && on.rides[0].isAboard == true)
        // (written by an earlier version)
        let text = String(decoding: try JSONEncoder().encode(waiting), as: UTF8.self)
        #expect(!text.contains("isAboard"))
        #expect(try JSONDecoder().decode(OutsideJourney.self, from: Data(text.utf8)) == waiting)
    }

    /// The widget's own asks and the app's news come in any order: only an answer that has the ride running again takes it back.
    @Test func aCancellationIsNotLostWithLaterNews() throws {
        let plain = journey(first: { $0.isLive = true }), off = journey(first: { $0.trouble = .cancelled })
        func says(_ j: OutsideJourney, _ m: Double) -> TripNow.Tone {
            self.says(m, j).tone
        }
        // heard before it was to leave, and again after that
        for m in [15.0, 25] {
            let j = plain.with(OutsideHeard(rides: off.rides, at: at(m), tried: at(m)))
            #expect(j.asOf == at(m) && says(j, 26) == .trouble, "\(m)")
        }
        // then the engine knows that ride no more, or none of them
        let known = plain.with(OutsideHeard(rides: off.rides, at: at(15), tried: at(15)))
        let filled = try #require(known.filled([nil, plain.rides[1]]))
        #expect(says(plain.with(OutsideHeard(rides: filled, at: at(25), tried: at(25))), 26) == .trouble)
        #expect(known.filled([nil, nil]) == nil)
        // it runs after all
        let again = try #require(known.filled([plain.rides[0], nil]))
        #expect(says(plain.with(OutsideHeard(rides: again, at: at(25), tried: at(25))), 26) == .ride)
        // the app heard it after the widget, within the step in which it says when
        var app = off
        (app.id, app.asOf) = (OutsideJourney.followed, at(10))
        let runs = OutsideHeard(rides: plain.rides, at: at(12), tried: at(12))
        #expect(says(app.with(runs), 25) == .trouble)
        #expect(says(app.with(OutsideHeard(rides: plain.rides, at: at(20), tried: at(20))), 25) == .ride)
    }

    @Test func anAnswerWithoutTheRideLeavesItCancelled() async throws {
        let s = store(), off = journey(first: { $0.trouble = .cancelled }), unknown = HTTPURLResponse(
            url: ok.url!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["grpc-status": "5"]
        )!
        s.tell([journey()])
        s.keep(OutsideHeard(rides: off.rides, at: at(5), tried: at(5)), of: "a")
        let heard = await OutsideTrip.ask(s, now: at(22)) { _ in (Data(), unknown) }
        let h = try #require(heard["a"])
        #expect(h.at == at(5) && h.tried == at(22) && h.fails == 0)
        #expect(says(25, journey().with(h)).title == "S3 is cancelled")
    }

    /// An answer that leaves out a ride still ahead brings its news, but its times are no newer for that.
    @Test func theAgeMovesOnlyWithAllRidesAhead() async throws {
        let trip = Kante_V1_Trip.with { t in
            (t.line, t.headsign) = (Fx.line("IC8", category: "IC", mode: .rail), "Romanshorn")
            (t.fromSeq, t.toSeq) = (1, 5)
            t.calls = [
                Fx.call(1, "Bern", dep: Fx.at(46), aimedDep: Fx.at(43), live: true),
                Fx.call(5, "Zürich HB", arr: Fx.at(102), aimedArr: Fx.at(99), live: true)
            ]
        }
        let answer = body(try trip.serializedData()), ok = ok, unknown = HTTPURLResponse(
            url: ok.url!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["grpc-status": "5"]
        )!
        func asked(_ m: Double, _ before: OutsideHeard?) async throws -> OutsideJourney {
            let s = store()
            s.tell([journey()])
            if let before { s.keep(before, of: "a") }
            let heard = await OutsideTrip.ask(s, now: at(m)) { q in
                let t = try Kante_V1_TripRequest(serializedBytes: q.httpBody!.dropFirst(5))
                return t.id == "st:IC 8" ? (answer, ok) : (Data(), unknown)
            }
            return journey().with(try #require(heard["a"]))
        }
        let before = OutsideHeard(rides: journey().rides, at: at(-25), tried: at(-25))
        let ahead = try await asked(10, before)
        #expect(ahead.rides[1].late == 3 && ahead.asOf == at(-25) && ahead.isOld(at(10)))
        let never = try await asked(10, nil)
        #expect(never.rides[1].late == 3 && never.asOf == nil && never.isOld(at(10)))
        // (the first ride is over: nothing more is to be heard of it)
        let later = try await asked(36, before)
        #expect(later.rides[1].late == 3 && later.asOf == at(36) && !later.isOld(at(36)))
    }

    /// What does not work says its day and its age; the smallest say the age too, and VoiceOver what is shown.
    @Test func theSmallestSayTheAgeAndTheDayOfWhatIsOff() throws {
        func shown(_ m: Double, _ asOf: Double?, _ j: OutsideJourney? = nil) -> TripShown {
            var j = j ?? journey()
            j.asOf = asOf.map(at)
            return TripShown([j], words: w, now: at(m))
        }
        let read = OutsideClock.hm(Date(timeIntervalSince1970: at(-40)))
        let old = shown(0, -40), fresh = shown(0, -5)
        #expect(old.line == "12:10 · As of \(read)" && old.age?.text == "As of \(read)" && old.age?.time == read)
        #expect(fresh.line == "12:10 Münchenbuchsee" && fresh.age == nil && shown(0, nil).age?.time == "")
        let off = journey(first: { $0.trouble = .cancelled })
        let tomorrow = shown(-24 * 60, -24 * 60, off), today = shown(0, -40, off)
        #expect(tomorrow.line == "Tomorrow · S3 is cancelled")
        #expect(tomorrow.now?.detail == "Tomorrow 12:20 · Münchenbuchsee" && today.now?
            .detail == "12:20 · Münchenbuchsee")
        #expect(shown(-72 * 60, -72 * 60, off).now?.day == "Tue 8 Dec" && today.now?.day == nil)
        #expect(today.spoken().hasSuffix("As of \(read)") && today.line == "S3 is cancelled")
        #expect(today.spoken(isLocked: true) == "This journey no longer works", "as the sign says, without a name")
        for m in [0.0, 12, 25, 36, 60, 100] {
            for j in [journey(), off, journey(first: { $0.trouble = .from })] {
                let text = shown(m, -40, j).spoken(isLocked: true)
                for name in ["Münchenbuchsee", "Bern", "Zürich", "Uster", "Rapperswil"] {
                    #expect(!text.contains(name), "\(m): \(text)")
                }
                #expect(!text.isEmpty, "\(m)")
            }
        }
        #expect(shown(0, -5).spoken(isLocked: true) == "Leave at 12:10, Train S3")
        #expect(shown(0, -5).spoken().contains("Münchenbuchsee"))
    }

    /// The Lock Screen's smallest: a trip of another day says so, and the time of getting off has the stop beside it, not the next line.
    @Test func theSmallestSaysTheDayAndTheStop() {
        func shown(_ m: Double, _ j: OutsideJourney? = nil) -> TripShown {
            var j = j ?? journey()
            j.asOf = at(m)
            return TripShown([j], words: w, now: at(m))
        }
        #expect([shown(0).circle, shown(0).line] == ["S3", "12:10 Münchenbuchsee"])
        #expect([shown(-24 * 60).circle, shown(-24 * 60).line] == ["Tomorrow", "Tomorrow 12:10 Münchenbuchsee"])
        #expect([shown(-72 * 60).circle, shown(-72 * 60).line] == ["Tue 8 Dec", "Tue 8 Dec 12:10 Münchenbuchsee"])
        // just before midnight: what runs down is the line's, the time alone needs its day
        let night = shown(12 * 60 - 20, journey(by: 12 * 60 - 5))
        #expect([night.circle, night.line] == ["S3", "Tomorrow 00:05 Münchenbuchsee"])
        #expect(shown(25).circle == "Bern" && shown(25).isStopInCircle && !shown(0).isStopInCircle)
        #expect(shown(36).circle == "IC 8" && shown(60).circle == "IC 8")
        #expect(shown(100).circle == "Uster" && shown(100).isStopInCircle)
        #expect(shown(25, journey(first: { $0.to = "Bern, Weissenbühl" })).circle == "Weissenbühl")
        #expect(OutsideJourney.Stop(name: "Bern,").short == "Bern,")
    }

    /// Whenever iOS looks: the picture on show counts down to nothing that has gone, and once all are over there is none.
    @Test func nothingThatIsOverStays() {
        for all in [
            [journey()],
            [journey(), journey("b", by: 30), journey("c", by: 60 * 26)],
            (0 ..< 6).map { journey("\($0)", by: Double($0) * 95) },
            []
        ] {
            for start in [-60.0 * 30, -90, 0, 24, 40, 105] {
                let dates = OutsideJourney.dates(of: all, from: at(start))
                #expect(dates.first == at(start) && dates.count <= OutsideJourney.maxEntries && zip(
                    dates,
                    dates.dropFirst()
                ).allSatisfy { $1 - $0 >= OutsideJourney.apartS })
                // (the last one is drawn without a journey, so it may stay)
                #expect(all.allSatisfy { $0.isOver(at(start)) } || dates.count > 1)
                for (from, to) in zip(dates, dates.dropFirst()) {
                    guard let j = OutsideJourney.next(of: all, now: from) else { continue }
                    let n = j.said(w, now: from)
                    if n.tone != .trouble, let until = n.until?.timeIntervalSince1970 { #expect(
                        to - until <= OutsideJourney.apartS,
                        "\(j.id) at \((from - noon) / 60): \(n.title)"
                    ) }
                    #expect(j.arrive + OutsideJourney.apartS >= to, "\(j.id) is over")
                }
                if all.count < 3 { #expect(OutsideJourney.next(of: all, now: dates[dates.count - 1]) == nil) }
            }
        }
    }

    // MARK: Asking

    /// Few asks of the 40 to 70 a day iOS gives: for one journey a day ahead no more than one in a quarter of an hour of its last hour and on the way.
    @Test func itAsksOftenOnlyWhereItMatters() {
        var t = at(-60 * 30), asks = 0, heard: [String: OutsideHeard] = [:]
        let all = [journey()]
        while let next = OutsideJourney.nextAsk(of: all, heard: heard, now: t) {
            if !OutsideJourney.due(of: all.map { $0.with(heard[$0.id]) }, heard: heard, now: t)
                .isEmpty
            { asks += 1; heard["a"] = OutsideHeard(
                rides: [nil, nil],
                at: t,
                tried: t
            ) }
            #expect(next >= t + 300)
            t = next
        }
        #expect((10 ... 14).contains(asks), "\(asks)")
        #expect(OutsideJourney.nextAsk(of: [], heard: [:], now: at(0)) == nil)
        let short = OutsideJourney(
            id: "s",
            rides: [ride("IC 8", "Bern", "Zürich HB", 0, 56) { $0.ask = nil }],
            destination: "Zürich HB",
            day: ""
        )
        #expect(OutsideJourney.due(of: [short], heard: [:], now: at(-5)).isEmpty && !short.isOld(at(-5)))
        #expect(OutsideJourney.nextAsk(of: [short], heard: [:], now: at(-5)) == at(56))
    }

    @Test func itSaysWhenItsTimesAreOld() {
        var j = journey()
        #expect(j.isOld(at(0)) && !j.isOld(at(-120)), "never heard of: said in the hour before")
        j.asOf = at(-10)
        #expect(!j.isOld(at(0)) && j.isOld(at(21)))
    }

    // MARK: What the app writes

    private func saved(_ description: String, _ rides: String = "st:be|1|st:zh|IC8 st:zh|2|st:us|S15") -> SavedJourney {
        func end(_ name: String, _ lon: Double) -> JourneyEnd {
            JourneyEnd(HistoryPlace(
                title: name,
                sub: "",
                kind: "station",
                origin: "kante",
                lat: 47,
                lon: lon,
                kanteID: "st:\(name)"
            ).searchResult.appPlace)
        }
        return SavedJourney(
            id: "A1-B2",
            j: SharedJourney(
                from: end("Bern", 7.4),
                to: end("Uster", 8.7),
                arriveBy: false,
                at: Int(noon),
                rides: rides,
                description: description
            ),
            dep: Int(noon),
            arr: Int(noon + 80 * 60),
            t: 1
        )
    }

    @Test func aSavedJourneyIsWrittenAsTheCardHasIt() throws {
        var s = saved("As written")
        let legs = [
            Fx.walk(.access, dep: Fx.noon, arr: Fx.at(7)),
            Fx.ride("ic", line: Fx.ic, headsign: "Zürich HB", from: Fx.call(1, "Bern", dep: Fx.at(7)),
                    to: Fx.call(2, "Zürich HB", arr: Fx.at(62))),
            Fx.ride("s", line: Fx.line("S15", category: "S", mode: .rail), headsign: "Uster",
                    from: Fx.call(1, "Zürich HB", dep: Fx.at(65)), to: Fx.call(2, "Uster", arr: Fx.at(76))),
            Fx.walk(.egress, dep: Fx.at(76), arr: Fx.at(80))
        ]
        let timeline = JourneyTimeline(Journey(Fx.journey("saved", legs)), destination: "Uster")
        s.plan = KeptJourney(timeline)
        let j = try #require(OutsideJourney(s))
        #expect(j.leave == noon && j.arrive == at(80))
        #expect([j.id, j.destination, j.day] + j.rides.map(\.label) == ["A1-B2", "Uster", "Tue 8 Dec", "IC 8", "S15"])
        for (i, ride) in j.rides.enumerated() {
            let key = try #require(ride.ask)
            #expect(key == legs[i + 1].ride.key)
            let body = try #require(OutsideTrip.request(key, engine: OwnServer.address)?.httpBody)
            let request = try Kante_V1_TripRequest(serializedBytes: body.dropFirst(5))
            let expected = Kante_V1_TripRequest.with { $0.id = key }
            #expect(request == expected)
        }
        var invalid = legs
        invalid[1].ride.to.quay.stationID = "home"
        s.plan = KeptJourney(JourneyTimeline(Journey(Fx.journey("private", invalid)), destination: "Home"))
        let other = try #require(OutsideJourney(s))
        #expect(other.rides[0].ask == nil && other.rides[1].ask != nil)
        #expect(other.with(OutsideHeard(rides: [j.rides[0], nil], at: noon, tried: noon)) == other)
        #expect(OutsideJourney(saved("on foot", "")) == nil)
    }

    @Test func theFollowedTripIsNewsByTheMinuteOnly() throws {
        func timeline(_ s: Int) -> JourneyTimeline {
            var a = Fx.direct("a", dep: 10)
            a.legs[1].ride.from.dep += UInt32(s)
            return JourneyTimeline(Journey(a), destination: "Uster")
        }
        let j = try #require(OutsideJourney(followed: timeline(0)))
        #expect(j.isFollowed && j.destination == "Uster" && j.rides.count == 1)
        #expect(j.rides[0].ask == timeline(0).journey.ridesKey)
        #expect(OutsideJourney(followed: timeline(20)) == j && OutsideJourney(followed: timeline(90)) != j)
    }

    @Test func theAppTellsWhatIsLiveAndWhichChangeCannotBeMade() throws {
        let a = Fx.call(1, "Bern", dep: Fx.at(20)), b = Fx.call(2, "Olten", arr: Fx.at(46)),
            c = Fx.call(1, "Olten", dep: Fx.at(55)), d = Fx.call(2, "Zürich HB", arr: Fx.at(90))
        var api = SaidStandIn.said(Fx.journey("t", [
            Fx.ride("ic", line: Fx.ic, headsign: "Zürich HB", from: a, to: b),
            Fx.ride("s", line: Fx.s3, headsign: "Zürich HB", from: c, to: d)
        ]))
        func told(_ t: JourneyTimeline, aboard: Set<Int> = []) throws -> [OutsideJourney.Ride] {
            try #require(OutsideJourney(followed: t, aboard: aboard)).rides
        }
        var t = JourneyTimeline(Journey(api), destination: "Zürich HB")
        #expect(try told(t).allSatisfy { $0.isLive == nil && $0.isMissed == nil })
        for (state, isLive) in [(Kante_V1_LiveState.timetable, false), (.stale, false), (.observed, true)] {
            t.apply(.with { ($0.calls, $0.liveInfo.state) = ([a, b], state) }, ride: 0, leg: 0,
                    at: Date(timeIntervalSince1970: at(10)))
            #expect(try told(t).map(\.isLive) == [isLive ? true : nil, nil], "\(state)")
        }
        // the engine says that the walk from one to the other takes longer than there is, whatever the two times look like
        #expect(!api.said.changes.isEmpty)
        func missed(_ spareS: Int32?, measured: Int32? = nil) -> JourneyTimeline {
            for i in api.said.changes.indices {
                api.said.changes[i] = .with { c in
                    c.level = .missed
                    if let spareS { c.spareS = spareS }
                    if let measured { c.stationWalk.spareS = measured }
                }
            }
            return JourneyTimeline(Journey(api), destination: "Zürich HB")
        }
        t = missed(-90)
        #expect(try told(t).map(\.isMissed) == [nil, true] && told(t).map(\.lacksS) == [nil, 120], "in full minutes")
        #expect(try told(t, aboard: [1]).allSatisfy { $0.isMissed == nil && $0.lacksS == nil }, "they are on it")
        // (by the walk measured in the station, where the level goes by that; or it is not said)
        #expect(try told(missed(5, measured: -6))[1].lacksS == 60)
        #expect(try told(missed(nil))[1].isMissed == true && told(missed(nil))[1].lacksS == nil)
    }

    /// The watch must know how old the times are to the second.
    @Test func whenTheFollowedTripWasHeardOfLast() {
        let a = Fx.call(1, "Bern", dep: Fx.at(20)), b = Fx.call(2, "Olten", arr: Fx.at(46)),
            c = Fx.call(1, "Olten", dep: Fx.at(55)), d = Fx.call(2, "Zürich HB", arr: Fx.at(90))
        var t = JourneyTimeline(Journey(Fx.journey("t", [
            Fx.ride("ic", line: Fx.ic, headsign: "Zürich HB", from: a, to: b),
            Fx.ride("s", line: Fx.s3, headsign: "Zürich HB", from: c, to: d)
        ])), destination: "Zürich HB")
        func hear(_ ride: Int, _ m: Double) {
            t.apply(.with { $0.calls = ride == 0 ? [a, b] : [c, d] }, ride: ride, leg: 0,
                    at: Date(timeIntervalSince1970: at(m)))
        }
        func heard(_ m: Double) -> Double? {
            t.heard(now: at(m)).map { ($0 - noon) / min }
        }
        #expect(heard(5) == nil)
        hear(0, 10); hear(1, 10.5)
        #expect(heard(11) == 10)
        // The engine did not know the first one any more: all of it is as old as that.
        hear(1, 12)
        #expect(heard(13) == 10)
        hear(0, 14)
        #expect(heard(15) == 12)
        // The first one should be over, and nothing was heard of it since.
        hear(1, 47)
        #expect(heard(48) == 14)
        // Now it is behind them.
        hear(0, 47); hear(1, 60)
        #expect(heard(61) == 60)
        hear(1, 91)
        #expect(heard(92) == 91)
    }

    /// It is no newer than the oldest news of a ride still to come, and never heard while there is none of one of them.
    @Test func theFollowedTripIsAsOldAsItsOldestNews() throws {
        func told(_ heard: [Double?], _ m: Double) throws -> OutsideJourney {
            var t = JourneyTimeline(Journey(Fx.journey("two", [
                Fx.ride("ic", line: Fx.ic, headsign: "Zürich HB", from: Fx.call(1, "Bern", dep: Fx.at(7)),
                        to: Fx.call(2, "Zürich HB", arr: Fx.at(62))),
                Fx.ride("s", line: Fx.line("S15", category: "S", mode: .rail), headsign: "Uster",
                        from: Fx.call(1, "Zürich HB", dep: Fx.at(70)), to: Fx.call(2, "Uster", arr: Fx.at(86)))
            ])), destination: "Uster")
            for (i, m) in heard.enumerated() {
                let calls = t.rides[i].legs[0].calls
                t.apply(
                    Kante_V1_Trip.with { $0.calls = calls },
                    ride: i,
                    leg: 0,
                    at: m.map { Date(timeIntervalSince1970: at($0)) } ?? .distantPast
                )
            }
            return try #require(OutsideJourney(followed: t, now: at(m)))
        }
        #expect(try told([50, 10], 55).asOf == at(10) && told([50, 10], 55).newest == at(50))
        #expect(try told([10, 50], 55).asOf == at(10))
        #expect(try told([10, 60], 65).asOf == at(60), "the first ride is over")
        // (an answer with the timetable alone has no time)
        #expect(try told([50, nil], 55).asOf == nil && told([50, nil], 55).isOld(at(55)))
        #expect(try told([50], 55).asOf == nil && told([nil, 60], 65).asOf == at(60) && told([], 55).newest == nil)
        #expect(try told([50, 60], 90).asOf == at(60), "all are over")
        // what the widget heard before the app's last news does not take its place, however old the other ride is
        let j = try told([50, 10], 55), runs = journey().rides.enumerated().map { i, r in
            var r = r
            (r.ask, r.isLive, r.late) = (j.rides[i].ask, true, 9)
            return r
        }
        #expect(j.with(OutsideHeard(rides: runs, at: at(30), tried: at(30))) == j)
        let later = j.with(OutsideHeard(rides: runs, at: at(54), tried: at(54)))
        #expect(later.asOf == at(54) && later.rides.map(\.late) == [9, 9])
    }

    // MARK: When to leave for Home and Work

    private func option(_ leave: Double, _ arrive: Double, stop: String? = "Stettbach") -> NowOption {
        var o = NowOption(leave: at(leave), arrive: at(arrive))
        (o.line, o.stop, o.dep) = (
            .init(category: "S", number: "15", operator: "SBB", to: "Rapperswil"),
            stop,
            at(leave + 6)
        )
        return o
    }

    @Test func whenToLeaveIsWhatTheCardSays() throws {
        let options = [option(5, 40), option(20, 55), option(8, 40)], ways = OutsideWays(
            ways: options.compactMap { OutsideWay($0) },
            asked: noon
        )
        for m in stride(from: 0.0, to: 30, by: 0.5) {
            #expect(ways.next(at(m))?.leave == NowOption.next(options, now: at(m))?.leave, "\(m)")
        }
        #expect(ways.next(noon)?.ride?.line.label == "S15" && ways.next(noon)?.ride?.stop == "Stettbach")
        #expect(OutsideWay(option(1, 2, stop: nil)) == nil, "kept by an earlier version")
        let walk = OutsideWays(ways: [try #require(OutsideWay(NowOption(leave: at(0), arrive: at(12))))], asked: noon)
        #expect(
            walk.next(at(60)) == OutsideWay(leave: at(60), arrive: at(72)) && walk.next(at(180)) == nil,
            "a walk never leaves, but they may be elsewhere by then"
        )
    }

    @Test func noTimeToLeaveStaysOnceItHasPassed() {
        let many = OutsideWays(
            ways: (0 ..< 30).compactMap { OutsideWay(option(Double($0) * 5, Double($0) * 5 + 30)) },
            asked: noon
        ), one = OutsideWays(ways: [OutsideWay(option(5, 40))!], asked: noon)
        for all in [[many], [one], [many, one], []] {
            let dates = OutsideWays.dates(of: all, from: at(1))
            #expect(dates.first == at(1) && dates == dates.sorted() && dates.count <= OutsideWays.maxEntries)
            for (from, to) in zip(dates.dropLast(), dates.dropFirst()) {
                for w in all { if let next = w.next(from) { #expect(to <= next.leave + OutsideJourney.grace + 1.5) } }
            }
            if dates.count < OutsideWays
                .maxEntries { #expect(all.allSatisfy { $0.next(dates[dates.count - 1]) == nil }) }
        }
        #expect(OutsideWays.dates(of: [one], from: at(6)) == [at(6)], "it has left: only the place is left to show")
    }

    @Test func whatIsWrittenSaysNoPosition() throws {
        let s = store()
        s.tell(ways: [OutsidePlace.home: OutsideWays(ways: [OutsideWay(option(5, 40))!], asked: noon)])
        let text = String(decoding: try #require(s.defaults.data(forKey: "outside.ways.v1")), as: UTF8.self)
        #expect(s.ways[OutsidePlace.home]?.ways.count == 1)
        for key in ["\"lat\"", "\"lon\"", "latitude", "longitude", "coord", "pos\""] { #expect(
            !text.contains(key),
            "\(key)"
        ) }
        #expect(s.tell(ways: [:]) && s.ways.isEmpty)
    }
}
