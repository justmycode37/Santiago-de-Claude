import CoreLocation
import MapKit
import Observation
import os
import UIKit

/// How the map looks: swisstopo's map in our colours or its satellite pictures with names (the web's "map" and "satellite").
enum MapStyleChoice: String, CaseIterable, Identifiable {
    case standard, satellite
    var id: String { rawValue }
}

/// What the traveller did to the map with their fingers.
nonisolated enum MapGesture: Sendable { case pan, zoom, rotate, pitch }

/// What the map shows once it has come to rest.
struct MapViewport {
    /// The middle of the free part (between the top bar and the sheet).
    var center: CLLocationCoordinate2D
    /// The free part of the map.
    var region: MKCoordinateRegion
    /// All of the map, also what lies under the sheet: what a layer loads and draws for.
    var bounds: GeoBox
    /// The web map's zoom (`MapZoom`).
    var zoom: Double
    /// Degrees clockwise from north that point up on the screen.
    var heading: Double
    /// 0 looks straight down.
    var pitch: Double
    /// Metres from the camera to the middle.
    var distance: Double
    /// The map's size in points.
    var size: CGSize
}

/// The camera in a frame while it moves: what a layer that draws every frame needs, and nothing that costs.
struct MapCameraFrame {
    var center: CLLocationCoordinate2D
    var zoom: Double
    var heading: Double
    var pitch: Double
    var metresPerPoint: Double
}

/// The map as the rest of the app sees it: what it shows and how to move it (docs/map.md). `Map/` alone touches
/// the engine's view; a feature draws through a `MapLayer`.
@Observable
final class MapModel {
    // MARK: What it shows (once it has come to rest)

    /// nil until the map has been drawn for the first time.
    private(set) var viewport: MapViewport?
    /// A frame of it, with its style, has been drawn since the app was started. `MapHost` says so.
    var hasDrawn = false
    /// Which stops the layers leave on the map (`MapSurface.setStops`).
    private(set) var shownStops = MapStops.all

    var center: CLLocationCoordinate2D { viewport?.center ?? start.center }
    var region: MKCoordinateRegion? { viewport?.region }
    var visibleBounds: GeoBox? { viewport?.bounds }
    var zoom: Double { viewport?.zoom ?? start.zoom }
    var heading: Double { viewport?.heading ?? 0 }
    var pitch: Double { viewport?.pitch ?? 0 }
    var is3D: Bool { Self.has3D ? in3D : pitch > 5 }

    // MARK: How it looks

    var style: MapStyleChoice {
        didSet {
            guard style != oldValue else { return }
            defaults.set(style.rawValue, forKey: Self.styleKey)
            host?.styleChanged()
        }
    }

    /// Counts the times the satellite's pictures did not come (`PictureWatch`): the page says so. `MapHost` counts.
    var picturesMissed = 0
    /// Counts the times the map could not be drawn at all: the page says so. `MapHost` counts.
    var failures = 0

    /// The parts of the map the top bar and the sheet cover, from the screen's edges. The middle of the map, what `fit`
    /// fits into and the map's source keep clear of them. The shell sets it while the sheet moves.
    var insets = UIEdgeInsets(top: 60, left: 0, bottom: 280, right: 0) {
        didSet { if insets != oldValue { host?.insetsChanged() } }
    }

    /// How much of the map's lower end is covered this moment, however much that is: who the map is from stands above it. The shell sets it.
    var covered: CGFloat = 0 { didSet { if covered != oldValue { host?.placeCredit() } } }

