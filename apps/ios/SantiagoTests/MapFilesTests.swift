// LOGIC_TEST
import Foundation
import Testing
@testable import Santiago

/// The map's files on the disk, with a network and a clock of the test's own. (What is kept, and what a place is worth: engine/rust/crates/rules/src/map_files.rs)
nonisolated struct MapFilesTests {
    private static let tiles = "https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0"
    private let bern = URL(string: "\(tiles)/14/8530/5765.pbf")!, zurich = URL(string: "\(tiles)/14/8580/5737.pbf")!
    private let font = URL(string: "https://vectortiles.geo.admin.ch/fonts/Frutiger%20Neue%20Bold/0-255.pbf")!

    /// What answers in place of the services.
    private final class Net: @unchecked Sendable {
        private let lock = NSLock()
        private var status = 200, isOnline = true, isHeld = false, time = Date(timeIntervalSince1970: 1_800_000_000)
        private var all: [(url: URL, since: Date?)] = []
        var asked: [(url: URL, since: Date?)] { lock.withLock { all } }
        var now: Date { lock.withLock { time } }
        func set(status: Int? = nil, isOnline: Bool? = nil, isHeld: Bool? = nil, daysOn: Double = 0) {
            lock.withLock {
                self.status = status ?? self.status
                self.isOnline = isOnline ?? self.isOnline
                self.isHeld = isHeld ?? self.isHeld
                time += daysOn * 86400
            }
        }
        @concurrent func answer(_ url: URL, _ since: Date?) async throws -> (Data, Int) {
            let n = lock.withLock { all.append((url, since)); return all.count }
            while lock.withLock({ isHeld }) {
                try Task.checkCancellation()
                await Task.yield()
            }
            let (status, isOnline) = lock.withLock { (self.status, self.isOnline) }
            guard isOnline else { throw URLError(.notConnectedToInternet) }
            return (status == 200 ? Data("tile \(n)".utf8) : Data(), status)
        }
    }

    private let net = Net()
    private let root = FileManager.default.temporaryDirectory.appending(path: "map-files-\(UUID().uuidString)")
    init() throws {
        try RulesDoor.open()
    }

    private func open() -> MapFiles {
        MapFiles(root: root, now: { [net] in net.now }, web: { [net] in try await net.answer($0, $1) })
    }
    private func text(_ files: MapFiles, _ url: URL) async -> String? {
        guard let (data, status) = try? await files.file(url), status == 200 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
    private func shelf(_ name: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: name).path)) ?? []).sorted()
    }
    private func until(_ check: () -> Bool) async throws {
        for _ in 0 ..< 2500 where !check() { try await Task.sleep(for: .milliseconds(2)) }
        try #require(check(), "in time")
    }
    private func clean() {
        try? FileManager.default.removeItem(at: root)
    }

    @Test func whatWasSeenIsThereWithoutANetworkAlsoAfterARestart() async {
        defer { clean() }
        let files = open()
        #expect(await text(files, bern) == "tile 1")
        #expect(await text(files, bern) == "tile 1")
        #expect(net.asked.count == 1, "loaded once")
        net.set(isOnline: false, daysOn: 90)
        #expect(await text(open(), bern) == "tile 1")
        await #expect(throws: URLError.self) { try await files.file(zurich) }
    }

    @Test func whoAsksForTheSameAtOnceWaitsForOneLoad() async throws {
        defer { clean() }
        let files = open()
        net.set(isHeld: true)
        let all = (0 ..< 4).map { _ in Task { await text(files, bern) } }
        let givenUp = Task { try await files.file(bern) }
        try await until { net.asked.count == 1 }
        givenUp.cancel()
        try await Task.sleep(for: .milliseconds(20))
        net.set(isHeld: false)
        for t in all { #expect(await t.value == "tile 1") }
        #expect(net.asked.count == 1)
    }

    @Test func whatNobodyWaitsForAnyMoreIsGivenUp() async throws {
        defer { clean() }
        let files = open()
        net.set(isHeld: true)
        let only = Task { try await files.file(bern) }
        try await until { net.asked.count == 1 }
        only.cancel()
        await #expect(throws: CancellationError.self) { try await only.value }
        net.set(isHeld: false)
        #expect(await text(files, bern) == "tile 2", "and is asked for anew")
    }

    @Test func whatTellsOfThePositionGoesWithIt() async {
        defer { clean() }
        let files = open()
        files.located()
        #expect(await text(files, bern) == "tile 1")
        #expect(await text(files, font) == "tile 2")
        #expect(shelf("located").count == 1)
        files.forget()
        #expect(shelf("located").isEmpty)
        let gone = files.gone
        #expect(gone.count == 2, "this one, and the sign of the first start")
        files.sweep()
        #expect(gone.allSatisfy { shelf($0).isEmpty } && files.gone == gone, "the sign stays for MapLibre's")
        files.cleared(gone)
        #expect(files.gone.isEmpty)
        #expect(await text(files, zurich) == "tile 3")
        files.forget()
        #expect(files.gone.isEmpty && shelf("seen").count == 1, "nothing tells of a position: nothing goes")
        net.set(isOnline: false)
        #expect(await text(files, zurich) == "tile 3")
        #expect(await text(files, font) == "tile 2")
        #expect(await text(files, bern) == nil)
    }

    /// The world in 3D keeps the same tiles decoded, in a folder of its own.
    @Test func whatOthersMadeOfTheFilesGoesWithThePositionAlone() async throws {
        defer { clean() }
        let other = root.appending(path: "../World-\(UUID().uuidString)").standardizedFileURL
        defer { try? FileManager.default.removeItem(at: other) }
        let files = MapFiles(
            root: root,
            others: [other],
            now: { [net] in net.now },
            web: { [net] in try await net.answer($0, $1) }
        )
        func make() throws {
            try FileManager.default.createDirectory(
                at: other.appending(path: "base-1"),
                withIntermediateDirectories: true
            )
            try Data("a tile".utf8).write(to: other.appending(path: "base-1/14-8530-5765"))
        }
        func isThere() -> Bool {
            FileManager.default.fileExists(atPath: other.path)
        }
        try make()
        files.forget()
        #expect(!isThere(), "it is from before there were shelves")
        files.sweep()
        #expect(files.gone.allSatisfy { shelf($0).isEmpty })
        files.cleared(files.gone)
        try make()
        files.forget()
        #expect(isThere(), "nothing tells of a position")
        files.located()
        files.forget()
        #expect(!isThere())
    }

    @Test func whatIsOnItsWayWhenItIsForgottenIsShownButNotKept() async throws {
        defer { clean() }
        let files = open()
        net.set(isHeld: true)
        let load = Task { await text(files, bern) }
        let ahead = Task { await files.keep([wanted(zurich)], on: .place) }
        try await until { net.asked.count == 2 }
        files.forget()
        net.set(isHeld: false)
        #expect(await load.value?.hasPrefix("tile") == true)
        _ = await ahead.value
        #expect(shelf("located").isEmpty && shelf("place").isEmpty && shelf("seen").isEmpty)
    }

    private func wanted(_ url: URL) -> MapFilesWire.Wanted {
        .init(
            address: url.absoluteString,
            name: MapFilesWire.file(.init(address: url.absoluteString, located: true))!.name
        )
    }

    /// The map reads the very files that were loaded ahead.
    @Test func theMapRoundThemIsThereWhereItWasNeverSeen() async throws {
        defer { clean() }
        let files = open()
        files.located()
        let round = try #require(MapFilesWire.place(.init(at: .init(lat: 46.9488, lon: 7.4391), now: 0))?.start.first?
            .files)
        #expect(await files.keep(round, on: .place) == .done)
        #expect(net.asked.count == round.count && shelf("place").count == round.count)
        #expect(await files.keep(round, on: .place) == .done && net.asked.count == round.count, "it is all there")
        net.set(isOnline: false)
        for w in round { #expect(try await files.file(#require(URL(string: w.address))).1 == 200) }
        files.forget()
        #expect(shelf("place").isEmpty)
    }

    @Test func aJourneyStaysWhenThePositionIsForgottenAndGivesWayToTheNext() async {
        defer { clean() }
        let files = open()
        files.located()
        #expect(await text(files, bern) == "tile 1")
        #expect(await files.keep([wanted(bern)], on: .journey) == .done && net.asked.count == 1, "it was there already")
        files.forget()
        #expect(await text(files, bern) == "tile 1")
        files.located()
        #expect(await files.keep([wanted(zurich)], on: .journey) == .done)
        #expect(shelf("journey") == [wanted(zurich).name] && shelf("located") == [wanted(bern).name])
        net.set(isOnline: false)
        #expect(await files.keep([wanted(font)], on: .journey) == .failed, "without a network the last one stays")
        #expect(shelf("journey") == [wanted(zurich).name])
    }

    @Test func anOldFileIsTheAnswerAtOnceAndIsAskedForAgainOnce() async throws {
        defer { clean() }
        #expect(await text(open(), bern) == "tile 1")
        let loaded = net.now
        net.set(status: 304, daysOn: 8)
        let files = open()
        #expect(await text(files, bern) == "tile 1")
        try await until { net.asked.count == 2 }
        #expect(net.asked[0].since == nil && net.asked[1].since == loaded)
        #expect(await text(files, bern) == "tile 1")
        try await Task.sleep(for: .milliseconds(50))
        #expect(await text(open(), bern) == "tile 1")
        #expect(net.asked.count == 2, "it is as good as new")
    }

    @Test func aTileThatDoesNotExistIsRememberedAndAFailureIsNot() async throws {
        defer { clean() }
        let files = open()
        net.set(status: 404)
        #expect(try await files.file(bern).1 == 204)
        net.set(status: 503)
        #expect(try await files.file(zurich).1 == 503)
        net.set(isOnline: false)
        #expect(try await files.file(bern).1 == 204, "the tile beside it need not wait")
        await #expect(throws: URLError.self) { try await files.file(zurich) }
    }

    @Test func whatIsNotTheMapsPassesThrough() async throws {
        defer { clean() }
        let files = open(), other = try #require(URL(string: "https://example.com/14/8530/5765.pbf"))
        #expect(await text(files, other) == "tile 1")
        #expect(await text(files, other) == "tile 2")
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }
}
