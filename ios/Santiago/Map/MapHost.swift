import CoreLocation
import MapKit
import SwiftUI
import UIKit

/// The map view itself: the one place that talks to `MKMapView`. `MapModel` tells it where to go, layers what to draw; it
/// tells them what the map shows and what the traveller did to it.
final class MapHost: NSObject {
    unowned let model: MapModel
    let view = MapCanvasView()
    private(set) var theme: MapTheme
    private(set) var frame: MapCameraFrame
    private(set) var isReady = false

    private var surfaces: [MapSurface] = []
    /// Each level's shapes, lowest first, as they lie on the map.
    private var placed: [MKOverlayLevel: [PlacedShape]] = [:]
    private var byOverlay: [ObjectIdentifier: PlacedShape] = [:]
    private var quiet: Set<ObjectIdentifier> = []
    private var stops: [ObjectIdentifier: MapStops] = [:]

    init(model: MapModel) {
        self.model = model
        theme = MapTheme(dark: false, satellite: model.style == .satellite, textScale: 1)
        frame = MapCameraFrame(center: model.start.center, zoom: model.start.zoom, heading: 0, pitch: 0, metresPerPoint: 1)
        super.init()
        view.delegate = self
        view.insetsLayoutMarginsFromSafeArea = false
        view.preservesSuperviewLayoutMargins = false
        view.layoutMargins = model.insets
        view.tintColor = UIColor(Palette.accent) // (the location's dot)
        view.showsCompass = false // (MapControls has it, with the other buttons)
        view.showsScale = true
        view.isPitchEnabled = true
        view.selectableMapFeatures = []
        view.showsUserLocation = model.showsUser
        // Switzerland and round it, wide enough for a journey from abroad
        let world = GeoBox(west: 0, south: 40, east: 17, north: 53)
        view.cameraBoundary = MKMapView.CameraBoundary(coordinateRegion: MKCoordinateRegion(
            center: world.center, span: MKCoordinateSpan(latitudeDelta: world.north - world.south, longitudeDelta: world.east - world.west)))
        view.register(MarkerView.self, forAnnotationViewWithReuseIdentifier: MarkerView.reuse)
        view.register(GroundView.self, forAnnotationViewWithReuseIdentifier: GroundView.reuse)
        view.onLayout = { [weak self] in self?.laidOut() }
        view.registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) { [weak self] (_: MapCanvasView, _) in
            self?.refreshTheme()
        }
        addGestures()
        theme = readTheme()
        configure()
    }

    // MARK: Size and insets

    /// The part of the map nothing covers.
    var freeRect: CGRect { view.bounds.inset(by: view.layoutMargins) }
    private var middle: CGPoint { CGPoint(x: freeRect.midX, y: freeRect.midY) }
    /// Metres from the camera to the middle; on the way somewhere, those it will end at. (Not worked out from what a point
    /// of the screen measures: tilted, that differs from place to place.)
    var distance: Double { view.camera.centerCoordinateDistance }

    private var laidSize = CGSize.zero

    private func laidOut() {
        guard view.bounds.height > 0, view.bounds.size != laidSize else { return }
        let first = !isReady
        let keep = first ? model.start.center : viewport?.center ?? frame.center, zoom = first ? model.start.zoom : viewport?.zoom ?? frame.zoom
        laidSize = view.bounds.size
        let far = MapZoom.distance(zoom: MapZoom.min, latitude: 47, height: laidSize.height)
        view.cameraZoomRange = MKMapView.CameraZoomRange(maxCenterCoordinateDistance: far)
        guard first else { // the phone was turned
            if model.follow != .none { applyFollow(animated: false); return }
            if let move, move.end > CACurrentMediaTime() { perform(move.make, duration: move.end - CACurrentMediaTime(), curve: move.curve); return }
            place(camera(center: keep, zoom: zoom, heading: view.camera.heading, pitch: view.camera.pitch))
            return
        }
        refreshTheme()
        place(camera(center: keep, zoom: zoom))
        isReady = true
        readFrame()
        model.ready()
        for s in surfaces { s.layer?.attach(to: s) }
        settleSoon()
    }

    func insetsChanged() {
        guard isReady else { view.layoutMargins = model.insets; return }
        let keep = frame.center, was = view.layoutMargins
        view.layoutMargins = model.insets
        // A move under way goes on, to where its middle is now.
        if let move, move.end > CACurrentMediaTime() + 0.05 { perform(move.make, duration: move.end - CACurrentMediaTime(), curve: move.curve); return }
        if model.follow != .none { return } // (MapKit keeps the dot in the middle by itself)
        // What was in the middle stays there: with the finger on the sheet at once, else as smoothly as the sheet.
        let jump = abs(model.insets.bottom - was.bottom) + abs(model.insets.top - was.top)
        let to = MKMapCamera(lookingAtCenter: keep, fromDistance: distance, pitch: view.camera.pitch, heading: view.camera.heading)
        if jump > 40, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.35, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { self.view.camera = to }
        } else {
            place(to)
        }
    }

    // MARK: Moving the camera

    private struct Move { var make: () -> MKMapCamera; var end: CFTimeInterval; var curve: MapModel.Curve }
    private var move: Move?

    private func camera(center: CLLocationCoordinate2D, zoom: Double, heading: Double = 0, pitch: Double = 0) -> MKMapCamera {
        MKMapCamera(lookingAtCenter: center, fromDistance: MapZoom.distance(zoom: zoom, latitude: center.latitude, height: view.bounds.height),
                    pitch: pitch, heading: heading)
    }

    private func place(_ c: MKMapCamera) { view.setCamera(c, animated: false) }

    /// - Parameter make: the camera to end at, worked out anew when the insets change on the way
    func go(duration: TimeInterval, curve: MapModel.Curve, _ make: @escaping () -> MKMapCamera) {
        if model.follow != .none {
            view.setUserTrackingMode(.none, animated: false)
            model.followEnded(.none)
        }
        perform(make, duration: duration, curve: curve)
    }

    /// Fingers move the map now.
    private var isHeld: Bool { [pan, pinch, turn].contains { $0.state == .began || $0.state == .changed } }

    private func perform(_ make: @escaping () -> MKMapCamera, duration: TimeInterval, curve: MapModel.Curve) {
        // What follows something waits while the traveller zooms: the next second it goes on from there.
        if curve == .linear, isHeld { return }
        let to = make()
        guard duration > 0, !UIAccessibility.isReduceMotionEnabled || curve == .linear else { move = nil; place(to); return }
        move = Move(make: make, end: CACurrentMediaTime() + duration, curve: curve)
        let metres = MKMapPoint(frame.center).distance(to: MKMapPoint(to.centerCoordinate))
        let screens = metres / max(frame.metresPerPoint * view.bounds.height, 1)
        let zoomed = abs(log2(max(to.centerCoordinateDistance, 1) / max(distance, 1)))
        if curve == .smooth, screens > 3 || zoomed > 4 {
            // Far away: MapKit's own flight, which does not draw all that lies between.
            view.setCamera(to, animated: true)
            return
        }
        let options: UIView.AnimationOptions = [curve == .linear ? .curveLinear : .curveEaseInOut, .allowUserInteraction, .beginFromCurrentState]
        UIView.animate(withDuration: duration, delay: 0, options: options) { self.view.camera = to }
    }

    /// The camera for what a caller gave, the rest as it is now.
    func move(center: CLLocationCoordinate2D?, zoom: Double?, distance: Double?, heading: Double?, pitch: Double?,
              duration: TimeInterval, curve: MapModel.Curve) {
        let c = center ?? frame.center, h = heading ?? view.camera.heading, p = pitch ?? view.camera.pitch
        let height = view.bounds.height, from = distance ?? self.distance
        let z = zoom ?? MapZoom.zoom(distance: from, latitude: c.latitude, height: height)
        go(duration: duration, curve: curve) { [unowned self] in camera(center: c, zoom: min(max(z, MapZoom.min), MapZoom.max), heading: h, pitch: p) }
    }

    func fit(_ box: GeoBox, maxZoom: Double, padding: CGFloat, duration: TimeInterval) {
        go(duration: duration, curve: .smooth) { [unowned self] in
            let free = freeRect.insetBy(dx: padding, dy: padding)
            let to = MapFit.camera(for: box, width: max(free.width, 80), height: max(free.height, 80), maxZoom: maxZoom)
            return camera(center: to.center, zoom: to.zoom)
        }
    }

    // MARK: Following

    func followChanged() {
        guard view.userTrackingMode != followMode else { return }
        move = nil
        applyFollow(animated: true)
    }

    private var followMode: MKUserTrackingMode { switch model.follow { case .none: .none; case .location: .follow; case .heading: .followWithHeading } }
    private func applyFollow(animated: Bool) { view.setUserTrackingMode(followMode, animated: animated) }

    func userChanged() { view.showsUserLocation = model.showsUser }

    // MARK: What it looks like

    private func readTheme() -> MapTheme {
        let scale = UIFontMetrics(forTextStyle: .caption1).scaledValue(for: 100, compatibleWith: view.traitCollection) / 100
        return MapTheme(dark: view.traitCollection.userInterfaceStyle == .dark, satellite: model.style == .satellite, textScale: min(max(scale, 0.9), 1.5))
    }

    private func refreshTheme() {
        let now = readTheme()
        guard now != theme else { return }
        theme = now
        for p in byOverlay.values { p.style(theme: theme, zoom: frame.zoom) }
        for s in surfaces { for a in s.markers.values { markerView(a)?.update(theme: theme, heading: frame.heading, animated: false) } }
        for s in surfaces { s.layer?.themeChanged(theme) }
        namesSoon()
    }

    func styleChanged() {
        configure()
        refreshTheme()
    }

    /// Apple's places that say where you are and do not compete with ours: no stops (we draw them), no shops or restaurants.
    private static let landmarks = MKPointOfInterestFilter(including: [
        .park, .nationalPark, .beach, .marina, .campground, .castle, .fortress, .landmark, .nationalMonument, .museum, .theater, .musicVenue,
        .stadium, .university, .library, .zoo, .aquarium, .amusementPark, .fairground, .planetarium, .airport, .hospital, .conventionCenter,
    ])

    private func configure() {
        switch model.style {
        case .standard:
            let c = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: quiet.isEmpty ? .default : .muted)
            c.pointOfInterestFilter = Self.landmarks
            c.showsTraffic = false
            view.preferredConfiguration = c
        case .satellite:
            let c = MKHybridMapConfiguration(elevationStyle: .realistic)
            c.pointOfInterestFilter = Self.landmarks
            c.showsTraffic = false
            view.preferredConfiguration = c
        }
        optionsChanged()
    }

    func optionsChanged() {
        view.showsBuildings = model.buildings // (a new configuration brings them back)
        view.isRotateEnabled = model.turns
    }

    func setQuiet(_ on: Bool, by surface: MapSurface) {
        let was = quiet.isEmpty
        if on { quiet.insert(ObjectIdentifier(surface)) } else { quiet.remove(ObjectIdentifier(surface)) }
        if was != quiet.isEmpty { configure() }
    }

    func setStops(_ left: MapStops?, by surface: MapSurface) {
        stops[ObjectIdentifier(surface)] = left
        model.stopsAsked(stops.values.min() ?? .all)
    }

    // MARK: Layers

    func attach(_ layer: MapLayer) {
        let s = MapSurface(host: self, layer: layer)
        surfaces.append(s)
        if isReady {
            layer.attach(to: s)
            if let v = model.viewport { layer.cameraSettled(v) }
        }
    }

    func detach(_ layer: MapLayer) {
        guard let k = surfaces.firstIndex(where: { $0.layer === layer }) else { return }
        let s = surfaces.remove(at: k)
        layer.detach()
        s.close()
    }

    // MARK: Markers

    func markerView(_ a: MarkerAnnotation) -> MarkerView? { view.view(for: a) as? MarkerView }

    func setMarkers(_ list: [MapMarker], of s: MapSurface, moving: TimeInterval) { MapCost.time("markers") { change(list, of: s, moving: moving) } }

    private func change(_ list: [MapMarker], of s: MapSurface, moving: TimeInterval) {
        var gone = Set(s.markers.keys), new: [MarkerAnnotation] = [], glide: [(MarkerAnnotation, CLLocationCoordinate2D)] = []
        var changed = false
        for m in list {
            gone.remove(m.id)
            guard let a = s.markers[m.id] else {
                let a = MarkerAnnotation(m, surface: s, zoom: frame.zoom)
                s.markers[m.id] = a
                new.append(a)
                continue
            }
            let old = a.marker
            guard old != m else { continue }
            changed = true
            a.marker = m
            a.zoomed(frame.zoom)
            if old.coordinate.latitude != m.coordinate.latitude || old.coordinate.longitude != m.coordinate.longitude { glide.append((a, m.coordinate)) }
            var look = old
            look.coordinate = m.coordinate
            if look != m { markerView(a)?.update(theme: theme, heading: frame.heading, animated: true) }
        }
        self.glide(glide, moving)
        if !gone.isEmpty { remove(gone.compactMap { s.markers.removeValue(forKey: $0) }) }
        if !new.isEmpty { view.addAnnotations(new) }
        if changed || !gone.isEmpty || !new.isEmpty { namesSoon() }
    }

    func moveMarkers(_ to: [String: CLLocationCoordinate2D], of s: MapSurface, moving: TimeInterval) {
        glide(to.compactMap { id, c in
            guard let a = s.markers[id] else { return nil }
            a.marker.coordinate = c
            return (a, c)
        }, moving)
    }

    private func glide(_ list: [(MarkerAnnotation, CLLocationCoordinate2D)], _ duration: TimeInterval) {
        guard !list.isEmpty else { return }
        guard duration > 0 else { for (a, c) in list { a.coordinate = c }; return }
        UIView.animate(withDuration: duration, delay: 0, options: [.curveLinear, .allowUserInteraction]) { for (a, c) in list { a.coordinate = c } }
    }

    private func remove(_ list: [MarkerAnnotation]) {
        let views = list.count <= 80 ? list.compactMap { markerView($0) } : []
        guard !views.isEmpty else { view.removeAnnotations(list); return }
        UIView.animate(withDuration: 0.15, delay: 0, options: .allowUserInteraction) { for v in views { v.alpha = 0 } } completion: { _ in
            self.view.removeAnnotations(list)
        }
    }

    // MARK: Names

    private var namesQueued = false
    private var namesZoom = 0.0, namesAt: CFTimeInterval = 0

    private func namesSoon() {
        guard !namesQueued else { return }
        namesQueued = true
        Task { @MainActor in
            if self.isMoving { try? await Task.sleep(for: .milliseconds(16)) }
            self.namesQueued = false
            self.placeNames()
        }
    }

    /// Shows the names that have room, the most important first.
    private func placeNames() {
        guard isReady else { return }
        MapCost.time("names") { layOutNames() }
    }

    private func layOutNames() {
        namesZoom = frame.zoom
        namesAt = CACurrentMediaTime()
        let seen = view.bounds.insetBy(dx: -60, dy: -60), until = namesAt + 0.004
        var later = false
        var items: [MapLabelLayout.Item] = [], owners: [MarkerAnnotation] = []
        for s in surfaces {
            for a in s.markers.values where a.isThere {
                let p = view.convert(a.coordinate, toPointTo: view)
                guard seen.contains(p) else { continue }
                let m = a.marker
                let icon = a.iconRect(at: p)
                var places: [CGRect] = []
                if let name = m.name {
                    // (many new names at once are measured over several frames)
                    guard let size = m.nameStyle.size(name, theme, orMeasure: CACurrentMediaTime() < until) else { later = true; continue }
                    places = m.nameStyle.sides.map { MarkerAnnotation.nameRect($0, icon: icon, size: size) }
                }
                let priority = (m.selected ? -1e9 : 0) - Double(m.band.rawValue) * 1e6 + m.importance
                items.append(.init(priority: priority, icon: icon, places: places, always: m.selected))
                owners.append(a)
            }
        }
        let sides = MapLabelLayout.place(items)
        for (a, side) in zip(owners, sides) where a.nameSide != side {
            guard side == nil || CACurrentMediaTime() < until + 0.004 else { later = true; continue }
            a.nameSide = side
            markerView(a)?.placeName(theme: theme, animated: true)
        }
        if later { namesSoon() }
    }

    // MARK: Shapes

    private func key(_ s: MapShape) -> Double { Double(s.band.rawValue) * 1e6 + s.order }

    func setShapes(_ list: [MapShape], of s: MapSurface) {
        var gone = Set(s.shapes.keys)
        for shape in list {
            gone.remove(shape.id)
            var old = s.shapes[shape.id]
            if let p = old {
                if p.shape == shape { continue }
                if p.shape.band == shape.band, p.shape.order == shape.order, p.shape.aboveLabels == shape.aboveLabels, p.shape.sameWay(as: shape) {
                    p.update(shape, theme: theme, zoom: frame.zoom)
                    continue
                }
            }
            if case .tiles(let t) = shape.geometry, let was = old, was.overlay === t { lift(was); old = nil } // (MapKit has an overlay once)
            let p = PlacedShape(shape, surface: s, theme: theme, zoom: frame.zoom)
            s.shapes[shape.id] = p
            byOverlay[ObjectIdentifier(p.overlay)] = p
            let level: MKOverlayLevel = shape.aboveLabels ? .aboveLabels : .aboveRoads
            let at = placed[level, default: []].firstIndex { key($0.shape) > key(shape) } ?? placed[level, default: []].count
            placed[level, default: []].insert(p, at: at)
            if p.overlay is MapTiles { _ = connection }
            view.insertOverlay(p.overlay, at: at, level: level)
            if let old { lift(old) } // (after the new one is there: no frame without either)
        }
        for id in gone { if let p = s.shapes.removeValue(forKey: id) { lift(p) } }
    }

    /// Fetches the tiles that did not come while there was no connection, once there is one.
    private lazy var connection: ConnectionWatch = {
        let c = ConnectionWatch()
        c.cameBack = { [weak self] in self?.byOverlay.values.forEach { $0.fetchMissed() } }
        return c
    }()

    private func lift(_ p: PlacedShape) {
        let level: MKOverlayLevel = p.shape.aboveLabels ? .aboveLabels : .aboveRoads
        placed[level]?.removeAll { $0 === p }
        view.removeOverlay(p.overlay)
        byOverlay[ObjectIdentifier(p.overlay)] = nil
    }

    // MARK: The camera moves and comes to rest

    private var settling: Task<Void, Never>?
    /// What the map showed when it last came to rest.
    private(set) var viewport: MapViewport?

    /// The camera is on its way, or came to rest a moment ago.
    private(set) var isMoving = false

    /// Where places are on the screen this moment.
    func projection() -> MapProjection? {
        MapProjection(round: view.convert(middle, toCoordinateFrom: view), reach: 60 * frame.metresPerPoint) { view.convert($0, toPointTo: view) }
    }

    /// Where the camera is this moment (MapKit's `camera` already says where an animation will end).
    private func readFrame() {
        let m = middle, half = 40.0
        let c = view.convert(m, toCoordinateFrom: view)
        let a = MKMapPoint(view.convert(CGPoint(x: m.x - half, y: m.y), toCoordinateFrom: view))
        let b = MKMapPoint(view.convert(CGPoint(x: m.x + half, y: m.y), toCoordinateFrom: view))
        guard CLLocationCoordinate2DIsValid(c) else { return }
        let points = hypot(b.x - a.x, b.y - a.y)
        guard points > 0, points.isFinite else { return }
        let mpp = points * MKMetersPerMapPointAtLatitude(c.latitude) / (2 * half)
        var heading = atan2(b.y - a.y, b.x - a.x) * 180 / .pi
        if heading < -0.05 { heading += 360 } else if heading < 0 { heading = 0 }
        // (tilted, a point is as large as the zoom says only where the camera looks straight at: in the middle of the whole view)
        let seen = MapProjection(round: c, reach: 60 * mpp) { view.convert($0, toPointTo: view) }?.view(at: CGPoint(x: view.bounds.midX, y: view.bounds.midY))
        let pitch = seen?.pitch ?? 0, size = seen.map { MKMapSize.world.width / $0.world * MKMetersPerMapPointAtLatitude(c.latitude) } ?? mpp
        let zoom = MapZoom.zoom(metresPerPoint: size, latitude: c.latitude)
        // (sent to 17 the camera says 16.99999: rounded, a threshold is met where it was meant)
        frame = MapCameraFrame(center: c, zoom: (zoom * 1000).rounded() / 1000, heading: heading, pitch: pitch, metresPerPoint: mpp)
    }

    private func moved() {
        guard isReady else { return }
        let before = frame
        isMoving = true
        MapCost.time("frame") { readFrame() }
        if abs(frame.zoom - before.zoom) > 0.0005 { MapCost.time("zoom") { zoomed() } }
        if abs(frame.heading - before.heading) > 0.05 {
            for s in surfaces { for a in s.markers.values where a.marker.rotation != nil { markerView(a)?.turned(heading: frame.heading) } }
        }
        MapCost.time("layers") { for s in surfaces { s.layer?.cameraMoved(frame) } }
        model.moveListeners.send(frame)
        if abs(frame.zoom - namesZoom) > 0.2, CACurrentMediaTime() - namesAt > 0.2 { placeNames() }
    }

    private func zoomed() {
        for p in byOverlay.values { p.zoomed(frame.zoom) }
        var some = false
        for s in surfaces {
            for a in s.markers.values {
                let (changed, went) = a.zoomed(frame.zoom)
                if changed { markerView(a)?.zoomed(theme: theme, went: went) }
                some = some || went
            }
        }
        if some { namesSoon() }
    }

    private func settleSoon() {
        settling?.cancel()
        settling = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard let self, !Task.isCancelled else { return }
            settle()
        }
    }

    private func settle() {
        guard isReady else { return }
        if let move, move.end <= CACurrentMediaTime() { self.move = nil }
        isMoving = false
        readFrame()
        // (MapKit's own rectangle leaves out what the margins cover)
        var r = view.visibleMapRect
        let b = view.bounds
        for corner in [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.maxX, y: b.maxY)] {
            let c = view.convert(corner, toCoordinateFrom: view)
            if CLLocationCoordinate2DIsValid(c) { r = r.union(MKMapRect(origin: MKMapPoint(c), size: MKMapSize(width: 0, height: 0))) } // (not the sky)
        }
        let nw = MKMapPoint(x: r.minX, y: r.minY).coordinate, se = MKMapPoint(x: r.maxX, y: r.maxY).coordinate
        let v = MapViewport(center: frame.center, region: view.region, bounds: GeoBox(west: nw.longitude, south: se.latitude, east: se.longitude, north: nw.latitude),
                            zoom: frame.zoom, heading: frame.heading, pitch: frame.pitch, distance: distance, size: view.bounds.size)
        viewport = v
        MapCost.time("settled") {
            model.settled(v)
            for s in surfaces { s.layer?.cameraSettled(v) }
        }
        placeNames()
    }

    // MARK: Touches

    private let tap = UITapGestureRecognizer(), twice = UITapGestureRecognizer(), press = UILongPressGestureRecognizer()
    private let pan = UIPanGestureRecognizer(), pinch = UIPinchGestureRecognizer(), turn = UIRotationGestureRecognizer()
    private var tapCount = 1
    private var said: Set<MapGesture> = []
    private var pitchBefore = 0.0

    private func addGestures() {
        twice.numberOfTapsRequired = 2
        press.minimumPressDuration = 0.5
        press.allowableMovement = 12
        tap.require(toFail: press) // (a press that dropped a pin is not a tap on it too)
        for (g, action) in [(tap, #selector(tapped)), (twice, #selector(tappedTwice)), (press, #selector(pressed)), (pan, #selector(panned)),
                            (pinch, #selector(pinched)), (turn, #selector(turned))] as [(UIGestureRecognizer, Selector)] {
            g.addTarget(self, action: action)
            g.delegate = self
            g.cancelsTouchesInView = false
            view.addGestureRecognizer(g)
        }
    }

    private func say(_ g: MapGesture) {
        guard said.insert(g).inserted else { return } // (once a gesture)
        move = nil
        model.gesture(g)
    }

    @objc private func panned() {
        switch pan.state {
        case .began:
            said = []
            pitchBefore = view.camera.pitch
            if tapCount >= 2 { say(.zoom) } else if pan.numberOfTouches == 1 { say(.pan) }
        case .changed:
            if tapCount >= 2 { return }
            let t = pan.translation(in: view)
            if abs(view.camera.pitch - pitchBefore) > 2 { say(.pitch) } else if hypot(t.x, t.y) > 24, !said.contains(.pitch), !said.contains(.zoom), !said.contains(.rotate) { say(.pan) }
        default: break
        }
    }

    @objc private func pinched() {
        if pinch.state == .began { said.remove(.zoom) }
        if pinch.state == .changed, abs(log2(max(pinch.scale, 0.01))) > 0.08 { say(.zoom) }
    }

    @objc private func turned() {
        if turn.state == .began { said.remove(.rotate) }
        if turn.state == .changed, abs(turn.rotation) > 0.2 { say(.rotate) }
    }

    @objc private func tappedTwice() { said = []; say(.zoom) }

    @objc private func tapped() {
        let p = tap.location(in: view), c = view.convert(p, toCoordinateFrom: view)
        if let pick = model.pickPoint { pick(c); return }
        if let hit = hit(at: p) {
            hit.target.surface.layer?.tapped(hit.target.id, at: c)
        } else {
            model.tapListeners.send(c)
        }
    }

    /// VoiceOver opens something: a tap in the middle of it.
    func activated(_ id: String, of s: MapSurface, at c: CLLocationCoordinate2D) {
        if let pick = model.pickPoint { pick(c) } else { s.layer?.tapped(id, at: c) }
    }

    @objc private func pressed() {
        guard press.state == .began, model.pickPoint == nil else { return }
        UIImpactFeedbackGenerator(style: .medium, view: view).impactOccurred(at: press.location(in: view))
        model.pressListeners.send(view.convert(press.location(in: view), toCoordinateFrom: view))
    }

    private struct Target { var surface: MapSurface; var id: String }

    /// What lies under or near a point of the map.
    private func hit(at p: CGPoint) -> MapHit<Target>? {
        var hits: [MapHit<Target>] = []
        let near = CGRect(x: p.x, y: p.y, width: 0, height: 0).insetBy(dx: -150, dy: -150)
        let ground = MKMapPoint(view.convert(p, toCoordinateFrom: view))
        let perPoint = frame.metresPerPoint * MKMapPointsPerMeterAtLatitude(ground.coordinate.latitude)
        for s in surfaces {
            for a in s.markers.values {
                guard let rank = a.marker.rank, a.isThere else { continue }
                let at = view.convert(a.coordinate, toPointTo: view)
                guard near.contains(at) else { continue }
                let icon = a.iconRect(at: at)
                var d = MapTapPicker.distance(p, to: icon)
                if let name = a.marker.name, let side = a.nameSide, side < a.marker.nameStyle.sides.count {
                    let r = MarkerAnnotation.nameRect(a.marker.nameStyle.sides[side], icon: icon, size: a.marker.nameStyle.image(name, theme).size)
                    d = min(d, MapTapPicker.distance(p, to: r))
                }
                hits.append(MapHit(rank: rank, distance: d, target: Target(surface: s, id: a.marker.id),
                                   z: Double(a.marker.band.zPriority(order: a.marker.selected ? 1 : a.marker.order * 0.9)), centre: hypot(p.x - icon.midX, p.y - icon.midY)))
            }
            for shape in s.shapes.values {
                guard let rank = shape.shape.rank, !shape.isOut else { continue }
                let d = shape.distance(to: ground) / max(perPoint, 1e-9) - shape.shape.width.value(at: frame.zoom) / 2
                hits.append(MapHit(rank: rank, distance: max(0, d), target: Target(surface: s, id: shape.shape.id), z: key(shape.shape), centre: max(0, d)))
            }
            for h in s.layer?.hits(at: p) ?? [] { hits.append(MapHit(rank: h.rank, distance: h.distance, target: Target(surface: s, id: h.target), z: h.z, centre: h.centre)) }
        }
        return MapTapPicker.pick(hits)
    }

    // MARK: The dot's cone

    /// Which way the phone points (degrees from north); nil hides the cone.
    var facing: Double? { didSet { if facing != oldValue { turnCone() } } }
    private weak var cone: UIImageView?

    private func turnCone() {
        guard let cone else { return }
        // (with the map turned the way you face, MapKit draws its own)
        guard let facing, model.follow != .heading else { cone.isHidden = true; return }
        cone.isHidden = false
        cone.transform = CGAffineTransform(rotationAngle: (facing - frame.heading) * .pi / 180)
    }

    private static let conePicture: UIImage = {
        let side: CGFloat = 96, c = CGPoint(x: side / 2, y: side / 2)
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { r in
            let g = r.cgContext, ink = UIColor.black // (tinted where it is shown, so it follows light and dark)
            g.move(to: c)
            g.addArc(center: c, radius: side / 2, startAngle: -.pi / 2 - 0.5, endAngle: -.pi / 2 + 0.5, clockwise: false)
            g.closePath()
            g.clip()
            let colors = [ink.withAlphaComponent(0.55).cgColor, ink.withAlphaComponent(0).cgColor] as CFArray
            if let fade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.2, 1]) {
                g.drawRadialGradient(fade, startCenter: c, startRadius: 0, endCenter: c, endRadius: side / 2, options: [])
            }
        }.withRenderingMode(.alwaysTemplate)
    }()
}

