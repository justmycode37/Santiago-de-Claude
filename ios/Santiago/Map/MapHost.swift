import CoreLocation
import MapKit
import MapLibre
import Metal
import UIKit
import os

/// The map view itself: the one place that talks to MapLibre. `MapModel` tells it where to go, layers what to draw; it
/// tells them what the map shows and what the traveller did to it.
final class MapHost: NSObject {
    unowned let model: MapModel
    let view: MapCanvasView
    private(set) var theme: MapTheme
    private(set) var frame: MapCameraFrame
    private(set) var isReady = false
    /// Its model has gone: what is still on its way ends here.
    private var isClosed = false
    func close() {
        (isReady, isClosed) = (false, true)
        settling?.cancel()
        hiding?.cancel()
    }

    private var map: GroundMap { view.map }
    private(set) var surfaces: [MapSurface] = []
    /// All shapes, the lowest first, as they lie on the map.
    private(set) var shapes: [PlacedShape] = []
    private var stops: [ObjectIdentifier: MapStops] = [:]

    init(model: MapModel) {
        self.model = model
        theme = MapTheme(dark: UITraitCollection.current.userInterfaceStyle == .dark, satellite: model.style == .satellite, textScale: 1)
        frame = MapCameraFrame(center: model.start.center, zoom: model.start.zoom, heading: 0, pitch: 0, metresPerPoint: 1)
        ground = MapStyle(theme)
        view = MapCanvasView()
        super.init()
        configure()
        view.cover(ground.ground)
        view.onLayout = { [weak self] in self?.laidOut() }
        map.onFrame = { [weak self] in self?.drawing() }
        view.registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self, UITraitAccessibilityContrast.self]) { [weak self] (_: MapCanvasView, _) in
            self?.refreshTheme()
        }
        for n in [UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] { NotificationCenter.default.addObserver(self, selector: #selector(cameBack), name: n, object: nil) }
        view.handle.onZoom = { [weak self] in self?.zoom(by: $0) }
        view.handle.onMove = { [weak self] in self?.pan($0) ?? false }
        NotificationCenter.default.addObserver(self, selector: #selector(shortOfMemory), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        addGestures()
    }

    private func configure() {
        map.delegate = self
        map.automaticallyAdjustsContentInset = false
        map.contentInset = model.insets
        map.minimumZoomLevel = MapZoom.min
        map.maximumZoomLevel = MapZoom.max
        map.maximumPitch = MapZoom.pitch
        // Switzerland and round it, wide enough for a journey from abroad
        map.maximumScreenBounds = MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: 40, longitude: 0), ne: CLLocationCoordinate2D(latitude: 53, longitude: 17))
        map.preferredFramesPerSecond = .maximum
        map.showsLogoView = false // (`MapCredit` says who it is from, MapControls has the compass)
        map.showsAttributionButton = false
        map.showsCompassView = false
        MLNOfflineStorage.shared.setMaximumAmbientCacheSize(MapStyle.kept) { _ in }
        place(Camera(center: model.start.center, zoom: model.start.zoom, heading: 0, pitch: 0))
        // Views over the map go with it only while MapLibre sends its frames together with UIKit's: it does as long as it has an
        // annotation with a view of its own. This one is never seen.
        let anchor = MLNPointAnnotation()
        anchor.coordinate = model.start.center
        map.addAnnotation(anchor)
        optionsChanged()
        map.styleJSON = ground.json
    }

    // MARK: Size and insets

    /// The part of the map nothing covers.
    var freeRect: CGRect { view.bounds.inset(by: map.contentInset) }
    /// Metres from the camera to the middle; on the way somewhere, those it will end at.
    var distance: Double {
        let to = move.flatMap { $0.end > CACurrentMediaTime() ? $0.make() : nil }
        return MapZoom.distance(zoom: to?.zoom ?? frame.zoom, latitude: to?.center.latitude ?? frame.center.latitude, height: view.bounds.height)
    }

    private var laidSize = CGSize.zero

    private func laidOut() {
        guard view.bounds.height > 0, view.bounds.size != laidSize else { return }
        guard !isClosed else { return }
        let first = !isReady, keep = first ? model.start.center : viewport?.center ?? frame.center, zoom = first ? model.start.zoom : viewport?.zoom ?? frame.zoom
        laidSize = view.bounds.size
        placeCredit()
        guard first else { // the phone was turned
            if model.follow != .none { follow(duration: 0, starting: false); return }
            if let move, move.end > CACurrentMediaTime() { perform(move.make, duration: move.end - CACurrentMediaTime(), curve: move.curve); return }
            place(Camera(center: keep, zoom: zoom, heading: frame.heading, pitch: frame.pitch))
            return
        }
        refreshTheme()
        if MapModel.has3D, world == nil { world = WorldMap(self, device: MTLCreateSystemDefaultDevice()) }
        place(Camera(center: keep, zoom: zoom, heading: 0, pitch: lie(at: zoom)))
        isReady = true
        readFrame()
        model.ready()
        for s in surfaces { s.layer?.attach(to: s) }
        settleSoon()
    }

    func insetsChanged() {
        let was = map.contentInset, now = model.insets
        guard isReady else { map.contentInset = now; return }
        defer { placeCredit() }
        // A move under way goes on, to where its middle is now.
        if let move, move.end > CACurrentMediaTime() + 0.05 {
            map.contentInset = now
            perform(move.make, duration: move.end - CACurrentMediaTime(), curve: move.curve)
            return
        }
        // The sheet has come up after it: the same again in what is free now.
        if let last = lastFit, last.until > CACurrentMediaTime() {
            map.contentInset = now
            perform(last.make, duration: 0.3, curve: .smooth)
            return
        }
        // What was in the middle stays there: with the finger on the sheet at once, else as smoothly as the sheet.
        let jump = abs(now.bottom - was.bottom) + abs(now.top - was.top)
        let softly = jump > 40 && view.window != nil && !UIAccessibility.isReduceMotionEnabled
        insetsEnd = softly ? CACurrentMediaTime() + 0.5 : 0
        map.setContentInset(now, animated: softly, completionHandler: nil)
        if jump <= 40 { moved() }
        settleSoon()
    }

    /// Until when the map may be on its way to new insets.
    private var insetsEnd: CFTimeInterval = 0

    /// A finger comes down: MapLibre stops the camera where it is, whatever comes of the touch. So it is not sent on later.
    private func touched() {
        (move, lastFit) = (nil, nil)
        world?.stop()
        guard insetsEnd > CACurrentMediaTime() else { return }
        insetsEnd = 0
        Task { [weak self] in self?.insetsAgain() } // (after MapLibre has stopped)
    }

    /// The middle the map is drawn round is half way, though its insets are said to be the new ones. The same ones again it would not take,
    /// so they come by way of others.
    private func insetsAgain() {
        var near = model.insets
        near.bottom += 0.5
        map.setContentInset(near, animated: false, completionHandler: nil)
        map.setContentInset(model.insets, animated: false, completionHandler: nil)
        moved()
        settleSoon()
    }

    /// What can really be seen of the map: the sheet may cover more than the camera keeps clear of (`MapModel.covered`).
    private var seenRect: CGRect {
        var i = map.contentInset
        i.bottom = max(i.bottom, model.covered + 16)
        return CGRect(x: i.left, y: i.top, width: max(0, view.bounds.width - i.left - i.right), height: max(0, view.bounds.height - i.top - i.bottom))
    }

    func placeCredit() {
        let r = seenRect, size = view.credit.bounds.size
        let before = view.credit.frame, wasHidden = view.credit.isHidden
        view.credit.frame.origin = CGPoint(x: r.minX + 16, y: r.maxY - size.height - 4)
        view.credit.isHidden = r.height < size.height + 8
        view.handle.frame = r
        guard isReady, view.credit.frame != before || view.credit.isHidden != wasHidden else { return }
        // (not in every frame in which a finger pulls the sheet)
        creditStays?.cancel()
        creditStays = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self, !isMoving else { return }
            namesSoon()
        }
    }
    private var creditStays: Task<Void, Never>?

    // MARK: Moving the camera

    /// What the camera looks at, and how: the middle of the free part.
    struct Camera { var center: CLLocationCoordinate2D, zoom: Double, heading: Double, pitch: Double }

    private struct Move { var make: () -> Camera; var end: CFTimeInterval; var curve: MapModel.Curve }
    private var move: Move?
    /// What `fit` was last asked for, for as long as the sheet may still be on its way up.
    private var lastFit: (make: () -> Camera, until: CFTimeInterval)?

    /// Every move of the camera that is not a finger's ends here.
    private func send(_ c: Camera, duration: TimeInterval = 0, curve: MapModel.Curve = .smooth, flying: Bool = false) {
        let size = map.bounds.size
        let to = MLNMapCamera(lookingAtCenter: c.center, altitude: MLNAltitudeForZoomLevel(c.zoom, c.pitch, c.center.latitude, size), pitch: c.pitch, heading: c.heading)
        if flying {
            map.fly(to: to, withDuration: duration, completionHandler: nil)
        } else {
            map.setCamera(to, withDuration: duration, animationTimingFunction: duration > 0 ? CAMediaTimingFunction(name: curve == .linear ? .linear : .easeInEaseOut) : nil)
        }
    }

    private func place(_ c: Camera) {
        if c.pitch > 0 { world?.fly(to: c.center, takes: 0, evenly: false) }
        send(c)
        guard isReady else { return }
        moved()
        settleSoon() // (MapLibre tells of it only while the app is in front)
    }

    /// - Parameters:
    ///   - make: the camera to end at, worked out anew when the insets change on the way
    ///   - fades: far away it is there at once, and does not fly
    private func go(duration: TimeInterval, curve: MapModel.Curve, fades: Bool = false, _ make: @escaping () -> Camera) {
        lastFit = nil
        endFollow(.none)
        perform(make, duration: duration, curve: curve, fades: fades)
    }

    /// Fingers move the map now.
    private var isHeld: Bool { [pan, pinch, turn].contains { $0.state == .began || $0.state == .changed } }

    /// With Reduce Motion only what follows something glides, and only as far as that moves: how the map lies changes at once, or the land
    /// would grow out of it and sink again. (Fingers that tilt the map move it themselves.)
    static func isCalm(_ curve: MapModel.Curve, from pitch: Double, to: Double) -> Bool { curve == .linear && abs(to - pitch) < 1 }

    private func perform(_ make: @escaping () -> Camera, duration: TimeInterval, curve: MapModel.Curve, fades: Bool = false) {
        // What follows something waits while the traveller zooms: the next second it goes on from there.
        if curve == .linear, isHeld { return }
        let to = make(), metres = LiveGeo.distM(frame.center, to.center), screens = metres / max(frame.metresPerPoint * view.bounds.height, 1)
        let fading = fades && duration > 0 && view.window != nil && MapFit.isFar(screens: screens, zooms: to.zoom - frame.zoom)
        if fading { view.fade() }
        // (nobody sees it, or nobody wants to: MapLibre moves only what is on a screen)
        guard !fading, duration > 0, view.window != nil, !UIAccessibility.isReduceMotionEnabled || Self.isCalm(curve, from: frame.pitch, to: to.pitch) else { move = nil; place(to); return }
        // Far away: a flight, out and in again.
        let flying = curve == .smooth && (screens > 3 || abs(to.zoom - frame.zoom) > 4), time = flying ? max(duration, 1.2) : duration
        move = Move(make: make, end: CACurrentMediaTime() + time, curve: curve)
        if to.pitch > 0 { world?.fly(to: to.center, takes: time, evenly: curve == .linear) }
        send(to, duration: time, curve: curve, flying: flying)
        settleSoon()
    }

    /// The camera for what a caller gave, the rest as it is now.
    func move(center: CLLocationCoordinate2D?, zoom: Double?, distance: Double?, heading: Double?, pitch: Double?,
              duration: TimeInterval, curve: MapModel.Curve) {
        let c = center ?? frame.center, h = heading ?? frame.heading, height = view.bounds.height
        let z = zoom ?? distance.map { MapZoom.zoom(distance: $0, latitude: c.latitude, height: height) } ?? frame.zoom
        let near = min(max(z, MapZoom.min), MapZoom.max)
        let to = Camera(center: c, zoom: near, heading: h, pitch: pitch.map { $0 > 0 ? $0 : lie(at: near) } ?? (model.in3D ? lie(at: near) : frame.pitch))
        go(duration: duration, curve: curve) { to }
    }

    func fit(_ box: GeoBox, maxZoom: Double, padding: CGFloat, duration: TimeInterval) {
        let make: () -> Camera = { [unowned self] in
            let free = freeRect.insetBy(dx: padding, dy: padding)
            let to = MapFit.camera(for: box, width: max(free.width, 80), height: max(free.height, 80), maxZoom: maxZoom)
            let pitch = lie(at: to.zoom)
            guard pitch > 0 else { return Camera(center: to.center, zoom: to.zoom, heading: 0, pitch: 0) }
            // (what fills less than the free part has room to grow)
            let scale = MapZoom.tile * pow(2, to.zoom) / 2, half = CGSize(width: (box.east - box.west) / 360 * scale, height: (MapFit.mercatorY(box.south) - MapFit.mercatorY(box.north)) * scale)
            let tight = log2(max(min(max(free.width, 80) / 2 / max(half.width, 1), max(free.height, 80) / 2 / max(half.height, 1)), 1))
            let zoom = to.zoom + min(0, MapTilt.room(half: half, pitch: pitch, focal: view.bounds.height * Self.focal) + tight)
            return Camera(center: to.center, zoom: zoom, heading: 0, pitch: lie(at: zoom))
        }
        go(duration: duration, curve: .smooth, fades: true, make)
        lastFit = (make, CACurrentMediaTime() + 1.2)
    }

    /// `fit` would change nothing worth a move: where the camera is, or is on its way to, the box is seen well. (Never on the tilted map.)
    func shows(_ box: GeoBox, maxZoom: Double, padding: CGFloat) -> Bool {
        guard isReady else { return false }
        let to = move.flatMap { $0.end > CACurrentMediaTime() ? $0.make() : nil } ?? Camera(center: frame.center, zoom: frame.zoom, heading: frame.heading, pitch: frame.pitch), free = freeRect
        return to.pitch < 1 && lie(at: to.zoom) == 0 && abs(to.heading) < 1
            && MapFit.holds(box, at: to.center, zoom: to.zoom, width: free.width, height: free.height, padding: padding, maxZoom: maxZoom)
    }

    /// The first position there is: the map goes there at once. One that sleeps by then is woken for one picture of it, which is there when its page is opened.
    func open(at c: CLLocationCoordinate2D) {
        let was = frame
        move(center: c, zoom: 15, distance: nil, heading: 0, pitch: 0, duration: 0, curve: .smooth)
        guard LiveGeo.distM(was.center, c) > 100 || abs(was.zoom - 15) > 0.5 else { return }
        isDrawn = false
        // (not where the world covers the flat map: it asks for no frames while nobody sees it, and its land there would not be loaded yet)
        guard model.isAsleep, showsFlat else { return }
        map.isHidden = false
        fallAsleep()
    }

    // MARK: The tilt

    private var tilt = MapTilt()

    /// How the map lies at a zoom.
    private func lie(at zoom: Double) -> Double { model.in3D ? tilt.pitch(at: zoom) : 0 }

    /// 3D was switched on or off.
    func tiltChanged() {
        guard isReady else { return }
        if model.in3D, tilt.chosen < 5 { tilt = MapTilt() }
        let now = frame
        perform({ [unowned self] in Camera(center: now.center, zoom: now.zoom, heading: now.heading, pitch: lie(at: now.zoom)) }, duration: 0.45, curve: .smooth)
    }

    /// Fingers zoom: the map lies down on the way out to the country, and rises again on the way in.
    private func lean() {
        guard model.in3D, !said.contains(.pitch) else { return }
        let zoom = map.zoomLevel, to = lie(at: zoom)
        guard abs(to - map.camera.pitch) > 0.3 else { return }
        send(Camera(center: map.centerCoordinate, zoom: zoom, heading: map.direction, pitch: to))
    }

    /// The map is at rest, but not as it should lie there (it went on zooming after the fingers).
    private func lieDown() {
        guard model.in3D, !isHeld, move == nil, abs(frame.pitch - lie(at: frame.zoom)) > 1 else { return }
        tiltChanged()
    }

    private func tilted() {
        guard MapModel.has3D else { return }
        if let left = MapTilt.left(with: frame.pitch, at: frame.zoom) { tilt = left; if !model.in3D { model.in3D = true; Haptics.answer(.snap) } } else if model.in3D { model.in3D = false; Haptics.answer(.snap) }
    }

    // MARK: Following

    private var followed = MapFollow.none

    func followChanged() {
        guard model.follow != followed else { return }
        let was = followed
        followed = model.follow
        map.anchorRotateOrZoomGesturesToCenterCoordinate = followed != .none
        guard isReady, followed != .none else { return }
        (move, lastFit) = (nil, nil)
        follow(duration: 0.6, starting: was == .none, northUp: was == .heading)
    }

    /// The map itself ends following, or stops turning.
    private func endFollow(_ now: MapFollow) {
        guard model.follow != now else { return }
        followed = now
        if now == .none { model.arrivalIsFelt = false }
        map.anchorRotateOrZoomGesturesToCenterCoordinate = now != .none
        model.followEnded(now)
    }

    /// The camera goes with the traveller's dot, at its pace.
    private func follow(duration: TimeInterval, starting: Bool, northUp: Bool = false) {
        guard followed != .none, isReady, let at = model.here?.at else { return }
        let heading = followed == .heading ? model.facing ?? frame.heading : northUp ? 0 : frame.heading
        let zoom = starting && frame.zoom < 13 ? 15 : frame.zoom
        let to = Camera(center: at, zoom: zoom, heading: heading, pitch: model.in3D ? lie(at: zoom) : frame.pitch)
        perform({ to }, duration: duration, curve: starting || northUp ? .smooth : .linear)
        guard model.arrivalIsFelt else { return }
        model.arrivalIsFelt = false
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            if let self, followed != .none { Haptics.play(.snap) }
        }
    }

    private var followedPlace: CLLocationCoordinate2D?, arrives: CFTimeInterval = 0

    /// Another fix, or the phone was turned.
    func travellerChanged() {
        guard followed != .none, !model.isAsleep, let at = model.here?.at else { return }
        // (the way into the middle is not cut short)
        if let move, move.curve == .smooth, move.end > CACurrentMediaTime() { return }
        let now = CACurrentMediaTime()
        if followedPlace?.latitude != at.latitude || followedPlace?.longitude != at.longitude {
            arrives = now + max(WhereYouAre.seconds(from: followedPlace, to: at), 0.2)
            followedPlace = at
        }
        follow(duration: max(arrives - now, 0.2), starting: false)
    }

    // MARK: What it looks like

    /// (asked from MapLibre's threads)
    private nonisolated let pictures = OSAllocatedUnfairLock(initialState: PictureWatch())

    private var ground: MapStyle
    /// The style's own layers are there: ours can go between them.
    private var style: MLNStyle?

    private func readTheme() -> MapTheme {
        let scale = UIFontMetrics(forTextStyle: .caption1).scaledValue(for: 100, compatibleWith: view.traitCollection) / 100
        return MapTheme(dark: view.traitCollection.userInterfaceStyle == .dark, satellite: model.style == .satellite, textScale: min(max(scale, 0.9), 1.5), strong: MapModel.has3D && view.traitCollection.accessibilityContrast == .high)
    }

    private func refreshTheme(comingBack: Bool = false) {
        let now = readTheme()
        view.credit.show(now)
        placeCredit()
        // (in the background iOS looks at the app in light and in dark for its pictures: not worth another map each time. On the way
        // to the front the app is still said to be there)
        guard now != theme, comingBack || UIApplication.shared.applicationState != .background else { return }
        theme = now
        world?.themeChanged(now)
        if MapStyle(now) != ground {
            ground = MapStyle(now)
            pictures.withLock { $0 = PictureWatch() }
            view.cover(nil)
            style = nil
            shapes.forEach { $0.forget() }
            map.styleJSON = ground.json
        } else {
            shapes.forEach { $0.style(theme) }
        }
        for s in surfaces { for a in s.markers.values { a.view?.update(theme: theme, heading: frame.heading, animated: false) } }
        for s in surfaces { s.layer?.themeChanged(theme) }
        namesSoon()
    }

    let warmUp = MapWarmUp()
    private var warmed = false
    /// All that belongs to the picture where the map is has been drawn once.
    private var isDrawn = false

    // MARK: Out of sight

    private var fallingAsleep: Task<Void, Never>?
    /// (the tests do not wait that long)
    var dozes = Duration.seconds(2)

    /// A map nobody sees would go on drawing, up to 120 times a second while anything on it moves. Hidden, MapLibre stops its clock.
    /// (Not at once: what comes over the map slides in, and a short look at another page is no reason to begin anew. And the first
    /// map is drawn to its end, so that it is there when its page is opened.)
    func awayChanged() {
        fallingAsleep?.cancel()
        guard model.isAway else {
            guard model.isAsleep else { return }
            (map.isHidden, model.isAsleep) = (false, false)
            world?.asleep(false)
            picturesSeen()
            travellerChanged()
            return
        }
        fallAsleep()
    }

    private func fallAsleep() {
        fallingAsleep?.cancel()
        fallingAsleep = Task { [weak self] in
            for _ in 0..<8 {
                guard let wait = self?.dozes, (try? await Task.sleep(for: wait)) != nil else { return }
                if self?.isDrawn ?? true { break }
            }
            guard let self, !Task.isCancelled else { return }
            (map.isHidden, model.isAsleep) = (true, true)
            world?.asleep(true)
        }
    }

    @objc private func shortOfMemory() { spare = [] }
    @objc private func cameBack() {
        refreshTheme(comingBack: true)
        if !model.isAsleep { picturesSeen() }
    }

    func styleChanged() { refreshTheme() }

    func optionsChanged() { map.isRotateEnabled = model.turns }

    private func styleLoaded(_ s: MLNStyle) {
        style = s
        hidden = []
        for p in shapes { enter(p) }
        room.again(in: s)
        if let world { s.addLayer(world.layer()) }
        if !showsFlat { hideFlat() }
    }

    /// The world in 3D, once there is one.
    var world: MapWorld? {
        didSet {
            guard world !== oldValue else { return }
            if let style, let old = oldValue.flatMap({ style.layer(withIdentifier: $0.identifier) }) { style.removeLayer(old) }
            if let style, let world { style.addLayer(world.layer()) }
            if world == nil { showsFlat = true; hideBehindLand(for: 0) } else { namesSoon() }
        }
    }

    /// Whether the flat map and the layers' shapes are drawn: the world hides them where it covers them.
    var showsFlat = true { didSet { if showsFlat != oldValue { hideFlat(); if showsFlat { namesSoon() } } } }
    private var hidden: [(layer: MLNStyleLayer, from: Float)] = []

    /// (by the zoom they begin at, not by whether they are visible: MapLibre would throw their tiles away and read them again)
    private func hideFlat() {
        for p in shapes { p.isHidden = !showsFlat }
        guard let style else { return }
        if showsFlat {
            for h in hidden { h.layer.minimumZoomLevel = h.from }
            hidden = []
        } else {
            let ours = Set(shapes.flatMap { $0.layers.map(\.identifier) } + [world?.identifier].compactMap(\.self))
            for l in style.layers where !ours.contains(l.identifier) {
                hidden.append((l, l.minimumZoomLevel))
                l.minimumZoomLevel = MapStyle.never
            }
        }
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

    private var grounds: [MapGround] = []

    func add(_ g: MapGround) {
        grounds.append(g)
        view.board.addSubview(g.view)
        if let project = projection() { g.follow(project) }
    }

    func remove(_ g: MapGround) {
        grounds.removeAll { $0 === g }
        g.view.removeFromSuperview()
    }

    // MARK: Markers

    func setMarkers(_ list: [MapMarker], of s: MapSurface, moving: TimeInterval) { MapCost.time("markers") { change(list, of: s, moving: moving) } }

    private func change(_ list: [MapMarker], of s: MapSurface, moving: TimeInterval) {
        var gone = Set(s.markers.keys), changed = false, moved = false
        for m in list {
            gone.remove(m.id)
            guard let a = s.markers[m.id] else {
                s.markers[m.id] = PlacedMarker(m, surface: s, zoom: frame.zoom)
                changed = true
                continue
            }
            let old = a.marker
            guard old != m else { continue }
            var same = old
            same.rotation = m.rotation
            if same == m, old.rotation != nil, m.rotation != nil { // (the cone, with each turn of the phone)
                a.marker = m
                a.view?.turned(heading: frame.heading)
                continue
            }
            changed = true
            a.marker = m
            a.zoomed(frame.zoom)
            if old.coordinate.latitude != m.coordinate.latitude || old.coordinate.longitude != m.coordinate.longitude {
                glide(a, to: m.coordinate, moving)
                moved = true
            }
            var look = old
            look.coordinate = m.coordinate
            if look != m { a.view?.update(theme: theme, heading: frame.heading, animated: true) }
        }
        for id in gone { if let a = s.markers.removeValue(forKey: id) { takeOff(a) } }
        guard changed || !gone.isEmpty else { return }
        if moved { startGliding() }
        placeMarkers(of: s)
        namesSoon()
    }

    func moveMarkers(_ to: [String: CLLocationCoordinate2D], of s: MapSurface, moving: TimeInterval) {
        for (id, c) in to {
            guard let a = s.markers[id] else { continue }
            a.marker.coordinate = c
            glide(a, to: c, moving)
        }
        startGliding()
        placeMarkers(of: s)
    }

    private struct Glide { var marker: PlacedMarker, from: CLLocationCoordinate2D, start: CFTimeInterval, end: CFTimeInterval }
    private var glides: [ObjectIdentifier: Glide] = [:]
    private var glideLink: CADisplayLink?

    private func glide(_ a: PlacedMarker, to c: CLLocationCoordinate2D, _ duration: TimeInterval) {
        a.coordinate = c
        glides[ObjectIdentifier(a)] = nil
        guard duration > 0, !model.isAsleep else { a.seenAt = c; return }
        let now = CACurrentMediaTime()
        glides[ObjectIdentifier(a)] = Glide(marker: a, from: a.seenAt, start: now, end: now + duration)
    }

    private func startGliding() {
        guard !glides.isEmpty, glideLink == nil else { return }
        let l = CADisplayLink(target: LinkTarget { [weak self] in self?.glided() }, selector: #selector(LinkTarget.fire))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        glideLink = l
    }

    private func glided() {
        let now = CACurrentMediaTime()
        advance(now)
        // (while the map moves they are placed with its frame)
        if !isMoving, let project = projection() { for g in glides.values { put(g.marker, project, making: .infinity) } }
        glides = glides.filter { $0.value.end > now }
        if glides.isEmpty { glideLink?.invalidate(); glideLink = nil }
    }

    private func advance(_ now: CFTimeInterval) {
        for g in glides.values {
            let t = min(1, max(0, (now - g.start) / max(g.end - g.start, 1e-6))), to = g.marker.coordinate
            g.marker.seenAt = CLLocationCoordinate2D(latitude: g.from.latitude + (to.latitude - g.from.latitude) * t, longitude: g.from.longitude + (to.longitude - g.from.longitude) * t)
        }
    }

    // Views are there only for what is on the screen; those no longer needed serve others.
    private var spare: [MarkerView] = []
    private var makeLater = false

    private func placeMarkers(of only: MapSurface? = nil) {
        guard isReady, let project = projection() else { return }
        // (many new ones at once come over several frames)
        let until = CACurrentMediaTime() + (isMoving ? 0.003 : 0.008)
        for s in surfaces where only == nil || s === only { for a in s.markers.values { put(a, project, making: until) } }
        guard makeLater else { return }
        makeLater = false
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(8))
            self?.placeMarkers()
        }
    }

    private func put(_ a: PlacedMarker, _ project: MapProjection, making until: CFTimeInterval) {
        let p = a.alpha > 0 || (a.view != nil && a.fadesUntil > CACurrentMediaTime()) ? project.point(a.seenAt, height: height(a)) : nil
        guard let p, view.bounds.insetBy(dx: -120, dy: -120).contains(p) else {
            // (kept while it is near: it may well come back)
            if let v = a.view, p == nil || !view.bounds.insetBy(dx: -500, dy: -500).contains(p!) { lay(v, aside: a) } else { a.view?.isHidden = true }
            return
        }
        if let v = a.view {
            if v.isHidden { v.isHidden = false }
            v.center = p
            return
        }
        // (at least one each time)
        guard !makeLater || CACurrentMediaTime() < until else { return }
        if let world, a.marker.goesBehindLand, world.isHidden(a.seenAt, above: Self.stands) {
            a.goes(behind: true, at: 0)
            hides = true
            // (the room it was given is another's)
            if a.marker.band == .places { namesSoon() }
            return
        }
        let v = spare.popLast() ?? MarkerView()
        v.take(a)
        v.update(theme: theme, heading: frame.heading, animated: false)
        v.center = p
        view.board.addSubview(v)
        v.alpha = 0
        UIView.animate(withDuration: 0.2, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { v.alpha = a.alpha }
        if CACurrentMediaTime() >= until { makeLater = true }
    }

    private func lay(_ v: MarkerView, aside a: PlacedMarker) {
        a.view = nil
        v.removeFromSuperview()
        if spare.count < 150 { spare.append(v) }
    }

    private func takeOff(_ a: PlacedMarker) {
        glides[ObjectIdentifier(a)] = nil
        guard let v = a.view else { return }
        UIView.animate(withDuration: 0.15, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { v.alpha = 0 } completion: { _ in self.lay(v, aside: a) }
    }

    /// How high the ground under a marker is, above the map's plane.
    private func height(_ a: PlacedMarker) -> Double {
        guard frame.pitch > 0, let world else { return 0 }
        let c = a.seenAt, version = world.landVersion
        // (looked up once for each state of the land: there are hundreds, in each frame)
        if a.land == nil || a.land!.version != version || a.land!.at.latitude != c.latitude || a.land!.at.longitude != c.longitude { a.land = (world.land(at: c), c, version) }
        return a.land!.sea.map(world.up) ?? 0
    }

    // MARK: Behind the land

    /// Metres above the ground at which a sign has to be seen to be there.
    private static let stands = 12.0
    /// Those still to be looked at in this round, and whether any is hidden.
    private var round: [PlacedMarker] = [], hides = false
    private var hiding: Task<Void, Never>?

    /// Looks at a few signs, for so many seconds; → whether all have had their turn. In a second or less it has gone round.
    @discardableResult private func hideBehindLand(for seconds: Double) -> Bool {
        guard let world, frame.pitch > 0 else {
            if hides { for s in surfaces { for a in s.markers.values where a.isBehind { goes(a, behind: false) } } }
            (hides, round) = (false, [])
            return true
        }
        let until = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < until {
            guard let a = round.popLast() else {
                round = surfaces.flatMap { $0.markers.values.filter { ($0.view != nil || $0.isBehind) && ($0.marker.goesBehindLand || $0.isBehind) } }
                return true
            }
            let behind = a.marker.goesBehindLand && world.isHidden(a.seenAt, above: Self.stands)
            if behind != a.isBehind { goes(a, behind: behind) }
        }
        return false
    }

    private func goes(_ a: PlacedMarker, behind: Bool) {
        a.goes(behind: behind, at: CACurrentMediaTime())
        if behind { hides = true }
        a.view?.zoomed(theme: theme, went: true)
        namesSoon()
    }

    /// The map stands still, or finer land has come: all are looked at once more, a little at a time.
    private func hideSoon() {
        guard hiding == nil, world != nil else { return }
        round = []
        hiding = Task { [weak self] in
            var rounds = 0
            while rounds < 2 {
                try? await Task.sleep(for: .milliseconds(16))
                guard let self, !isMoving, !isClosed else { break }
                if hideBehindLand(for: 0.001) { rounds += 1 }
            }
            self?.hiding = nil
            self?.placeMarkers()
            // (the views of those that have faded serve others)
            guard self?.hides == true else { return }
            try? await Task.sleep(for: .milliseconds(220))
            if let self, !isMoving { placeMarkers() }
        }
    }

    // MARK: Names

    private var namesQueued = false
    private let room = NameRoom()
    private var namesZoom = 0.0, namesAt: CFTimeInterval = 0
    /// Seconds from one layout to the next while the map moves, about as on MapLibre's own (0.3); in the world as often as the ground's
    /// names are (`NamePart`). (Once it rests they are laid out at once.)
    private static let namesOften = 0.25

    /// For the vehicles once they are the world's: where the names and signs are that go before their labels: of what is chosen, the traveller's own, and who the map is from. Points of the map's view, as of the last layout.
    var firstLabels: [CGRect] { zip(placed.items, placed.sides).flatMap { item, side in item.isFirst ? [item.icon] + (side.map { [item.places[$0]] } ?? []) : [] } + placed.reserved }
    private var placed: (items: [MapLabelLayout.Item], sides: [Int?], reserved: [CGRect]) = ([], [], [])

    /// The world shows other labels of vehicles than before, or they have moved on (`MapWorld.labels`).
    func labelsMoved() { namesSoon() }

    private func namesSoon() {
        guard !namesQueued else { return }
        namesQueued = true
        Task { @MainActor [weak self] in
            if let self, isMoving { try? await Task.sleep(for: .seconds(max(0.016, namesAt + Self.namesOften - CACurrentMediaTime()))) }
            self?.namesQueued = false
            self?.placeNames()
        }
    }

    /// Shows the names that have room, the most important first.
    private func placeNames() {
        guard isReady else { return }
        MapCost.time("signs") { makeRoom() }
        MapCost.time("names") { layOutNames() }
    }

    /// Of the places' signs that would lie on each other only the most important one is there, and none on who the map is from.
    private func makeRoom() {
        let credit = view.credit.isHidden ? [] : [view.credit.frame], project = projection()
        var signs: [MapSignRoom.Sign] = [], owners: [PlacedMarker] = [], came = false
        for s in surfaces {
            for a in s.markers.values where a.marker.band == .places {
                guard a.strength > 0.05 else { a.hasRoom = false; continue }
                let icon = a.iconRect(at: .zero), at = MapSignRoom.at(a.coordinate, zoom: frame.zoom, heading: frame.heading, pitch: frame.pitch)
                let p = project?.point(a.seenAt, height: height(a)).map { CGPoint(x: $0.x + icon.midX, y: $0.y + icon.midY) }
                signs.append(.init(id: a.marker.id, at: at + SIMD2(icon.midX, icon.midY), radius: icon.width / 2, priority: a.marker.importance, isShown: a.hasRoom, always: a.marker.selected, onScreen: p))
                owners.append(a)
            }
        }
        for (a, isShown) in zip(owners, MapSignRoom.shown(signs, taken: credit)) where a.hasRoom != isShown {
            a.hasRoom = isShown
            if !isShown { a.fades(at: CACurrentMediaTime()) }
            a.view?.zoomed(theme: theme, went: true)
            came = came || isShown
        }
        if came { placeMarkers() }
    }

    private func layOutNames() {
        guard let project = projection() else { return }
        namesZoom = frame.zoom
        namesAt = CACurrentMediaTime()
        let seen = view.bounds.insetBy(dx: -60, dy: -60), until = namesAt + 0.004
        // (each time at least one new name, however busy the phone is: else they might never come)
        var later = false, measured = 0, shown = 0
        var items: [MapLabelLayout.Item] = [], owners: [PlacedMarker] = []
        for s in surfaces {
            for a in s.markers.values where a.isThere {
                guard let p = project.point(a.seenAt, height: height(a)), seen.contains(p) else { continue }
                let m = a.marker
                let icon = a.iconRect(at: p)
                var places: [CGRect] = []
                if m.name != nil {
                    // (many new names at once are measured over several frames)
                    var known = m.nameSize(theme, orMeasure: false)
                    if known == nil, measured == 0 || CACurrentMediaTime() < until {
                        known = m.nameSize(theme)
                        measured += 1
                    }
                    guard let size = known else { later = true; continue }
                    places = m.nameRects(icon: icon, size: size)
                }
                let priority = (m.selected ? -1e9 : 0) - Double(m.band.rawValue) * 1e6 + m.importance
                items.append(.init(priority: priority, icon: icon, places: places, always: m.selected,
                                   isFirst: m.selected || m.band > .vehicles, isShown: a.nameSide != nil))
                owners.append(a)
            }
        }
        let credit = view.credit.isHidden ? nil : view.credit.frame, reserved = credit.map { [$0] } ?? []
        let sides = MapLabelLayout.place(items, taken: world?.labels ?? [], reserved: reserved)
        placed = (items, sides, reserved)
        for (a, side) in zip(owners, sides) where a.nameSide != side {
            if side != nil {
                guard shown == 0 || CACurrentMediaTime() < until + 0.004 else { later = true; continue }
                shown += 1
            }
            a.nameSide = side
            a.view?.placeName(theme: theme, animated: true)
        }
        // (hidden, it is not laid out; when it comes back it has its own names in place of the world's)
        if showsFlat {
            var taken = owners.compactMap { $0.nameRoom(theme) }
            // (its place on the map is another in every frame of a move: only at rest)
            if !isMoving, let c = credit {
                taken.append(.init(at: view.coordinate(at: CGPoint(x: c.midX, y: c.midY)), area: CGRect(x: -c.width / 2, y: -c.height / 2, width: c.width, height: c.height)))
            }
            room.take(taken, in: style)
        }
        // (the flat map has its own names)
        if let world, frame.pitch > 0 {
            // (all there are, seen or not: the world's names keep clear of them wherever the camera goes until the next layout)
            NameCost.time {
                var signs: [WorldSign] = []
                for s in surfaces { for a in s.markers.values where a.isThere { a.addSigns(to: &signs, theme) } }
                world.laidOut(signs, reserved: reserved)
            }
        }
        if later { namesSoon() }
    }

    // MARK: Shapes

    private static func height(_ s: MapShape) -> Double { (s.aboveLabels ? 1e9 : 0) + Double(s.band.rawValue) * 1e6 + s.order }

    func setShapes(_ list: [MapShape], of s: MapSurface) {
        var gone = Set(s.shapes.keys), changed = false
        for shape in list {
            gone.remove(shape.id)
            let old = s.shapes[shape.id]
            if old?.shape == shape { continue }
            changed = true
            if let old, old.become(shape, theme: theme, zoom: frame.zoom) { continue }
            let p = PlacedShape(shape, surface: s, zoom: frame.zoom), height = Self.height(shape)
            s.shapes[shape.id] = p
            shapes.insert(p, at: shapes.firstIndex { Self.height($0.shape) > height } ?? shapes.count)
            enter(p)
            if let old { lift(old) } // (after the new one is there: no frame without either)
        }
        for id in gone { if let p = s.shapes.removeValue(forKey: id) { lift(p) } }
        if changed || !gone.isEmpty { world?.shapesChanged() }
    }

    /// Puts a shape into the style: under the next one that is there, else under the names, or on top of all.
    private func enter(_ p: PlacedShape) {
        guard let style, p.layers.isEmpty, let k = shapes.firstIndex(where: { $0 === p }) else { return }
        let next = shapes[(k + 1)...].first { $0.shape.aboveLabels == p.shape.aboveLabels && !$0.layers.isEmpty }?.layers.first
            ?? (p.shape.aboveLabels ? nil : style.layer(withIdentifier: MapStyle.shapes))
        p.isHidden = !showsFlat
        p.enter(style, theme: theme) { l in if let next { style.insertLayer(l, below: next) } else { style.addLayer(l) } }
    }

    private func lift(_ p: PlacedShape) {
        shapes.removeAll { $0 === p }
        p.leave(style)
    }

    // MARK: The camera moves and comes to rest

    private var settling: Task<Void, Never>?
    /// What the map showed when it last came to rest.
    private(set) var viewport: MapViewport?

    /// The camera is on its way, or came to rest a moment ago.
    private(set) var isMoving = false

    private var project: MapProjection?

    /// Where places are on the screen this moment.
    func projection() -> MapProjection? { project }

    private func readFrame() {
        let c = map.centerCoordinate, camera = map.camera
        guard CLLocationCoordinate2DIsValid(c) else { return }
        let zoom = map.zoomLevel, mpp = MapZoom.metresPerPoint(zoom: zoom, latitude: c.latitude)
        // (sent to 17 the camera may say 16.99999: rounded, a threshold is met where it was meant)
        let pitch = camera.pitch < 0.05 ? 0 : camera.pitch, heading = map.direction
        frame = MapCameraFrame(center: c, zoom: (zoom * 1000).rounded() / 1000, heading: heading, pitch: pitch, metresPerPoint: mpp)
        let free = freeRect, lens = MapProjection.Lens(focal: view.bounds.height * Self.focal, middle: CGPoint(x: free.midX, y: free.midY))
        project = MapProjection(round: c, reach: 60 * mpp, lens: lens) { map.convert($0, toPointTo: map) }
    }

    /// MapLibre's lens sees 0.6435 rad of the map's height.
    private static let focal = 0.5 / tan(0.6435011087932844 / 2)

    /// MapLibre is about to draw a frame: what lies over the map goes to where the camera is in it.
    private func drawing() {
        guard isReady else { return }
        let c = map.centerCoordinate, was = frame
        guard c.latitude != was.center.latitude || c.longitude != was.center.longitude || abs(map.zoomLevel - was.zoom) > 0.0006
                || map.direction != was.heading || project == nil || abs(map.camera.pitch - was.pitch) > 0.05 else { return }
        moved()
        settleSoon()
    }

    private func moved() {
        guard isReady else { return }
        let before = frame
        isMoving = true
        MapCost.time("frame") { readFrame() }
        if world != nil { tiltLimit() }
        if !glides.isEmpty { advance(CACurrentMediaTime()) }
        if abs(frame.zoom - before.zoom) > 0.0005 { MapCost.time("zoom") { zoomed() } }
        if abs(frame.heading - before.heading) > 0.05 {
            for s in surfaces { for a in s.markers.values where a.marker.rotation != nil { a.view?.turned(heading: frame.heading) } }
        }
        MapCost.time("place") {
            placeMarkers()
            if let project { grounds.forEach { $0.follow(project) } }
        }
        if world != nil { _ = MapCost.time("hide") { hideBehindLand(for: 0.00006) } }
        MapCost.time("layers") { for s in surfaces { s.layer?.cameraMoved(frame) } }
        model.moveListeners.send(frame)
        // (as the map begins to tilt the world hears where the signs are. In the world names stand upright: as it turns they come to lie on each other, and
        // the world's own would take the room of what comes into view)
        if world != nil, frame.pitch > 0, before.pitch == 0 || !showsFlat { namesSoon() }
        if abs(frame.zoom - namesZoom) > 0.2, CACurrentMediaTime() - namesAt > 0.2 { placeNames() }
    }

    /// The camera stays above the land: softly down, at once up again. Not down on the way somewhere: MapLibre would end the move there.
    private func tiltLimit() {
        let most = min(MapZoom.pitch, world?.highestPitch ?? MapZoom.pitch), now = map.maximumPitch
        if abs(most - now) > 0.1, most > now || move == nil { map.maximumPitch = most > now ? most : max(most, min(now, frame.pitch) - 1.5) }
    }

    /// The world's ground has another height now: what stands on it goes along.
    func heightsChanged() { placeMarkers(); if !isMoving { hideSoon() } }
    /// Finer land has come where the map's middle is.
    func middleMoved() { if !isMoving, !isHeld { settleSoon() } }

    private func zoomed() {
        for p in shapes { p.zoomed(frame.zoom) }
        var some = false
        for s in surfaces {
            for a in s.markers.values {
                let (changed, went) = a.zoomed(frame.zoom)
                if changed { a.view?.zoomed(theme: theme, went: went) }
                some = some || went
            }
        }
        if some { namesSoon() }
    }

    private var rest = MapRest(began: 0, lastMoved: 0)

    /// Every frame that moves the camera ends here, and so does all that asks for a layout: after the last of them the map comes
    /// to rest once, for certain, whether MapLibre tells of it or not (`MapRest`).
    private func settleSoon() {
        rest.lastMoved = CACurrentMediaTime()
        guard settling == nil else { return }
        rest.began = rest.lastMoved
        settling = Task { [weak self] in
            while true {
                guard let wait = self?.untilRest() else { return }
                if wait <= 0 { break }
                try? await Task.sleep(for: .seconds(max(wait, 0.005)))
            }
            guard let self, !isClosed else { return }
            settling = nil
            settle()
        }
    }

    private func untilRest() -> Double {
        let now = CACurrentMediaTime()
        return rest.wait(now: now, arrives: move?.curve == .smooth ? move?.end : nil, glides: move?.curve == .linear)
    }

    private func settle() {
        guard isReady else { return }
        if let move, move.end <= CACurrentMediaTime() { self.move = nil }
        isMoving = false
        readFrame()
        if world != nil { tiltLimit() }
        if frame.pitch > 0, model.follow == .none, move == nil, let r = world?.rest() {
            send(Camera(center: r.center, zoom: r.zoom, heading: frame.heading, pitch: frame.pitch))
            readFrame()
        }
        let all = box(of: view.bounds), free = box(of: freeRect)
        let region = MKCoordinateRegion(center: free.center, span: MKCoordinateSpan(latitudeDelta: free.north - free.south, longitudeDelta: free.east - free.west))
        let v = MapViewport(center: frame.center, region: region, bounds: all, zoom: frame.zoom, heading: frame.heading, pitch: frame.pitch, distance: distance, size: view.bounds.size)
        viewport = v
        placeMarkers()
        MapCost.time("settled") {
            model.settled(v)
            for s in surfaces { s.layer?.cameraSettled(v) }
        }
        placeNames()
        hideSoon()
        lieDown()
    }

    /// What a part of the screen shows.
    private func box(of r: CGRect) -> GeoBox {
        let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)]
        return GeoBox(corners.map(view.coordinate)) ?? GeoBox(center: frame.center, latitudeDelta: 0.01, longitudeDelta: 0.01)
    }

    // MARK: VoiceOver

    /// (as a pinch does: what is followed is followed on)
    private func zoom(by steps: Double) {
        model.gesture(.zoom)
        lastFit = nil
        let now = frame, zoom = min(max((now.zoom + steps).rounded(), MapZoom.min), MapZoom.max)
        perform({ [unowned self] in Camera(center: now.center, zoom: zoom, heading: now.heading, pitch: model.in3D ? lie(at: zoom) : now.pitch) }, duration: 0.3, curve: .smooth)
    }

    /// Two thirds of what is seen on, that way on the screen.
    private func pan(_ way: CGVector) -> Bool {
        guard isReady else { return false }
        endFollow(.none)
        model.gesture(.pan)
        lastFit = nil
        let r = freeRect, now = frame, to = view.coordinate(at: CGPoint(x: r.midX + way.dx * r.width * 2 / 3, y: r.midY + way.dy * r.height * 2 / 3))
        guard CLLocationCoordinate2DIsValid(to) else { return false }
        perform({ Camera(center: to, zoom: now.zoom, heading: now.heading, pitch: now.pitch) }, duration: 0.3, curve: .smooth)
        return true
    }

    // MARK: Touches

    private let tap = UITapGestureRecognizer(), twice = UITapGestureRecognizer(), press = UILongPressGestureRecognizer()
    private let pan = UIPanGestureRecognizer(), pinch = UIPinchGestureRecognizer(), turn = UIRotationGestureRecognizer()
    private var tapCount = 1
    private var said: Set<MapGesture> = []
    private var pitchBefore = 0.0
    private var north = HapticPoint(0, slack: 1.5, isPast: false)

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

    var isTouched: Bool { [pan, pinch, turn].contains { $0.state == .began || $0.state == .changed } }

    private func say(_ g: MapGesture) {
        guard said.insert(g).inserted else { return } // (once a gesture)
        move = nil
        if g == .pan { endFollow(.none) } else if g == .rotate, followed == .heading { endFollow(.location) }
        model.gesture(g)
    }

    @objc private func panned() {
        switch pan.state {
        case .began:
            said = []
            pitchBefore = frame.pitch
            if tapCount >= 2 { say(.zoom) } else if pan.numberOfTouches == 1 { say(.pan) }
        case .changed:
            if tapCount >= 2 { return }
            let t = pan.translation(in: view)
            if abs(frame.pitch - pitchBefore) > 2 { say(.pitch) } else if hypot(t.x, t.y) > 24, !said.contains(.pitch), !said.contains(.zoom), !said.contains(.rotate) { say(.pan) }
        case .ended, .cancelled:
            if said.contains(.pitch) { readFrame(); tilted() }
        default: break
        }
    }

    @objc private func pinched() {
        if pinch.state == .began { said.remove(.zoom) }
        if pinch.state == .changed, abs(log2(max(pinch.scale, 0.01))) > 0.08 { say(.zoom) }
        if pinch.state == .changed { lean() }
    }

    @objc private func turned() {
        let off = map.direction > 180 ? map.direction - 360 : map.direction
        if turn.state == .began { said.remove(.rotate); north = HapticPoint(0, slack: 1.5, isPast: off > 0) }
        if turn.state == .changed, abs(turn.rotation) > 0.2 { say(.rotate) }
        // (felt as the fingers turn it past north; the other side, where the angle jumps, is not north)
        if turn.state == .changed {
            if abs(off) > 90 { _ = north.settles(off > 0) } else if north.passes(off) { Haptics.play(.select) }
        }
    }

    @objc private func tappedTwice() { said = []; say(.zoom) }

    /// The place a finger is on.
    private func place(under p: CGPoint) -> CLLocationCoordinate2D { (frame.pitch > 0 ? world?.place(under: p) : nil) ?? view.coordinate(at: p) }

    @objc private func tapped() {
        let p = tap.location(in: view), c = place(under: p)
        if let pick = model.pickPoint { pick(c); Haptics.answer(.select); return }
        if let hit = hit(at: p) {
            hit.target.surface.layer?.tapped(hit.target.id, at: c)
            Haptics.answer(.select) // (what opens says more)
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
        let p = press.location(in: view)
        Haptics.play(.lift)
        model.pressListeners.send(place(under: p))
    }

    private struct Target { var surface: MapSurface; var id: String }

    /// What lies under or near a point of the map.
    private func hit(at p: CGPoint) -> MapHit<Target>? {
        guard let project else { return nil }
        var hits: [MapHit<Target>] = []
        let near = CGRect(x: p.x, y: p.y, width: 0, height: 0).insetBy(dx: -150, dy: -150)
        let ground = place(under: p), points = MapZoom.tile * pow(2, frame.zoom)
        for s in surfaces {
            for a in s.markers.values {
                guard let rank = a.marker.rank, a.isThere, let at = project.point(a.seenAt, height: height(a)), near.contains(at) else { continue }
                let icon = a.iconRect(at: at)
                var d = MapTapPicker.distance(p, to: icon)
                if let side = a.nameSide, let size = a.marker.nameSize(theme), case let places = a.marker.nameRects(icon: icon, size: size), side < places.count {
                    d = min(d, MapTapPicker.distance(p, to: places[side]))
                }
                hits.append(MapHit(rank: rank, distance: d, target: Target(surface: s, id: a.marker.id),
                                   z: Double(a.marker.band.zPriority(order: a.marker.selected ? 1 : a.marker.order * 0.9)), centre: hypot(p.x - icon.midX, p.y - icon.midY)))
            }
            for shape in s.shapes.values {
                guard let rank = shape.shape.rank, !shape.isOut else { continue }
                let d = max(0, shape.outline.distance(to: ground) * points - shape.shape.width.value(at: frame.zoom) / 2)
                hits.append(MapHit(rank: rank, distance: d, target: Target(surface: s, id: shape.shape.id), z: Self.height(shape.shape), centre: d))
            }
            for h in s.layer?.hits(at: p) ?? [] { hits.append(MapHit(rank: h.rank, distance: h.distance, target: Target(surface: s, id: h.target), z: h.z, centre: h.centre)) }
        }
        return MapTapPicker.pick(hits)
    }
}

