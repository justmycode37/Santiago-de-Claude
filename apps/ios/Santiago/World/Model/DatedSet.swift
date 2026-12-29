import Foundation
import os

/// Tiles of swisstopo in a folder with the day they were made on. One day there is a new folder, and at some time the old one is gone: then the service answers 403 to every
/// tile, the same as for "there is no such tile".
///
/// The app starts with the folder it knew last and asks in the background where the tiles are now. The answer is for the next start, so that nothing changes under one's eyes;
/// but if the old folder is gone, for now.
nonisolated final class DatedSet: Sendable {
    struct Place: Codable, Equatable, Sendable {
        /// The folder's name, 20250101.
        var day: Int
        /// What the service wants to have with each address, if it does.
        var version = ""
    }

    private struct State { var now: Place, next: Date }
    private struct Kept: Codable { var place: Place, asked: Date }

    /// What names the folder, without a day itself.
    private let list: URL
    private let read: @Sendable (Data) -> Place?, file: @Sendable (Place) -> URL?
    private let key: String, patience: Double, defaults: @Sendable () -> UserDefaults
    private let state: OSAllocatedUnfairLock<State>
    /// Where the app started: what is on the disk is of that day.
    let start: Place

    /// - Parameters:
    ///   - built: as it was when the app was built, good until the service says otherwise
    ///   - patience: seconds until the list is asked for again while the folder is still there
    ///   - read: the place a list names
    ///   - file: a small file that is always in the folder
    init(
        _ name: String,
        built: Place,
        list: URL,
        patience: Double,
        defaults: @escaping @Sendable () -> UserDefaults = { .standard },
        read: @escaping @Sendable (Data) -> Place?,
        file: @escaping @Sendable (Place) -> URL?
    ) {
        (self.list, self.read, self.file, self.patience, self.defaults, key) = (
            list,
            read,
            file,
            patience,
            defaults,
            "santiago.world.\(name)"
        )
        let kept = defaults().data(forKey: key).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) }?.place
        // (an app that is newer than what was kept knows better; and what was kept has to be such as a list can name)
        start = kept.flatMap { p in
            p.day >= built.day && p.day <= 99_999_999 && p.version.isEmpty == built.version.isEmpty && p.version
                .allSatisfy { $0.isNumber || $0 == "." } ? p : nil
        } ?? built
        state = OSAllocatedUnfairLock(initialState: State(now: start, next: .distantPast))
    }

    var now: Place { state.withLock { $0.now } }
    /// While this one is to be had, 403 means that there is no such tile.
    var proof: URL? { file(now) }

    /// Dataset list ceiling (`trees/tileset.json` is ~1.55 MB; 8 MB leaves >5x headroom while blocking memory exhaustion).
    static let maxBytes = 8_000_000

    /// Asks where the tiles are now, at most every 20 seconds.
    @concurrent func ask(_ fetch: TileFeed.Fetch) async {
        let now: Place? = state.withLock { s in
            guard s.next < Date() else { return nil }
            s.next = Date().addingTimeInterval(20)
            return s.now
        }
        guard let now, let file = file(now),
              let answer = try? await TileFeed.$fetchLimit
                  .withValue(Self.maxBytes, operation: { try await fetch(file) }) else { return }
        let isGone = answer.1 != 200 || answer.0.count > Self.maxBytes,
            asked = defaults().data(forKey: key).flatMap { try? JSONDecoder().decode(
                Kept.self,
                from: $0
            ) }?.asked ?? .distantPast
        guard isGone || abs(asked.timeIntervalSinceNow) > patience else { return }
        guard let (data, status) = try? await TileFeed.$fetchLimit.withValue(
                  Self.maxBytes,
                  operation: { try await fetch(list) }
              ),
              status == 200, data.count <= Self.maxBytes, let new = read(data) else { return }
        // (a new folder is only believed when it is there)
        if new != now {
            guard let file = self.file(new),
                  let answer = try? await TileFeed.$fetchLimit.withValue(
                      Self.maxBytes,
                      operation: { try await fetch(file) }
                  ),
                  answer.1 == 200, answer.0.count <= Self.maxBytes else { return }
        }
        if let data = try? JSONEncoder().encode(Kept(place: new, asked: Date())) { defaults().set(data, forKey: key) }
        if isGone { state.withLock { $0.now = new } }
    }

    /// The folder does not answer any more: finds out where the tiles are now.
    func lost(_ fetch: @escaping TileFeed.Fetch) {
        Task.detached(priority: .utility) { await self.ask(fetch) }
    }

    /// The day an address begins with: "20250101/…".
    static func day(_ path: Substring) -> Int? {
        let d = path.prefix { $0 != "/" }
        return d.count == 8 && d.allSatisfy(\.isNumber) ? Int(d) : nil
    }

    /// Asks for all of them, for the next start.
    static func askAll(_ fetch: TileFeed.Fetch) async {
        await land.ask(fetch)
        await trees.ask(fetch)
    }

    // MARK: The two there are

    private static let host = "https://3d.geo.admin.ch/"

    /// swissALTI3D. Its list is `layer.json`, a third of a kilobyte, which each folder has too.
    static let land = land()
    static func land(_ defaults: @escaping @Sendable () -> UserDefaults = { .standard }) -> DatedSet {
        let root = host + "ch.swisstopo.terrain.3d/v1/"
        return DatedSet(
            "land",
            built: Place(day: 2025_01_01, version: "1.43646.0"),
            list: URL(string: root + "layer.json")!,
            patience: 86400,
            defaults: defaults
        ) { data in
            struct List: Decodable { var tiles: [String], version: String }
            guard let l = try? JSONDecoder().decode(List.self, from: data), let path = l.tiles.first,
                  let day = DatedSet.day(path[...]),
                  // (another kind of address would have to be learnt first)
                  path.hasSuffix("/{z}/{x}/{y}.terrain?v={version}"), !l.version.isEmpty,
                  l.version.allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
            return Place(day: day, version: l.version)
        } file: { URL(string: "\(root)\($0.day)/layer.json") }
    }

    /// The trees. Their list is 300 KB, so it is asked for once a month, or when the folder is gone; the file that is always there is one small tile.
    static let trees = trees()
    static func trees(_ defaults: @escaping @Sendable () -> UserDefaults = { .standard }) -> DatedSet {
        let root = host + "ch.swisstopo.vegetation.3d/v1/"
        return DatedSet(
            "trees",
            built: Place(day: 2025_07_28),
            list: URL(string: root + "tileset.json")!,
            patience: 30 * 86400,
            defaults: defaults
        ) { data in
            // (the first address in it that begins with a day; all of it is a megabyte and a half of JSON)
            let mark = Data(#""uri":""#.utf8)
            var from = data.startIndex
            while let at = data.range(of: mark, in: from ..< data.endIndex) {
                if let day = DatedSet.day(String(
                    decoding: data[at.upperBound ..< min(data.endIndex, at.upperBound + 9)],
                    as: UTF8.self
                )[...]) { return Place(day: day) }
                from = at.upperBound
            }
            return nil
        } file: { URL(string: "\(root)\($0.day)/10/220/816.i3dm") }
    }
}
