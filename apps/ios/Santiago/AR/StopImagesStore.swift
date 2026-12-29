import CoreLocation
import Foundation

/// The reference photos' fingerprints and the lines of each edge for the stops around, from the web app's `stop-images/`: the index once, then
/// the packs of the tiles nearby, kept on disk by the system's URL cache.
final class StopImagesStore {
    private var index: StopImagesIndex?
    private var tiles: [String: StopImagesTile] = [:]
    private var used: [String: Double] = [:]
    private var busy = false
    private var failedAt = -Double.infinity
    private var packsFailed: [String: Double] = [:]

    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.requestCachePolicy = .useProtocolCachePolicy
        c.urlCache = URLCache(
            memoryCapacity: 2 << 20,
            diskCapacity: 40 << 20,
            directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appending(path: "stop-images")
        )
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }()

    func photos(_ uic: Int) -> [StopPhoto]? {
        tiles.values.lazy.compactMap { $0.photos[uic] }.first
    }
    func lines(_ uic: Int) -> [StopLines]? {
        tiles.values.lazy.compactMap { $0.lines[uic] }.first
    }

    /// Loads what is not here yet of the tiles within `metres` of a place.
    func load(around c: CLLocationCoordinate2D, metres: Double, now: Double) {
        guard !busy, now - failedAt > 60 else { return }
        busy = true
        Task { [weak self] in
            await self?.fetch(c, metres, now)
            self?.busy = false
        }
    }

    private func fetch(_ c: CLLocationCoordinate2D, _ metres: Double, _ now: Double) async {
        if index == nil {
            index = await Self.index()
            if index == nil { failedAt = now; return }
        }
        guard let index else { return }
        let d = metres / 111_195, dx = d / max(0.1, cos(c.latitude * .pi / 180))
        let want = index.tiles(
            west: c.longitude - dx,
            south: c.latitude - d,
            east: c.longitude + dx,
            north: c.latitude + d
        )
        for t in want where tiles[t.key] != nil { used[t.key] = now }
        for pack in Set(want.filter { tiles[$0.key] == nil }.map(\.pack))
            where now - (packsFailed[pack] ?? -.infinity) > 60
        {
            guard let got = await Self.pack(pack) else { packsFailed[pack] = now; continue }
            for (k, t) in got { (tiles[k], used[k]) = (t, now) }
        }
        // not more than two dozen: the oldest that are not needed here go
        if tiles.count > 24 {
            let keep = Set(want.map(\.key))
            for k in tiles.keys.filter({ !keep.contains($0) }).sorted(by: { used[$0] ?? 0 < used[$1] ?? 0 })
                .prefix(tiles.count - 24)
            { (
                tiles[k],
                used[k]
            ) = (nil, nil) }
        }
    }

    @concurrent nonisolated private static func index() async
        -> StopImagesIndex?
    {
        await data("index.js", most: 4 << 20).flatMap(StopImagesIndex.init(script:))
    }

    @concurrent nonisolated private static func pack(_ name: String) async -> [String: StopImagesTile]? {
        await data("p/\(name).js", most: 4 << 20).map(StopImagesIndex.tiles(pack:))
    }

    nonisolated private static func data(_ path: String, most: Int) async -> Data? {
        guard let (d, r) = try? await session.data(
            for: URLRequest(url: StopImagesSource.base.appending(path: path),
                            timeoutInterval: session.configuration.timeoutIntervalForRequest),
            upTo: most
        ), (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return d
    }
}
