// LOGIC_TEST
import Foundation
import SwiftProtobuf
import Testing
@testable import Santiago

/// The widgets' own reader of the engine's answer against the generated messages and the app's board, and when a widget asks again.
struct OutsideBoardTests {
    private static let t0: UInt32 = 1_800_000_000
    private var now: Date { Date(timeIntervalSince1970: TimeInterval(Self.t0)) }

    private func line(_ name: String, _ cat: String, _ mode: Kante_V1_Mode,
                      _ op: String = "") -> Kante_V1_Line
    {
        .with { (
            $0.name,
            $0.category,
            $0.mode,
            $0.operator
        ) = (name, cat, mode, op) }
    }
    private var answer: Kante_V1_DeparturesResponse {
        .with { r in
            r.station = .with { $0.name = "Bern"; $0.id = "st:Parentch:1:sloid:7000" }
            r.realtime = true
            r.quays = [
                .with {
                    $0.id = "q7"; $0.label = "7"; $0.sectors = "AB"; $0.precision = .edge; $0
                        .pos = .with { $0.latE7 = 469_000_000; $0.lonE7 = -5 }; $0.level = -1; $0.modes = [
                            .rail,
                            .tram
                        ]
                },
                .with { $0.id = "qH"; $0.label = "Kante H"; $0.precision = .edgeAtStation },
                .with { $0.id = "qS"; $0.label = "9"; $0.precision = .station },
                .with { $0.id = "q0"; $0.precision = .edge },
            ]
            let lines: [(Kante_V1_Line, String)] = [
                (line("S7", "S", .rail, "RBS"), "q7"), (line("IC1", "IC", .rail), "qH"), (line("", "IC", .rail), "qS"),
                (
                    line("10", "B", .bus, "Bernmobil"),
                    "qH"
                ), (line("M80", "B", .bus), "q0"),
                (line("9", "T", .tram, "Bernmobil"), "gone"), (line("CC", "CC", .rack), "q7"), (
                    line("", "B", .bus),
                    "qH"
                ), (line("3", "BAT", .boat), "qH"), (line("M2", "M", .metro), "qH"),
                (line("5", "XY", .onDemand), "qH"), (line("PB", "PB", .cableway), "q0"), (
                    line("x", "", .unspecified),
                    "q7"
                ), (line("S 12", "s", .rail), "q7"), (line("7", "FUN", .funicular), "q7"),
            ]
            r.departures = lines.enumerated().map { i, l in
                .with { d in
                    d.line = l.0
                    d.quayID = l.1
                    d.number = "134\(i)"
                    d.tripID = "t\(i)"
                    d.serviceDate = "2027-01-15"
                    d.seq = UInt32(i)
                    d.dep = Self.t0 + UInt32((i * 7) % 15) * 60
                    d.live = i % 2 == 0
                    if i % 3 != 0 { d.aimedDep = d.dep - UInt32(i) * 25 }
                    d.cancelled = i == 4
                    if i % 4 != 1 { d.headsign = "Nach \(i) Zürich" }
                    if i % 2 == 1 { d.towards = "Richtung \(i)" }
                    if i % 5 == 0 { d.plannedLabel = i == 0 ? "7D" : "3" }
                    d.bearing = 12.5
                    if i == 3 { d.headwayS = 600 }
                }
            }
            r.topUps = [.with { $0.quayID = "q7"; $0.departures = [.with { $0.dep = 5 }] }]
        }
    }

    private func body(_ message: Data, trailers: String = "grpc-status: 0\r\n") -> Data {
        func frame(_ flag: UInt8,
                   _ d: Data) -> Data
        {
            Data([flag]) + withUnsafeBytes(of: UInt32(d.count).bigEndian) { Data($0) } + d
        }
        return frame(0, message) + frame(0x80, Data(trailers.utf8))
    }
    private func response(
        _ status: Int = 200,
        _ headers: [String: String] = ["Content-Type": "application/grpc-web+proto"]
    ) -> URLResponse {
        HTTPURLResponse(
            url: URL(string: OwnServer.address)!,
            statusCode: status,
            httpVersion: nil,
            headerFields: headers
        )!
    }