    /// Something lies over the whole map (the sheet pulled all the way up, the AR camera): what moves on it stands still
    /// meanwhile. The shell sets it.
    var isCovered = false { didSet { if isCovered != oldValue { host?.sightChanged() } } }
    /// Connections, or the trip that is followed, are drawn: other lines keep quiet. `JourneyMapLayer` sets it.
    var showsJourney = false
    /// The levels of the station it is near.
    let levels = MapLevels()
    /// Why nothing of the map can be seen: another page is on show, or the camera, a station in 3D or a piste map lies over the whole screen, which need the
    /// phone for themselves.
    enum Away { case no, page, under }
    /// The shell sets it.
    var away = Away.no {
        didSet {
            guard away != oldValue else { return }
            if away == .no { looksAtMap() }
            host?.awayChanged()
        }
    }
    var isAway: Bool {
        get { away != .no }
        set { away = newValue ? .page : .no }
    }
    /// It has been away for a moment: it draws nothing, and nothing is fetched for it. `MapHost` says so.
    var isAsleep = false { didSet { if isAsleep != oldValue { host?.sightChanged() } } }
    /// It still draws behind another page, or only pauses while that one is scrolled: it stays in the screen's picture (`RootView`). `MapHost` says so.
    var isDrawnBehind = false
    /// The app is in the background (a followed trip goes on there). `MapHost` says so.
    var isBehind = false { didSet { if isBehind != oldValue { host?.sightChanged() } } }
    /// The app goes on in the background too, for a trip that is followed or a day that is measured, whatever is in front and whoever has the camera.
    @ObservationIgnored var goesOnUnseen: () -> Bool = { false }
    var isSeen: Bool { !isCovered && !isAsleep && !isBehind }

    /// Whether the map opens tilted from near: without it it opens flat, and "3D" only tilts it.
    #if DEBUG
        // (`dev.sh shot … -- -santiago.world NO`; the tests ask for it where they need it)
        static let has3D = UserDefaults.standard
            .object(forKey: "santiago.world") == nil ? NSClassFromString("XCTestCase") == nil : UserDefaults.standard
            .bool(forKey: "santiago.world")
    #else
        static let has3D = true
    #endif
    /// The map lies tilted wherever it is near enough (the engine's `Tilt`). The setting `map3d`; the shell keeps both the same.
    var in3D = MapModel.has3D {
        didSet {
            guard in3D != oldValue else { return }
            if in3D { fall = nil }
            host?.tiltChanged()
        }
    }
    /// Why the map is flat although nobody chose that; nil once 3D is on again. The setting says so.
    private(set) var fall: MapDiary.Fall? { didSet { defaults.set(fall?.rawValue, forKey: Self.fallKey) } }
    private static let fallKey = "santiago.world.fall"

    /// The iPhone does not keep up with the map in 3D. (Never while the map goes along with a vehicle, a trip or the traveller: who follows
    /// something in 3D goes on seeing it so. It is asked again every ten seconds of movement.)
    func giveUp3D() {
        guard in3D, !isFollowing else { return }
        in3D = false
        fall = .slow
    }

    /// At the start, with the setting: was the app gone the last time while 3D was on the screen, the map begins flat.
    /// - Returns: what the setting is from here on
    func startAgain(_ wants3D: Bool) -> Bool {
        var start = MapDiary.Start.asChosen, wants3D = wants3D
        // (what was too slow in another version may not be in this one)
        if fall == .slow,
           MapDiary.last(in: defaults).map({ $0.build != MapDiary.app }) ?? false
        { (wants3D, fall) = (
            true,
            nil
        ) }
        #if DEBUG
            let isScene = DebugScene.requested != nil // (the app is ended in the middle of every scene)
        #else
            let isScene = false
        #endif
        if Self.has3D, !isScene { start = MapDiary.start(in: defaults) }
        in3D = Self.has3D && wants3D && start == .asChosen
        if start == .off { fall = .ended }
        return wants3D && start != .off
    }
    @ObservationIgnored private lazy var ahead = EarlyMap.last(in: defaults)
    /// The app is in front. (iOS also starts it in the background, for a button or a notice: that is no start without a look at the map.)
    private func begins() {
        guard !hasBegun else { return }
        hasBegun = true
        ahead.start(build: MapDiary.app)
        ahead.keep(in: defaults)
    }
    @ObservationIgnored private var hasBegun = false
    /// Somebody has looked at the map since the app was started.
    @ObservationIgnored private(set) var wasLookedAt = false
    /// Low Power Mode is on, or the phone is hot: a map in 3D is not made ahead, and a flat one a little later (`EarlyMap`).
    static var isSparing: Bool {
        let p = ProcessInfo.processInfo
        return p.isLowPowerModeEnabled || p.thermalState == .serious || p.thermalState == .critical
    }

