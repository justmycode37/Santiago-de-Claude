import KanteEngine
import MapLibre
import MetalKit
import UIKit

// (here and not beside `MapShot`: Model/ is also built without the engine, by scripts/test-logic.sh)
extension MapShot {
    init(_ v: KanteMapView) {
        self.init(
            center: CLLocationCoordinate2D(latitude: v.lat, longitude: v.lon),
            zoom: v.zoom,
            heading: v.bearing < 0 ? v.bearing + 360 : v.bearing,
            pitch: v.pitch
        )
    }
    var view: KanteMapView {
        KanteMapView(lon: center.longitude, lat: center.latitude, zoom: zoom, bearing: heading, pitch: pitch)
    }
}

/// The engine, the remaining custom layers on a transparent view, and accessible controls.
final class MapCanvasView: UIView {
    let engine: MapEngineView
    let map: GroundMap
    /// Markers and what layers draw frame by frame. Touches go through it to the map (`MapHost` tells them apart).
    let board = MarkerBoard()
    let credit = MapCredit()
    /// The map itself for VoiceOver, under its markers.
    let handle = MapHandle()
    var onLayout: (() -> Void)?
    var onWindowChange: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?()
    }

    /// Another page is on show: the markers are not VoiceOver's then. (`accessibilityHidden` around it does not reach them, and SwiftUI sets
    /// the view's own property back.)
    var isBehind = false
    override var accessibilityElementsHidden: Bool {
        get { isBehind }
        set {}
    }

    init(style: MapStyle, look: KanteMapView) {
        engine = MapEngineView(style: style.rawValue, look: look)
        #if DEBUG
            ShaderTimes.watch()
            // (`dev.sh shot map-satellite:… … -- -santiago.map.offline YES`: `MapFiles` has no network, and MapLibre's requests go to a port of the phone where nobody answers)
            if UserDefaults.standard.bool(forKey: "santiago.map.offline") {
                let none = URLSessionConfiguration.ephemeral
                none.connectionProxyDictionary = ["HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 9]
                MLNNetworkConfiguration.sharedManager.sessionConfiguration = none
            }
        #endif
        // (it starts with a size, as MapLibre does not like none, and with nothing on it: the first style is to be heard of)
        map = GroundMap(frame: CGRect(x: 0, y: 0, width: 402, height: 874), styleJSON: MapStyle.empty)
        super.init(frame: map.frame)
        clipsToBounds = true
        // (what VoiceOver finds here are the app's markers, not every street)
        map.accessibilityElementsHidden = true
        map.isUserInteractionEnabled = false
        map.isOpaque = false
        map.backgroundColor = .clear
        map.backendResource().mtkView?.isOpaque = false
        for v in [engine, map, engine.above, handle, board, credit] { addSubview(v) }
    }

    required init?(coder: NSCoder) {
        fatalError("not from a storyboard")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // (at once: what is asked of the camera in this layout goes by it)
        if engine.frame != bounds { engine.frame = bounds; engine.resize(bounds.size) }
        if map.frame != bounds { map.frame = bounds }
        engine.above.frame = bounds
        board.frame = bounds
        onLayout?()
    }

    func point(for c: CLLocationCoordinate2D) -> CGPoint {
        map.convert(c, toPointTo: map)
    }
    func coordinate(at p: CGPoint) -> CLLocationCoordinate2D {
        map.convert(p, toCoordinateFrom: map)
    }

    // MARK: A curtain while the ground changes

    private(set) var curtain: UIView?
    /// The flat map has been whole behind it once: from then on it only waits for the world's ground.
    var mapWasWhole = false

    /// What is seen now stays (at the start: the ground's colour) until `lift`: another style is loaded behind it.
    func cover(_ color: UIColor?) {
        curtain?.removeFromSuperview()
        let c: UIView
        if let color { c = UIView(); c.backgroundColor = color }
        else if let picture = engine.snapshotView(afterScreenUpdates: false) { c = picture } else { return }
        hang(c, over: map, atMost: 1.5)
    }

    /// The map goes far away at once: what is seen now, its markers too, fades into what is there, as soon as the ground is, 0.6 s later at most.
    func fade() {
        guard curtain == nil, let picture = snapshotView(afterScreenUpdates: false) else { return }
        hang(picture, over: credit, atMost: 0.6)
    }

    private func hang(_ c: UIView, over v: UIView, atMost seconds: Double) {
        c.frame = bounds
        c.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        c.isUserInteractionEnabled = false
        insertSubview(c, aboveSubview: v)
        (curtain, mapWasWhole) = (c, false)
        Task { [weak self, weak c] in // (with a slow network better a part of the map than none)
            try? await Task.sleep(for: .seconds(seconds))
            if let self, let c, curtain === c { lift() }
        }
    }

    func lift() {
        guard let c = curtain else { return }
        curtain = nil
        UIView
            .animate(withDuration: 0.25, delay: 0, options: .allowUserInteraction) { c.alpha = 0 } completion: { _ in
                c.removeFromSuperview()
            }
    }
}

