#if DEBUG
    import CoreLocation
    import UIKit
    #if canImport(KanteEngine)
        import KanteEngine
    #endif

    /// The map's scenes for `scripts/dev.sh shot` (App/DebugScene.swift).
    enum MapScenes {
        private static let bern = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391)
        private static let zurich = CLLocationCoordinate2D(latitude: 47.3770, longitude: 8.5405)

        static let all: [String: DebugScene.Run] = [
            // the map's engine alone (docs/map-engine.md): map-engine, or map-engine:dark
            "map-engine": { _, style in
                #if canImport(KanteEngine)
                    let bern = KanteMapView(lon: 7.4474, lat: 46.948, zoom: 14, bearing: 0, pitch: 0)
                    let map = MapEngineView(style: (style == "dark" ? MapStyle.dark : .light).json, look: bern)
                    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
                    guard let window = scene?.windows.first else { return }
                    map.frame = window.bounds
                    map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    window.addSubview(map)
                #endif
            },
            // map-bern, or map-bern:lat,lon,zoom[,pitch,heading]
            "map-bern": { app, at in
                app.detent = .peek
                go(app, at, or: bern, zoom: 14.5)
            },
            // each platform and bay round Zürich HB
            "map-zurich-stops": { app, at in
                app.detent = .peek
                go(app, at, or: zurich, zoom: 17.5)
            },
            "map-satellite": { app, at in
                app.detent = .peek
                go(app, at, or: bern, zoom: 15, style: .satellite)
            },
            // Satellite and back a few times, another page, the side menu over the photo; ends over the photo
            "satellite-switch": { app, _ in
                app.detent = .peek
                app.settings.settings.liveVehicles = false
                func wait(_ s: Double = 1) async {
                    try? await Task.sleep(for: .seconds(s))
                }
                go(app, "", or: bern, zoom: 15)
                await wait(3)
                for style in [MapStyleChoice.satellite, .standard, .satellite] { app.map.style = style; await wait() }
                for page in [AppPage.now, .map, .explore, .map] { app.page = page; await wait() }
                for _ in 0 ..< 2 { app.menu.open(); await wait(); app.menu.close(); await wait() }
            },
            "map-3d": { app, at in
                app.detent = .peek
                go(
                    app,
                    at,
                    or: CLLocationCoordinate2D(latitude: 46.9466, longitude: 7.4440),
                    zoom: 16,
                    pitch: 60,
                    heading: 30
                )
            },
            // the list of a station's levels, open beside the map: Zürich HB, or map-levels:lat,lon. (They are made first, in a build for testing for up to 50 s: --wait 60)
            "map-levels": { app, at in
                app.detent = .peek
                go(
                    app,
                    at,
                    or: CLLocationCoordinate2D(latitude: 47.3786, longitude: 8.5385),
                    zoom: 17.2,
                    pitch: 55
                )
                for _ in 0 ..< 480
                    where app.map.levels.station == nil { try? await Task.sleep(for: .milliseconds(250)) }
                app.map.levels.isListed = app.map.levels.station != nil
            },
            // two taps on the map as it lies there, in 3D or flat: map-taps:47.05,8.3,9
            "map-taps": { app, at in
                app.detent = .peek
                go(app, at, or: bern, zoom: 9)
                try? await Task.sleep(for: .seconds(4))
                app.map.hostView().tiltByTaps()
            },
            // what runs now, from the engine
            "map-vehicles": { app, at in
                app.detent = .peek
                app.settings.settings.liveVehicles = true
                go(app, at, or: zurich, zoom: 17)
            },
            // made-up vehicles, the same every time
            "map-fleet": { app, at in
                fleet(app, 60)
                go(app, at, or: zurich, zoom: 17)
            },
            // one of each formation side by side: map-types:47.3785,8.5385,17.5,0,0,dpz,rabe511-6 (tilted: with `-santiago.world NO`)
            "map-types": { app, at in
                app.settings.settings.liveVehicles = false
                app.detent = .peek
                let words = at.split(separator: ",").map(String.init)
                app.map.add(VehicleLayer(source: VehicleFleet(round: zurich, each: Array(words.dropFirst(5)))))
                go(app, at, or: zurich, zoom: 17)
            },
            // the hiking routes
            "map-tiles": { app, at in
                app.detent = .peek
                app.map.add(TilesLayer())
                go(app, at, or: CLLocationCoordinate2D(latitude: 46.6240, longitude: 8.0414), zoom: 13)
            },
            // a journey from near: map-journey:Zürich, ETH>Bern@47.3765,8.5480,16
            "map-journey": { app, trip in
                let parts = trip.split(separator: "@").map(String.init)
                await DebugScene.plan(app, parts.first ?? "")
                app.open(.journeys)
                for _ in 0 ..< 60 where app.journeys.selected == nil { try? await Task.sleep(for: .milliseconds(250)) }
                app.detent = .peek
                try? await Task.sleep(for: .seconds(1))
                go(app, parts.count > 1 ? parts[1] : "", or: zurich, zoom: 16.5)
            },
            // vehicles on discs of the ground while the camera moves: do they stay together?
            "map-drift": { app, _ in
                app.detent = .peek
                app.settings.settings.liveVehicles = false
                go(app, "", or: zurich, zoom: 17)
                try? await Task.sleep(for: .seconds(2))
                await MapDrift(app.map, round: zurich).run()
            },
            // the frames' times with 200 vehicles while the map moves (16 s; take the picture after 25); map-meter:bare, :vehicles, :markers: with nothing else on it;
            // :cold, :warm: bare as on a new installation, without and with MapWarmUp
            "map-meter": { app, only in
                app.map.style = .standard
                fleet(app, 200)
                for l in app.map.layers
                    where ["bare", "cold", "warm"]
                    .contains(only) || only == "vehicles" && !(l is VehicleLayer) || only == "markers" &&
                    l is VehicleLayer { app.map.remove(l) }
                if only == "cold" || only == "warm" {
                    try? await Task.sleep(for: .seconds(3))
                    MapWarmUp.forget()
                    if only == "warm" { await app.map.hostView().warmUp.run(.light, round: bern) }
                }
                await MapMeter(app.map).run(round: zurich)
            },
        ]

        @discardableResult
        private static func fleet(_ app: AppModel, _ count: Int) -> VehicleLayer {
            app.detent = .peek
            app.settings.settings.liveVehicles = false
            let layer = VehicleLayer(source: VehicleFleet(round: zurich, count: count))
            app.map.add(layer)
            return layer
        }

        private final class TilesLayer: MapLayer {
            private let tiles = MapTiles.swisstopo("ch.astra.wanderland")
            func attach(to surface: MapSurface) {
                surface.setShapes([MapShape(
                    id: "routes",
                    geometry: .tiles(tiles),
                    alpha: 0.6,
                    band: .base
                )])
            }
        }

        /// Each scene sets the style: the map keeps the last one's choice.
        private static func go(
            _ app: AppModel,
            _ at: String,
            or c: CLLocationCoordinate2D,
            zoom: Double,
            pitch: Double = 0,
            heading: Double = 0,
            style: MapStyleChoice = .standard
        ) {
            app.map.style = style
            let n = at.split(separator: ",").compactMap { Double($0) }
            let to = n.count >= 2 ? CLLocationCoordinate2D(latitude: n[0], longitude: n[1]) : c
            app.map.setCamera(
                center: to,
                zoom: n.count > 2 ? n[2] : zoom,
                heading: n.count > 4 ? n[4] : heading,
                pitch: n.count > 3 ? n[3] : pitch,
                duration: 0
            )
        }
    }
#endif