    /// Whether a map in 3D is made before anybody looks at it; asked with the app in front.
    func mayMakeAhead() -> Bool {
        begins()
        return ahead.may(isSparing: Self.isSparing)
    }
    /// (Before `begins` the mark is still the last start's, which is to be read first: the map is laid out, and may even fall asleep, before anything is made.)
    func makesAhead(_ now: Bool) {
        if hasBegun, ahead.making(now) { ahead.keep(in: defaults) }
    }
    func madeAhead() {
        if hasBegun, ahead.isMaking, ahead.made() { ahead.keep(in: defaults) }
    }
    func looksAtMap() {
        begins()
        wasLookedAt = true
        if ahead.looked() { ahead.keep(in: defaults) }
    }
    /// Settings › Map and display: two fingers turn the map.
    var turns = true { didSet { if turns != oldValue { host?.optionsChanged() } } }

    /// Which way the phone points, degrees from north: the cone of the dot.
    private(set) var facing: Double?
    /// - Parameter spread: half the angle it may be off
    func points(to degrees: Double?, spread: Double) {
        if facing != degrees { facing = degrees }
        tell(.compass, degrees.map { Facing(deg: ($0 * 2).rounded() / 2, spread: spread.rounded()) })
    }
    private struct Facing: Encodable { var deg, spread: Double }
    /// Where the traveller is, and to how many metres (nil: not known).
    private(set) var here: (at: CLLocationCoordinate2D, accuracy: Double?)?
    /// Metres a second, as the last fix has it.
    @ObservationIgnored private var speed: Double?
    private struct Dot: Encodable { var at: [Double], acc: Double?, speed: Double? }
    private func tellHere() {
        tell(
            .here,
            here.map { Dot(at: [$0.at.latitude, $0.at.longitude], acc: $0.accuracy, speed: isInside ? nil : speed) }
        )
    }
    /// While a station's own ways say where they are: what the last fix said. (`here` is the place on the ways then.)
    @ObservationIgnored private var outside: (at: CLLocationCoordinate2D, accuracy: Double?)?
    @ObservationIgnored private var isInside = false

    /// The vehicle the traveller is in, and how many metres ahead of its middle: the dot is at that place in it, on its track and as high, wherever the fixes are.
    /// `isEntering`: they have just got in, and the vehicle still comes to them: the dot is where `carriedPlace` says.
    struct Carried: Equatable { var vehicle: String, metres: Double, isEntering = false }
    var carried: Carried? { didSet { if carried == nil, oldValue != nil { host?.carry(nil) } } }
    @ObservationIgnored var carriedPlace: () -> CLLocationCoordinate2D? = { nil }
    /// Where the map shows them at this moment; nil: nobody sees it.
    func shownPlace() -> CLLocationCoordinate2D? {
        showsUser && !isAsleep ? host?.seenDot : nil
    }
    /// The place is forgotten: then nobody is in a vehicle either.
    @ObservationIgnored var forgotten: () -> Void = {}
    /// Whether the traveller's dot is on the map (the app may use the location).
    var showsUser = false

    // MARK: Along with somebody

    /// Whom the map goes along with. The engine says it, and ends it: by a hand, or by whatever else moves the map.
    private(set) var follows = MapFollows.nobody
    var isFollowing: Bool { follows.isOn }

    /// The locate button was tapped: its arrival at the traveller's dot is felt, once.
    @ObservationIgnored var arrivalIsFelt = false

    func goAlong(_ with: MapAlong) {
        if with != .nobody { viewChosen = true; moves += 1 }
        run { $0.goAlong(with) }
    }

    /// What the camera has to know to go along with somebody, as the engine reads it.
    func tell(_ what: MapTold, _ known: (some Encodable)?) {
        guard let data = try? JSONEncoder().encode([what.rawValue: known]) else { return }
        tell(what, message: String(decoding: data, as: UTF8.self))
    }
    func tell(_ what: MapTold, message: String) {
        if let host, host.isReady { host.tell(what, message) } else { told[what] = message }
    }
    /// (what was said before there was a map)
    @ObservationIgnored private var told: [MapTold: String] = [:]

