import CoreLocation
import MapLibre
import UIKit

extension MapWarmUp {
    /// The first map cannot show anything without them. On a new installation they are made while another page is on show, by one small picture of the ground's
    /// own layers with nothing to fetch (`MapStyle.toPrepare`). The map behind that page waits for it (`MapHost.makeInSteps`); one that is asked for does not.
    /// - Parameter style: the drawn map's light one has all that the dark one has, too
    /// - Returns: whether they are being made now
    static func prepare(_ style: MapStyle, zoom: Double, pitch: Double) -> Bool {
        #if DEBUG
            // (to measure a start without it: `-santiago.prepares NO`)
            if UserDefaults.standard.string(forKey: "santiago.prepares") == "NO" { return false }
        #endif
        if isPreparing { return true }
        guard isDue, UserDefaults.standard.string(forKey: preparedKey) != version,
              let url = style.url else { return false }
        isPreparing = true
        Task {
            defer { isPreparing = false }
            guard let file = await written(url) else { return }
            if await draws(file, zoom: zoom, pitch: pitch) { UserDefaults.standard.set(version, forKey: preparedKey) }
        }
        return true
    }
    private(set) static var isPreparing = false
    static let preparedKey = "santiago.map.prepared"
    /// (nobody cancels it, nor lets go of it before it is done: MapLibre would have the main thread wait for its own until then)
    private static var first: MLNMapSnapshotter?

    /// Draws the style in this file once, where its land is.
    static func draws(_ file: URL, zoom: Double, pitch: Double) async -> Bool {
        let size = CGSize(width: 64, height: 64)
        let camera = MLNMapCamera(
            lookingAtCenter: CLLocationCoordinate2D(latitude: 0, longitude: 0),
            altitude: MLNAltitudeForZoomLevel(zoom, pitch, 0, size),
            pitch: pitch,
            heading: 0
        )
        let options = MLNMapSnapshotOptions(styleURL: file, camera: camera, size: size)
        options.scale = scale
        options.showsLogo = false
        options.showsAttribution = false
        let s = MLNMapSnapshotter(options: options)
        first = s
        defer { first = nil }
        return await withCheckedContinuation { (go: CheckedContinuation<Bool, Never>) in s.start { picture, _ in
            go.resume(returning: picture != nil)
        } }
    }

    @concurrent nonisolated static func written(_ style: URL) async -> URL? {
        guard let json = try? Data(contentsOf: style), let land = MapStyle.toPrepare(json) else { return nil }
        let file = URL.temporaryDirectory.appending(path: "santiago-\(style.lastPathComponent)")
        do { try land.write(to: file, options: .atomic) } catch { return nil }
        return file
    }
}

extension MapStyle {
    /// The style's own areas, lines and names over a land of three shapes, all at every zoom, with nothing to fetch. MapLibre makes a program for each set of
    /// properties that depend on what is drawn: who draws this has the ground's own ones made (`MapWarmUp`). Not those of its photos and patterns.
    nonisolated static func toPrepare(_ json: Data) -> Data? {
        guard var style = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let layers = style["layers"] as? [[String: Any]] else { return nil }
        style["layers"] = layers.compactMap { layer -> [String: Any]? in
            var layer = layer, layout = layer["layout"] as? [String: Any] ?? [:]
            let paint = layer["paint"] as? [String: Any] ?? [:]
            switch layer["type"] as? String {
            case "background": return layer
            case "fill", "line": guard paint["fill-pattern"] == nil, paint["line-pattern"] == nil else { return nil }
            case "symbol":
                guard layout["text-field"] != nil else { return nil }
                layout["icon-image"] = nil
                // (iOS draws this one itself; the letters of others would come from the network)
                layout["text-field"] = "\u{4E2D}"
                (layout["text-allow-overlap"], layout["text-ignore-placement"]) = (true, true)
            default: return nil
            }
            for k in ["source-layer", "filter", "minzoom", "maxzoom"] { layer[k] = nil }
            (layer["source"], layer["layout"]) = ("land", layout)
            return layer
        }
        func shape(_ type: String, _ at: [Any]) -> [String: Any] {
            [
                "type": "Feature",
                "properties": [String: Any](),
                "geometry": ["type": type, "coordinates": at] as [String: Any]
            ]
        }
        let shapes = [
            shape("Polygon", [[[-1, -1], [1, -1], [1, 1], [-1, 1], [-1, -1]]]),
            shape("LineString", [[-1, 0], [1, 0]]),
            shape("Point", [0, 0])
        ]
        style["sources"] = ["land": [
            "type": "geojson",
            "data": ["type": "FeatureCollection", "features": shapes] as [String: Any]
        ] as [String: Any]]
        (style["sprite"], style["glyphs"]) = (nil, nil)
        return try? JSONSerialization.data(withJSONObject: style)
    }
}
