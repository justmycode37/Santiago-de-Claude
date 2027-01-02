#if canImport(KanteEngine)
    import CoreLocation
    import KanteEngine
    import Network
    import QuartzCore
    import UIKit

    /// How the camera gets somewhere (`kante_map_travel`).
    enum MapWay {
        case atOnce
        /// Straight there, in so many seconds.
        case glides(Double)
        /// As suits the way: straight if it is near, in a flight if it is further, at once if it is far.
        case suits

        fileprivate var numbers: (how: Int32, seconds: Double) {
            switch self {
            case .atOnce: (0, 0)
            case .glides(let s): (1, s)
            case .suits: (3, 0)
            }
        }
    }

    /// What becomes of something a finger has hold of (`MapEngineView.grip`).
    enum MapHeld { case carried(CLLocationCoordinate2D), dropped(CLLocationCoordinate2D), putBack }

    /// What a hand does to the map.
    enum MapHand: Int { case drags, zooms, turns, tilts }

    /// Whom the camera goes along with (docs/map-engine.md, "Along with somebody"), as the engine numbers them.
    enum MapFollows: Int {
        /// `facing`: and the map turns as they do. `start`: a trip before anybody knows where they are on it. `away`: a trip goes on, and a hand or
        /// something else has the map.
        case nobody, here, facing, vehicle, trip, start, away

        var isOn: Bool { self != .nobody && self != .away }
        /// The traveller's own place.
        var isHere: Bool { self == .here || self == .facing }
        var isTrip: Bool { self == .trip || self == .start }
    }

    /// What the camera is told to go along with.
    enum MapAlong: Equatable {
        /// The button that leads to the traveller: again, and the map turns with them. During a trip it leads to that.
        case press
        /// (a trip that is not known yet takes the camera by itself as soon as it is)
        case here, facing, trip, nobody
        /// - Parameter near: it was chosen in a list, not on the map: the map goes near it
        case vehicle(String, near: Bool)
    }

    /// What the camera has to know to go along with somebody: where the traveller is, which way their phone points, the trip they follow (in the words
    /// of the rules), and where the vehicle is that the map has none of.
    enum MapTold: String, CaseIterable { case here, compass, trip, at }

    /// How far the map has got (`KanteMapNow.state`).
    enum MapState: Int { case waits, draws, whole, heldUp, lost, failed }

    /// The map's engine (docs/map-engine.md) in a view. All that is decided about the map is decided in Rust. Here it gets what only
    /// iOS has: a layer, fingers, files from the network, and the time of the next frame.
    final class MapEngineView: UIView {
        override class var layerClass: AnyClass { CAMetalLayer.self }

        /// The camera has moved, or something else covers the map's edges.
        var onLook: (KanteMapNow) -> Void = { _ in }
        /// A hand begins to move the map, also a wheel, or a tap that zooms or tilts it.
        var onHand: (MapHand) -> Void = { _ in }
        /// Fingers have laid it flat, or tilted it.
        var onTilt: (Bool) -> Void = { _ in }
        var onFollows: (MapFollows) -> Void = { _ in }
        var onHeld: (MapHeld) -> Void = { _ in }
        /// After each frame: what of the map moves by itself, or by a hand, is in `now`.
        var onStep: () -> Void = {}
        /// With `failed`: why.
        var onState: (MapState, String?) -> Void = { _, _ in }
        var onPicture: (PictureWatch.Tile, Bool?) -> Void = { _, _ in }

        /// (it has no layer yet, and keeps what it is told until then)
        private let map: OpaquePointer?
        private var style: String
        private var isShown = false
        private var told: KanteMapNow
        private var state = MapState.waits
        private var link: CADisplayLink?
        private var alarm: (at: Double, task: Task<Void, Never>)?
        private var loads: [UInt32: Task<Void, Never>] = [:]
        /// The number the engine knows each finger by.
        private var fingers: [ObjectIdentifier: Int64] = [:], last: Int64 = 0
        private let swipes = UIPanGestureRecognizer(), wheel = UIPanGestureRecognizer()

        /// The map as it is this moment.
        var now: KanteMapNow { kante_map_now(map) }
        /// …and as it will be once nothing that it was told moves it any more.
        var goal: KanteMapNow { kante_map_goal(map) }

        /// A station by itself in place of the map (docs/map-engine.md, "One station by itself").
        private let station: String?
        /// Where its files are from.
        private let files: (URL) async throws -> (Data, Int)

        /// - Parameters:
        ///   - size: until it is laid out
        ///   - station: only this one is shown, with nothing round it: its key
        init(
            style: String,
            look: KanteMapView = KanteMapView(lon: 0, lat: 0, zoom: 16, bearing: 0, pitch: 0),
            size: CGSize = CGSize(width: 402, height: 874),
            station: String? = nil,
            files: @escaping (URL) async throws -> (Data, Int) = { try await MapFiles.shared.file($0) }
        ) {
            self.style = style
            (self.station, self.files) = (station, files)
            map = kante_map_new(nil, size.width, size.height, 1, style, look)
            told = kante_map_now(map)
            super.init(frame: CGRect(origin: .zero, size: size))
            isMultipleTouchEnabled = true
            isOpaque = true
            // (its frame goes out with UIKit's own, so that the app's markers never are a frame ahead of it or behind)
            (layer as? CAMetalLayer)?.presentsWithTransaction = true
            if let station {
                update(channel: "station", ["open": ["key": station]])
            } else {
                // (marks and names stand on the land where the map is tilted)
                update(channel: "land", json: "true")
                tellSupply()
            }
            network.pathUpdateHandler = { [weak self] path in
                let isConstrained = path.isConstrained
                Task { @MainActor in
                    guard let self, self.isConstrained != isConstrained else { return }
                    self.isConstrained = isConstrained
                    self.tellSupply()
                }
            }
            network.start(queue: .global(qos: .utility))
            for (g, kind) in [(swipes, UIScrollTypeMask.continuous), (wheel, .discrete)] {
                g.allowedScrollTypesMask = kind
                g.allowedTouchTypes = []
                g.addTarget(self, action: #selector(scrolled))
                addGestureRecognizer(g)
            }
            tellCalm()
            for (name, does) in [
                (UIAccessibility.reduceMotionStatusDidChangeNotification, #selector(tellCalm)),
                (.NSProcessInfoPowerStateDidChange, #selector(powerChanged)),
                (ProcessInfo.thermalStateDidChangeNotification, #selector(powerChanged)),
                (UIApplication.willEnterForegroundNotification, #selector(cameBack)),
                (UIApplication.didBecomeActiveNotification, #selector(cameBack)),
                (UIApplication.didReceiveMemoryWarningNotification, #selector(trim)),
                // (iOS ends the biggest apps in the background first)
                (UIApplication.didEnterBackgroundNotification, #selector(trim))
            ] {
                NotificationCenter.default.addObserver(self, selector: does, name: name, object: nil)
            }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("made in code only")
        }

        isolated deinit {
            link?.invalidate()
            network.cancel()
            alarm?.task.cancel()
            loads.values.forEach { $0.cancel() }
            kante_map_free(map)
        }

        // MARK: What stands on the land

        private let network = NWPathMonitor()
        /// Data have to last.
        private var isConstrained = false
        /// (from any thread)
        @objc private nonisolated func powerChanged() {
            Task { @MainActor [weak self] in self?.tellSupply() }
        }
        /// How much of the buildings, trees and stations there is to be: all, or less on a phone that is hot or saves its battery.
        private func tellSupply() {
            guard station == nil else { return }
            let much = MapModel.isSparing ? 0.6 : 1
            update(channel: "scenery", json: "{\"houses\":true,\"much\":\(much),\"lean\":\(isConstrained)}")
            update(channel: "stations", json: "{\"stations\":true,\"much\":\(much),\"lean\":\(isConstrained)}")
        }

        /// Something lies over all of it: nothing has to glide or shimmer.
        var isCovered = false { didSet { if isCovered != oldValue { tellCalm() } } }

        /// Nothing glides while Reduce Motion is on.
        @objc private func tellCalm() {
            kante_map_calm(map, UIAccessibility.isReduceMotionEnabled || isCovered)
            wake()
        }

        /// (iOS lets nobody draw in the background; and what had failed is tried again)
        @objc private func cameBack() {
            if state == .failed { isShown = false }
            setNeedsLayout()
            wake()
        }
        /// It keeps what is in the picture, and gives back the rest.
        @objc private func trim() {
            kante_map_trim(map)
        }
        /// Nobody sees it for long: it gives back all of the map, and begins again with what it was told when it is seen again.
        func letGo() {
            isShown = false
            givenBack += 1
            _ = kante_map_show_on(map, nil)
            kante_map_trim(map)
        }
        /// How many times it did.
        private(set) var givenBack = 0
        private var isBehind: Bool { UIApplication.shared.applicationState == .background }

        // MARK: The layer

        /// The size it has from now on, also before it is in a window: what is asked of the camera goes by it.
        func resize(_ size: CGSize) {
            guard size.width > 0, size.height > 0 else { return }
            if frame.size != size { frame.size = size }
            let ratio = max(traitCollection.displayScale, 1)
            layer.contentsScale = ratio
            kante_map_resize(map, size.width, size.height, ratio)
            tell()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            resize(bounds.size)
            guard !isHidden, bounds.width > 0, bounds.height > 0, window != nil, !isBehind else { return }
            if !isShown {
                isShown = true
                _ = kante_map_show_on(map, Unmanaged.passUnretained(layer).toOpaque())
            }
            // (now, not with the next frame: until then the old picture would be stretched)
            step(to: CACurrentMediaTime())
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            tellSeen()
            link?.invalidate()
            link = nil
            guard window != nil else { return }
            // (weak: a link keeps its target)
            let l = CADisplayLink(target: Beat { [weak self] time, lasts in
                self?.beat = lasts
                self?.step(to: time)
            }, selector: #selector(Beat.fire))
            l.add(to: .main, forMode: .common)
            link = l
            pace()
            setNeedsLayout()
        }

        private final class Beat: NSObject {
            private let does: (_ time: Double, _ lasts: Double) -> Void
            init(_ does: @escaping (_ time: Double, _ lasts: Double) -> Void) {
                self.does = does
            }
            @objc func fire(_ link: CADisplayLink) {
                does(link.targetTimestamp, link.targetTimestamp - link.timestamp)
            }
        }

        // MARK: Frames

        override var isHidden: Bool {
            didSet {
                tellSeen()
                if isHidden { link?.isPaused = true } else { setNeedsLayout(); wake() }
            }
        }

        /// It draws, and what is sent somewhere is seen on its way.
        var isRunning: Bool { window != nil && !isHidden }

        /// Somebody sees it, if it is in a window: nothing glides where nobody does.
        var isSeen = true { didSet { tellSeen() } }
        private func tellSeen() {
            kante_map_see(map, isSeen && isRunning)
        }

        /// Seconds from one frame of the screen to the next, as it goes now.
        private(set) var beat = 1 / 60.0

        private func wake() {
            if !isHidden { link?.isPaused = false }
        }

        private func step(to time: Double) {
            guard !isBehind else { link?.isPaused = true; return }
            let again = MapCost.time("engine") { kante_map_frame(map, time) }
            link?.isPaused = !again
            fetch()
            hear()
            pace()
            tell()
            onStep()
            setAlarm(now.due)
        }

        private func hear() {
            var x = 0.0, y = 0.0
            while case let what = kante_map_event(map, &x, &y), what != 0 {
                switch what {
                case 2: MapHand(rawValue: Int(x)).map(onHand)
                case 3, 4: onTilt(what == 4)
                case 7:
                    follows = MapFollows(rawValue: Int(x)) ?? .nobody
                    onFollows(follows)
                case 8: onHeld(.carried(CLLocationCoordinate2D(latitude: y, longitude: x)))
                case 9: onHeld(.dropped(CLLocationCoordinate2D(latitude: y, longitude: x)))
                case 10: onHeld(.putBack)
                default: break
                }
            }
        }
        private(set) var follows = MapFollows.nobody
        /// (what moves with somebody needs no more frames than they have)
        private func pace() {
            let most: Float = follows.isOn && !now.isHeld ? 60 : 120
            guard let link, link.preferredFrameRateRange.maximum != most else { return }
            link.preferredFrameRateRange = CAFrameRateRange(minimum: most / 2, maximum: most, preferred: most)
        }

        /// Says what is new of the map.
        private func tell() {
            let seen = now
            if !seen.looks(like: told) { told = seen; onLook(seen) }
            guard let new = MapState(rawValue: Int(seen.state)), new != state else { return }
            state = new
            let why = new == .failed ? kante_map_error(map).map { String(cString: $0) } : nil
            onState(new, why)
        }

        /// Nothing moves, but a file is to be asked for again, or the camera goes back to what it follows.
        private func setAlarm(_ at: Double) {
            guard at != alarm?.at else { return }
            alarm?.task.cancel()
            alarm = at > 0 ? (at, Task { [weak self] in
                guard (try? await Task.sleep(for: .seconds(max(0, at - CACurrentMediaTime())))) != nil else { return }
                self?.alarm = nil
                self?.wake()
            }) : nil
        }

        // MARK: Files

        private func fetch() {
            var id: UInt32 = 0
            var address: UnsafePointer<CChar>?
            while case let what = kante_map_ask(map, &id, &address), what != 0 {
                if what == 2 {
                    loads.removeValue(forKey: id)?.cancel()
                } else if let address, let url = URL(string: String(cString: address)) {
                    load(url, for: id)
                } else {
                    kante_map_answer(map, id, nil, 0, false)
                }
            }
        }

        private func load(_ url: URL, for id: UInt32) {
            let parts = url.deletingPathExtension().pathComponents.suffix(3).compactMap(Int.init)
            let tile = url.pathExtension == "jpeg" && parts.count == 3 ?
                PictureWatch.Tile(x: parts[1], y: parts[2], z: parts[0]) : nil
            if let tile { onPicture(tile, nil) }
            loads[id] = Task { [weak self, files] in
                var file: Data?, hasFailed = false
                do {
                    let (data, status) = try await files(url)
                    if (200 ..< 300).contains(status), status != 204 { file = data }
                    hasFailed = status >= 500 || status == 429
                } catch {
                    hasFailed = true
                }
                guard !Task.isCancelled else { return }
                if let tile { self?.onPicture(tile, file != nil) }
                self?.answer(id, file, hasFailed: hasFailed)
            }
        }

        private func answer(_ id: UInt32, _ file: Data?, hasFailed: Bool) {
            guard loads.removeValue(forKey: id) != nil else { return }
            if let file {
                file.withUnsafeBytes { b in
                    // (an empty file has no address, and is there all the same)
                    var none: UInt8 = 0
                    let bytes = b.bindMemory(to: UInt8.self).baseAddress
                    withUnsafePointer(to: &none) { kante_map_answer(map, id, bytes ?? $0, b.count, false) }
                }
            } else {
                kante_map_answer(map, id, nil, 0, hasFailed)
            }
            wake()
        }

        // MARK: What it is told

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            // (a mouse's second button turns the map)
            let turns = event?.buttonMask.contains(.secondary) == true
            for t in touches {
                last += 1
                fingers[ObjectIdentifier(t)] = last
                tell(turns ? 4 : 0, t)
            }
        }
        override func touchesMoved(_ touches: Set<UITouch>, with _: UIEvent?) {
            touches.forEach { tell(1, $0) }
        }
        override func touchesEnded(_ touches: Set<UITouch>, with _: UIEvent?) {
            for t in touches {
                tell(2, t)
                fingers.removeValue(forKey: ObjectIdentifier(t))
            }
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with _: UIEvent?) {
            touches.first.map { tell(3, $0) }
            fingers.removeAll()
        }
        private func tell(_ what: Int32, _ touch: UITouch) {
            guard let finger = fingers[ObjectIdentifier(touch)] else { return }
            let p = touch.preciseLocation(in: self)
            kante_map_finger(map, what, finger, p.x, p.y, touch.timestamp)
            wake()
        }

        /// A mouse's wheel, or two fingers on a trackpad. (The engine counts as a browser does: the other way.)
        @objc private func scrolled(_ g: UIPanGestureRecognizer) {
            let by = g.translation(in: self), at = g.location(in: self)
            g.setTranslation(.zero, in: self)
            guard by != .zero else { return }
            kante_map_wheel(map, at.x, at.y, -by.x, -by.y, g === swipes, CACurrentMediaTime())
            wake()
        }

        func update(channel: String, json: String) {
            if kante_map_update(map, channel, json) { wake() }
        }

        func update(channel: String, _ value: some Encodable) {
            guard let data = try? JSONEncoder().encode(value) else { return }
            update(channel: channel, json: String(decoding: data, as: UTF8.self))
        }

        func hit(channel: String, at point: CGPoint) -> String? {
            kante_map_hit(map, channel, point.x, point.y).map { String(cString: $0) }
        }

        /// The finger that was held still on what stands at a place has hold of that now (`onHeld`), and not of the map.
        /// - Parameter covered: what covers the edges in truth; let go there it goes back
        func grip(_ c: CLLocationCoordinate2D, covered: UIEdgeInsets) -> Bool {
            defer { wake() }
            return kante_map_grip(map, c.longitude, c.latitude, 2, covered.numbers)
        }

        /// Where a place is on the screen this moment, on the land as it is drawn, and whether a hill stands before it; nil: behind the eye.
        func spot(_ c: CLLocationCoordinate2D) -> (at: CGPoint, isHidden: Bool)? {
            var x = 0.0, y = 0.0
            let found = kante_map_spot(map, c.longitude, c.latitude, &x, &y)
            return found == 0 ? nil : (CGPoint(x: x, y: y), found == 2)
        }

        /// The place of the ground at a point of the screen; nil: there is sky.
        func place(at p: CGPoint) -> CLLocationCoordinate2D? {
            var lon = 0.0, lat = 0.0
            guard kante_map_place(map, p.x, p.y, &lon, &lat) else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }

        /// Whether two fingers turn the map.
        func turns(_ on: Bool) {
            update(channel: "viewport", json: "[null, \(on)]")
        }

        func show(style: String) {
            guard style != self.style else { return }
            self.style = style
            _ = kante_map_style(map, style)
            wake()
        }

        // MARK: The camera

        /// - Parameters:
        ///   - to: `nan`: as it is, and for the pitch as it was chosen to lie there
        ///   - covered: what covers the edges there
        /// - Returns: the seconds it takes; -1: it is there at once, and `now` says so; 0: it was there already
        func travel(to: KanteMapView, covered: UIEdgeInsets, _ way: MapWay) -> Double {
            let (how, seconds) = way.numbers
            let takes = kante_map_travel(map, to, covered.numbers, how, seconds)
            hear()
            tell()
            wake()
            return takes
        }

        /// The same, to where all of them are seen so far `apart` from what covers the edges.
        func fit(_ places: [CLLocationCoordinate2D], apart: CGFloat, nearest: Double, covered: UIEdgeInsets,
                 _ way: MapWay) -> Double
        {
            let (how, seconds) = way.numbers
            let takes = kante_map_fit(map, places.numbers, places.count, [Double](repeating: apart, count: 4), nearest,
                                      0, covered.numbers, how, seconds)
            hear()
            tell()
            wake()
            return takes
        }

        private struct Whom: Encodable { var who: String, id: String? = nil, near: Bool? = nil }
        /// From here on along with them, until a hand or something else takes the map (`onFollows`).
        func goAlong(_ with: MapAlong) {
            switch with {
            case .press: update(channel: "along", json: "\"press\"")
            case .vehicle(let id, let near):
                known[.at] = nil
                update(channel: "along", ["follow": Whom(who: "vehicle", id: id, near: near)])
            default: update(channel: "along", ["follow": Whom(who: "\(with)")])
            }
            hear()
        }

        private var known: [MapTold: String] = [:]
        /// - Parameter message: `{"here":…}` and so on, as the engine reads it
        func tell(_ what: MapTold, _ message: String) {
            guard known.updateValue(message, forKey: what) != message else { return }
            update(channel: "along", json: message)
            hear()
        }

        /// Where the camera has the traveller it goes along with: their dot is there too, for one of the two ahead of the other would be seen as a tremble.
        var traveller: CLLocationCoordinate2D? {
            guard let text = hit(channel: "along", at: .zero),
                  let p = try? JSONDecoder().decode([Double].self, from: Data(text.utf8)) else { return nil }
            return CLLocationCoordinate2D(latitude: p[0], longitude: p[1])
        }

        /// Something else covers the edges.
        func cover(_ covered: UIEdgeInsets) {
            kante_map_cover(map, covered.numbers)
            tell()
            wake()
        }

        /// What is chosen on the map, which stays in sight; nil: nothing.
        func choose(_ place: CLLocationCoordinate2D?, isNew: Bool) {
            kante_map_choose(map, place?.longitude ?? .nan, place?.latitude ?? .nan, isNew)
            tell()
            wake()
        }

        /// So many steps nearer, about the middle. What it goes along with it goes on with, from there.
        func zoom(by steps: Double) {
            kante_map_zoom(map, steps, .nan, .nan, 0.3, CACurrentMediaTime())
            wake()
        }

        /// What was in the middle is seen so many points from it.
        func pan(by way: CGVector) {
            kante_map_pan(map, way.dx, way.dy, 0.3)
            hear()
            wake()
        }

        /// Whether it lies tilted from near.
        func tilt(_ on: Bool) {
            guard now.isTilted != on else { return }
            kante_map_tilt(map, on)
            wake()
        }

        #if DEBUG
            func debugTapTwice(at p: CGPoint) {
                for (k, what) in [0, 2, 0, 2].enumerated() { debugFinger(Int32(what), p, after: Double(k) * 0.03) }
            }
            /// Comes down (0), goes on (1), goes up (2), or the system takes it away (3).
            func debugFinger(_ what: Int32, _ p: CGPoint, after: Double = 0) {
                last += what == 0 ? 1 : 0
                kante_map_finger(map, what, last, p.x, p.y, CACurrentMediaTime() + after)
                wake()
            }
        #endif
    }

    extension KanteMapView {
        /// As the map is.
        static let same = KanteMapView(lon: .nan, lat: .nan, zoom: .nan, bearing: .nan, pitch: .nan)
    }

    /// The camera's own answers: no platform has projections or fits of its own (`kante_now_…`).
    extension KanteMapNow {
        /// Fingers have hold of it.
        var isHeld: Bool { Int(flags) & 2 != 0 }
        /// The camera moves, or fingers have hold of it.
        var isMoving: Bool { Int(flags) & 3 != 0 }
        /// It was chosen to lie tilted from near.
        var isTilted: Bool { tilt > 0 }
        var covered: UIEdgeInsets { UIEdgeInsets(top: top, left: left, bottom: bottom, right: right) }

        fileprivate func looks(like o: KanteMapNow) -> Bool {
            view.lon == o.view.lon && view.lat == o.view.lat && view.zoom == o.view.zoom && view.bearing == o.view
                .bearing && view.pitch == o.view.pitch && covered == o.covered && width == o.width && height == o.height
        }

        /// `MapEngineView.fit` would change nothing worth a move.
        func holds(_ places: [CLLocationCoordinate2D], covered: UIEdgeInsets, apart: CGFloat, nearest: Double) -> Bool {
            withUnsafePointer(to: self) {
                kante_now_holds($0, places.numbers, places.count, covered.numbers, [Double](repeating: apart, count: 4),
                                nearest)
            }
        }

        /// Whether all of them are in the part that `edges` leave free.
        func shows(_ places: [CLLocationCoordinate2D], in edges: UIEdgeInsets) -> Bool {
            withUnsafePointer(to: self) { kante_now_shows($0, places.numbers, places.count, edges.numbers) }
        }

        /// How it is chosen to lie at a zoom.
        func lies(at zoom: Double) -> Double {
            withUnsafePointer(to: self) { kante_now_lies($0, zoom) }
        }
    }

    private extension UIEdgeInsets {
        /// As the engine has them.
        var numbers: [Double] { [left, top, right, bottom] }
    }

    private extension [CLLocationCoordinate2D] {
        var numbers: [Double] { flatMap { [$0.longitude, $0.latitude] } }
    }
#endif