    func followed(_ who: MapFollows) {
        follows = who
        if !who.isHere { arrivalIsFelt = false }
        followListeners.send(who)
    }

    // MARK: Moving it

    enum Curve { case smooth, linear }

    /// Counts what sends the camera somewhere: fingers, the buttons on the map, a search, a journey. (Not one that follows something, second by second.)
    @ObservationIgnored private(set) var moves = 0

    /// Brings a place to the middle.
    func show(_ c: CLLocationCoordinate2D, zoom: Double = 16, animated: Bool = true) {
        setCamera(center: c, zoom: zoom, heading: 0, pitch: 0, duration: animated ? 0.6 : 0)
    }

    /// Something was opened (a place): the map goes there, unless it is in sight already.
    /// - Parameter zoom: at least as near as this
    func reveal(_ c: CLLocationCoordinate2D, zoom least: Double) {
        if !isInSight(c) { setCamera(center: c, zoom: max(host?.frame.zoom ?? zoom, least)) }
    }

    /// In the free part of the map, and it stays there: not on a map that goes along with something, nor while nobody has chosen what it shows, as
    /// the first position would take it away again.
    func isInSight(_ c: CLLocationCoordinate2D) -> Bool {
        viewChosen && !isFollowing && host?.sees(c) == true
    }

    /// Shows all the points, north up, in the free part of the map.
    func fit(_ points: [CLLocationCoordinate2D], maxZoom: Double = 17, padding: CGFloat = 36, animated: Bool = true) {
        guard let box = GeoBox(points) else { return }
        fit(box, maxZoom: maxZoom, padding: padding, animated: animated)
    }

    func fit(_ box: GeoBox, maxZoom: Double = 17, padding: CGFloat = 36, animated: Bool = true) {
        viewChosen = true
        moves += 1
        run { $0.fit(box, maxZoom: maxZoom, padding: padding, duration: animated ? 0.6 : 0) }
    }

    /// `fit` would change nothing worth a move: all the points are seen, about as large as they could be.
    func shows(_ points: [CLLocationCoordinate2D], maxZoom: Double = 17, padding: CGFloat = 36) -> Bool {
        GeoBox(points).map { host?.shows($0, maxZoom: maxZoom, padding: padding) ?? false } ?? false
    }

    /// Moves the camera; what is nil stays as it is. The map goes along with nobody then.
    /// - Parameters:
    ///   - zoom: the web's zoom; or `distance`: metres from the camera to the middle
    ///   - pitch: 0 is how the map lies: flat, in 3D as it was chosen
    func setCamera(
        center: CLLocationCoordinate2D? = nil,
        zoom: Double? = nil,
        distance: Double? = nil,
        heading: Double? = nil,
        pitch: Double? = nil,
        duration: TimeInterval = 0.6,
        curve: Curve = .smooth
    ) {
        moves += 1
        viewChosen = true
        run { $0.move(
            center: center,
            zoom: zoom,
            distance: distance,
            heading: heading,
            pitch: pitch,
            duration: duration,
            curve: curve
        ) }
    }

    /// Between looking straight down and across the land.
    func toggle3D() {
        if Self.has3D { in3D.toggle(); return }
        if is3D { setCamera(pitch: 0) }
        else { setCamera(zoom: zoom < Self.min3DZoom ? Self.min3DZoom : nil, pitch: 60) }
    }
    /// From further away there is nothing to see across.
    static let min3DZoom = 13.0

    /// Fingers are moving the map.
    var isTouched: Bool { host?.isTouched ?? false }

    // MARK: Listening

    /// The traveller moved the map themselves.
    /// The listener is forgotten with its owner.
    func onUserGesture(_ owner: AnyObject, _ then: @escaping (MapGesture) -> Void) {
        gestureListeners.add(owner, then)
    }

    /// The map goes along with somebody else from now on.
    func onFollows(_ owner: AnyObject, _ then: @escaping (MapFollows) -> Void) {
        followListeners.add(owner, then)
    }

