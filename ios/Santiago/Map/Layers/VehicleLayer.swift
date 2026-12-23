import CoreLocation
import MapKit
import OSLog
import UIKit

/// Who knows the vehicles (`LiveVehiclesStore`). The layer watches everything here but the clock.
protocol VehicleSource: AnyObject {
    var vehicles: [MapVehicle] { get }
    /// Where they are shown: the layer moves it on every frame, the source reads places from it.
    var layout: VehicleLayout { get }
    /// The engine's clock now (unix s).
    func engineNow() -> Double
    /// No answer for a while: all are drawn faded.
    var isStale: Bool { get }
    /// The one that is followed, or that you are on: ringed, the others step back.
    var focusedVehicle: String? { get }
    /// The one whose card is open: ringed.
    var openVehicle: String? { get }
    /// Shown however far the map is (a journey's own rides).
    var showsAtAnyZoom: Bool { get }
    /// The sectors of the platform a train is coming to.
    func sectors(at edge: CLLocationCoordinate2D) -> [(letter: String, coordinate: CLLocationCoordinate2D)]
    func vehicleTapped(_ id: String)
}

/// The vehicles (src/app/live-vehicles.ts): from zoom 14 a badge each, from 15 each part true to size along its way, with
/// the badge above, from 16 the line's name and from 17 where it goes. Drawn as Core Animation layers that are only moved:
/// one display link, which runs while there is something to move.
final class VehicleLayer: MapLayer {
    private let source: VehicleSource
    private var surface: MapSurface?
    private var ground: MapGround?
    private let bodies = CALayer(), rings = CALayer(), badges = CALayer(), letters = CALayer()
    private var glyphs: [String: VehicleGlyph] = [:]
    private var link: CADisplayLink?
    private var drawnAt = 0.0, fastest = 0.0
    private var drawnFrame: CFTimeInterval = -1
    /// The zoom the parts' pictures were drawn for: while the map zooms they are stretched, and drawn anew at rest.
    private var artZoom = 0.0
    private var active = true
    private var watches: [NSObjectProtocol] = []
    private static let signs = OSSignposter(subsystem: "app.omniroute.santiago", category: "Vehicles")
    /// How long the last frame took to work out (s), for the frame meter.
    private(set) var lastCost = 0.0

    init(source: VehicleSource) { self.source = source }