    @Test func itReadsWhatTheAppReads() throws {
        let app = DepartureBoard.board(answer), mine = try OutsideBoard.read(
            body(try answer.serializedData()),
            response()
        )
        #expect(app.count == 15 && mine.count == app.count)
        for (a, m) in zip(app, mine) {
            #expect(m.dep == a.api.dep && m.line.label == a.line.label && m.line == a.line, "\(m) \(a.line)")
            #expect(LineColors.color(for: m.line) == LineColors.color(for: a.line))
            #expect(m.to == a.towards && m.late == a.lateMinutes && m.cancelled == a.cancelled && m.live == a.api.live)
            #expect(
                m.platform == a.platform && m.planned == a.plannedPlatform && m.kind.rawValue == "\(a.kind)",
                "\(m) \(String(describing: a.platform))"
            )
        }
    }

    @Test func itAsksWhatTheAppAsks() throws {
        let r = try #require(OutsideBoard.request(station: "st:Parentch:1:sloid:7000", engine: OwnServer.address)),
            b = [UInt8](try #require(r.httpBody))
        #expect(r.url?.absoluteString == "\(OwnServer.address)/kante.v1.Engine/Departures" && r
            .httpMethod == "POST")
        #expect(b[0] == 0 && Int(b[4]) == b.count - 5)
        let m = try Kante_V1_DeparturesRequest(serializedBytes: Data(b[5...]))
        #expect(m.station == "st:Parentch:1:sloid:7000" && m.limit == 200)
        #expect(OutsideBoard.request(station: "a", engine: "") == nil && OutsideBoard.request(
            station: "a",
            engine: "ftp://x.ch"
        ) == nil)
        #expect(OwnServer.address == KanteClient.defaultURL.absoluteString)
    }

    @Test func aBrokenAnswerIsNone() throws {
        let whole = body(try answer.serializedData())
        for n in [0, 3, 40, whole.count - 30, whole.count - 1] {
            #expect(throws: (any Error).self) { try OutsideBoard.read(
                whole.prefix(n),
                response()
            ) }
        }
        #expect(throws: (any Error).self) { try OutsideBoard.read(whole, response(502)) }
        #expect(throws: (any Error).self) { try OutsideBoard.read(
            Data("<html>".utf8),
            response(200, ["Content-Type": "text/html"])
        ) }
        #expect(throws: OutsideBoardError.unknownStop) { try OutsideBoard.read(
            Data(),
            response(200, ["grpc-status": "5"])
        ) }
        #expect(throws: OutsideBoardError.unknownStop) { try OutsideBoard.read(
            body(Data(), trailers: "grpc-status:3\r\n"),
            response()
        ) }
        #expect(throws: OutsideBoardError.noAnswer("grpc-status 8")) { try OutsideBoard.read(
            body(Data(), trailers: "grpc-status: 8\r\n"),
            response()
        ) }
        // (any bytes at all: an error or an answer, never a crash or a loop)
        var r = SystemRandomNumberGenerator()
        for _ in 0 ..< 2000 {
            var bytes = [UInt8](try answer.serializedData())
            for _ in 0 ..< 4 { bytes[Int.random(in: 0 ..< bytes.count, using: &r)] = .random(in: 0 ... 255, using: &r) }
            _ = try? OutsideBoard.departures(bytes[...])
        }
    }

    @Test func aStopByItselfIsAskedForByItsOtherId() async throws {
        let stop = OutsideStop(uic: "8507000", name: "Bern"), good = body(try answer.serializedData()), ok = response()
        nonisolated(unsafe) var asked: [String] = []
        let r = await OutsideBoard.load(stop, engine: OwnServer.address) { q in
            let id = try Kante_V1_DeparturesRequest(serializedBytes: q.httpBody!.dropFirst(5)).station
            asked.append(id)
            return id.contains("Parent") ? (body(Data(), trailers: "grpc-status: 3\r\n"), ok) : (good, ok)
        }
        #expect(asked == ["st:Parentch:1:sloid:7000", "st:ch:1:sloid:7000"] && (try? r.get().count) == 15)
        #expect(stop.stations.first == Station.id(uic: "8507000") && OutsideStop(uic: "8000105", name: "Frankfurt")
            .stations.isEmpty)
    }

    // MARK: What is kept, and when it is asked again

    private func departure(_ min: Double, live: Bool = false) -> OutsideDeparture {
        OutsideDeparture(
            dep: Self.t0 + UInt32(min * 60),
            aimed: 0,
            live: live,
            cancelled: false,
            category: "S",
            number: "1",
            operator: "",
            to: "Thun",
            kind: .platform
        )
    }
    @Test func whatHasLeftGoes() {
        let b = KeptBoard(tried: now).after(.success([departure(5), departure(1), departure(60 * 13)]), now: now)
        #expect(b.departures.count == 2 && b.upcoming(now).map(\.dep) == [Self.t0 + 60, Self.t0 + 300])
        #expect(b.upcoming(now.addingTimeInterval(85)).count == 2 && b.upcoming(now.addingTimeInterval(95)).count == 1)
        #expect(b.ahead(from: now).dates == [now, now.addingTimeInterval(91), now.addingTimeInterval(331)])
    }

    /// Whatever the board: the last picture has no departure left, says what to do, and none stays longer than a minute after it has gone.
    @Test func noDepartureStaysOnceItHasGone() {
        let boards: [[Double]] = [
            [5],
            [1, 5],
            [0],
            [0, 0, 0],
            [1, 1.2, 1.4, 1.6, 3],
            (0 ..< 200).map(Double.init),
            (0 ..< 200).map { Double($0) / 5 },
            (0 ..< 60).map { Double($0) * 11 }
        ]
        for minutes in boards {
            let (board, dates) = KeptBoard(departures: minutes.map { departure($0) }, at: now, tried: now)
                .ahead(from: now)
            #expect(dates.first == now && dates.count > 1 && dates.count <= KeptBoard.maxEntries)
            #expect(zip(dates, dates.dropFirst()).allSatisfy { $1.timeIntervalSince($0) >= 60 })
            #expect(
                board.upcoming(dates.last!).isEmpty && board.empty(.own) == OutsideWords.own.ranOut,
                "\(minutes.count) departures"
            )
            for (from, to) in zip(dates, dates.dropFirst()) {
                #expect(!board.upcoming(from).isEmpty, "nothing is shown as run out while something is left")
                #expect(board.upcoming(from)
                    .allSatisfy {
                        to.timeIntervalSince($0.date) <= KeptBoard.staysS + 61 || board.upcoming(to).contains($0)
                    })
            }
        }
        // (a busy station: an hour ahead at least, though the widget is to ask again after twenty minutes)
        let busy = KeptBoard(departures: (0 ..< 200).map { departure(Double($0) / 2) }, at: now, tried: now)
            .ahead(from: now)
        #expect(busy.dates.last!.timeIntervalSince(now) >= 3500)
        #expect(KeptBoard(departures: [], at: now, tried: now).ahead(from: now).dates == [now])
    }

    /// The phone's clock is five minutes behind: the pictures come by its clock, and the times in them are the timetable's.
    @Test func aWrongPhoneClockMovesNoPrintedTime() {
        let phone = now.addingTimeInterval(-300), board = KeptBoard(tried: now).after(
            .success([departure(1), departure(5), departure(9)]),
            now: now
        )
        let made = board.pictures(phone: phone, error: 300), right = board.ahead(from: now)
        #expect(made.pictures.map(\.now) == right.dates && made.pictures.map(\.at) == right.dates
            .map { $0.addingTimeInterval(-300) })
        #expect(made.pictures[0].at == phone && made.ask == board.nextAsk(now).addingTimeInterval(-300))
        #expect(made.board.upcoming(made.pictures[0].now).map(\.time) == [1, 5, 9]
            .map { OutsideClock.hm(now.addingTimeInterval($0 * 60)) })
        #expect(made.board.status(.own) == "As of \(OutsideClock.hm(now))")
        // (by the phone's own clock the one that has gone would still be listed)
        #expect(made.board.upcoming(made.pictures[1].now).count == 2)
        let same = board.pictures(phone: now, error: 0)
        #expect(same.pictures.allSatisfy { $0.at == $0.now } && same.ask == board.nextAsk(now))
    }

    /// Between the pictures: from a time to the minutes an hour before, from two digits to one, and that it is old.
    @Test func theMinutesChangeHowTheyAreDrawnInTime() {
        var off = departure(3)
        off.cancelled = true
        let made = KeptBoard(departures: [off, departure(70), departure(90)], at: now, tried: now).pictures(
            phone: now,
            error: 0
        ), dates = made.pictures.map(\.now)
        let turns = made.board.turns(between: dates, oldS: 900, minutesS: TripNow.countsS)
            .map { $0.timeIntervalSince(now) }
        let wanted: [Double] = [601, 900, 3601,
                                4801] // (an hour before the one in 70 minutes; old; ten minutes before it, and before the one in 90)
        #expect(turns == wanted, "\(turns)")
        #expect(KeptBoard(tried: now).turns(between: [now], oldS: 900, minutesS: TripNow.countsS).isEmpty)
    }

    @Test func itSaysHowOldItIs() {
        let w = OutsideWords.own, hm = OutsideClock.hm(now)
        let good = KeptBoard(tried: now).after(.success([departure(5)]), now: now)
        #expect(good.status(w) == "As of \(hm)")
        let old = good.after(.failure(URLError(.notConnectedToInternet)), now: now.addingTimeInterval(1200))
        #expect(old.status(w) == "No connection · as of \(hm)" && old.departures.count == 1 && old.fails == 1)
        #expect(old.empty(w) == w.failed && good.empty(w) == w.ranOut)
        #expect(KeptBoard(tried: now).after(.failure(URLError(.timedOut)), now: now).status(w) == "No connection")
        let broken = good.after(.failure(OutsideBoardError.noAnswer("HTTP 502")), now: now)
        #expect(
            broken.status(w) == "As of \(hm)" && broken.fails == 1,
            "the engine's failure is not a missing connection"
        )
        #expect(KeptBoard(tried: now).after(.failure(OutsideBoardError.noAnswer("")), now: now).empty(w) == w.failed)
        #expect(KeptBoard(tried: now).after(.success([]), now: now).empty(w) == w.noDepartures)
        let unknown = good.after(.failure(OutsideBoardError.unknownStop), now: now)
        #expect(unknown.status(w).isEmpty && unknown.empty(w) == w.unknown)
        #expect(old.after(.success([]), now: now).fails == 0)
    }

    @Test func itAsksAgainWithSense() {
        func min(_ b: KeptBoard) -> Double {
            b.nextAsk(now).timeIntervalSince(now) / 60
        }
        let hours = [5.0, 90]
        #expect(min(KeptBoard(departures: hours.map { departure($0, live: true) }, at: now, tried: now)) == 20)
        #expect(min(KeptBoard(departures: hours.map { departure($0) }, at: now, tried: now)) == 30)
        #expect(
            min(KeptBoard(departures: [departure(5, live: true)], at: now, tried: now)) == 20,
            "the list ends before: not sooner than ever"
        )
        #expect((0 ... 6).map { min(KeptBoard(
            departures: hours.map { departure($0, live: true) },
            at: now,
            tried: now,
            same: $0
        )) } == [20, 30, 40, 50, 60, 60, 60])
        #expect(
            min(KeptBoard(departures: [departure(150)], at: now, tried: now)) == 120,
            "half an hour before the first one in the morning"
        )
        #expect(min(KeptBoard(departures: [departure(600)], at: now, tried: now)) == 180)
        #expect((1 ... 6).map { min(KeptBoard(departures: [departure(5)], at: now, tried: now, fails: $0)) } == [
            5,
            10,
            20,
            30,
            30,
            30
        ])
    }

    @Test func nothingNewIsCounted() {
        let later = now.addingTimeInterval(1200), all = [departure(5), departure(30), departure(60)]
        let b = KeptBoard(tried: now).after(.success(all), now: now)
        #expect(b.same == 0)
        let still = b.after(.success([departure(30), departure(60), departure(90)]), now: later)
        #expect(still.same == 1 && still.after(.success([departure(30), departure(60), departure(90)]), now: later)
            .same == 2)
        #expect(still.after(.success([departure(33), departure(60), departure(90)]), now: later).same == 0)
        #expect(still.after(.failure(URLError(.timedOut)), now: later).same == 0)
    }

    /// iOS gives a widget 40 to 70 asks a day: also a stop where delays change all the time gets along with them, and by night there are few.
    @Test func aDayOfAsks() {
        var at = now, asks = 0, night = 0
        while at < now.addingTimeInterval(86400) {
            let t = at.timeIntervalSince(now) / 60
            at = KeptBoard(departures: (0 ..< 200).map { departure(t + Double($0), live: true) }, at: at, tried: at)
                .nextAsk(at)
            asks += 1
            if OutsideClock.isNight(at) { night += 1 }
        }
        #expect((40 ... 70).contains(asks) && night <= 7, "\(asks), by night \(night)")
    }

    @Test func aHugeAnswerIsGivenUp() async throws {
        func bytes(_ n: Int)
            -> AsyncStream<UInt8>
        {
            var left = n; return AsyncStream { left -= 1; return left >= 0 ? 7 : nil }
        }
        #expect(try await OutsideBoard.whole(bytes(5000), expected: -1).count == 5000)
        await #expect(throws: (any Error).self) { try await OutsideBoard.whole(
            bytes(10),
            expected: Int64(OutsideBoard.maxBytes) + 1
        ) }
        await #expect(throws: (any Error).self) { try await OutsideBoard.whole(bytes(.max), expected: -1) }
    }

    /// One end for all of it: a body that goes on dripping is given up, too.
    @Test func whatTakesTooLongIsGivenUp() async throws {
        let start = ContinuousClock.now
        await #expect(throws: URLError.self) {
            try await OutsideLine.until(start + .milliseconds(100)) { () async throws -> Int in
                while true { try await Task.sleep(for: .milliseconds(10)) }
            }
        }
        #expect(start.duration(to: .now) < .seconds(5))
        #expect(try await OutsideLine.until(.now + .seconds(20)) { 7 } == 7)
        #expect(start.duration(to: .now) < .seconds(10), "it does not wait for the end")
        await #expect(throws: OutsideBoardError.unknownStop) {
            try await OutsideLine.until(.now + .seconds(20)) { () async throws -> Int in
                throw OutsideBoardError.unknownStop
            }
        }
    }

    @Test func aDepartureInOneSentence() {
        var d = departure(5, live: true)
        (d.aimed, d.platform, d.planned) = (Self.t0 + 120, "7", "3")
        #expect(d.spoken(.own) == "\(d.time), Train S1, to Thun, 3 min late, Platform 7, not 3")
        d.cancelled = true
        #expect(d.spoken(.own).contains("Cancelled") && !d.spoken(.own).contains("late"))
    }

    // MARK: Stops by name

    @Test func stopsAreFoundByName() async throws {
        let file = URL(filePath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Santiago/Resources/Data/Stops/platforms.bin")
        let pack = try #require(PlatformStore.unpack(try Data(contentsOf: file)))
        #expect(StopSearch.find("bern", in: pack).first == OutsideStop(uic: "8507000", name: "Bern"))
        #expect(StopSearch.find("zurich hb", in: pack).first?.uic == "8503000")
        #expect(StopSearch.find("  ", in: pack).isEmpty && StopSearch.find("xqzvkw", in: pack).isEmpty)
        for uic in ["8503000", "8507000", "8500010", "8501008", "8501120", "8506000", "8505000", "8506302", "8505300"] {
            #expect(
                StopSearch.stop(uic, in: pack) != nil,
                "\(uic)"
            )
        }
    }
}
