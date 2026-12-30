// LOGIC_TEST
import Foundation
import Synchronization
import Testing
@testable import Santiago

/// "Not ready yet" against "cannot be had": what the engine's session asks for and what comes of it, made up.
struct EngineStandTests {
    private static let base = "client/00000000000000aa/base.bin"
    private static func file(_ code: Int, _ text: String = "", heldBack: Bool = false) -> EngineFile {
        EngineFile(code: code, data: Data(text.utf8), isHeldBack: heldBack)
    }
    private static let release = file(200, #"{"format":3,"release":"00000000000000aa"}"#)
    /// In front, and the release is known.
    private static func begun() -> EngineWatch {
        var w = EngineWatch()
        w.front(true)
        w.asks(EngineWatch.release)
        w.got(EngineWatch.release, release)
        return w
    }

    @Test func theTimetableComesAndIsOpened() {
        var w = Self.begun()
        #expect(w.stand == .opening)
        w.rests()
        w.asks(Self.base)
        #expect(w.stand == .loading(nil))
        w.came(0.4)
        #expect(w.stand == .loading(0.4) && w.stand.isComing)
        w.got(Self.base, Self.file(200))
        #expect(w.stand == .opening)
        w.now(.open)
        #expect(w.stand == .ready)
        w.now(.asleep)
        #expect(w.stand == .ready)
        // (while it is open it asks for the release now and then: that changes nothing)
        w.asks(EngineWatch.release)
        w.got(EngineWatch.release, Self.file(0))
        #expect(w.stand == .ready)
        w.front(false)
        w.now(.closed)
        #expect(w.stand == .away)
    }

    @Test func eachCauseIsAnotherOne() {
        func closed(_ what: (inout EngineWatch) -> Void) -> EngineStand {
            var w = Self.begun()
            what(&w)
            w.now(.closed)
            return w.stand
        }
        func afterRelease(_ f: EngineFile) -> EngineStand {
            var w = EngineWatch()
            w.front(true)
            w.asks(EngineWatch.release)
            w.got(EngineWatch.release, f)
            w.now(.closed)
            return w.stand
        }
        #expect(afterRelease(Self.file(0)) == .offline)
        #expect(afterRelease(Self.file(502)) == .offline)
        #expect(afterRelease(Self.file(200, "<html>Sign in</html>")) == .offline)
        #expect(afterRelease(Self.file(404)) == .nothingThere)
        #expect(afterRelease(Self.file(200, #"{"format":9}"#)) == .outdated)
        let a = closed { $0.asks(Self.base); $0.got(Self.base, Self.file(0)) }
        #expect(a == .offline)
        let b = closed { $0.asks(Self.base); $0.got(Self.base, Self.file(0, heldBack: true)) }
        #expect(b == .heldBack)
        let c = closed { $0.room(memory: true, storage: false) }
        #expect(c == .noStorage)
        let d = closed { $0.room(memory: false, storage: true) }
        #expect(d == .closed)
        let e = closed { $0.drops(Self.base) }
        #expect(e == .nothingThere)
        let f = closed { $0.rests() }
        #expect(f == .closed)
        // (what is said twice is still so for the same cause)
        let g = closed { $0.now(.closed) }
        #expect(g == .outdated)
        let h = closed { $0.asks(Self.base); $0.got(Self.base, Self.file(EngineFile.notKept)); $0.now(.open) }
        #expect(h == .closed, "it was used, though it could not be kept")
        var often = EngineWatch()
        often.front(true, leftAlone: true)
        often.now(.closed)
        #expect(often.stand == .leftAlone)
    }

    /// The session gives up waiting for it on a slow line; the file still comes.
    @Test func aSlowTimetableIsStillOnItsWay() {
        var w = Self.begun()
        w.asks(Self.base)
        w.now(.closed)
        w.rests()
        #expect(w.stand == .loading(nil) && w.isLate)
        w.came(0.8)
        #expect(w.stand == .loading(0.8))
        w.got(Self.base, Self.file(200))
        #expect(w.stand == .opening && !w.isLate)
        w.now(.open)
        #expect(w.stand == .ready)
    }

    @Test func itGoesOnLoadingWhileTheAppIsAway() {
        var w = Self.begun()
        w.asks(Self.base)
        w.front(false)
        w.now(.closed)
        #expect(w.stand == .away)
        w.front(true)
        #expect(w.stand == .loading(nil))
        w.came(0.5)
        #expect(w.stand == .loading(0.5))
    }

    /// The server has another release while the timetable of the last one is asked for.
    @Test func aTimetableThatIsGoneIsNotTheLastWord() {
        var w = Self.begun()
        w.asks(Self.base)
        w.asks(EngineWatch.release)
        w.got(Self.base, Self.file(404))
        w.now(.closed)
        #expect(w.stand == .opening)
        w.got(EngineWatch.release, Self.release)
        w.asks("client/00000000000000bb/base.bin")
        #expect(w.stand == .loading(nil))
    }

    /// The session does not look again each time that the app comes to the front.
    @Test func whatLastsIsStillSoWhenTheAppIsBack() {
        var w = Self.begun()
        w.room(memory: true, storage: false)
        w.now(.closed)
        #expect(w.stand == .noStorage)
        w.front(false)
        #expect(w.stand == .away && w.lacksStorage)
        w.front(true)
        w.rests()
        #expect(w.stand == .noStorage)
    }

    /// Away for a moment only: the session closes for that when the app is back already.
    @Test func theClosingForBeforeIsNoCause() {
        var full = Self.begun()
        full.room(memory: true, storage: false)
        full.now(.closed)
        full.front(false)
        full.front(true)
        full.now(.closed)
        full.rests()
        #expect(full.stand == .noStorage)
        full.front(false)
        #expect(full.lacksStorage)

        var open = Self.begun()
        open.now(.open)
        open.front(false)
        open.front(true)
        open.now(.closed)
        #expect(open.stand == .opening)
        var closed = open
        closed.rests()
        #expect(closed.stand == .closed, "nothing more came")
        open.room(memory: true, storage: true)
        open.now(.open)
        #expect(open.stand == .ready)
    }

    @Test func whereTheStairsAreHasACauseOfItsOwn() {
        let files = ["step-free", "few"].map { "client/00000000000000aa/footpaths/\($0).bin" }
        var w = Self.begun()
        w.now(.open)
        files.forEach { w.asks($0) }
        #expect(w.ways == .waysComing && w.stand == .ready)
        files.forEach { w.got($0, Self.file(0, heldBack: true)) }
        #expect(w.ways == .waysHeldBack)
        files.forEach { w.asks($0) }
        #expect(w.ways == .waysHeldBack, "that it is tried again changes nothing")
        w.loadsWays()
        #expect(w.ways == .waysComing)
        w.got(files[0], Self.file(200))
        w.got(files[1], Self.file(0))
        #expect(w.ways == .waysFailed)
        w.got(files[1], Self.file(200))
        #expect(w.ways == nil)
        // the session says it too
        w.waysAre(.loading)
        #expect(w.ways == .waysComing)
        w.waysAre(.held)
        #expect(w.ways == .waysFailed)
        w.waysAre(.there)
        #expect(w.ways == nil)
        w.got(files[0], Self.file(0, heldBack: true))
        w.waysAre(.held)
        #expect(w.ways == .waysHeldBack, "why, only the app knows")
    }

    /// Each says something of its own, and has a button only where one can do something.
    @Test func whatIsSaidOfThem() {
        let causes: [EngineStand] = [
            .offline, .heldBack, .noStorage, .closed, .leftAlone, .outdated, .unfit, .waysHeldBack, .waysFailed,
        ]
        #expect(Set(causes.compactMap(\.text)).count == causes.count)
        #expect(EngineStand.offline.lacks != nil && EngineStand.waysFailed.lacks == nil)
        #expect(EngineStand.heldBack.button == "Load 18 MB" && EngineStand.waysHeldBack.button == "Load 4 MB")
        #expect(EngineStand.outdated.button == nil && EngineStand.unfit.button == nil)
        #expect(EngineStand.loading(0.42).text == "Loading the timetable: 42%")
        #expect(EngineStand.ready.text == nil)
        for s in [EngineStand.opening, .loading(nil), .ready, .away, .offline] { #expect(s.mayCome, "\(s)") }
        for s in [EngineStand.heldBack, .noStorage, .closed, .leftAlone, .outdated, .unfit] {
            #expect(!s.mayCome, "\(s)")
        }
    }

    // MARK: Waiting

    /// Asks for the release, then for the timetable, and is open. The answers come from the test.
    private nonisolated final class Session: EngineSession {
        private var says: [EngineTask] = [], asked: [UInt64: String] = [:], ids: UInt64 = 0
        /// It does not look for the timetable again (too little storage).
        private var isGivenUp = false, ways = 0
        private let world: World
        init(_ world: World) {
            self.world = world
            world.state.withLock { $0.sessions += 1 }
        }
        private func get(_ path: String) {
            ids += 1
            asked[ids] = path
            if EngineWatch.isBase(path) { world.state.withLock { $0.bases.asked += 1 } }
            says.append(.get(ids, path: path, etag: "", pauseS: 20))
        }
        func front(_ on: Bool, _ now: Int64) {
            // (what it asked for before counts no more)
            asked = asked.filter { $0.value != EngineWatch.release }
            if on { if !isGivenUp { get(EngineWatch.release) } } else { says.append(.state(.closed)) }
        }
        func again(online: Bool, _ now: Int64) {
            world.state.withLock { $0.agains += 1 }
            get(EngineWatch.release)
        }
        func memoryIsShort(_ now: Int64) {}
        func ask(_ id: UInt64, _ method: String, _ request: Data, alone: Bool, _ now: Int64) {
            if ways < 2, world.now.needsWays {
                ways = 0
                for name in ["step-free", "few"] { get("client/00000000000000aa/footpaths/\(name).bin") }
                return says.append(.said(id, .noWays(.loading)))
            }
            says.append(.said(
                id,
                world.state
                    .withLock { $0.answers.isEmpty ? .done(Data("plan".utf8), isLive: true) : $0.answers.removeFirst() }
            ))
        }
        func prepare(_ request: Data, wakes: Bool, _ now: Int64) {}
        func cancel(_ id: UInt64, _ now: Int64) {}
        func room(memory: Bool, storage: Bool) {
            isGivenUp = !storage
            says.append(.state(storage ? .open : .closed))
        }
        func got(_ id: UInt64, _ file: EngineFile, _ now: Int64) {
            guard let path = asked.removeValue(forKey: id) else { return }
            if EngineWatch.isBase(path) { world.state.withLock { $0.bases.got += 1 } }
            if EngineWatch.isWays(path) {
                world.state.withLock { $0.got.append(file.code) }
                ways += file.code == 200 ? 1 : 0
                if file.code != 200 { says.append(.ways(.held)) } else if ways == 2 { says.append(.ways(.there)) }
            } else if file.code != 200 { says.append(.state(.closed)) }
            else if path == EngineWatch.release { get(EngineStandTests.base) }
            else { says.append(.room) }
        }
        func next(_ now: Int64) -> EngineTask {
            says.isEmpty ? .wait(till: -1) : says.removeFirst()
        }
    }
    private nonisolated final class World: Sendable {
        struct State {
            var sessions = 0, agains = 0, isOff = false, isSparing = false, holds = false, needsWays = false,
                hasStorage = true, isHeld = false
            /// What came of the ways without stairs.
            var got: [Int] = []
            /// How often the session asked for the timetable, and was answered.
            var bases = (asked: 0, got: 0)
            /// How often the release was asked for, whether that has to wait, and which of them fails all the same.
            var releases = 0, holdsRelease = false, fails = 0
            /// What came as slow as it wants.
            var large: [String] = []
            var loaded: [String] = [], answers: [LocalEngine.Answer] = []
        }
        let state = Mutex(State())
        let folder = FileManager.default.temporaryDirectory.appending(path: "stand-\(UUID().uuidString)")
        var now: State { state.withLock { $0 } }
        deinit { try? FileManager.default.removeItem(at: folder) }

        func engine() -> LocalEngine {
            LocalEngine(.init(
                server: URL(string: "https://engine.test")!,
                folder: folder,
                session: { _, _ in Session(self) },
                get: { r, _ in try await self.answer(r) },
                getLarge: { r, _ in
                    self.state.withLock { $0.large.append(String(r.url!.path().dropFirst())) }
                    return try await self.answer(r)
                },
                hasStorage: { self.now.hasStorage }
            ))
        }
        private func answer(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let path = String(r.url!.path().dropFirst())
            self.state.withLock { $0.loaded.append(path) }
            if path == EngineWatch.release {
                let n = self.state.withLock { $0.releases += 1; return $0.releases }
                while self.now.holdsRelease, self.now.fails != n { try await Task.sleep(for: .milliseconds(2)) }
                if self.now.fails == n { throw URLError(.timedOut) }
            }
            while self.now.holds, EngineWatch.isBase(path) {
                self.state.withLock { $0.isHeld = true }
                try await Task.sleep(for: .milliseconds(5))
            }
            self.state.withLock { $0.isHeld = false }
            if self.now.isOff { throw URLError(.notConnectedToInternet) }
            if self.now.isSparing, !r.allowsConstrainedNetworkAccess { throw URLError(
                .notConnectedToInternet,
                userInfo: [NSURLErrorNetworkUnavailableReasonKey: URLError.NetworkUnavailableReason.constrained
                    .rawValue]
            ) }
            return (
                path == EngineWatch.release ? EngineStandTests.release.data : Data("base".utf8),
                HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!
            )
        }
    }
    /// Waits until it is so, or until nothing more happens by itself: how fast the machine is does not matter.
    private static func until(_ e: LocalEngine, _ w: World, _ what: () -> Bool,
                              at: SourceLocation = #_sourceLocation) async
    {
        while !what(), !w.now.isHeld, await !e.isAtRest { try? await Task.sleep(for: .milliseconds(2)) }
        #expect(what(), "\(e.stand)", sourceLocation: at)
    }
    /// Nobody gives up here for want of time.
    private static let ever = 1e6
    private static func queries(_ e: LocalEngine) -> LocalQueries {
        LocalQueries(e, comesS: ever, opensS: ever)
    }

    @Test func aPlanAskedMeanwhileWaitsAndIsAnswered() async throws {
        let w = World(), e = w.engine(), queries = Self.queries(e)
        w.state.withLock { $0.holds = true }
        await e.isInFront(true)
        let plan = Task { try await queries.call("CachedPlan", Data(), liveOnly: false, within: Self.ever) { $0 } }
        await Self.until(e, w) { e.stand == .loading(nil) }
        w.state.withLock { $0.holds = false }
        #expect(try await plan.value == Data("plan".utf8))
        #expect(w.now.loaded == [EngineWatch.release, Self.base])
    }

    @Test func askedForAgainOnItsWayTheTimetableIsLoadedOnce() async {
        let w = World(), e = w.engine()
        w.state.withLock { $0.holds = true }
        await e.isInFront(true)
        while w.now.bases.asked < 1 { await Task.yield() }
        await e.isInFront(false)
        await e.isInFront(true)
        while w.now.bases.asked < 2 { await Task.yield() }
        #expect(e.stand == .loading(nil))
        w.state.withLock { $0.holds = false }
        while w.now.bases.got < 2 { await Task.yield() }
        while await !e.isAtRest { await Task.yield() }
        #expect(e.stand == .ready && w.now.loaded.count(where: EngineWatch.isBase) == 1)
    }

    /// Asked for before the app was away, and failed only now: a newer one is on its way.
    @Test func anOlderRequestIsNoNews() async throws {
        let w = World(), e = w.engine(), queries = Self.queries(e)
        w.state.withLock { $0.holdsRelease = true }
        await e.isInFront(true)
        while w.now.releases < 1 { await Task.yield() }
        await e.isInFront(false)
        await e.isInFront(true)
        while w.now.releases < 2 { await Task.yield() }
        let plan = Task { try await queries.call("CachedPlan", Data(), liveOnly: false, within: Self.ever) { $0 } }
        w.state.withLock { $0.fails = 1 }
        while await e.gets > 1 { await Task.yield() }
        #expect(e.stand == .opening)
        w.state.withLock { $0.holdsRelease = false }
        #expect(try await plan.value == Data("plan".utf8))
        #expect(e.stand == .ready && w.now.agains == 0)
    }

    /// The timetable and the files for everybody have no limit in all, the others do.
    @Test func whatIsLargeMayTakeItsTime() async {
        let w = World(), e = w.engine()
        await e.isInFront(true)
        await Self.until(e, w) { e.stand == .ready }
        w.state.withLock { $0.needsWays = true }
        _ = await e.ask("CachedPlan", Data(), alone: true)
        await Self.until(e, w) { e.ways == nil && w.now.got.count == 2 }
        #expect(w.now.large.count == 3 && w.now.large.allSatisfy { EngineWatch.isBase($0) || EngineWatch.isWays($0) })
    }

    @Test func whoIsNotAnsweredHearsWhyAndWhetherToAskAgain() async throws {
        let w = World(), e = w.engine(), queries = Self.queries(e)
        w.state.withLock { $0.isOff = true }
        await e.isInFront(true)
        await Self.until(e, w) { e.stand == .offline }
        let gone = await #expect(throws: KanteError.self) {
            try await queries.call("CachedWalk", Data(), liveOnly: false, within: Self.ever) { $0 }
        }
        #expect(gone?.reason == .notYet && gone?.stand == .offline && gone?.canRetry == true)
        #expect(w.now.agains == 1, "asked for once more, not round and round")
        // The network is back.
        w.state.withLock { $0.isOff = false }
        await e.again(atOnce: true)
        await Self.until(e, w) { e.stand == .ready }
        // Open, but a file it needs is still on its way (code 1), and what cannot be had at all (code 0).
        w.state.withLock { $0.answers = [.notYet, .noWays(.loading), .noWays(.held), .none] }
        let later = await #expect(throws: KanteError.self) {
            try await queries.call("CachedPlan", Data(), liveOnly: false, within: Self.ever) { $0 }
        }
        #expect(later?.reason == .notYet && later?.stand == .loading(nil))
        for stand in [EngineStand.waysComing, .waysFailed] {
            let without = await #expect(throws: KanteError.self) {
                try await queries.call("CachedPlan", Data(), liveOnly: false, within: Self.ever) { $0 }
            }
            #expect(without?.reason == .notYet && without?.stand == stand && e.ways == stand)
        }
        let never = await #expect(throws: KanteError.self) {
            try await queries.call("CachedPlan", Data(), liveOnly: false, within: Self.ever) { $0 }
        }
        #expect(never?.reason == .private)
    }

    @Test func inLowDataModeOneTapLoadsAllOfIt() async {
        let w = World(), e = w.engine()
        w.state.withLock { ($0.isSparing, $0.needsWays) = (true, true) }
        await e.isInFront(true)
        await Self.until(e, w) { e.stand == .heldBack }
        await e.load()
        await Self.until(e, w) { e.stand == .ready }
        _ = await e.ask("CachedPlan", Data(), alone: true)
        await Self.until(e, w) { w.now.loaded.count(where: EngineWatch.isWays) == 2 && e.ways == nil }
        guard case .done = await e.ask("CachedPlan", Data(), alone: true) else {
            Issue.record("the ways without stairs are here"); return
        }
    }

    @Test func inLowDataModeTheStairsAreAskedForByThemselves() async {
        let w = World(), first = w.engine()
        await first.isInFront(true)
        await Self.until(first, w) { first.stand == .ready }
        w.state.withLock { ($0.isSparing, $0.needsWays) = (true, true) }
        let e = w.engine()
        await e.isInFront(true)
        await Self.until(e, w) { e.stand == .ready }
        _ = await e.ask("CachedPlan", Data(), alone: true)
        await Self.until(e, w) { w.now.got.count == 2 }
        while await !e.isAtRest { await Task.yield() }
        #expect(e.ways == .waysHeldBack)
        await e.loadWays()
        #expect(e.ways == .waysComing)
        _ = await e.ask("CachedPlan", Data(), alone: true)
        await Self.until(e, w) { e.ways == nil }
    }

    @Test func whereTheStairsAreCannotBeKept() async throws {
        let w = World(), e = w.engine()
        await e.isInFront(true)
        await Self.until(e, w) { e.stand == .ready }
        // (a file where their folder should be)
        try Data().write(to: w.folder.appending(path: "00000000000000aa/footpaths"))
        w.state.withLock { $0.needsWays = true }
        _ = await e.ask("CachedPlan", Data(), alone: true)
        await Self.until(e, w) { w.now.got == [EngineFile.notKept, EngineFile.notKept] }
        while await !e.isAtRest { await Task.yield() }
        #expect(e.ways == .waysFailed && e.stand == .ready)
    }

    @Test func onceThereIsRoomAgainItIsOpened() async {
        let w = World(), e = w.engine()
        w.state.withLock { $0.hasStorage = false }
        await e.isInFront(true)
        await Self.until(e, w) { e.stand == .noStorage }
        await e.isInFront(false)
        await e.isInFront(true)
        await Self.until(e, w) { e.stand == .noStorage }
        #expect(w.now.sessions == 1)
        // away for longer: it has closed for that before the app is back
        await e.isInFront(false)
        await Self.until(e, w) { e.stand == .away }
        while await !e.isAtRest { await Task.yield() }
        w.state.withLock { $0.hasStorage = true }
        await e.isInFront(true)
        await Self.until(e, w) { e.stand == .ready }
        #expect(w.now.sessions == 2)
    }

    @Test func aNewTryIsANewStart() async throws {
        let w = World(), e = w.engine()
        w.state.withLock { $0.isOff = true }
        await e.isInFront(true)
        await Self.until(e, w) { e.stand == .offline }
        w.state.withLock { $0.isOff = false }
        await e.startAgain()
        await Self.until(e, w) { e.stand == .ready }
        #expect(w.now.sessions == 2)
        await e.startAgain()
        #expect(w.now.sessions == 2, "it is open")
    }
}