    func attach(to surface: MapSurface) {
        self.surface = surface
        for (n, l) in [letters, bodies, rings, badges].enumerated() { l.zPosition = CGFloat(n) * 1000 }
        surface.observe { [weak self] in
            guard let self else { return }
            layoutChanged(Set(source.vehicles.map(\.id)))
            _ = (source.isStale, source.focusedVehicle, source.openVehicle, source.showsAtAnyZoom)
            wake()
        }
        let center = NotificationCenter.default
        for (name, on) in [(UIApplication.didEnterBackgroundNotification, false), (UIApplication.willEnterForegroundNotification, true)] {
            watches.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.active = on; self?.wake() }
            })
        }
    }

    func detach() {
        watches.forEach(NotificationCenter.default.removeObserver)
        watches = []
        rest()
        surface = nil
    }

    func cameraMoved(_ camera: MapCameraFrame) {
        if link == nil { wake() }
        guard link != nil else { return }
        draw(moving: true)
        drawnFrame = CACurrentMediaTime()
    }

    func cameraSettled(_ viewport: MapViewport) {
        ground?.recentre()
        wake()
        if link != nil { draw(moving: false) }
    }

    func themeChanged(_ theme: MapTheme) {
        for g in glyphs.values { g.forget() }
        if link != nil { draw(moving: false) }
    }

    // MARK: When to draw

    private var wanted: Bool {
        guard active, let surface, !source.vehicles.isEmpty else { return false }
        return surface.camera.zoom >= VehicleLook.minZoom || source.showsAtAnyZoom || source.focusedVehicle != nil
    }

    private func layoutChanged(_ ids: Set<String>) { source.layout.keep(ids) }

    private func wake() {
        guard wanted, let surface else { rest(); return }
        if ground == nil {
            let g = surface.ground(band: .vehicles)
            for l in [letters, bodies, rings, badges] { g.content.addSublayer(l) }
            g.elements = { [weak self] in self?.spoken() ?? [] }
            ground = g
        }
        guard link == nil else { return }
        let l = CADisplayLink(target: Tick { [weak self] in self?.tick($0) }, selector: #selector(Tick.fire(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
        drawnAt = 0
    }

    /// Nothing to move: no display link, nothing on the map.
    private func rest() {
        link?.invalidate()
        link = nil
        glyphs.values.forEach { $0.remove() }
        glyphs = [:]
        letters.sublayers = nil
        ground?.close()
        ground = nil
    }

    private final class Tick: NSObject {
        private let run: (CADisplayLink) -> Void
        init(_ run: @escaping (CADisplayLink) -> Void) { self.run = run }
        @objc func fire(_ l: CADisplayLink) { run(l) }
    }

    private func tick(_ l: CADisplayLink) {
        guard let surface else { return }
        let now = CACurrentMediaTime()
        // (drawn with the map already this frame)
        if now - drawnFrame < l.duration * 0.5 { return }
        let speed = fastest / max(surface.camera.metresPerPoint, 1e-6)
        guard VehicleLook.due(since: now - drawnAt, pointsPerSecond: speed, tilted: surface.camera.pitch > 3, free: source.focusedVehicle != nil) else { return }
        draw(moving: false)
    }

    // MARK: Drawing

    private func draw(moving: Bool) {
        guard let surface, let ground, let origin = ground.origin else { return }
        let state = Self.signs.beginInterval("draw"), start = CACurrentMediaTime()
        defer { Self.signs.endInterval("draw", state); lastCost = CACurrentMediaTime() - start }
        drawnAt = start
        let camera = surface.camera, zoom = camera.zoom, screen = surface.bounds, project = surface.projection(), list = source.vehicles
        source.layout.step(list, at: source.engineNow(), clock: start) { screen.insetBy(dx: -screen.width, dy: -screen.height).contains(project.point($0)) }
        if !moving || abs(zoom - artZoom) > 0.7 { artZoom = (zoom * 4).rounded() / 4 }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        fastest = 0
        var seen = Set<String>()
        let scene = Scene(theme: surface.theme, camera: camera, project: project, origin: origin, artZoom: artZoom, focus: source.focusedVehicle,
                          open: source.openVehicle, stale: source.isStale)
        if zoom < VehicleLook.bodyZoom {
            let near = screen.insetBy(dx: -60, dy: -60)
            for v in list {
                guard let s = source.layout.shown[v.id] else { continue }
                let p = project.point(s.coordinate)
                guard near.contains(p) else { continue }
                fastest = max(fastest, s.speed)
                seen.insert(v.id)
                glyph(v.id).badge(v, at: p, scene)
            }
        } else {
            let perMetre = 1 / camera.metresPerPoint
            let placed = source.layout.place(list, clock: start) { c, reach in
                let p = project.point(c), pad = 60 + reach * perMetre
                if screen.insetBy(dx: -pad, dy: -pad).contains(p) { return .yes }
                return screen.insetBy(dx: -screen.width, dy: -screen.height).contains(p) ? .near : .no
            }
            for p in placed {
                fastest = max(fastest, p.speed)
                seen.insert(p.vehicle.id)
                glyph(p.vehicle.id).body(p, scene)
            }
        }
        for (id, g) in glyphs where !seen.contains(id) {
            g.remove()
            glyphs[id] = nil
        }
        drawSectors(scene)
    }

    private func glyph(_ id: String) -> VehicleGlyph {
        if let g = glyphs[id] { return g }
        let g = VehicleGlyph(bodies: bodies, rings: rings, badges: badges)
        glyphs[id] = g
        return g
    }

    /// From close, the sectors of the platform the followed (or open) train is coming to, or stands at.
    private func drawSectors(_ s: Scene) {
        var out: [(String, CGPoint)] = []
        if s.camera.zoom >= 17, let id = s.focus ?? s.open, let shown = source.layout.shown[id], shown.hop.mode == .rail,
           LiveGeo.distM(shown.coordinate, shown.hop.to) <= 90 {
            out = source.sectors(at: shown.hop.to).map { ($0.letter, s.point($0.coordinate)) }
        }
        while (letters.sublayers?.count ?? 0) > out.count { letters.sublayers?.last?.removeFromSuperlayer() }
        for (n, (letter, p)) in out.enumerated() {
            let l = letters.sublayers.flatMap { n < $0.count ? $0[n] : nil } ?? { let l = CALayer(); letters.addSublayer(l); return l }()
            VehicleGlyph.show(MapNameStyle(size: 12, weight: .bold).image(letter, s.theme), on: l, at: p)
        }
    }

    /// What a frame's vehicles are drawn with.
    struct Scene {
        var theme: MapTheme, camera: MapCameraFrame, project: MapProjection, origin: CGPoint, artZoom: Double
        var focus: String?, open: String?, stale: Bool

        /// On the ground's content.
        func point(_ c: CLLocationCoordinate2D) -> CGPoint { place(project.point(c)) }
        func place(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - origin.x, y: p.y - origin.y) }
        var tilted: Bool { camera.pitch > 3 }
        func isAside(_ id: String) -> Bool { focus != nil && focus != id }
        func alpha(_ v: MapVehicle, faded: Double) -> Double { isAside(v.id) ? 0.3 : stale || !v.live ? faded : 1 }
    }

    #if DEBUG
    /// What is drawn and where its zero lies on the screen, for the tests: MapKit draws nothing offscreen.
    var debugContent: (CALayer, CGPoint)? { ground.flatMap { g in g.origin.map { (g.content, $0) } } }
    #endif

    // MARK: Touch and VoiceOver

    func hits(at point: CGPoint) -> [MapHit<String>] {
        guard let origin = ground?.origin else { return [] }
        let p = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        return glyphs.compactMap { id, g in
            let d = g.distance(to: p)
            return d <= MapTapPicker.reach ? MapHit(rank: .vehicle, distance: d, target: id) : nil
        }
    }

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) { source.vehicleTapped(id) }

    private func spoken() -> [UIAccessibilityElement] {
        guard let surface, let origin = ground?.origin else { return [] }
        return source.vehicles.compactMap { v in
            guard let g = glyphs[v.id] else { return nil }
            let e = SpokenVehicle(accessibilityContainer: surface.host.view) { [weak self, weak surface] in
                guard let self, let surface, let c = source.layout.shown[v.id]?.coordinate else { return }
                surface.host.activated(v.id, of: surface, at: c)
            }
            e.accessibilityLabel = v.headsign.isEmpty ? v.line.label : String(localized: "\(v.line.label) to \(v.headsign)")
            e.accessibilityTraits = .button
            e.accessibilityFrameInContainerSpace = g.box.offsetBy(dx: origin.x, dy: origin.y)
            return e
        }
    }

    private final class SpokenVehicle: UIAccessibilityElement {
        private let open: () -> Void
        init(accessibilityContainer c: Any, open: @escaping () -> Void) {
            self.open = open
            super.init(accessibilityContainer: c)
        }
        override func accessibilityActivate() -> Bool { open(); return true }
    }
}

