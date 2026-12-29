// LOGIC_TEST, and in the simulator (there it is not quite the same code)
import Foundation
import Synchronization
import Testing
@testable import Santiago

/// The engine in the app, with a made-up session and a made-up server. (What the real session decides is tested where it is: engine/rust/crates/client.)
struct LocalEngineTests {
    init() throws {
        try RulesDoor.open()
    }

    /// A session that answers "<method> <files it has>", once it has what it wants. Used on the engine's own thread alone.
    private nonisolated final class Session: EngineSession {
        private struct Question { var id: UInt64, method: String, alone: Bool, gets = 0, isWithout = false }
        private let world: World
        private var says: [EngineTask] = [], line: [Question] = [], at: Question?
        private var has: Set<String> = [], coming: [UInt64: String] = [:], ids: UInt64 = 0
        init(_ world: World) {
            self.world = world
        }
        deinit { world.change { $0.freed += 1 } }

        func front(_ on: Bool, _ now: Int64) {
            says.append(.state(on ? .open : .closed))
        }
        func again(online: Bool, _ now: Int64) {
            world.change { $0.agains += 1 }
        }
        func memoryIsShort(_ now: Int64) {
            world.change { ($0.shorts, $0.isShort) = ($0.shorts + 1, $0.staysShort) }
        }
        func ask(_ id: UInt64, _ method: String, _ request: Data, alone: Bool, _ now: Int64) {
            if method == "CachedPlan" { says.append(.state(.open)) }
            line.append(Question(id: id, method: method, alone: alone))
        }
        func prepare(_ request: Data, wakes: Bool, _ now: Int64) {
            world.change { $0.prepared.append(wakes) }
        }
        func cancel(_ id: UInt64, _ now: Int64) {
            world.change { $0.calledOff += 1 }
            line.removeAll { $0.id == id }
            if at?.id == id { at = nil }
        }
        func room(memory: Bool, storage: Bool) {
            world.change { $0.room = [memory, storage] }
        }
        func got(_ id: UInt64, _ file: EngineFile, _ now: Int64) {
            guard let name = coming.removeValue(forKey: id) else { return }
            world.change { $0.got[name] = file }
            if file.code == 200 { has.insert(name) } else { at?.isWithout = true }
            at?.gets -= 1
        }
        func next(_ now: Int64) -> EngineTask {
            let told = world.state.withLock { s -> EngineTask? in
                s.looks += 1
                return s.says.isEmpty ? nil : s.says.removeFirst()
            }
            if let told { return told }
            if !says.isEmpty { return says.removeFirst() }
            if at == nil, !line.isEmpty { at = line.removeFirst() }
            guard let q = at else { return .wait(till: -1) }
            guard q.gets <= 0 else { return .wait(till: -1) }
            let w = world.now, isLive = !w.isOff, missing = w.wants.filter { !has.contains($0) }
            world.change { $0.asked.append(q.method) }
            if w.replies[q.method] == nil, isLive || q.alone, !q.isWithout, !missing.isEmpty {
                at?.gets = missing.count
                for name in missing {
                    ids += 1
                    coming[ids] = name
                    let path = name.hasPrefix("live/") ? name : "client/\(World.release)/\(name).bin"
                    says.append(.get(ids, path: path, etag: w.etag, pauseS: 20, diskOnly: q.method == "CachedPlan"))
                }
                return .more
            }
            at = nil
            if q.method == "CachedPlan", missing.isEmpty, w.replies[q.method] == nil {
                return .said(q.id, .done(Data(), isLive: false))
            }
            return .said(
                q.id,
                w.replies[q.method] ?? (!isLive && !q.alone || !missing.isEmpty ? .none : LocalEngineTests
                    .done("\(q.method) \(has.sorted().joined(separator: ","))\(isLive ? " live" : "")"))
            )
        }
    }
    /// The server and what was asked of it and of the session.
    nonisolated final class World: Sendable {
        static let release = "00000000000000aa"
        struct State {
            var isOff = false, etag = "", slowMs = 0, t = 1000.0, restS = 0.0
            var wants: [String] = [], replies: [String: LocalEngine.Answer] = [:]
            var prepared: [Bool] = []
            /// What it says before anything else.
            var says: [EngineTask] = []
            var asked: [String] = [], loaded: [String] = [], etags: [String?] = [], got: [String: EngineFile] = [:]
            /// The phone has little memory left, also when some was given back.
            var isShort = false, staysShort = false, shorts = 0
            var calledOff = 0, agains = 0, freed = 0, looks = 0, room: [Bool] = [], noted: Data?
        }
        let state = Mutex(State())
        let folder = FileManager.default.temporaryDirectory.appending(path: "kante-\(UUID().uuidString)")
        var now: State { state.withLock { $0 } }
        func change(_ body: (inout State) -> Void) {
            state.withLock { body(&$0) }
        }
        deinit { try? FileManager.default.removeItem(at: folder) }

        func engine() -> LocalEngine {
            LocalEngine(.init(
                server: URL(string: "https://engine.test")!,
                folder: folder,
                session: { noted, _ in
                    self.change { $0.noted = noted }
                    return Session(self)
                },
                get: { r, began in
                    let a = try await self.answer(r)
                    began()
                    // (the rest of it takes a while)
                    self.change { $0.t += $0.restS }
                    return a
                },
                clock: { self.now.t },
                isShort: { self.now.isShort },
                hasStorage: { false }
            ))
        }
        private func answer(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let s = now
            if s.isOff { throw URLError(.notConnectedToInternet) }
            change {
                $0.loaded.append(r.url!.path())
                $0.etags.append(r.value(forHTTPHeaderField: "If-None-Match"))
            }
            if s.slowMs > 0 { try await Task.sleep(for: .milliseconds(s.slowMs)) }
            let headers = ["ETag": "b", "Date": "Mon, 28 Dec 2026 01:00:00 GMT"]
            return (
                Data("file".utf8),
                HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: headers)!
            )
        }
        /// (it opens beside the caller)
        func opened() async -> LocalEngine {
            let e = engine()
            await e.isInFront(true)
            await until { e.isReady }
            return e
        }
        func file(_ path: String) -> URL {
            folder.appending(path: path)
        }
        func has(_ path: String) -> Bool {
            FileManager.default.fileExists(atPath: file(path).path)
        }
        func write(_ paths: String...) {
            for p in paths {
                try? FileManager.default.createDirectory(
                    at: file(p).deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try? Data("file".utf8).write(to: file(p))
            }
        }
    }
    /// (on a slow computer it may take a while)
    private static func until(_ what: () -> Bool) async {
        for _ in 0 ..< 4000 where !what() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(what())
    }
    private nonisolated static func done(_ s: String) -> LocalEngine.Answer {
        .done(
            Data(s.utf8),
            isLive: s.hasSuffix(" live")
        )
    }
    /// Says this, as soon as it is asked what to do.
    private static func hears(_ e: LocalEngine, _ w: World, _ tasks: EngineTask...) async {
        w.change { $0.says += tasks }
        await e.again()
        await until { w.now.says.isEmpty }
    }

