import MapLibre
import SwiftUI

/// The tour's map (`makeTrip` in src/onboarding.ts): Bern from the side with its houses standing up, the way, the stops and you on it. It
/// is one of its own, on the ground of the app's. A display link moves you and the camera, so it runs as smoothly as the screen does.
struct DemoMapView: UIViewRepresentable {
    let player: DemoPlayer

    func makeUIView(context: Context) -> DemoMap { DemoMap(player, isDark: context.environment.colorScheme == .dark) }
    func updateUIView(_ map: DemoMap, context: Context) {}
    static func dismantleUIView(_ map: DemoMap, coordinator: ()) { map.end() }
}

final class DemoMap: UIView, MLNMapViewDelegate {
    private let player: DemoPlayer
    private let map: GroundMap
    private let stops: [(view: UIView, at: CLLocationCoordinate2D)]
    private let puck = DemoPuck()
    private var link: CADisplayLink?
    private var last: CFTimeInterval?
    private var eye = DemoEye()
    private var frameNow: DemoFrame
    private static let pitch = 54.0

    init(_ player: DemoPlayer, isDark: Bool) {
        self.player = player
        frameNow = player.frame
        let size = CGRect(x: 0, y: 0, width: 402, height: 740)
        map = GroundMap(frame: size, styleJSON: Self.style(isDark: isDark))
        let track = DemoRoute.track
        stops = [("Hirschengraben", track.at(DemoRoute.rideStart), true), ("Bern, Bahnhof", track.at(DemoRoute.rideEnd), false),
                 (String(localized: "Main entrance"), DemoRoute.walk3.at(DemoRoute.walk3.total), false)]
            .map { name, at, isLeft in (UIHostingConfiguration { DemoStop(name: name, isLeft: isLeft) }.margins(.all, 0).makeContentView(), DemoRoute.coordinate(at)) }
        super.init(frame: size)
        clipsToBounds = true
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        map.delegate = self
        map.compassView.isHidden = true
        (map.logoView.isHidden, map.attributionButton.isHidden) = (true, true)
        addSubview(map)
        for v in stops.map(\.view) + [you] { addSubview(v) }
        map.onFrame = { [weak self] in self?.place() }
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    private lazy var you: UIView = UIHostingConfiguration { DemoPuckView(puck: puck) }.margins(.all, 0).makeContentView()

    func end() { link?.invalidate(); link = nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard map.frame != bounds else { return }
        map.frame = bounds
        look()
    }

    @objc private func step(_ link: CADisplayLink) {
        let dt = min(0.1, last.map { link.timestamp - $0 } ?? 0)
        last = link.timestamp
        player.tick(dt)
        frameNow = player.frame
        if player.reduceMotion { eye.look(at: frameNow) } else if player.elapsed > 0 { eye.follow(frameNow, after: dt) }
        if puck.isTram != frameNow.asTram { puck.isTram = frameNow.asTram }
        look()
    }

    private func look() {
        let c = DemoRoute.coordinate(eye.center)
        let to = MLNMapCamera(lookingAtCenter: c, altitude: MLNAltitudeForZoomLevel(frameNow.zoom, Self.pitch, c.latitude, map.bounds.size), pitch: Self.pitch,
                              heading: (eye.bearing.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360))
        map.setCamera(to, animated: false)
        place()
    }

    private func place() {
        for s in stops { s.view.center = map.convert(s.at, toPointTo: self) }
        you.center = map.convert(DemoRoute.coordinate(frameNow.you), toPointTo: self)
        for v in stops.map(\.view) + [you] where v.bounds.width != 1 { v.bounds = CGRect(x: 0, y: 0, width: 1, height: 1) }
    }

    // MARK: The style: the app's ground, on it the houses and the ways

    private static func style(isDark: Bool) -> String {
        let ground = (isDark ? MapStyle.dark : .light).json
        guard var style = (try? JSONSerialization.jsonObject(with: Data(ground.utf8))) as? [String: Any], var layers = style["layers"] as? [[String: Any]],
              var sources = style["sources"] as? [String: Any] else { return ground }
        if let houses = layers.first(where: { $0["type"] as? String == "fill" && $0["source-layer"] as? String == "building" })?["source"] {
            layers.append(["id": "tour-houses", "type": "fill-extrusion", "source": houses, "source-layer": "building", "minzoom": 15, "paint": [
                "fill-extrusion-color": isDark ? "#3a3d47" : "#e9e6e0", "fill-extrusion-opacity": 0.94,
                "fill-extrusion-height": ["coalesce", ["get", "render_height"], ["get", "height"], 15] as [Any]] as [String: Any]])
        }
        func add(_ id: String, _ line: [CLLocationCoordinate2D], _ color: String, _ width: Double, edge: String, _ edgeWidth: Double) {
            sources[id] = ["type": "geojson", "data": ["type": "Feature", "properties": [String: Any](),
                                                       "geometry": ["type": "LineString", "coordinates": line.map { [$0.longitude, $0.latitude] }] as [String: Any]] as [String: Any]] as [String: Any]
            for (part, c, w) in [("case", edge, edgeWidth), ("line", color, width)] {
                layers.append(["id": "\(id)-\(part)", "type": "line", "source": id, "layout": ["line-cap": "round", "line-join": "round"],
                               "paint": ["line-color": c, "line-width": w] as [String: Any]])
            }
        }
        add("tour-ride", DemoRoute.track.coordinates(from: DemoRoute.rideStart - 30, to: DemoRoute.rideEnd + 26), DemoLook.tramHex, 6.5, edge: isDark ? "#1c1c1e" : "#ffffff", 11)
        for (id, walk) in [("tour-walk1", DemoRoute.walk1Points), ("tour-walk3", DemoRoute.walk3Points)] { add(id, walk.map(DemoRoute.coordinate), "#ffd34b", 7, edge: "#14161a", 10) }
        (style["layers"], style["sources"]) = (layers, sources)
        return (try? JSONSerialization.data(withJSONObject: style)).flatMap { String(data: $0, encoding: .utf8) } ?? ground
    }

    // MARK: Whether it is there: drawn whole, and with a tile (without a network it is drawn too, empty)

    private var hasTile = false

    func mapViewDidFinishRenderingMap(_ mapView: MLNMapView, fullyRendered: Bool) { if fullyRendered, hasTile { player.mapReady() } }
    func mapViewDidBecomeIdle(_ mapView: MLNMapView) { if hasTile { player.mapReady() } }

    nonisolated func mapView(_ mapView: MLNMapView, tileDidTriggerAction operation: MLNTileOperation, x: Int, y: Int, z: Int, wrap: Int, overscaledZ: Int, sourceID: String) {
        guard operation == .endParse, sourceID.hasPrefix("base") else { return }
        Task { @MainActor [weak self] in self?.hasTile = true }
    }

    func mapView(_ mapView: MLNMapView, didFailToLoadImage imageName: String) -> UIImage? { MapPictures.image(imageName) }
}

/// The demo's tram, red as on the web.
enum DemoLook {
    static let tramHex = "#d6001c", tram = Color(hex: 0xD6001C), ink = Color(hex: 0x14161A)
}

/// A stop: the white dot with its dark ring, and its name beside it (`.ob-stop`).
private struct DemoStop: View {
    let name: String, isLeft: Bool