/// One vehicle's layers.
final class VehicleGlyph {
    private let body = CALayer(), top = CALayer(), badge = CALayer(), sign = CALayer()
    /// The body from below: what joins the parts, their sides, their roofs.
    private let links = CALayer(), walls = CALayer(), roofs = CALayer()
    private var cars: [(layer: CALayer, art: VehicleArt.Car)] = [], joints: [CALayer] = []
    private var ring: CALayer?, dot: CALayer?
    /// Its sides, on a tilted map.
    private var sides: CAShapeLayer?, windows: CAShapeLayer?
    private weak var rings: CALayer?
    private var spans: [(CGPoint, CGPoint)] = [], half = 0.0
    /// The badge's frame on the ground's content.
    private(set) var box = CGRect.zero

    init(bodies: CALayer, rings: CALayer, badges: CALayer) {
        self.rings = rings
        bodies.addSublayer(body)
        for l in [links, walls, roofs] { body.addSublayer(l) }
        badges.addSublayer(top)
        top.addSublayer(badge)
        for l in [body, top] {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.duration = 0.25
            l.add(fade, forKey: "come")
        }
    }

    func remove() {
        body.removeFromSuperlayer()
        top.removeFromSuperlayer()
        ring?.removeFromSuperlayer()
    }

    /// Other colours: every picture is drawn anew.
    func forget() { clearBody() }

