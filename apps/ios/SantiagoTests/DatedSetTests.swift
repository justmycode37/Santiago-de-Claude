// LOGIC_TEST
import CoreLocation
import Foundation
import os
import Testing
@testable import Santiago

/// Where swisstopo's tiles are: a new day, a service that says no in passing, no connection.
@MainActor struct DatedSetTests {
    /// A service that has the folders of some days and says 403 to all else.
    nonisolated final class Service: Sendable {
        struct State { var days: Set<Int>, names: Int, isBlocked = false, isOffline = false, asked: [String] = [] }
        let state: OSAllocatedUnfairLock<State>
        init(days: Set<Int>, names: Int) {
            state = OSAllocatedUnfairLock(initialState: State(days: days, names: names))
        }
        var fetch: TileFeed.Fetch {
            { [state] url in
                try state.withLock { s in
                    if s.isOffline { throw URLError(.notConnectedToInternet) }
                    s.asked.append(url.path)
                    if s.isBlocked { return (Data(), 403) }
                    let parts = url.pathComponents,
                        folder = parts.lazy.compactMap { $0.count == 8 ? Int($0) : nil }.first
                    // (tiles of level 14 do not exist, whatever the folder)
                    if let folder {
                        return s.days.contains(folder) && !parts.contains("14") ? (Data("tile".utf8), 200) : (
                            Data(),
                            403
                        )
                    }
                    if parts.last == "layer.json" { return (
                        Data(#"{"tiles":["\#(s.names)/{z}/{x}/{y}.terrain?v={version}"],"version":"2.5.0"}"#.utf8),
                        200
                    ) }
                    if parts.last == "tileset.json" { return (
                        Data(#"{"root":{"content":{"uri":"top.json"},"children":[{"content":{"uri":"\#(s.names)/tileset6.json"}}]}}"#
                            .utf8),
                        200
                    ) }
                    if parts.last == "tiles.json" { return (Data("{}".utf8), 200) }
                    return (Data(), 403)
                }
            }
        }
    }
    static func defaults() -> @Sendable () -> UserDefaults {
        let name = "dated-\(UUID().uuidString)"
        UserDefaults(suiteName: name)!.removePersistentDomain(forName: name)
        return { UserDefaults(suiteName: name)! }
    }

    /// A new folder beside the old one: nothing changes now, and the next start has it.
    @Test func aNewDayIsForTheNextStart() async {
        for make in [DatedSet.land, DatedSet.trees] as [(@escaping @Sendable () -> UserDefaults) -> DatedSet] {
            let d = Self.defaults(), set = make(d), old = set.now
            let service = Service(days: [old.day, 2027_01_01], names: 2027_01_01)
            await set.ask(service.fetch)
            #expect(set.now == old && set.start == old)
            let next = make(d)
            #expect(next.start.day == 2027_01_01 && next.now == next.start)
            // (it was asked for just now: only the small file is looked at)
            let before = service.state.withLock { $0.asked.count }
            await next.ask(service.fetch)
            #expect(service.state.withLock { $0.asked.count } == before + 1)
        }
    }

    /// What was kept counts only if a list could have named it: a day of eight digits, and a version where there is one. Else the app starts where it was built.
    @Test func onlyAPlaceThatCanBeIsTakenUp() throws {
        for (name, make, version) in [("land", DatedSet.land, "2.5.0"), ("trees", DatedSet.trees, "")] as [(
            String,
            (@escaping @Sendable () -> UserDefaults) -> DatedSet,
            String
        )] {
            func start(_ day: Int, _ version: String) -> DatedSet.Place {
                let d = Self.defaults()
                d().set(
                    Data(#"{"place":{"day":\#(day),"version":"\#(version)"},"asked":0}"#.utf8),
                    forKey: "santiago.world.\(name)"
                )
                return make(d).start
            }
            let built = make(Self.defaults()).start
            #expect(start(2027_01_01, version) == DatedSet.Place(day: 2027_01_01, version: version) && start(
                built.day,
                version
            ).version == version && start(9999_12_31, version).day == 9999_12_31)
            for day in [.max, .min, 100_000_000, built.day - 1, 0, -1] { #expect(
                start(day, version) == built,
                "\(name) \(day)"
            ) }
            for other in ["2.5.0&x=/../", "a", " ", version.isEmpty ? "2.5.0" : ""] { #expect(
                start(2027_01_01, other) == built,
                "\(name) \(other)"
            ) }
        }
        // (the numbers made of the day have room)
        #expect(LandSource(dated: .land(Self.defaults())).version > 0 && TreeSource(dated: .trees(Self.defaults()))
            .version > 0)
    }

    /// The old folder is gone: the new one counts at once, and the version with it. The tiles on the disk stay those of the start.
    @Test func anOldDayThatIsGoneIsLeftAtOnce() async throws {
        let set = DatedSet.land(Self.defaults()), service = Service(days: [2027_01_01], names: 2027_01_01),
            source = LandSource(dated: set), version = source.version
        await set.ask(service.fetch)
        #expect(set.now == DatedSet.Place(day: 2027_01_01, version: "2.5.0") && source.version == version)
        let url = try #require(source.url(LandGrid.key(12, .init(latitude: 46.9, longitude: 7.4))))
        #expect(url.absoluteString.contains("/v1/20270101/12/") && url.absoluteString
            .hasSuffix(".terrain?v=2.5.0") && source.proof(TileKey(
                12,
                0,
                0
            ))?.absoluteString.contains("/20270101/layer.json") == true)
    }

    /// Refused in passing, without a connection, or sent to a folder that is not there: it stays where it is.
    @Test func whatIsNotCertainChangesNothing() async {
        for change in 0 ..< 3 {
            let d = Self.defaults(), set = DatedSet.land(d), old = set.now, service = Service(
                days: change == 2 ? [] : [old.day],
                names: 2027_01_01
            )
            service.state
                .withLock { if change == 0 { $0.isBlocked = true } else if change == 1 { $0.isOffline = true } }
            await set.ask(service.fetch)
            #expect(set.now == old && DatedSet.land(d).start == old)
        }
    }

    /// The whole way of a tile through the feed: 403 is only "nothing there" while the service has the file that is always there; else the tile fails, is not kept as nothing, and comes later.
    @Test func aPassingNoIsNotKept() async throws {
        let place = CLLocationCoordinate2D(latitude: 46.9, longitude: 7.4), old = 2025_01_01
        for name in ["land", "map", "trees"] {
            let service = Service(days: [old, 2025_07_28], names: old)
            let source: any TileSource = switch name {
            case "land": LandSource(dated: .land(Self.defaults()), web: service.fetch)
            case "map": VectorSource(name: "base")
            default: TreeSource(dated: .trees(Self.defaults()), web: service.fetch)
            }
            let folder = FileManager.default.temporaryDirectory.appending(path: "dated-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let feed = TileFeed(folder: folder, fetch: service.fetch),
                key = name == "trees" ? TileKey(14, 14, 14) : LandGrid.key(
                    14,
                    place
                )
            service.state.withLock { $0.isBlocked = true }
            var got: [TileBlob?] = []
            let n = feed.add(source) { got.append($1) }
            feed.want(n, [.init(key: key, rank: 0)])
            for _ in 0 ..< 400 where feed.counts.failed == 0 { try await Task.sleep(for: .milliseconds(5)) }
            feed.deliver()
            #expect(feed.counts.failed == 1 && feed.counts.empty == 0 && got.isEmpty, "\(name)")
            let kept = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
                .flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] } ?? []
            #expect(kept.isEmpty, "\(name)")
        }
    }

    /// A tile is refused as the whole folder is gone: the next one comes from the new folder.
    @Test func aRefusedTileFindsTheNewDay() async throws {
        let set = DatedSet.land(Self.defaults()), service = Service(days: [2027_01_01], names: 2027_01_01),
            source = LandSource(
                dated: set,
                web: service.fetch
            )
        source.refused(TileKey(12, 0, 0))
        for _ in 0 ..< 400 where set.now.day != 2027_01_01 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(set.now.day == 2027_01_01)
    }
}