/// `MLNMapView` that tells of each frame right before it draws it, when what lies over it can still go with it.
final class GroundMap: MLNMapView {
    var onFrame: (() -> Void)?

    /// (MapLibre calls this in every frame, before it draws, to move views to where the camera is in that frame)
    override func updateUserLocationAnnotationView() {
        onFrame?()
        #if DEBUG
            MapCost.drawingSince = CACurrentMediaTime()
        #endif
    }
}

/// The map as VoiceOver has it: a swipe up or down zooms, one with three fingers moves it.
final class MapHandle: UIView {
    var onZoom: ((Double) -> Void)?
    /// The way over the screen the map is to show more of; → whether it can.
    var onMove: ((CGVector) -> Bool)?

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
    }

    // (asked for each time: the app's language can change while the map is there)
    override var accessibilityLabel: String? {
        get { String(localized: "Map") }
        set {}
    }
    override var accessibilityHint: String? {
        get { String(localized: "Swipe up or down to zoom, with three fingers to move the map.") }
        set {}
    }

    required init?(coder: NSCoder) {
        fatalError("not from a storyboard")
    }

    override func accessibilityIncrement() {
        onZoom?(1)
    }
    override func accessibilityDecrement() {
        onZoom?(-1)
    }

    /// (the map goes with the fingers)
    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let way: CGVector
        switch direction {
        case .left: way = CGVector(dx: 1, dy: 0)
        case .right: way = CGVector(dx: -1, dy: 0)
        case .up: way = CGVector(dx: 0, dy: 1)
        case .down: way = CGVector(dx: 0, dy: -1)
        default: return false
        }
        guard onMove?(way) == true else { return false }
        UIAccessibility.post(notification: .pageScrolled, argument: nil)
        return true
    }
}

final class MarkerBoard: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        nil
    }
}

/// Who the map is from, small, above the sheet; a tap leads to them. Names keep out from under it while the map rests (`MapHost.layOutNames`);
/// what is there while it moves, and lines and houses at any time, fade out into the ground's colour round the words. That is one still picture.
final class MapCredit: UIButton {
    private let backing = UIImageView()
    private var shown: MapTheme?
    /// The ground is swisstopo's, the places, slopes and ways on it are OpenStreetMap's.
    private static let words = "© swisstopo, OpenStreetMap"
    private static let sources = [
        ("© swisstopo", "https://www.swisstopo.admin.ch/en"),
        ("© OpenStreetMap contributors", "https://www.openstreetmap.org/copyright"),
        ("MapLibre", "https://maplibre.org")
    ]

    init() {
        super.init(frame: .zero)
        addSubview(backing)
        accessibilityLabel = Self.words
        showsMenuAsPrimaryAction = true
        menu = UIMenu(children: Self.sources.map { name, address in
            UIAction(title: name) { _ in if let url = URL(string: address) { UIApplication.shared.open(url) } }
        })
    }

    required init?(coder: NSCoder) {
        fatalError("not from a storyboard")
    }

    /// (a finger covers more than the words)
    override func point(inside point: CGPoint,
                        with event: UIEvent?) -> Bool
    {
        bounds.insetBy(dx: -8, dy: -14).contains(point)
    }

    /// The words lie on top.
    override func layoutSubviews() {
        super.layoutSubviews()
        if subviews.first !== backing { sendSubviewToBack(backing) }
    }

    func show(_ theme: MapTheme) {
        guard theme != shown else { return }
        shown = theme
        setImage(
            MapNameStyle(size: 10, weight: .regular, ink: 0x515151, darkInk: 0xBDBDBD, maxWidth: 220).image(
                Self.words,
                theme
            ),
            for: .normal
        )
        sizeToFit()
        backing.image = Self.backing(bounds.size, theme)
        backing.frame = bounds.insetBy(dx: -Self.fade, dy: -Self.fade)
    }

    /// Points round the words until nothing is left of the backing.
    private static let fade: CGFloat = 12

    /// The ground's colour, whole behind the words and without an edge: only the shadow of a shape that lies outside of the picture.
    private static func backing(_ words: CGSize, _ theme: MapTheme) -> UIImage {
        let size = CGSize(width: words.width + 2 * fade, height: words.height + 2 * fade)
        let color = theme.satellite ? UIColor(hex: 0x212121).withAlphaComponent(0.85) : MapStyle(theme).ground
        return UIGraphicsImageRenderer(size: size).image { r in
            let g = r.cgContext, scale = abs(g.ctm.a), shape = CGRect(origin: .zero, size: size).insetBy(
                dx: fade / 2,
                dy: fade / 2
            )
            // (a shadow is measured in pixels, whatever the scale)
            g.setShadow(
                offset: CGSize(width: size.width * 2 * scale, height: 0),
                blur: fade / 2 * scale,
                color: color.cgColor
            )
            UIColor.black.setFill()
            UIBezierPath(roundedRect: shape.offsetBy(dx: -size.width * 2, dy: 0), cornerRadius: shape.height / 2).fill()
        }
    }
}