    private func clearBody() {
        for l in [links, walls, roofs] { l.sublayers = nil }
        (cars, joints, dot, sides, windows) = ([], [], nil, nil, nil)
    }

    static func show(_ image: UIImage, on l: CALayer, at p: CGPoint, scale: CGFloat = 1) {
        let cg = image.cgImage
        if l.contents as! CGImage? !== cg { l.contents = cg; l.contentsScale = image.scale }
        l.bounds = CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
        l.position = p
    }

    // MARK: From further away

    func badge(_ v: MapVehicle, at p: CGPoint, _ s: VehicleLayer.Scene) {
        if !cars.isEmpty || dot != nil { clearBody() }
        let c = s.place(p), scale = VehicleLook.badgeScale(s.camera.zoom), icon = MapIcon.vehicle(v.line, labelled: false, extra: v.extra)
        Self.show(icon.image(s.theme), on: badge, at: c, scale: scale)
        sign.removeFromSuperlayer()
        top.opacity = Float(s.alpha(v, faded: 0.45))
        top.zPosition = s.focus == v.id || s.open == v.id ? 1 : 0
        let r = icon.size.width * scale / 2
        (spans, half) = ([(c, c)], r)
        box = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
        setRing(s.focus == v.id || s.open == v.id ? r + 6 : nil, at: c, color(v, s))
    }

    private func color(_ v: MapVehicle, _ s: VehicleLayer.Scene) -> UInt32 {
        let c = LineColors.color(for: v.line)
        return s.theme.dark ? c.darkLine : c.bg
    }

    private func setRing(_ radius: CGFloat?, at c: CGPoint, _ color: UInt32) {
        guard let radius else { ring?.removeFromSuperlayer(); ring = nil; return }
        let l = ring ?? { let l = CALayer(); l.borderWidth = 2.5; rings?.addSublayer(l); ring = l; return l }()
        let ink = UIColor(hex: color)
        l.backgroundColor = ink.withAlphaComponent(0.16).cgColor
        l.borderColor = ink.withAlphaComponent(0.9).cgColor
        l.bounds = CGRect(x: 0, y: 0, width: 2 * radius + 2.5, height: 2 * radius + 2.5)
        l.cornerRadius = radius + 1.25
        l.position = c
    }

    // MARK: True to size