    /// Before a question it gives back what it can where little is left; where that does not help it is closed (told twice).
    @Test func givesBackBeforeAQuestionWhereLittleIsLeft() async {
        let w = World(), e = await w.opened()
        _ = await e.ask("Plan", Data(), alone: false)
        #expect(w.now.shorts == 0)
        w.change { $0.isShort = true }
        #expect(await e.ask("Plan", Data(), alone: false) == Self.done("Plan  live") && w.now.shorts == 1)
        w.change { ($0.isShort, $0.staysShort) = (true, true) }
        await e.prepare(Data())
        #expect(w.now.shorts == 1 && w.now.prepared.isEmpty)
        await e.memoryIsShort()
        #expect(w.now.shorts == 3)
    }

    @Test func loadsWhatAQuestionWantsAndKeepsIt() async {
        let w = World(), e = await w.opened()
        w.change { ($0.wants, $0.etag) = (["ground/1", "live/profiles"], "a") }
        #expect(await e.ask("Plan", Data(), alone: false) == Self.done("Plan ground/1,live/profiles live"))
        #expect(w.now.loaded.sorted() == ["/client/00000000000000aa/ground/1.bin", "/live/profiles"])
        // (what it has already, what the server has now and when it came)
        #expect(w.now.etags.contains("a"))
        let live = w.now.got["live/profiles"]
        #expect(live?.etag == "b" && live?.date == 1_798_419_600 && live?.came == 1_000_000)
        // (when it began to come, however long the rest of it took)
        w.change { ($0.wants, $0.restS) = (["live/now"], 4) }
        _ = await e.ask("Plan", Data(), alone: false)
        #expect(w.now.got["live/now"]?.came == 1_000_000 && w.now.t == 1004)
        w.change { ($0.wants, $0.restS) = (["ground/1", "live/profiles"], 0) }
        // Another start: only what changes with the day is asked for again.
        w.change { $0.loaded = [] }
        #expect(await w.opened().ask("Plan", Data(), alone: false) == Self.done("Plan ground/1,live/profiles live"))
        #expect(w.now.loaded == ["/live/profiles"])
        // Without a connection it is told so.
        w.change { ($0.wants, $0.isOff) = (["ground/1", "ground/3"], true) }
        #expect(await w.opened().ask("Plan", Data(), alone: true) == .none)
        #expect(w.now.got["ground/1"]?.code == 200 && w.now.got["ground/3"]?.code == 0)
    }