private final class LinkTarget: NSObject {
    private let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}

extension MapHost: MLNMapViewDelegate {
    func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) { styleLoaded(style) }
    func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) { settleSoon() }
    func mapViewDidFinishRenderingFrame(_ mapView: MLNMapView, fullyRendered: Bool) {
        guard fullyRendered else { return }
        isDrawn = true
        view.lift()
        if !warmed { warmed = true; Task { await warmUp.run(ground, round: frame.center) } }
    }
    func mapView(_ mapView: MLNMapView, didFailToLoadImage imageName: String) -> UIImage? { MapPictures.image(imageName) }
    /// (some of it did not come: better what there is than nothing)
    func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: any Error) { view.lift() }

    /// (from whichever thread works on the tile)
    nonisolated func mapView(_ mapView: MLNMapView, tileDidTriggerAction operation: MLNTileOperation, x: Int, y: Int, z: Int, wrap: Int, overscaledZ: Int, sourceID: String) {
        #if DEBUG
        TileCount.now.withLock { $0[operation.rawValue, default: 0] += 1 }
        #endif
        guard sourceID == MapStyle.pictures else { return }
        switch operation {
        case .loadFromCache, .loadFromNetwork: pictures.withLock { $0.came(fromNetwork: operation == .loadFromNetwork) }
        case .requestedFromNetwork, .error:
            guard pictures.withLock({ $0.asked(at: CACurrentMediaTime()) }) else { return }
            Task { @MainActor [weak self] in self?.lookForPictures() }
        default: break
        }
    }

    /// In a while: whether one has come.
    private func lookForPictures() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(PictureWatch.patience + 0.1))
            guard let self, ground == .satellite else { return }
            let isSeen = !model.isAsleep && UIApplication.shared.applicationState != .background
            switch pictures.withLock({ $0.look(at: CACurrentMediaTime(), isSeen: isSeen) }) {
            case .nothing: break
            case .say: model.picturesMissed += 1
            case .lookAgain: lookForPictures()
            }
        }
    }

    private func picturesSeen() { if pictures.withLock({ $0.seen(at: CACurrentMediaTime()) }) { lookForPictures() } }

    func mapView(_ mapView: MLNMapView, viewFor annotation: any MLNAnnotation) -> MLNAnnotationView? {
        let v = MLNAnnotationView(annotation: annotation, reuseIdentifier: nil)
        v.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        v.isEnabled = false
        v.isHidden = true
        return v
    }
}

extension MapHost: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    /// A tap on something opens it at once; on the empty map it waits whether a second one zooms.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        g === tap && other === twice && model.pickPoint == nil && hit(at: g.location(in: view)) == nil
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.view is UIControl { return false } // (the map's source)
        if g === tap { touched() }
        if g === pan, pan.numberOfTouches == 0 { tapCount = touch.tapCount }
        return true
    }
}
