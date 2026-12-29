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
    private static let release = file(200, #"{"format":2,"release":"00000000000000aa"}"#)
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
        #expect(closed { $0.asks(Self.base); $0.got(Self.base, Self.file(0)) } == .offline)
        #expect(closed { $0.asks(Self.base); $0.got(Self.base, Self.file(0, heldBack: true)) } == .heldBack)
        #expect(closed { $0.room(memory: true, storage: false) } == .noStorage)
        #expect(closed { $0.room(memory: false, storage: true) } == .closed)
        #expect(closed { $0.drops(Self.base) } == .nothingThere)
        #expect(closed { $0.rests() } == .closed)
        var often = EngineWatch()
        often.front(true, leftAlone: true)
        often.now(.closed)
        #expect(often.stand == .leftAlone)
    }

    /// Each says something of its own, and has a button only where one can do something.
    @Test func whatIsSaidOfThem() {
        let causes: [EngineStand] = [.offline, .heldBack, .noStorage, .closed, .leftAlone, .outdated, .unfit]
        #expect(Set(causes.compactMap(\.text)).count == causes.count)
        #expect(causes.allSatisfy { $0.stillWorks != nil })
        #expect(EngineStand.heldBack.button == "Load 14 MB")
        #expect(EngineStand.outdated.button == nil && EngineStand.unfit.button == nil)
        #expect(EngineStand.loading(0.42).text == "Loading the timetable: 42%")
        #expect(EngineStand.ready.text == nil)
        #expect([EngineStand.opening, .loading(nil), .ready, .away, .offline].allSatisfy(\.mayCome))
        #expect(![EngineStand.heldBack, .noStorage, .closed, .leftAlone, .outdated, .unfit].contains(where: \.mayCome))
    }

    // MARK: Waiting

    /// Asks for the release, then for the timetable, and is open. The answers come from the test.
    private nonisolated final class Session: EngineSession {
        private var says: [EngineTask] = [], asked: [UInt64: String] = [:], ids: UInt64 = 0
        private let world: World
        init(_ world: World) {
            self.world = world
            world.state.withLock { $0.sessions += 1 }
        }
        private func get(_ path: String) {
            ids += 1
            asked[ids] = path
            says.append(.get(ids, path: path, etag: "", pauseS: 20))
        }
        func front(_ on: Bool, _ now: Int64) {
            if on { get(EngineWatch.release) } else { says.append(.state(.closed)) }
        }
        func again(online: Bool, _ now: Int64) {
            world.state.withLock { $0.agains += 1 }
            get(EngineWatch.release)
        }
        func memoryIsShort(_ now: Int64) {}
        func ask(_ id: UInt64, _ method: String, _ request: Data, alone: Bool, _ now: Int64) {
            says.append(.said(
                id,
                world.state
                    .withLock { $0.answers.isEmpty ? .done(Data("plan".utf8), isLive: true) : $0.answers.removeFirst() }
            ))
        }
        func prepare(_ request: Data, wakes: Bool, _ now: Int64) {}
        func cancel(_ id: UInt64, _ now: Int64) {}
        func room(memory: Bool, storage: Bool) {}
        func got(_ id: UInt64, _ file: EngineFile, _ now: Int64) {
            guard let path = asked.removeValue(forKey: id) else { return }
            if file.code != 200 { says.append(.state(.closed)) }
            else if path == EngineWatch.release { get(EngineStandTests.base) }
            else { says.append(.state(.open)) }
        }
        func next(_ now: Int64) -> EngineTask {
            says.isEmpty ? .wait(till: -1) : says.removeFirst()
        }
    }
    private nonisolated final class World: Sendable {
        struct State {
            var sessions = 0, agains = 0, isOff = false, isSparing = false, holds = false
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
                get: { r, _ in
                    let path = String(r.url!.path().dropFirst())
                    self.state.withLock { $0.loaded.append(path) }
                    while self.now.holds, EngineWatch.isBase(path) { try await Task.sleep(for: .milliseconds(5)) }
                    if self.now.isOff { throw URLError(.notConnectedToInternet) }
                    if self.now.isSparing, !r.allowsConstrainedNetworkAccess { throw URLError(.dataNotAllowed) }
                    return (
                        path == EngineWatch.release ? EngineStandTests.release.data : Data("base".utf8),
                        HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!
                    )
                }
            ))
        }
    }
    private static func until(_ what: () -> Bool) async {
        for _ in 0 ..< 2000 where !what() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(what())
    }

    @Test func aPlanAskedMeanwhileWaitsAndIsAnswered() async throws {
        let w = World(), e = w.engine(), sides = EngineSides(e)
        w.state.withLock { $0.holds = true }
        await e.isInFront(true)
        let plan = Task { try await sides.cached("CachedPlan", Data(), liveOnly: false, within: 60) { $0 } }
        await Self.until { e.stand == .loading(nil) }
        w.state.withLock { $0.holds = false }
        #expect(try await plan.value == Data("plan".utf8))
        #expect(w.now.loaded == [EngineWatch.release, Self.base])
    }

    @Test func whoIsNotAnsweredHearsWhyAndWhetherToAskAgain() async throws {
        let w = World(), e = w.engine(), sides = EngineSides(e)
        w.state.withLock { $0.isOff = true }
        await e.isInFront(true)
        await Self.until { e.stand == .offline }
        let gone = await #expect(throws: KanteError.self) {
            try await sides.cached("CachedWalk", Data(), liveOnly: false, within: 0.2) { $0 }
        }
        #expect(gone?.reason == .notYet && gone?.stand == .offline && gone?.canRetry == true)
        #expect(w.now.agains == 1, "asked for once more, not round and round")
        // The network is back.
        w.state.withLock { $0.isOff = false }
        await e.again(atOnce: true)
        await Self.until { e.stand == .ready }
        // Open, but a file it needs is still on its way (code 1), and what cannot be had at all (code 0).
        w.state.withLock { $0.answers = [.notYet, .none] }
        let later = await #expect(throws: KanteError.self) {
            try await sides.cached("CachedPlan", Data(), liveOnly: false, within: 1) { $0 }
        }
        #expect(later?.reason == .notYet && later?.stand == .loading(nil))
        let never = await #expect(throws: KanteError.self) {
            try await sides.cached("CachedPlan", Data(), liveOnly: false, within: 1) { $0 }
        }
        #expect(never?.reason == .private)
    }

    @Test func aNewTryIsANewStart() async throws {
        let w = World(), e = w.engine()
        w.state.withLock { $0.isOff = true }
        await e.isInFront(true)
        await Self.until { e.stand == .offline }
        w.state.withLock { $0.isOff = false }
        await e.startAgain()
        await Self.until { e.stand == .ready }
        #expect(w.now.sessions == 2)
        await e.startAgain()
        #expect(w.now.sessions == 2, "it is open")
    }
}