    @Test func aPrivatePlanWakesFromDiskAndDoesNotDownloadMissingFiles() async throws {
        let w = World(), e = await w.opened()
        w.change { $0.wants = ["ground/1"] }
        _ = await e.ask("Plan", Data(), alone: true)
        #expect(w.has("\(World.release)/ground/1.bin"))
        let reopened = await w.opened(), phone = KanteClient(baseURL: nil, local: reopened)
        await Self.hears(reopened, w, .state(.asleep))
        w.change { $0.loaded = []; $0.got = [:] }
        let r = Kante_V1_PlanRequest.with { $0.from.pos.latE7 = 469_500_000 }
        _ = try await phone.plan(r)
        #expect(w.now.got["ground/1"]?.code == 200)
        w.change { $0.wants = ["ground/2", "live/unavailable"] }
        do {
            _ = try await phone.plan(r)
            Issue.record("A missing file should end a private request")
        } catch let error as KanteError { #expect(error.reason == .private) }
        #expect(w.now.got["ground/2"]?.code == 0)
        #expect(w.now.got["live/unavailable"]?.code == 0)
        #expect(w.now.loaded.isEmpty)
        w.change { $0.t += 60; $0.wants = ["live/profiles"] }
        _ = await reopened.ask("Refresh", Data(), alone: true)
        #expect(w.now.loaded == ["/live/profiles"])
    }

    @Test func whatIsOnItsWayIsNotLoadedTwice() async {
        let w = World(), e = await w.opened()
        w.change { ($0.wants, $0.slowMs) = (["ground/1"], 300) }
        let first = Task { await e.ask("Plan", Data(), alone: false) }
        await Self.until { !w.now.loaded.isEmpty }
        first.cancel()
        #expect(await first.value == .none)
        #expect(await e.ask("Plan", Data(), alone: false) == Self.done("Plan ground/1 live"))
        #expect(w.now.loaded.count == 1 && w.now.calledOff == 1)
    }

    @Test func whatToKeepAndWhatNot() async {
        let w = World(), e = await w.opened(), own = World.release
        #expect(w.now.noted == nil)
        w.write("\(own)/ground/1.bin", "\(own)/ground/2.bin", "\(own)/base.kept", "00000000000000bb/base.bin")
        e.keep(meta: Data("meta".utf8))
        await Self.hears(e, w, .drop("client/\(own)/ground/1.bin"), .note(Data("noted".utf8)), .room, .tidy(own))
        await Self.until { !w.has("00000000000000bb") }
        #expect(!w.has("\(own)/ground/1.bin") && w.has("\(own)/ground/2.bin") && w.has("\(own)/base.kept"))
        #expect(w.now.room == [true, false])
        _ = await w.opened()
        #expect(w.now.noted == Data("noted".utf8) && e.meta == Data("meta".utf8))
    }

    @Test func ofVeryManyFilesThoseNotUsedForLongGo() async throws {
        let w = World(), e = await w.opened(), own = World.release
        w.write("\(own)/ground/0.bin")
        // (not on the thread of the other tests, which look at the clock)
        await Task.detached {
            for n in 0 ... 4000 {
                _ = FileManager.default.createFile(
                    atPath: w.file("\(own)/ground/\(n).bin").path,
                    contents: nil,
                    attributes: [.modificationDate: Date(timeIntervalSinceNow: Double(-n - 2) * 86400)]
                )
            }
        }.value
        // (the lines are loaded all or not at all)
        w.write("\(own)/shapes/0.bin")
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -9000 * 86400)],
            ofItemAtPath: w.file("\(own)/shapes/0.bin").path
        )
        // (the oldest is used now)
        w.change { $0.wants = ["ground/4000"] }
        _ = await e.ask("Plan", Data(), alone: false)
        await Self.hears(e, w, .tidy(own))
        await Self.until { !w.has("\(own)/ground/3499.bin") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: w.file("\(own)/ground").path).count == 3500)
        #expect(w.has("\(own)/ground/4000.bin") && w.has("\(own)/ground/3498.bin"))
        #expect(w.has("\(own)/shapes/0.bin"))
    }

    @Test(arguments: [true, false]) func whoHasNoServerDoesNotWaitForThePageToBeDrawn(opens: Bool) async {
        let w = World(), e = w.engine()
        w.change { $0.isOff = true }
        let app = Task {
            await e.notYet(60)
            await e.isInFront(opens)
        }
        #expect(await e.ask("Plan", Data(), alone: false) == .none)
        let answer = await e.ask("Plan", Data(), alone: true)
        if case .done(_, let isLive) = answer { #expect(opens && !isLive) } else { #expect(!opens && answer == .none) }
        await app.value
    }

    @Test func aPrivateLinkPointAtLaunchWaitsForTheLocalEngine() async throws {
        let w = World(), e = w.engine(), client = KanteClient(baseURL: nil, local: e)
        let place = Kante_V1_Place.with { $0.name = "Kramgasse" }
        let data = try place.serializedData()
        w.change { $0.replies["CachedReverse"] = .done(data, isLive: false) }
        let app = Task {
            await e.notYet(60)
            await e.isInFront(true)
        }
        defer { app.cancel() }
        let found = try await client.reverse(.with { $0.pos.latE7 = 469_500_000 })
        #expect(found.name == place.name)
        #expect(w.now.asked == ["CachedReverse"])
        #expect(w.now.loaded.isEmpty)
    }

    @Test func whenItEndsNobodyWaitsForIt() async {
        let w = World(), e = await w.opened()
        w.change { ($0.wants, $0.slowMs) = (["ground/1"], 500) }
        async let asked = e.ask("Plan", Data(), alone: false)
        await Self.until { !w.now.loaded.isEmpty }
        await Self.hears(e, w, .ended)
        #expect(await asked == .none)
        #expect(await e.ask("Plan", Data(), alone: false) == .none)
        #expect(!e.isReady && w.now.freed == 1)
        // The app comes to the front again.
        w.change { $0.wants = [] }
        await e.isInFront(true)
        await Self.until { e.isReady }
        #expect(await e.ask("Plan", Data(), alone: false) == Self.done("Plan  live"))
        // What the one before had asked for is not for this one.
        w.change { ($0.wants, $0.slowMs) = (["near/2"], 1500) }
        #expect(await e.ask("Plan", Data(), alone: false) == Self.done("Plan near/2 live"))
        #expect(Array(w.now.got.keys) == ["near/2"] && w.has("\(World.release)/ground/1.bin"))
    }

    @Test func itIsLookedAfterWhenItSaidSo() async {
        let w = World(), e = await w.opened()
        await Self.hears(e, w, .state(.asleep), .wait(till: 1_000_200))
        #expect(e.isReady && e.state == .asleep)
        let looks = w.now.looks
        await Self.until { w.now.looks > looks }
    }

    @Test func whereItIsNotOpenItIsToTryAgain() async throws {
        let w = World(), e = await w.opened(), server = Server()
        await e.isInFront(false)
        await Self.until { !e.isReady }
        let sides = EngineSides(e, clock: { w.now.t })
        #expect(try await Self.says(sides, "Plan", server) == "server")
        await Self.until { w.now.agains == 1 }
    }

    // MARK: The app and the server

    /// The server beside it: its answer is "server", after `ms`, or it is away.
    private nonisolated final class Server: Sendable {
        let asked = Mutex(0), ms = Mutex(0), isOff = Mutex(false), code = Mutex(14)
        @Sendable func answer() async throws -> Data {
            asked.withLock { $0 += 1 }
            try await Task.sleep(for: .milliseconds(ms.withLock { $0 }))
            if isOff.withLock({ $0 }) { throw KanteError.status(code.withLock { $0 }, message: "no") }
            return Data("server".utf8)
        }
        var times: Int { asked.withLock { $0 } }
    }
    private static func answer(
        _ sides: EngineSides,
        _ method: String,
        _ request: Data,
        _ server: Server
    ) async throws -> Data {
        try await sides.answer(
            method,
            request,
            read: { if $0 == Data("bad".utf8) { throw URLError(.cannotDecodeRawData) }; return $0 },
            there: server.answer
        ).0
    }
    private static func says(_ sides: EngineSides, _ method: String, _ server: Server) async throws -> String {
        text(try await answer(sides, method, Data(), server))
    }
    private static func text(_ d: Data) -> String {
        String(decoding: d, as: UTF8.self)
    }

    @Test func personalRequestsUseOnlyTheOpenSession() async throws {
        let w = World(), e = await w.opened(), c = KanteClient(baseURL: nil, local: e)
        w.change {
            $0.replies = ["CachedPlan": .done(Data(), isLive: false), "CachedWalk": .done(Data(), isLive: false),
                          "CachedRefresh": .servers, "CachedVehicles": .none, "CachedDue": .none, "CachedMatch": .none,
                          "CachedIdentify": .none, "CachedReverse": .none]
        }
        c.prepare(.with { $0.from.pos.latE7 = 469_500_000 })
        await Self.until { !w.now.prepared.isEmpty }
        #expect(w.now.prepared == [false])
        _ = try await c.plan(.with { $0.from.pos.latE7 = 469_500_000; $0.page = "later" })
        _ = try await c.planWalk(.with { $0.from.pos.lonE7 = 74_000_000 })
        await #expect(throws: KanteError.self) { try await c.refresh([.init()]) }
        await #expect(throws: KanteError.self) { try await c.cachedVehicles(.init()) }
        await #expect(throws: KanteError.self) { try await c.due(.with { $0.near = .init() }) }
        await #expect(throws: KanteError.self) { try await c.match(.init()) }
        await #expect(throws: KanteError.self) { try await c.identify(.init()) }
        await #expect(throws: KanteError.self) { try await c.reverse(.init()) }
        #expect(w.now.asked == ["CachedPlan", "CachedWalk", "CachedRefresh", "CachedVehicles",
                                "CachedDue", "CachedMatch", "CachedIdentify", "CachedReverse"])
        #expect(w.now.loaded.isEmpty)
    }

    @Test func aNearbyRideLostItsLiveTimesToTheTimetable() async throws {
        let w = World(), e = await w.opened(), c = KanteClient(baseURL: nil, local: e)
        let request = Kante_V1_TripRequest.with { $0.id = "near"; $0.date = "2026-12-08" }
        let data = try Kante_V1_Trip.with { $0.tripID = request.id }.serializedData()
        w.change { $0.replies["CachedGetTrip"] = .done(data, isLive: false) }
        #expect(try await c.cachedTrip(request).tripID == "near")
        await #expect(throws: KanteError.self) { try await c.cachedTrip(request, liveOnly: true) }
        w.change { $0.replies["CachedGetTrip"] = .done(data, isLive: true) }
        #expect(try await c.cachedTrip(request, liveOnly: true).tripID == "near")
        #expect(w.now.asked == ["CachedGetTrip", "CachedGetTrip", "CachedGetTrip"])
        #expect(w.now.loaded.isEmpty)
    }

    /// The stops beside the phone: with live data from here; by the timetable alone it is no answer, and a stop it does not know stays unknown.
    @Test func departuresNearbyComeFromHere() async throws {
        let w = World(), e = await w.opened(), c = KanteClient(baseURL: nil, local: e)
        let data = try Kante_V1_DeparturesResponse.with { $0.realtime = true; $0.station.name = "Teststadt" }
            .serializedData()
        w.change { $0.replies["CachedDepartures"] = .done(data, isLive: true) }
        #expect(try await c.nearbyDepartures(.with { $0.station = "st:1" }).station.name == "Teststadt")
        // without live data they are the timetable's
        let planned = try Kante_V1_DeparturesResponse.with { $0.station.name = "Teststadt" }.serializedData()
        w.change { $0.replies["CachedDepartures"] = .done(planned, isLive: false) }
        let byTimetable = try await c.nearbyDepartures(.with { $0.station = "st:1" })
        #expect(byTimetable.station.name == "Teststadt" && !byTimetable.realtime)
        #expect(w.now.loaded.isEmpty)
        w.change { $0.replies["CachedDepartures"] = .refused(KanteError.notFound, "unknown station") }
        let refusal = await #expect(throws: KanteError.self) {
            try await c.nearbyDepartures(.with { $0.station = "st:2" })
        }
        #expect(refusal?.code == KanteError.notFound)
        #expect(w.now.asked == ["CachedDepartures", "CachedDepartures", "CachedDepartures"])
    }

    @Test func aSavedRideWentOnlineAndLostTheLocalNotFound() async throws {
        let w = World(), e = await w.opened(), c = KanteClient(baseURL: nil, local: e)
        let held = Journey(Fx.direct("saved", dep: 10)).asked()
        w.change { $0.replies["CachedRefresh"] = .refused(KanteError.notFound, "reissued") }
        let refusal = await #expect(throws: KanteError.self) { try await c.refresh([held], localOnly: true) }
        #expect(refusal?.code == KanteError.notFound)
        let data = try Kante_V1_RefreshResponse.with { $0.realtime = true; $0.said = [held.said] }.serializedData()
        w.change { $0.replies["CachedRefresh"] = .done(data, isLive: false) }
        await #expect(throws: KanteError.self) { try await c.refresh([held], localOnly: true) }
        #expect(w.now.asked == ["CachedRefresh", "CachedRefresh"])
        #expect(w.now.loaded.isEmpty)
    }

    @Test func aPlanStartsLocallyWhenTheServerHasNotAnswered() async throws {
        let w = World(), sides = EngineSides(await w.opened()), server = Server()
        server.ms.withLock { $0 = 60000 }
        #expect(try await Self.says(sides, "Plan", server) == "Plan  live")
        #expect(server.times == 1 && !sides.isAlone)
    }

    @Test func aLocalRefusalKeepsItsCodeWhenTheServerIsGone() async throws {
        let w = World(), sides = EngineSides(await w.opened()), server = Server()
        w.change { $0.replies = ["Reach": .refused(KanteError.notFound, "no")] }
        server.isOff.withLock { $0 = true }
        let failure = await #expect(throws: KanteError.self) { try await Self.says(sides, "Reach", server) }
        #expect(failure?.code == KanteError.notFound)
    }

    @Test func aServerThatIsAskedTooMuchIsNotAway() async throws {
        let w = World(), sides = EngineSides(await w.opened(), clock: { w.now.t }), server = Server()
        w.change { $0.isOff = true }
        server.isOff.withLock { $0 = true }
        server.code.withLock { $0 = KanteError.resourceExhausted }
        for times in 1 ... 2 {
            #expect(try await Self.says(sides, "Plan", server) == "Plan ")
            #expect(server.times == times)
        }
        server.isOff.withLock { $0 = false }
        #expect(try await Self.says(sides, "Search", server) == "server")
        #expect(!sides.isAlone)
    }

    @Test func anAnswerThatCannotBeReadIsNone() async throws {
        let w = World(), sides = EngineSides(await w.opened(), clock: { w.now.t }), server = Server()
        w.change { $0.replies = ["Reach": .done(Data("bad".utf8), isLive: true)] }
        server.ms.withLock { $0 = 100 }
        #expect(try await Self.says(sides, "Reach", server) == "server")
        #expect(w.now.asked == ["Reach"])
    }

    @Test func whatIsAskedOfTheServerAloneTellsThatItIsThere() async throws {
        let w = World(), sides = EngineSides(await w.opened(), clock: { w.now.t }), server = Server()
        w.change { $0.isOff = true }
        server.isOff.withLock { $0 = true }
        #expect(try await Self.says(sides, "Reverse", server) == "Reverse ")
        server.isOff.withLock { $0 = false }
        #expect(try await Self.says(sides, "Vehicles", server) == "server")
        #expect(try await Self.says(sides, "Reverse", server) == "server")
    }

    @Test func aQuestionNobodyWaitsForStops() async throws {
        let w = World(), e = await w.opened(), sides = EngineSides(e, clock: { w.now.t }), server = Server()
        w.change { ($0.wants, $0.slowMs) = (["ground/1"], 30000) }
        server.ms.withLock { $0 = 100 }
        #expect(try await Self.says(sides, "Reverse", server) == "server")
        w.change { $0.wants = [] }
        #expect(await e.ask("Plan", Data(), alone: false) == Self.done("Plan  live"))
        #expect(w.now.calledOff == 1)
    }

    @Test func withoutTheServerTheAppAnswersAndSaysSo() async throws {
        let w = World(), sides = EngineSides(await w.opened(), clock: { w.now.t }), server = Server()
        w.change { $0.isOff = true }
        server.isOff.withLock { $0 = true }
        #expect(try await Self.says(sides, "Plan", server) == "Plan ")
        #expect(sides.isAlone && server.times == 1)
        var told = sides.aloneBegan.makeAsyncIterator()
        #expect(await told.next() != nil)
        // It is not asked for a while, but as soon as the phone is online again.
        #expect(try await Self.says(sides, "Search", server) == "Search ")
        #expect(server.times == 1)
        w.change { ($0.isOff, $0.t) = (false, $0.t + 20) }
        server.isOff.withLock { $0 = false }
        sides.wake()
        #expect(try await Self.says(sides, "Search", server) == "server")
        #expect(!sides.isAlone)
        w.change { $0.replies = ["GetTrip": Self.done("GetTrip ")] }
        server.ms.withLock { $0 = 100 }
        let live = try await sides.answer("GetTrip", Data(), isLiveOnly: true, read: { $0 }, there: server.answer)
        #expect(Self.text(live.0) == "server" && !live.isTimetable)
        server.ms.withLock { $0 = 0 }
        // Nobody can: what the server's silence was is told.
        w.change { $0.replies = ["Plan": .servers] }
        server.isOff.withLock { $0 = true }
        let gone = await #expect(throws: KanteError.self) { try await Self.answer(
            sides,
            "Plan",
            Data(),
            server
        ) }
        #expect(gone?.reason == .down)
    }

    @Test func leftAloneAfterItEndedTwice() {
        var e = EngineEnds()
        e.started(at: 1e6, build: "1")
        #expect(!e.isTooOften && e.times == 0)
        for _ in 0 ..< 2 { e.isOpen = true; e.started(at: 1e6 + 100, build: "1") }
        #expect(e.isTooOften && !e.isOpen)
        var other = e
        other.isOpen = true
        other.started(at: 1e6 + 200, build: "2")
        #expect(!other.isTooOften && other.times == 0)
        e.started(at: 1e6 + EngineEnds.weekS + 200, build: "1")
        #expect(!e.isTooOften)
    }
}
