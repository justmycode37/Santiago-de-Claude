import CoreLocation
import MapLibre
import Network
import UIKit

/// Keeps the map round where the traveller is and along the journey they follow (`MapKept`) on the phone, for tunnels, mountains and
/// abroad. All else that was seen lately stays too, as long as there is room (`MapStyle.kept`).
final class MapKeep {
    /// One place and one journey: the next takes the place of the last.
    private enum Kind: String { case place, journey }
    private var wanted: [Kind: String] = [:]
    /// (without words: a pack would fetch all of the fonts)
    private static let style = Bundle.main.url(forResource: "ground-kept", withExtension: "json")

    private var stay = MapKept.Stay()
    /// How often the place was forgotten: what was to be kept before is not kept any more, even if the traveller is back at that place since.
    private var timesForgotten = 0
    private var forgetting: Task<Void, Never>?

    func place(_ c: CLLocationCoordinate2D, speed: Double?) {
        guard stay.isWorthIt(c, speed: speed, at: ProcessInfo.processInfo.systemUptime) else { return }
        keep(.place, MapKept.key(c)) { [MapKept.place(c)] }
    }

    func journey(_ id: String, _ parts: @escaping () -> [MapKept.Part]) {
        keep(.journey, "journey|\(id)", parts)
    }

    /// The app may not know where the traveller is any more: what is kept round there goes too, and what is still on its way does not come.
    func forgetPlace() {
        timesForgotten += 1
        wanted[.place] = nil
        stay = MapKept.Stay()
        forgetting?.cancel() // (this one does its work too)
        forgetting = Task {
            try? await Task.sleep(for: .seconds(2)) // (after what is seen)
            if Task.isCancelled { return }
            guard let packs = await Self.packs() else { return }
            let gone = packs.filter { MapKept.isPlace(Self.name($0)) }
            if gone.isEmpty { return }
            Self.limitTiles()
            for p in gone where p.state != .invalid { try? await MLNOfflineStorage.shared.removePack(p) }
        }
    }
    /// (there may be no map yet, and with a pack MapLibre clears what is over its limit; not waited for, as where the map is made)
    private static func limitTiles() {
        MLNOfflineStorage.shared.setMaximumAmbientCacheSize(MapStyle.kept) { _ in }
    }

    private func isForgotten(_ kind: Kind, since times: Int) -> Bool {
        kind == .place && times != timesForgotten
    }

    /// (they are read when they are first asked for)
    private static func packs() async -> [MLNOfflinePack]? {
        let store = MLNOfflineStorage.shared
        for _ in 0 ..< 50 where store.packs == nil { try? await Task.sleep(for: .milliseconds(100)) }
        return store.packs
    }

    private func keep(_ kind: Kind, _ key: String, _ parts: @escaping () -> [MapKept.Part]) {
        guard wanted[kind] != key, let style = Self.style else { return }
        wanted[kind] = key
        let times = timesForgotten
        Task {
            try? await Task.sleep(for: .seconds(kind == .place ? 8 : 2)) // (after what is seen)
            guard !isForgotten(kind, since: times) else { return }
            guard wanted[kind] == key,
                  await !Self.isDear() else { wanted[kind] = wanted[kind] == key ? nil : wanted[kind]; return }
            if kind == .place { await forgetting?.value } // (it would take the new one with it)
            let store = MLNOfflineStorage.shared
            guard let packs = await Self.packs(), wanted[kind] == key, !isForgotten(kind, since: times) else { return }
            let mine = packs.filter { Self.name($0).hasPrefix(kind.rawValue) },
                there = mine.filter { Self.name($0) == key }
            for p in there { p.resume() }
            if there.isEmpty {
                for p in parts() {
                    let lines = p.lines.map { MLNPolyline(coordinates: $0, count: UInt($0.count)) }
                    let region = MLNShapeOfflineRegion(
                        styleURL: style,
                        shape: MLNMultiPolyline(polylines: lines),
                        fromZoomLevel: p.from,
                        toZoomLevel: p.to
                    )
                    let pack = try? await store.addPack(for: region, withContext: Data(key.utf8))
                    guard !isForgotten(kind, since: times) else {
                        if let pack, pack.state != .invalid { try? await store.removePack(pack) }
                        return
                    }
                    pack?.resume()
                }
            }
            // (what they held stays among what was seen lately)
            for p in mine where p.state != .invalid && Self.name(p) != key { try? await store.removePack(p) }
        }
    }

    private static func name(_ p: MLNOfflinePack) -> String {
        p.state == .invalid ? "" : String(
            decoding: p.context,
            as: UTF8.self
        )
    }

    /// Low Data Mode, or no network at all.
    static func isDear() async -> Bool {
        let watch = NWPathMonitor()
        defer { watch.cancel() }
        for await path in watch { return path.isConstrained || path.status != .satisfied }
        return true
    }
}
