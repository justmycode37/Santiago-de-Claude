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

    func place(_ c: CLLocationCoordinate2D, speed: Double?) {
        guard stay.isWorthIt(c, speed: speed, at: ProcessInfo.processInfo.systemUptime) else { return }
        keep(.place, MapKept.key(c)) { [MapKept.place(c)] }
    }

    func journey(_ id: String, _ parts: @escaping () -> [MapKept.Part]) { keep(.journey, "journey|\(id)", parts) }

    private func keep(_ kind: Kind, _ key: String, _ parts: @escaping () -> [MapKept.Part]) {
        guard wanted[kind] != key, let style = Self.style else { return }
        wanted[kind] = key
        Task {
            try? await Task.sleep(for: .seconds(kind == .place ? 8 : 2)) // (after what is seen)
            guard wanted[kind] == key, await !Self.isDear() else { wanted[kind] = wanted[kind] == key ? nil : wanted[kind]; return }
            let store = MLNOfflineStorage.shared
            for _ in 0..<50 where store.packs == nil { try? await Task.sleep(for: .milliseconds(100)) }
            guard let packs = store.packs, wanted[kind] == key else { return }
            let mine = packs.filter { Self.name($0).hasPrefix(kind.rawValue) }, there = mine.filter { Self.name($0) == key }
            for p in there { p.resume() }
            if there.isEmpty {
                for p in parts() {
                    let lines = p.lines.map { MLNPolyline(coordinates: $0, count: UInt($0.count)) }
                    let region = MLNShapeOfflineRegion(styleURL: style, shape: MLNMultiPolyline(polylines: lines), fromZoomLevel: p.from, toZoomLevel: p.to)
                    (try? await store.addPack(for: region, withContext: Data(key.utf8)))?.resume()
                }
            }
            // (what they held stays among what was seen lately)
            for p in mine where Self.name(p) != key { try? await store.removePack(p) }
        }
    }

    private static func name(_ p: MLNOfflinePack) -> String { p.state == .invalid ? "" : String(decoding: p.context, as: UTF8.self) }

    /// Low Data Mode, or no network at all.
    static func isDear() async -> Bool {
        let watch = NWPathMonitor()
        defer { watch.cancel() }
        for await path in watch { return path.isConstrained || path.status != .satisfied }
        return true
    }
}