    /// Every frame in which the camera moves. Cheap work only.
    func onCameraMove(_ owner: AnyObject, _ then: @escaping (MapCameraFrame) -> Void) {
        moveListeners.add(owner, then)
    }

    /// A long press anywhere (0.5 s).
    func onLongPress(_ owner: AnyObject, _ then: @escaping (CLLocationCoordinate2D) -> Void) {
        pressListeners.add(
            owner,
            then
        )
    }

    /// While set, a tap picks a point of the map and nothing else ("Pick a spot on the map").
    @ObservationIgnored var pickPoint: ((CLLocationCoordinate2D) -> Void)?

    // MARK: Layers

    /// Puts a layer on the map (once); it draws as soon as there is one.
    func add(_ layer: MapLayer) {
        guard !layers.contains(where: { $0 === layer }) else { return }
        layers.append(layer)
        host?.attach(layer)
    }

    func remove(_ layer: MapLayer) {
        layers.removeAll { $0 === layer }
        host?.detach(layer)
    }

    // MARK: Where it opens

    /// The last place the traveller was at zoom 15, else Bern at 13, as the web map does.
    private(set) var start: (center: CLLocationCoordinate2D, zoom: Double)
    /// The camera has been put somewhere on purpose: the first fix does not take it away.
    @ObservationIgnored private var viewChosen = false

    private static let bern = (center: CLLocationCoordinate2D(latitude: 46.9480, longitude: 7.4474), zoom: 13.0)
    static let switzerland = GeoBox(west: 5.7, south: 45.6, east: 10.7, north: 48.0)
    private static let styleKey = "santiago.map.style", placeKey = "santiago.map.last"

    /// A fix: the first one in Switzerland opens the map there, and the last is kept for the next start (to about 10 m).
    /// - Parameters:
    ///   - speed: metres a second; nil: not known
    func located(_ c: CLLocationCoordinate2D, accuracy: Double? = nil, speed: Double? = nil) {
        if isInside { outside = (c, accuracy) } else { here = (c, accuracy) }
        self.speed = speed
        tellHere()
        let isOnTheMap = Self.switzerland.contains(c)
        keeper.place(c, speed: speed, isKept: isOnTheMap)
        guard isOnTheMap else { return }
        if !viewChosen {
            // (there is no map yet: it begins at the last place there was until then)
            if host == nil { start = (c, 15) } else {
                viewChosen = true
                run { $0.open(at: c) }
            }
        }
        if Date().timeIntervalSince(savedAt) > 30 {
            savedAt = Date()
            defaults.set(
                [(c.latitude * 1e4).rounded() / 1e4, (c.longitude * 1e4).rounded() / 1e4],
                forKey: Self.placeKey
            )
        }
    }

    /// They walk through a station whose ways are known: they are here on them, whatever the fixes say below its roof. nil: the fixes count again.
    func stands(inside c: CLLocationCoordinate2D?, accuracy: Double? = nil, level _: Double = 0) {
        guard c != nil || isInside else { return }
        if !isInside { outside = here }
        isInside = c != nil
        if let c {
            guard here.map({ $0.at.isSame(as: c) && $0.accuracy == accuracy }) != true else { return }
            here = (c, accuracy)
        } else {
            (here, outside) = (outside, nil)
        }
        tellHere()
    }

    /// The app may not know where the traveller is any more: nor does the map, now and at the next start.
    func forgetPlace() {
        keeper.forgetPlace()
        (here, outside, isInside) = (nil, nil, false)
        tellHere()
        points(to: nil, spread: 0)
        forgotten()
        savedAt = .distantPast
        defaults.removeObject(forKey: Self.placeKey)
        start = Self.bern
    }

