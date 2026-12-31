// LOGIC_TEST
import Foundation
@testable import Santiago
import Testing

/// What happens by itself after one fix, or one way of the journey they follow. Nobody asks a second time in these tests.
struct MapAheadTests {
    /// The network and the clock: a wait is over when `pass` says so.
    private nonisolated final class World: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [String] = [], waits: [(Double, CheckedContinuation<Void, Never>)] = []
        private var status = 200, isOnline = true, isDear = false, broken = ""
        var all: [String] { lock.withLock { asked } }
        var waiting: [Double] { lock.withLock { waits.map(\.0) } }
        var saves: Bool { lock.withLock { isDear } }
        func set(isOnline: Bool = true, isDear: Bool = false, broken: String = "") {
            lock.withLock { (self.isOnline, self.isDear, self.broken) = (isOnline, isDear, broken) }
        }
        func pass() {
            for w in lock.withLock({ defer { waits = [] }; return waits }) { w.1.resume() }
        }
        @Sendable func wait(_ seconds: Double) async {
            await withCheckedContinuation { c in lock.withLock { waits.append((seconds, c)) } }
        }
        @concurrent func answer(_ url: URL) async throws -> (Data, Int) {
            try lock.withLock {
                guard isOnline else { throw URLError(.notConnectedToInternet) }
                asked.append(url.absoluteString)
                return url.absoluteString == broken ? (Data(), 503) : (
                    Data("tile".utf8),
                    200
                )
            }
        }
    }

    private let world = World(), ahead: MapAhead, files: MapFiles
    private let root = FileManager.default.temporaryDirectory.appending(path: "map-ahead-\(UUID().uuidString)")
    private let bern = MapFilesWire.Point(lat: 46.9488, lon: 7.4391), thun = MapFilesWire.Point(
        lat: 46.7548,
        lon: 7.6296
    )
    init() throws {
        try RulesDoor.open()
        files = MapFiles(root: root) { [world] url, _ in try await world.answer(url) }
        ahead = MapAhead(files: files, isDear: { [world] in world.saves }, wait: world.wait)
    }

    private func shelf(_ name: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: name).path)) ?? []).sorted()
    }
    private func until(_ check: () -> Bool) async throws {
        for _ in 0 ..< 2500 where !check() { try? await Task.sleep(for: .milliseconds(2)) }
        try #require(check(), "in time")
    }
    private func clean() {
        try? FileManager.default.removeItem(at: root)
    }

    @Test func aJourneyBegunWithoutANetworkIsLoadedOnceThereIsOne() async throws {
        defer { clean() }
        world.set(isOnline: false, isDear: true)
        ahead.journey(stops: [bern])
        try await until { world.waiting == [2] }
        world.pass()
        try await until { world.waiting == [300] }
        #expect(world.all.isEmpty)
        world.set()
        ahead.online()
        try await until { world.waiting.last == 2 }
        world.pass()
        try await until { !shelf("journey").isEmpty && shelf("journey").count == world.all.count }
        #expect(Set(world.all).count == world.all.count)
    }

    @Test func oneTileThatFailsIsTriedAgainAndTheOthersDoNotWaitForIt() async throws {
        defer { clean() }
        let all = try #require(MapFilesWire.journey(.init(rides: [], stops: [bern], walks: []))?.start.first?.files)
        world.set(broken: all[3].address)
        ahead.journey(stops: [bern])
        try await until { world.waiting == [2] }
        world.pass()
        try await until { world.waiting == [30] }
        #expect(shelf("journey").count == all.count - 1)
        world.set()
        world.pass()
        try await until { shelf("journey").count == all.count }
        #expect(world.all.count == all.count + 1, "the one alone is asked for again")
    }

    @Test func anotherWayOfTheSameJourneyIsLoadedAndTheLastOneGivenUp() async throws {
        defer { clean() }
        ahead.journey(walks: [[bern, bern]])
        try await until { world.waiting == [2] }
        ahead.journey(walks: [[bern, thun]])
        try await until { world.waiting == [2, 2] }
        world.pass()
        let wanted = MapFilesWire.journey(.init(rides: [], stops: [], walks: [[bern, thun]]))?.start.first?.files
        try await until { shelf("journey") == wanted?.map(\.name).sorted() }
        let asked = world.all.count
        ahead.journey(walks: [[bern, thun]])
        #expect(world.waiting.isEmpty && world.all.count == asked)
    }

    @Test func aPlaceThatIsForgottenIsNotTriedAgain() async throws {
        defer { clean() }
        files.located()
        world.set(isOnline: false)
        ahead.place(bern, speed: 1, now: 0)
        try await until { world.waiting == [8] }
        world.pass()
        try await until { world.waiting == [30] }
        ahead.forgetPlace()
        world.set()
        ahead.online()
        world.pass()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(world.all.isEmpty && world.waiting.isEmpty && shelf("place").isEmpty)
    }
}
