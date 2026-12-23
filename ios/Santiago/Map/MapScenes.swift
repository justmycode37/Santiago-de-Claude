#if DEBUG
import CoreLocation
import MapKit

/// The map's scenes for `scripts/dev.sh shot` (App/DebugScene.swift).
enum MapScenes {
    private static let bern = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391)

    static let all: [String: DebugScene.Run] = [
        // map-bern, or map-bern:lat,lon,zoom[,pitch,heading]
        "map-bern": { app, at in
            app.detent = .peek
            go(app, at, or: bern, zoom: 14.5)
        },
        // each platform and bay round Zürich HB
        "map-zurich-stops": { app, at in
            app.detent = .peek
            go(app, at, or: CLLocationCoordinate2D(latitude: 47.3770, longitude: 8.5405), zoom: 17.5)
        },
        "map-satellite": { app, at in
            app.detent = .peek
            app.map.style = .satellite
            go(app, at, or: bern, zoom: 15)
        },
        "map-3d": { app, at in
            app.detent = .peek
            go(app, at, or: CLLocationCoordinate2D(latitude: 46.9466, longitude: 7.4440), zoom: 16, pitch: 60, heading: 30)
        },
    ]

    /// The scenes' style is theirs: the choice of the last one is not kept.
    private static func go(_ app: AppModel, _ at: String, or c: CLLocationCoordinate2D, zoom: Double, pitch: Double = 0, heading: Double = 0) {
        let n = at.split(separator: ",").compactMap { Double($0) }
        let to = n.count >= 2 ? CLLocationCoordinate2D(latitude: n[0], longitude: n[1]) : c
        app.map.setCamera(center: to, zoom: n.count > 2 ? n[2] : zoom, heading: n.count > 4 ? n[4] : heading, pitch: n.count > 3 ? n[3] : pitch, duration: 0)
    }
}
#endif