    func body(_ p: VehicleLayout.Placed, _ s: VehicleLayer.Scene) {
        let v = p.vehicle, make = v.make, zoom = s.camera.zoom, perMetre = 1 / s.camera.metresPerPoint
        let W = CGFloat(VehicleLook.width(make, zoom: zoom, pointsPerMetre: perMetre)), fill = color(v, s)
        let marked = s.focus == v.id || s.open == v.id
        body.opacity = Float(s.alpha(v, faded: 0.55))
        var centre = s.point(p.shown.coordinate), lift = W / 2
        if let parts = p.cars {
            if dot != nil || cars.count != parts.count { clearBody() }
            centre = draw(parts, under: p.tunnel, v, W: W, fill: fill, doors: marked && zoom >= 17, s)
            if s.tilted { lift = 2 }
        } else {
            if dot == nil { clearBody(); let l = CALayer(); roofs.addSublayer(l); dot = l }
            let r = W * 0.8
            dot?.bounds = CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r)
            dot?.cornerRadius = r
            dot?.position = centre
            dot?.backgroundColor = UIColor(hex: fill).cgColor
            dot?.borderColor = UIColor(hex: VehicleLook.shade(fill, 0.55)).cgColor
            dot?.borderWidth = 1.2
            (spans, half) = ([(centre, centre)], r)
        }
        setRing(marked ? max(16, W * 1.6) : nil, at: centre, fill)
        top.isHidden = s.isAside(v.id)
        top.opacity = s.stale || !v.live ? 0.7 : 1
        top.zPosition = marked ? 1 : 0
        label(v, above: CGPoint(x: centre.x, y: centre.y - lift), s)
    }

    private func label(_ v: MapVehicle, above p: CGPoint, _ s: VehicleLayer.Scene) {
        let zoom = s.camera.zoom, icon = MapIcon.vehicle(v.line, labelled: zoom >= 16, extra: v.extra), scale: CGFloat = zoom >= 18 ? 0.95 : 0.8
        let size = CGSize(width: icon.size.width * scale, height: icon.size.height * scale)
        box = CGRect(x: p.x - size.width / 2, y: p.y - 6 - size.height, width: size.width, height: size.height)
        Self.show(icon.image(s.theme), on: badge, at: CGPoint(x: box.midX, y: box.midY), scale: scale)
        guard zoom >= 17, !v.headsign.isEmpty else { sign.removeFromSuperlayer(); return }
        if sign.superlayer == nil { top.addSublayer(sign) }
        let image = MapNameStyle(size: 11, weight: .semibold, maxWidth: 160).image("→ \(v.headsign)", s.theme)
        Self.show(image, on: sign, at: CGPoint(x: box.midX, y: box.minY - 2 - image.size.height / 2))
    }

    /// Lays each part along its stretch of the way; returns the middle of the vehicle on the screen.
    private func draw(_ parts: [(CLLocationCoordinate2D, CLLocationCoordinate2D)], under: [Bool], _ v: MapVehicle, W: CGFloat, fill: UInt32, doors: Bool, _ s: VehicleLayer.Scene) -> CGPoint {
        let make = v.make, n = parts.count, artMetre = 1 / MapZoom.metresPerPoint(zoom: s.artZoom, latitude: s.camera.center.latitude)
        let artW = (CGFloat(VehicleLook.width(make, zoom: s.artZoom, pointsPerMetre: artMetre)) * 2).rounded() / 2
        let widthM = Double(W) * s.camera.metresPerPoint
        let up = s.tilted ? CGFloat((make.road ? 3.1 : v.hop.mode == .tram ? 3.4 : 4.1) * min(2, widthM / make.width) * sin(s.camera.pitch * .pi / 180)) : 0
        let hulls = s.tilted ? CGMutablePath() : nil, glass = s.tilted ? CGMutablePath() : nil
        spans = []
        half = W / 2 + 2
        var start = 0.0
        for (i, (a, b)) in parts.enumerated() {
            let length = make.parts[i]
            defer { start += length + make.gap }
            var p = s.point(a), q = s.point(b)
            let dx = q.x - p.x, dy = q.y - p.y, l = max(hypot(dx, dy), 0.01)
            var side = CGVector(dx: -dy / l * W, dy: dx / l * W) // (to its right, as wide as it is)
            if s.tilted {
                let h = LiveGeo.bearing(a, b) * .pi / 180, r = s.point(LiveGeo.offset(a, east: cos(h) * widthM, north: -sin(h) * widthM))
                side = CGVector(dx: r.x - p.x, dy: r.y - p.y)
                // how large a metre is here, across the screen: nearer ones are larger
                let e = s.camera.heading * .pi / 180, across = s.point(LiveGeo.offset(a, east: cos(e) * 10, north: -sin(e) * 10))
                let lift = up * hypot(across.x - p.x, across.y - p.y) / 10
                func corner(_ c: CGPoint, _ k: CGFloat, _ h: CGFloat) -> CGPoint { CGPoint(x: c.x + side.dx * k, y: c.y + side.dy * k - lift * h) }
                hulls?.addLines(between: VehicleArt.hull([p, q].flatMap { c in [-0.5, 0.5].flatMap { k in [corner(c, k, 0), corner(c, k, 1)] } }))
                hulls?.closeSubpath()
                let near: CGFloat = side.dy >= 0 ? 0.5 : -0.5 // the side one sees
                func along(_ t: CGFloat, _ h: CGFloat) -> CGPoint { corner(CGPoint(x: p.x + dx * t, y: p.y + dy * t), near, h) }
                glass?.addLines(between: [along(0.06, 0.45), along(0.94, 0.45), along(0.94, 0.82), along(0.06, 0.82)])
                glass?.closeSubpath()
                p.y -= lift
                q.y -= lift
            }
            spans.append((p, q))
            let artL = max(1, (CGFloat(length * artMetre) * 2).rounded() / 2)
            let art = VehicleArt.Car(fill: fill, length: artL, width: artW, front: i == n - 1, back: i == 0 && make.cabs == 2, dark: s.theme.dark,
                                     tunnel: i < under.count && under[i], doors: doors ? make.doors.filter { $0 >= start && $0 <= start + length }.map { CGFloat(($0 - start) / length) * artL } : [])
            if i >= cars.count {
                let l = CALayer()
                l.allowsEdgeAntialiasing = true
                roofs.addSublayer(l)
                cars.append((l, art))
                set(l, art)
            } else if cars[i].art != art {
                cars[i].art = art
                set(cars[i].layer, art)
            }
            let c = cars[i].layer
            c.position = CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2)
            c.setAffineTransform(CGAffineTransform(a: (q.x - p.x) / artL, b: (q.y - p.y) / artL, c: side.dx / artW, d: side.dy / artW, tx: 0, ty: 0))
        }
        for i in 1..<max(n, 1) { // what joins the parts
            if joints.count < i {
                let l = CALayer()
                links.addSublayer(l)
                joints.append(l)
            }
            let j = joints[i - 1], a = spans[i - 1].1, b = spans[i].0
            j.backgroundColor = UIColor(hex: s.theme.dark ? 0x3A4049 : 0x59606B).cgColor
            j.bounds = CGRect(x: 0, y: 0, width: hypot(b.x - a.x, b.y - a.y) + 1, height: W * 0.74)
            j.position = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            j.setAffineTransform(CGAffineTransform(rotationAngle: atan2(b.y - a.y, b.x - a.x)))
        }
        setSides(hulls, glass, fill, s)
        let k = n / 2, (a, b) = n % 2 == 1 ? spans[k] : (spans[k - 1].1, spans[k].0)
        return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }

    private func set(_ l: CALayer, _ art: VehicleArt.Car) {
        let image = VehicleArt.image(art)
        l.contents = image.cgImage
        l.contentsScale = image.scale
        l.bounds = CGRect(origin: .zero, size: image.size)
    }

    private func setSides(_ hulls: CGPath?, _ glass: CGPath?, _ fill: UInt32, _ s: VehicleLayer.Scene) {
        guard let hulls, let glass else {
            sides?.removeFromSuperlayer()
            windows?.removeFromSuperlayer()
            (sides, windows) = (nil, nil)
            return
        }
        func shape(_ was: CAShapeLayer?) -> CAShapeLayer {
            if let was { return was }
            let l = CAShapeLayer()
            walls.addSublayer(l)
            return l
        }
        let side = shape(sides), pane = shape(windows)
        side.path = hulls
        side.fillColor = UIColor(hex: VehicleLook.shade(fill, 0.72)).cgColor
        side.strokeColor = UIColor(hex: VehicleLook.shade(fill, 0.55)).cgColor
        side.lineWidth = 1
        side.lineJoin = .round
        pane.path = glass
        pane.fillColor = UIColor(hex: s.theme.dark ? 0x9FC3EA : 0x1C2A3D).cgColor
        (sides, windows) = (side, pane)
    }

    /// Points from `p` to its body or badge.
    func distance(to p: CGPoint) -> Double {
        var d = top.isHidden ? .infinity : MapTapPicker.distance(p, to: box)
        for (a, b) in spans { d = min(d, max(0, MapTapPicker.distance(p, toLine: [a, b]) - half)) }
        return d
    }
}