    var body: some View {
        Color.clear.frame(width: 1, height: 1)
            .overlay { Circle().fill(.white).strokeBorder(DemoLook.ink, lineWidth: 3).frame(width: 14, height: 14) }
            .overlay(alignment: isLeft ? .trailing : .leading) {
                Text(verbatim: name).font(.web(13, 600)).foregroundStyle(.white).fixedSize().padding(.horizontal, 9).frame(height: 28)
                    .background(DemoLook.ink, in: RoundedRectangle(cornerRadius: 9, style: .circular))
                    .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
                    .offset(x: isLeft ? -13 : 13, y: 1)
            }
            .environment(\.layoutDirection, .leftToRight)
    }
}

@Observable
private final class DemoPuck { var isTram = false }

/// You (`.ob-puck`): the blue dot, which becomes the tram's badge once the app knows you are on it.
private struct DemoPuckView: View {
    let puck: DemoPuck
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var beats = false

    var body: some View {
        ZStack {
            ZStack {
                Circle().fill(Palette.you).frame(width: 41, height: 41).scaleEffect(still ? 1 : beats ? 1.25 : 0.45).opacity(still ? 0.22 : beats ? 0 : 0.4)
                    .animation(still ? nil : .easeOut(duration: 1.8).repeatForever(autoreverses: false), value: beats)
                Circle().fill(Palette.you).strokeBorder(.white, lineWidth: 3.5).frame(width: 22, height: 22).shadow(color: .black.opacity(0.35), radius: 3, y: 1)
            }
            .scaleEffect(puck.isTram ? 0.4 : 1)
            .animation(move, value: puck.isTram)
            .opacity(puck.isTram ? 0 : 1)
            .animation(fade, value: puck.isTram)
            HStack(spacing: 4) {
                Icon(WebIcon.Tour.tram, size: 20, line: 2)
                Text(verbatim: "9").font(.web(17, 700))
            }
            .foregroundStyle(.white)
            .padding(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 11))
            .frame(height: 36)
            .background {
                Capsule(style: .circular).inset(by: -3).fill(.white).shadow(color: .black.opacity(0.4), radius: 5, y: 3)
                Capsule(style: .circular).fill(DemoLook.tram)
            }
            .fixedSize()
            .scaleEffect(puck.isTram ? 1 : 0.3)
            .animation(move, value: puck.isTram)
            .opacity(puck.isTram ? 1 : 0)
            .animation(fade, value: puck.isTram)
        }
        .frame(width: 1, height: 1)
        .environment(\.layoutDirection, .leftToRight)
        .onAppear { beats = true }
    }

    private var move: Animation? { still ? nil : WebCurve.spring.animation(0.6) }
    private var fade: Animation? { still ? nil : .easeInOut(duration: 0.5) }
}
