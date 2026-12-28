// LOGIC_TEST
import Foundation
import Synchronization
import Testing
@testable import Santiago

/// The engine in the app, with a made-up library and a made-up server.
struct LocalEngineTests {
    /// A library that answers "<method> <files it has>", once it has what it wants.
    private nonisolated final class Core: EngineCore {
        let world: World
        var has: [String] = [], isLive = false
        init(_ world: World) {
            self.world = world
        }
        /// (what broke is not asked anything any more)
        private var isBroken = false
        private func used(_ r: EngineReply) -> EngineReply {
            if isBroken { world.change { $0.misused += 1 } }
            if r == .broken { isBroken = true }
            return r
        }
        func ask(_ method: String, _ request: Data) -> EngineReply {
            used(said(method))
        }
        private func said(_ method: String) -> EngineReply {
            world.change { $0.asked.append(method) }
            if let r = world.now.replies[method] { return r }
            let missing = world.now.wants.filter { !has.contains($0) }
            return missing
                .isEmpty ? .done(
                    Data("\(method) \(has.sorted().joined(separator: ","))\(isLive ? " live" : "")".utf8)
                ) :
                .wants(missing)
        }
        func add(_ name: String, _ data: Data?) -> EngineReply {
            if data == Data("bad".utf8) { return .failed("bad") }
            has.append(name)
            return .done(Data())
        }
        func live(_ data: Data?, now: Double?) -> EngineReply {
            if let r = world.now.replies["live"] { return used(r) }
            if let data, data != Data("now".utf8) { return .failed("no live data") }
            isLive = data != nil
            world.change { $0.now = now }
            return .done(Data())
        }
        func giveUp() {
            world.change { $0.givenUp += 1 }
        }
        func rest() -> EngineReply {
            world.change { $0.rested += 1 }
            return used(.done(Data()))
        }
    }
    /// The server and what was asked of it and of the library.
    private nonisolated final class World: Sendable {
        struct State {
            var isOff = false, liveFails = false, liveMs = 0, page = false, release = "00000000000000aa", format = 2,
                hasLive = true, etag = "a",
                t = 1000.0
            /// It keeps what it unpacks, and that is good.
            var keeps = false, isKeptGood = true, hasRoom = true, hasStorage = true, isBaseGood = true, restS = 60.0
            var wants: [String] = [], replies: [String: EngineReply] = [:], bad: [String] = [], slowMs = 0,
                profilesMs = 0
            var asked: [String] = [], loaded: [String] = [], opened = 0, givenUp = 0, rested = 0, misused = 0,
                now: Double?
        }
        private let state = Mutex(State())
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
                format: 2,
                open: { folder, _, base in
                    let s = self.now
                    if base == nil, !s.isKeptGood { return nil }
                    if !s.isBaseGood { throw LocalEngine.Failure("bad") }
                    if s.keeps { try Data("kept".utf8).write(to: folder.appending(path: "base.kept")) }
                    self.change { $0.opened += 1 }
                    return Core(self)
                },
                get: { try await self.answer($0) },
                clock: { self.now.t },
                hasRoom: { self.now.hasRoom },
                hasStorage: { self.now.hasStorage },
                restS: now.restS
            ))
        }
        private func answer(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let path = r.url!.path(), s = now
            if s.isOff { throw URLError(.notConnectedToInternet) }
            change { $0.loaded.append(path) }
            if s.slowMs > 0, path.contains("ground") { try await Task.sleep(for: .milliseconds(s.slowMs)) }
            if s.profilesMs > 0, path == "/live/profiles" { try await Task.sleep(for: .milliseconds(s.profilesMs)) }
            func say(_ code: Int, _ text: String = "", _ headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
                (
                    Data(text.utf8),
                    HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: nil, headerFields: headers)!
                )
            }
            if s.page { return say(200, "<html>") }
            switch path {
            case "/client/release.json": return say(
                    200,
                    #"{"format":\#(s.format),"release":"\#(s.release)","trips":"1","feed":"20261219","more":1}"#
                )
            case "/live/now":
                if s.liveMs > 0 { try await Task.sleep(for: .milliseconds(s.liveMs)) }
                if s.liveFails { return say(503) }
                guard s.hasLive else { return say(404) }
                if r.value(forHTTPHeaderField: "If-None-Match") == s.etag { return say(304) }
                return say(200, "now", ["ETag": s.etag, "Date": "Mon, 28 Dec 2026 01:00:00 GMT"])
            default: return s.bad.contains(where: path.contains) ? say(200, "bad") : path
                .hasPrefix("/client/\(s.release)/") || path.hasPrefix("/live/") ? say(
                    200,
                    "file"
                ) : say(404)
            }
        }
        /// (it opens beside the caller)
        func opened() async -> LocalEngine {
            let e = engine()
            await e.isInFront(true)
            await until { e.isReady }
            return e
        }
    }
    private static func until(_ what: () -> Bool) async {
        for _ in 0 ..< 400 where !what() { try? await Task.sleep(for: .milliseconds(5)) }
    }
    private nonisolated static func done(_ s: String) -> LocalEngine.Answer {
        .done(
            Data(s.utf8),
            isLive: s.hasSuffix(" live")
        )
    }

    @Test func loadsWhatAQuestionWantsAndKeepsIt() async {
        let w = World(), e = await w.opened()
        w.change { $0.wants = ["ground/1", "near/2"] }
        #expect(await e.ask("Plan", Data(), alone: false) == Self.done("Plan ground/1,near/2 live"))
        #expect(w.now.now == 1_798_419_600)
        #expect(w.now.loaded.filter { $0.hasSuffix(".bin") }.sorted() == ["base", "ground/1", "near/2"]
            .map { "/client/00000000000000aa/\($0).bin" })
        // Another start without the server: the same answer, by the timetable.
        w.change { ($0.isOff, $0.loaded) = (true, []) }
        let later = await w.opened()
        #expect(await later.ask("Plan", Data(), alone: false) == .noLive)
        #expect(await later.ask("Plan", Data(), alone: true) == Self.done("Plan ground/1,near/2"))
        // What it does not have cannot be had now.
        w.change { $0.wants.append("ground/3") }
        #expect(await later.ask("Plan", Data(), alone: true) == .none)
        #expect(w.now.givenUp == 1)
    }

    @Test func leavesTheServerWhatIsTheServers() async {
        let w = World(), e = await w.opened()
        w.change { $0.replies = ["Search": .wants(["server"]), "Reach": .refused(3, "no"), "GetTrip": .failed("?")] }
        #expect(await e.ask("Search", Data(), alone: false) == .servers)
        #expect(await e.ask("Reach", Data(), alone: false) == .refused(3, "no"))
        #expect(await e.ask("GetTrip", Data(), alone: false) == .none)
        #expect(e.isReady && w.now.opened == 1 && w.now.givenUp == 2)
    }

    @Test func opensWithWhatItUnpackedAnotherTime() async {
        let w = World()
        w.change { $0.keeps = true }
        _ = await w.opened()
        let base = w.folder.appending(path: "00000000000000aa/base.bin")
        try? FileManager.default.removeItem(at: base)
        w.change { $0.loaded = [] }
        _ = await w.opened()
        #expect(w.now.opened == 2 && !w.now.loaded.contains { $0.hasSuffix("base.bin") })
        // It is no good after all: with the file.
        w.change { $0.isKeptGood = false }
        _ = await w.opened()
        #expect(w.now.opened == 3 && w.now.loaded.contains { $0.hasSuffix("base.bin") })
    }

    @Test func whatABrokenOneUnpackedIsNotKept() async {
        let w = World()
        w.change { ($0.keeps, $0.replies) = (true, ["Reach": .broken]) }
        let e = await w.opened()
        w.change { $0.keeps = false }
        #expect(await e.ask("Reach", Data(), alone: false) == .none)
        await Self.until { w.now.opened == 2 && e.isReady }
        #expect(w.now.opened == 2)
        #expect(!FileManager.default.fileExists(atPath: w.folder.appending(path: "00000000000000aa/base.kept").path))
    }

    @Test func givesBackMemoryInAPause() async {
        let w = World()
        w.change { $0.restS = 0.05 }
        let e = await w.opened()
        #expect(w.now.rested == 0)
        _ = await e.ask("Plan", Data(), alone: false)
        await Self.until { w.now.rested == 1 }
        #expect(w.now.rested == 1 && e.isReady)
    }

    @Test func whenMemoryIsShortItRestsFirstAndClosesIfThatWasNotEnough() async {
        let w = World(), e = await w.opened()
        await e.memoryIsShort()
        #expect(e.isReady && w.now.rested == 1)
        w.change { $0.t += 100 }
        await e.memoryIsShort()
        #expect(e.isReady && w.now.rested == 2)
        w.change { $0.t += 10 }
        await e.memoryIsShort()
        #expect(!e.isReady)
        await e.isInFront(true)
        await Self.until { e.isReady }
        #expect(e.isReady)
    }

    @Test func restsAlsoAfterAQuestionWithoutLiveData() async {
        let w = World()
        w.change { $0.restS = 0.05 }
        let e = await w.opened()
        await e.prepare(Data())
        await Self.until { w.now.rested == 1 }
        w.change { ($0.hasLive, $0.t) = (false, $0.t + 100) }
        #expect(await e.ask("Plan", Data(), alone: false) == .noLive)
        await Self.until { w.now.rested == 2 }
        #expect(w.now.rested == 2)
    }

    @Test func waitsUntilThereIsRoom() async {
        let w = World(), e = w.engine()
        w.change { $0.hasRoom = false }
        await e.isInFront(true)
        await Self.until { !w.now.loaded.isEmpty }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(!e.isReady && w.now.opened == 0)
        w.change { ($0.hasRoom, $0.t) = (true, $0.t + 61) }
        await e.again()
        await Self.until { e.isReady }
        #expect(e.isReady)
        #expect(!EngineRoom.isIn(3_000_000_000) && EngineRoom.isIn(3_700_000_000))
        #expect(EngineRoom.ways(3_700_000_000) == 150_000 && EngineRoom.ways(7_900_000_000) == 0)
    }

    @Test func anotherFormatIsNotForIt() async {
        let w = World(), e = w.engine()
        w.change { $0.format = 3 }
        await e.isInFront(true)
        await Self.until { !w.now.loaded.isEmpty }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(!e.isReady && w.now.opened == 0)
        #expect(await e.ask("Plan", Data(), alone: true) == .none)
    }

    @Test func liveDataIsAskedForAgainWhenItIsOld() async {
        let w = World(), e = await w.opened()
        func times() -> Int {
            w.now.loaded.filter { $0 == "/live/now" }.count
        }
        _ = await e.ask("Plan", Data(), alone: false)
        w.change { $0.t += 10 }
        _ = await e.ask("Plan", Data(), alone: false)
        #expect(times() == 1)
        // (hardly older than it may be: asked for, but not waited for)
        w.change { $0.t += 20 }
        #expect(await e.ask("Plan", Data(), alone: false) == Self.done("Plan  live"))
        await Self.until { times() == 2 }
        #expect(times() == 2)
        // Away for longer: without it, so the server is to answer.
        try? await Task.sleep(for: .milliseconds(20))
        w.change { ($0.t, $0.hasLive) = ($0.t + 100, false) }
        #expect(await e.ask("Plan", Data(), alone: false) == .noLive)
        #expect(await e.ask("Plan", Data(), alone: true) == Self.done("Plan "))
    }

    @Test func oneRequestThatFailsDoesNotTakeTheDelaysAway() async {
        let w = World(), e = await w.opened()
        _ = await e.ask("Plan", Data(), alone: false)
        w.change { ($0.t, $0.liveFails) = ($0.t + 40, true) }
        for _ in 1 ... 2 {
            #expect(await e.ask("Plan", Data(), alone: false) == Self.done("Plan  live"))
            try? await Task.sleep(for: .milliseconds(20))
        }
        // (after a minute they are old)
        w.change { $0.t += 25 }
        #expect(await e.ask("Plan", Data(), alone: false) == .noLive)
    }

    @Test func liveDataIsAsOldAsWhenItCame() async {
        let w = World(), e = await w.opened()
        _ = await e.ask("Plan", Data(), alone: false)
        // New live data comes while a long question is at work, and the next one has to wait for that.
        w.change { ($0.wants, $0.slowMs, $0.t, $0.etag) = (["ground/1"], 150, $0.t + 30, "b") }
        async let first = e.ask("Plan", Data(), alone: false)
        await Self.until { w.now.loaded.filter { $0 == "/live/now" }.count == 2 }
        try? await Task.sleep(for: .milliseconds(30))
        w.change { $0.t += 40 }
        _ = await first
        await Self.until { w.now.now.map { $0 > 1_798_419_601 } == true }
        // (the server's clock has gone on, too)
        #expect(w.now.now == 1_798_419_640)
        // 40 s old by now: asked for again.
        _ = await e.ask("Plan", Data(), alone: false)
        await Self.until { w.now.loaded.filter { $0 == "/live/now" }.count == 3 }
        #expect(w.now.loaded.filter { $0 == "/live/now" }.count == 3)
    }

    @Test func aQuestionThatWaitedForVeryLongHasNoOldLiveData() async {
        let w = World(), e = await w.opened()
        _ = await e.ask("Plan", Data(), alone: false)
        w.change { ($0.wants, $0.slowMs) = (["ground/1"], 150) }
        async let first = e.ask("Plan", Data(), alone: false)
        await Self.until { w.now.loaded.contains { $0.contains("ground") } }
        async let second = e.ask("Departures", Data(), alone: false)
        try? await Task.sleep(for: .milliseconds(30))
        // (none to be had now, should the second one only get to asking for it here)
        w.change { ($0.t, $0.hasLive) = ($0.t + 91, false) }
        _ = await first
        #expect(await second == .noLive)
    }

    @Test func withoutAServerLiveDataIsNotWaitedForLong() async {
        let w = World(), e = await w.opened(), start = ContinuousClock.now
        w.change { $0.liveMs = 5000 }
        #expect(await e.ask("Plan", Data(), alone: true) == Self.done("Plan "))
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func aBadTimetableIsNotLoadedAgainEveryMinute() async {
        let w = World(), e = w.engine()
        func times() -> Int {
            w.now.loaded.filter { $0.hasSuffix("base.bin") }.count
        }
        w.change { $0.isBaseGood = false }
        await e.isInFront(true)
        await Self.until { times() == 1 }
        try? await Task.sleep(for: .milliseconds(30))
        w.change { $0.t += 61 }
        await e.again()
        await e.again(atOnce: true)
        await e.isInFront(true)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(times() == 1 && !e.isReady)
        w.change { ($0.t, $0.isBaseGood) = ($0.t + 1800, true) }
        await e.again()
        await Self.until { e.isReady }
        #expect(times() == 2 && e.isReady)
    }

    @Test func notLoadedWhereThereIsNoStorageOrTheServerHasNothing() async {
        let w = World(), e = w.engine()
        w.change { $0.hasStorage = false }
        await e.isInFront(true)
        await Self.until { !w.now.loaded.isEmpty }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(w.now.loaded == ["/client/release.json"] && !e.isReady)
        // It comes to the front again: the server is not asked again each time.
        await e.isInFront(false)
        await e.isInFront(true)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(w.now.loaded.count == 1)
    }

    @Test func takesTheNewReleaseAndDropsTheOldOne() async {
        let w = World(), e = await w.opened()
        w.change { ($0.release, $0.t) = ("00000000000000bb", $0.t + 3600) }
        _ = await e.ask("Plan", Data(), alone: false)
        await Self
            .until {
                w.now.opened == 2 && !FileManager.default
                    .fileExists(atPath: w.folder.appending(path: "00000000000000aa").path)
            }
        #expect(w.now.opened == 2 && e.isReady)
        #expect(!FileManager.default.fileExists(atPath: w.folder.appending(path: "00000000000000aa").path))
        #expect(FileManager.default.fileExists(atPath: w.folder.appending(path: "00000000000000bb/base.bin").path))
    }

    @Test func aBrokenOneIsReplacedAndABadFileNotKept() async {
        let w = World(), e = await w.opened()
        w.change { ($0.wants, $0.bad) = (["ground/1"], ["ground/1"]) }
        #expect(await e.ask("Plan", Data(), alone: false) == .none)
        w.change { $0.bad = [] }
        #expect(await e.ask("Plan", Data(), alone: false) == Self.done("Plan ground/1 live"))
        w.change { $0.replies = ["Plan": .broken] }
        #expect(await e.ask("Plan", Data(), alone: false) == .none)
        w.change { $0.replies = [:] }
        await Self.until { w.now.opened == 2 && e.isReady }
        #expect(await e.ask("Plan", Data(), alone: false) == Self.done("Plan ground/1 live"))
    }

    @Test func whatBreaksOverLiveDataIsNotUsedAgain() async {
        let w = World(), e = await w.opened()
        _ = await e.ask("Plan", Data(), alone: false)
        w.change { ($0.t, $0.etag, $0.replies) = ($0.t + 100, "b", ["live": .broken]) }
        _ = await e.ask("Plan", Data(), alone: true) // (none, or from the new one that is open by then)
        w.change { ($0.replies, $0.t) = ([:], $0.t + 20) }
        await Self.until { w.now.opened >= 2 && e.isReady }
        #expect(await e.ask("Plan", Data(), alone: false) == Self.done("Plan  live"))
        #expect(w.now.opened >= 2 && w.now.misused == 0)
    }

    @Test func aQuestionInTheQueueDoesNotGoWithoutLiveData() async {
        let w = World(), e = await w.opened()
        _ = await e.ask("Plan", Data(), alone: false)
        // The first one takes long; meanwhile the live data goes, and the second one was let in while it was there.
        w.change { ($0.wants, $0.slowMs, $0.t, $0.hasLive) = (["ground/1"], 200, $0.t + 30, false) }
        async let first = e.ask("Plan", Data(), alone: false)
        await Self.until { w.now.asked.count == 2 && w.now.loaded.filter { $0 == "/live/now" }.count == 2 }
        try? await Task.sleep(for: .milliseconds(20))
        async let second = e.ask("Departures", Data(), alone: false)
        #expect(await first == Self.done("Plan ground/1 live"))
        #expect(await second == .noLive)
    }

    @Test func openedLaterWhereItCouldNotBeAtTheStart() async throws {
        let w = World(), e = w.engine(), sides = EngineSides(e, clock: { w.now.t }), server = Server()
        w.change { $0.isOff = true }
        await e.isInFront(true)
        try? await Task.sleep(for: .milliseconds(30))
        w.change { $0.isOff = false }
        #expect(Self.text(try await Self.answer(sides, "Plan", Data(), isServers: false, server)) == "server")
        try? await Task.sleep(for: .milliseconds(30))
        #expect(!e.isReady) // (not with every question)
        w.change { $0.t += 61 }
        _ = try await Self.answer(sides, "Plan", Data(), isServers: false, server)
        await Self.until { e.isReady }
        #expect(e.isReady)
    }

    @Test func aSignInPageIsNoRelease() async {
        let w = World(), e = await w.opened()
        w.change { ($0.page, $0.t, $0.hasLive) = (true, $0.t + 3600, false) }
        #expect(await e.ask("Plan", Data(), alone: true) == Self.done("Plan "))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(e.isReady && w.now.opened == 1)
    }

    @Test func inTheBackgroundItIsClosed() async {
        let w = World(), e = await w.opened()
        // (also in the middle of a question)
        w.change { ($0.wants, $0.slowMs) = (["ground/1"], 30000) }
        async let long = e.ask("Plan", Data(), alone: false)
        await Self.until { !w.now.asked.isEmpty }
        await e.isInFront(false)
        #expect(await long == .none)
        w.change { $0.wants = [] }
        #expect(!e.isReady)
        #expect(await e.ask("Plan", Data(), alone: true) == .none)
        await e.isInFront(true)
        await Self.until { e.isReady }
        #expect(e.isReady && w.now.opened == 2)
    }

    @Test func aQuestionStopsWhatIsGotReady() async {
        let w = World(), e = await w.opened()
        _ = await e.ask("Reach", Data(), alone: false)
        w.change { ($0.wants, $0.slowMs) = (["ground/1"], 400) }
        await e.prepare(Data())
        await Self.until { w.now.asked.contains("Prepare") }
        w.change { $0.wants = [] }
        let start = ContinuousClock.now
        #expect(await e.ask("Plan", Data(), alone: false) == Self.done("Plan  live"))
        #expect(ContinuousClock.now - start < .milliseconds(300))
    }

    // MARK: The app and the server

    /// The server beside it: its answer is "server", after `ms`, or it is away.
    private nonisolated final class Server: Sendable {
        let asked = Mutex(0), ms = Mutex(0), isOff = Mutex(false)
        @Sendable func answer() async throws -> Data {
            asked.withLock { $0 += 1 }
            try await Task.sleep(for: .milliseconds(ms.withLock { $0 }))
            if isOff.withLock({ $0 }) { throw KanteError(reason: .down) }
            return Data("server".utf8)
        }
        var times: Int { asked.withLock { $0 } }
    }
    private static func answer(
        _ sides: EngineSides,
        _ method: String,
        _ request: Data,
        isServers: Bool,
        _ server: Server
    ) async throws -> Data {
        try await sides.answer(
            method,
            request,
            isServers: isServers,
            read: { if $0 == Data("bad".utf8) { throw URLError(.cannotDecodeRawData) }; return $0 },
            there: server.answer
        ).0
    }
    private static func text(_ d: Data) -> String {
        String(decoding: d, as: UTF8.self)
    }

    @Test func theAppAnswersFirst() async throws {
        let w = World(), sides = EngineSides(await w.opened(), clock: { w.now.t }), server = Server()
        #expect(Self.text(try await Self.answer(sides, "Plan", Data(), isServers: false, server)) == "Plan  live")
        #expect(server.times == 0 && !sides.isAlone)
        // What is the server's, and what is found only there.
        #expect(Self.text(try await Self.answer(sides, "Search", Data(), isServers: true, server)) == "server")
        w.change { $0.replies = ["GetTrip": .refused(KanteError.notFound, "no"), "Reach": .refused(3, "no")] }
        #expect(Self.text(try await Self.answer(sides, "GetTrip", Data(), isServers: false, server)) == "server")
        let no = await #expect(throws: KanteError.self) { try await Self.answer(
            sides,
            "Reach",
            Data(),
            isServers: false,
            server
        ) }
        #expect(no?.reason == .refused && no?.code == 3)
        #expect(server.times == 2)
    }

    @Test func theServerHelpsOutWhenItTakesLong() async throws {
        let w = World(), server = Server()
        let sides = EngineSides(await w.opened(), clock: { w.now.t + ProcessInfo.processInfo.systemUptime })
        // (waiting for other questions does not make the phone slow)
        for n in 1 ... 3 {
            w.change { ($0.wants, $0.slowMs) = (["ground/0\(n)"], 600) }
            async let long = sides.local.ask("Plan", Data(), alone: false)
            await Self.until { w.now.loaded.contains { $0.contains("ground/0\(n)") } }
            #expect(Self.text(try await Self.answer(sides, "Reverse", Data(), isServers: false, server)) == "server")
            _ = await long
        }
        for n in 1 ... 3 {
            w.change { ($0.wants, $0.slowMs) = (["ground/\(n)"], 900) }
            #expect(Self.text(try await Self.answer(sides, "Reverse", Data(), isServers: false, server)) == "server")
        }
        // Three times in a row: it rests, and the server is asked at once.
        w.change { ($0.wants, $0.asked) = ([], []) }
        #expect(Self.text(try await Self.answer(sides, "Reverse", Data(), isServers: false, server)) == "server")
        #expect(w.now.asked.isEmpty)
        w.change { $0.t += 301 }
        #expect(Self.text(try await Self.answer(sides, "Reverse", Data(), isServers: false, server))
            .hasPrefix("Reverse"))
    }

    @Test func aServerThatOnlyHangsIsNotWaitedForLong() async throws {
        let w = World(), sides = EngineSides(await w.opened(), clock: { w.now.t }), server = Server()
        w.change { $0.hasLive = false }
        server.ms.withLock { $0 = 20000 }
        let start = ContinuousClock.now
        #expect(Self.text(try await Self.answer(sides, "Reverse", Data(), isServers: false, server)) == "Reverse ")
        #expect(sides.isAlone && ContinuousClock.now - start < .seconds(4))
    }

    @Test func whatIsCalledOffDoesNotSpoilTheLiveData() async {
        let w = World(), e = await w.opened()
        w.change { ($0.wants, $0.profilesMs) = (["live/profiles"], 30000) }
        let first = Task { await e.ask("Plan", Data(), alone: false) }
        await Self.until { w.now.loaded.contains("/live/profiles") }
        first.cancel()
        _ = await first.value
        w.change { $0.wants = [] }
        #expect(await e.ask("Plan", Data(), alone: false) == Self.done("Plan  live"))
        #expect(w.now.loaded.filter { $0 == "/live/now" }.count == 1)
    }

    @Test func aSearchTheServerIsSlowWithIsAnsweredByTheApp() async throws {
        let w = World(), sides = EngineSides(await w.opened(), clock: { w.now.t }), server = Server()
        server.ms.withLock { $0 = 5000 }
        let start = ContinuousClock.now
        #expect(Self.text(try await Self.answer(sides, "Search", Data(), isServers: true, server)) == "Search  live")
        #expect(ContinuousClock.now - start < .seconds(1.4)) // (as long as the list of results waits)
        #expect(!sides.isAlone)
    }

    @Test func anAnswerThatCannotBeReadIsNone() async throws {
        let w = World(), sides = EngineSides(await w.opened(), clock: { w.now.t }), server = Server()
        w.change { $0.replies = ["Plan": .done(Data("bad".utf8))] }
        #expect(Self.text(try await Self.answer(sides, "Plan", Data(), isServers: false, server)) == "server")
    }

    @Test func aQuestionNobodyWaitsForStops() async throws {
        let w = World(), e = await w.opened(), sides = EngineSides(e, clock: { w.now.t }), server = Server()
        w.change { ($0.wants, $0.slowMs) = (["ground/1"], 30000) }
        #expect(Self.text(try await Self.answer(sides, "Reverse", Data(), isServers: false, server)) == "server")
        w.change { $0.wants = [] }
        #expect(await e.ask("Plan", Data(), alone: false) == Self.done("Plan  live"))
        #expect(w.now.givenUp == 1)
    }

    @Test func withoutTheServerTheAppAnswersAndSaysSo() async throws {
        let w = World(), sides = EngineSides(await w.opened(), clock: { w.now.t }), server = Server()
        w.change { $0.isOff = true }
        server.isOff.withLock { $0 = true }
        #expect(Self.text(try await Self.answer(sides, "Plan", Data(), isServers: false, server)) == "Plan ")
        #expect(sides.isAlone && server.times == 1)
        var told = sides.aloneBegan.makeAsyncIterator()
        #expect(await told.next() != nil)
        // It is not asked for a while, but as soon as the phone is online again.
        #expect(Self.text(try await Self.answer(sides, "Search", Data(), isServers: true, server)) == "Search ")
        #expect(server.times == 1)
        w.change { ($0.isOff, $0.t) = (false, $0.t + 20) }
        server.isOff.withLock { $0 = false }
        sides.wake()
        #expect(Self.text(try await Self.answer(sides, "Search", Data(), isServers: true, server)) == "server")
        #expect(!sides.isAlone)
        // Where only live data counts, the server is asked all the same.
        server.isOff.withLock { $0 = true }
        #expect(Self.text(try await Self.answer(sides, "Plan", Data(), isServers: false, server)) == "Plan  live")
        w.change { ($0.isOff, $0.t) = (true, $0.t + 100) }
        #expect(Self.text(try await Self.answer(sides, "Plan", Data(), isServers: false, server)) == "Plan ")
        server.isOff.withLock { $0 = false }
        let live = try await sides.answer(
            "GetTrip",
            Data(),
            isServers: false,
            isLiveOnly: true,
            read: { $0 },
            there: server.answer
        )
        #expect(Self.text(live.0) == "server" && !live.isTimetable)
        // Nobody can: what the server's silence was is told.
        w.change { $0.replies = ["Plan": .wants(["server"])] }
        server.isOff.withLock { $0 = true }
        let gone = await #expect(throws: KanteError.self) { try await Self.answer(
            sides,
            "Plan",
            Data(),
            isServers: false,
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