    // MARK: Plumbing

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var savedAt = Date.distantPast
    @ObservationIgnored private(set) var layers: [MapLayer] = []
    /// Parts of the map that are kept for where there is no network.
    @ObservationIgnored let keeper = MapKeep()
    @ObservationIgnored private lazy var whereYouAre = WhereYouAre(map: self)
    /// The app has begun on another page: the map is made in steps, so that no finger on that page waits for it (`MapHost`). The shell sets it.
    @ObservationIgnored var isMadeInSteps = false
    /// The map view, made when it is first shown and kept.
    @ObservationIgnored private var host: MapHost?
    @ObservationIgnored private var pending: [(MapHost) -> Void] = []
    @ObservationIgnored let gestureListeners = Listeners<MapGesture>()
    @ObservationIgnored private let followListeners = Listeners<MapFollows>()
    @ObservationIgnored let moveListeners = Listeners<MapCameraFrame>()
    @ObservationIgnored let pressListeners = Listeners<CLLocationCoordinate2D>()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        fall = defaults.string(forKey: Self.fallKey).flatMap(MapDiary.Fall.init)
        style = defaults.string(forKey: Self.styleKey).flatMap(MapStyleChoice.init) ?? .standard
        if let p = defaults.array(forKey: Self.placeKey) as? [Double], p.count == 2,
           case let c = CLLocationCoordinate2D(latitude: p[0], longitude: p[1]), Self.switzerland.contains(c)
        {
            start = (c, 15)
        } else {
            start = Self.bern
        }
    }

    /// Now, or as soon as the map has a size.
    private func run(_ move: @escaping (MapHost) -> Void) {
        if let host, host.isReady { move(host) } else { pending.append(move) }
    }

    /// (Not an `isolated deinit`: with one the tests' module does not compile, "containing class is not isolated to an actor".)
    deinit {
        let host = host
        if Thread.isMainThread { MainActor.assumeIsolated { host?.close() } }
        else { Task { @MainActor in host?.close() } }
    }

    /// The land of the map, once there is one (`HillWatch`).
    var world: (any MapLand)? {
        #if DEBUG
            if let debugLand { return debugLand }
        #endif
        return host?.view.engine
    }
    #if DEBUG
        /// The tests' own.
        @ObservationIgnored var debugLand: (any MapLand)?
    #endif

    func hostView() -> MapHost {
        if let host { return host }
        let h = MapHost(model: self)
        host = h
        h.attach(whereYouAre)
        for l in layers { h.attach(l) }
        return h
    }

    func ready() {
        guard let host else { return }
        for what in MapTold.allCases { if let message = told.removeValue(forKey: what) { host.tell(what, message) } }
        let moves = pending
        pending = []
        for m in moves { m(host) }
    }

    #if DEBUG
        /// The app has ended as far as a test goes, which may keep it: its map goes, with all it has on the graphics chip.
        func end() {
            host?.close()
            host?.view.removeFromSuperview()
            host = nil
        }

        /// The place in the middle of the free part and where a place is on the screen, in the frame drawn last (`VehicleTrace`).
        var debugMiddle: CLLocationCoordinate2D { host.map { $0.view.coordinate(at: CGPoint(
            x: $0.freeRect.midX,
            y: $0.freeRect.midY
        )) } ?? center }
        /// As if fingers had brought the map so near.
        func debugNear(_ zoom: Double) {
            guard let host else { return }
            host.view.engine.zoom(by: zoom - host.frame.zoom)
        }
        func debugPoint(_ c: CLLocationCoordinate2D) -> CGPoint? {
            host?.view.engine.spot(c)?.at
        }
    #endif

    func settled(_ v: MapViewport) {
        viewport = v
    }
    func stopsAsked(_ s: MapStops) {
        if shownStops != s { shownStops = s }
    }

    func gesture(_ g: MapGesture) {
        viewChosen = true
        moves += 1
        gestureListeners.send(g)
    }
}

/// Who wants to hear of something, without keeping them alive.
final class Listeners<Value> {
    private var list: [(owner: Weak, then: (Value) -> Void)] = []
    private struct Weak { weak var object: AnyObject? }

    func add(_ owner: AnyObject, _ then: @escaping (Value) -> Void) {
        list.removeAll { $0.owner.object == nil || $0.owner.object === owner }
        list.append((Weak(object: owner), then))
    }

    func send(_ value: Value) {
        for l in list where l.owner.object != nil { l.then(value) }
    }
    var isEmpty: Bool { list.isEmpty }
}