extension MapHost: MKMapViewDelegate {
    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
        moved()
        if facing != nil { turnCone() }
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) { settleSoon() }

    func mapView(_ mapView: MKMapView, didChange mode: MKUserTrackingMode, animated: Bool) {
        model.followEnded(mode == .none ? .none : mode == .follow ? .location : .heading)
        turnCone()
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        if annotation is GroundAnnotation {
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: GroundView.reuse, for: annotation) as? GroundView
            v?.update()
            return v
        }
        guard let a = annotation as? MarkerAnnotation else { return nil } // (the user's dot is MapKit's)
        let v = mapView.dequeueReusableAnnotationView(withIdentifier: MarkerView.reuse, for: a) as? MarkerView
        v?.update(theme: theme, heading: frame.heading, animated: false)
        return v
    }

    func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
        for v in views {
            if let dot = v as? MKUserLocationView {
                dot.canShowCallout = false
                dot.isEnabled = false
                dot.zPriority = MKAnnotationViewZPriority(rawValue: MapBand.user.zPriority(order: 1))
                guard cone == nil || cone?.superview !== dot else { continue }
                let c = UIImageView(image: Self.conePicture)
                c.tintColor = UIColor(Palette.accent)
                c.center = CGPoint(x: dot.bounds.midX, y: dot.bounds.midY)
                c.isHidden = true
                dot.insertSubview(c, at: 0)
                cone = c
                turnCone()
            } else if let m = v as? MarkerView, let alpha = (m.annotation as? MarkerAnnotation)?.alpha {
                m.alpha = 0
                UIView.animate(withDuration: 0.2, delay: 0, options: .allowUserInteraction) { m.alpha = alpha }
            }
        }
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        byOverlay[ObjectIdentifier(overlay)]?.renderer ?? MKOverlayRenderer(overlay: overlay)
    }
}

extension MapHost: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    /// A tap on something opens it at once; on the empty map it waits whether a second one zooms.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        g === tap && other === twice && model.pickPoint == nil && hit(at: g.location(in: view)) == nil
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if g === pan, pan.numberOfTouches == 0 { tapCount = touch.tapCount }
        return true
    }
}

/// `MKMapView` that says when it has been laid out.
final class MapCanvasView: MKMapView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}
