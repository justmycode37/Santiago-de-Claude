import CoreLocation
import Network
import Observation
import UIKit

/// The tour's stage: the app's own map, lent for as long as the tour is up and seen through its clear cover. Each page has its place in it: the flight down to
/// the station (`TourFlight`), the journey with the guide (`DemoTimeline`), the town. What moves is a function of the seconds a display link counts, which runs
/// only while something moves. Where nothing is to move, or no map can be loaded, `still` says which picture is shown in its place.
@Observable
final class TourStage {
    /// The film's journey: what the guide says now, and how many metres are left to walk.
    private(set) var card = DemoCard.walkToTram
    private(set) var metres: Int?
    private(set) var isPlaying = false
    /// The film has come to its end.
    private(set) var isOver = false
    /// The picture over the map; nil: the map itself is seen.
    private(set) var still: TourStill? = .town

    @ObservationIgnored private let map: MapModel
    @ObservationIgnored private let live: LiveVehiclesStore
    /// Reduce Motion: pictures only.
    @ObservationIgnored private let isCalm: Bool
    @ObservationIgnored private let monitor = NWPathMonitor()
    /// Without a network, or with one that is to be spared, it is pictures too.
    @ObservationIgnored private var isSparing = false
    @ObservationIgnored private var page: TourPage?
    @ObservationIgnored private var clock = 0.0
    @ObservationIgnored private var hasFlown = false
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var last: CFTimeInterval?
    @ObservationIgnored private var way: TourWay?
    @ObservationIgnored private var tram: TourTram?
    @ObservationIgnored private var tramLayer: VehicleLayer?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(map: MapModel, live: LiveVehiclesStore, isCalm: Bool) {
        (self.map, self.live, self.isCalm) = (map, live, isCalm)
        map.lend { $0 is VehicleLayer }
        monitor.pathUpdateHandler = { [weak self] path in
            let spares = path.status == .unsatisfied || path.isConstrained
            Task { @MainActor in self?.spare(spares) }
        }
        monitor.start(queue: DispatchQueue(label: "santiago.tour"))
    }

    private var isStill: Bool { isCalm || isSparing }

    private func spare(_ now: Bool) {
        guard now != isSparing else { return }
        isSparing = now
        if let page { self.page = nil; show(page) }
    }

    /// The parts of the map the page's words cover.
    var room = UIEdgeInsets(top: 60, left: 0, bottom: 300, right: 0) { didSet { if room != oldValue { map.insets = room; if link == nil { lay() } } } }

    // MARK: The pages

    func show(_ to: TourPage) {
        guard to != page else { return }
        let from = page
        page = to
        stop()
        // (the live vehicles are seen on the first page alone; behind the pages one reads nothing is to move)
        live.makesWay = to != .hello
        guard !isStill else {
            still = to == .hello ? .station : to == .guide ? .ride : .town
            (card, isOver) = (.getOff, true)
            return
        }
        switch to {
        case .hello:
            strikeFilm()
            hasFlown ? begin(at: TourFlight.end) : fly()
        case .search, .guide:
            // (one page ahead: its part of the map is there when it opens)
            setFilm()
            begin(at: 0)
            if to == .guide { play() }
        case .explore, .places, .travel, .location:
            strikeFilm()
            still = nil
            if from == .guide { map.setCamera(TourFlight.town, takes: 1.2) } else { lay() }
        }
    }

    private func begin(at t: Double) {
        clock = t
        isOver = false
        still = nil
        lay()
    }

    /// Once the town is there, down to the station: until then a picture of it is over the map.
    private func fly() {
        still = .town
        clock = 0
        lay()
        task = Task { [weak self] in
            // (whole in a second or two; while trains come and names move it may never quite be: after a while it is enough that nothing is bare)
            var whole = 0, polls = 0
            while whole < 3 {
                guard (try? await Task.sleep(for: .milliseconds(80))) != nil, let self else { return }
                polls += 1
                whole = map.isWhole || (polls > 45 && !map.isBare) ? whole + 1 : 0
            }
            guard let self, !Task.isCancelled else { return }
            hasFlown = true
            still = nil
            // (the picture fades first)
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
            play()
        }
    }

    // MARK: What moves

    private var end: Double { page == .hello ? TourFlight.end : DemoTimeline.end }

    /// The button on the film, and a touch on the first page: nothing moves that cannot be stopped.
    func toggle() {
        if isPlaying { stop() } else if isOver { begin(at: 0); play() } else if page == .guide || clock > 0 { play() }
    }

    private func play() {
        guard link == nil, clock < end else { return }
        let l = CADisplayLink(target: Beat { [weak self] in self?.beat($0) }, selector: #selector(Beat.fire(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        (link, last, isPlaying) = (l, nil, true)
    }

    private func stop() {
        task?.cancel()
        link?.invalidate()
        (task, link, last) = (nil, nil, nil)
        if isPlaying { isPlaying = false }
    }

    private func beat(_ l: CADisplayLink) {
        // (after a break, in the background or in a stutter, it goes on from where it was)
        clock = min(end, clock + min(1.0 / 20, max(0, l.targetTimestamp - (last ?? l.targetTimestamp - 1.0 / 60))))
        last = l.targetTimestamp
        lay()
        if clock >= end { stop(); isOver = true }
    }

    /// The map as it is at this moment.
    private func lay() {
        switch page {
        case .hello: map.setCamera(TourFlight.shot(at: clock), takes: 0)
        case .search, .guide:
            let f = DemoTimeline.frame(at: clock)
            way?.you = f.asTram ? nil : f.you
            tram?.metres = DemoTimeline.tram(at: clock)
            map.setCamera(f.camera, takes: 0)
            let left = f.left.map { Int(($0 / 10).rounded(.up)) * 10 }
            if metres != left { metres = left }
            if card != f.card {
                card = f.card
                if card == .getOff, page == .guide, isPlaying { Haptics.play(.getOff) }
            }
        default: map.setCamera(TourFlight.town, takes: 0)
        }
    }

    /// The film's own things on the map, in place of the live vehicles.
    private func setFilm() {
        guard way == nil else { return }
        let w = TourWay(), t = TourTram(), l = VehicleLayer(source: t)
        (way, tram, tramLayer) = (w, t, l)
        map.add(w)
        map.add(l)
    }

    private func strikeFilm() {
        if let way { map.remove(way) }
        if let tramLayer { map.remove(tramLayer) }
        (way, tram, tramLayer) = (nil, nil, nil)
    }

    /// The map is the app's again.
    func strike(showsUser: Bool) {
        stop()
        monitor.cancel()
        strikeFilm()
        map.takeBack(showsUser: showsUser)
        live.makesWay = false
    }

    /// (a display link keeps its target)
    private final class Beat: NSObject {
        private let run: (CADisplayLink) -> Void
        init(_ run: @escaping (CADisplayLink) -> Void) { self.run = run }
        @objc func fire(_ l: CADisplayLink) { run(l) }
    }

    #if DEBUG
    /// A scene: this moment, and it stands.
    func hold(at t: Double) { stop(); hasFlown = true; begin(at: t) }
    #endif
}

private extension MapModel {
    func setCamera(_ s: MapShot, takes: Double) {
        setCamera(center: s.center, zoom: s.zoom, heading: s.heading, pitch: s.pitch, duration: takes, curve: takes > 0 ? .smooth : .linear)
    }
}

/// The film's lines, its stops and you.
private final class TourWay: MapLayer {
    private var surface: MapSurface?
    private var isDrawn = false
    /// nil: on the tram, which one sees.
    var you: CLLocationCoordinate2D? {
        didSet {
            guard isDrawn, (you == nil) == (oldValue == nil) else { return drawMarkers() }
            if let you { surface?.moveMarkers(["you": you]) }
        }
    }
    static let line = ShownLine(category: "T", number: "9", operator: "Städtische Verkehrsbetriebe Bern")
    private static let walk = UIColor(Palette.walk)

    func attach(to surface: MapSurface) {
        self.surface = surface
        let color = LineColors.color(for: Self.line)
        let ride = DemoRoute.track.coordinates(from: DemoRoute.rideStart, to: DemoRoute.rideEnd)
        func dots(_ id: String, _ l: DemoRoute.Line) -> MapShape {
            MapShape(id: id, geometry: .line(l.coordinates()), stroke: Self.walk, width: 6, dash: [0.01, 1.75], band: .journey, order: 4)
        }
        surface.setShapes([MapShape(id: "ride", geometry: .line(ride), stroke: UIColor(hex: color.bg), width: 8, band: .journey, on: .road, order: 2),
                           dots("walk1", DemoRoute.walk1), dots("walk3", DemoRoute.walk3)])
        drawMarkers()
    }

    func detach() { (surface, isDrawn) = (nil, false) }

    private func drawMarkers() {
        guard let surface else { return }
        let color = LineColors.color(for: Self.line)
        func stop(_ id: String, _ at: Double, _ name: String) -> MapMarker {
            var m = MapMarker(id: id, coordinate: DemoRoute.coordinate(DemoRoute.track.at(at)), icon: .rideStop(color, radius: 5.5, stroke: 2.5))
            (m.name, m.band, m.importance) = (name, .stops, -1000)
            m.nameStyle = MapNameStyle(size: 14, weight: .semibold, maxWidth: 150, lines: 2, sides: [.right, .left, .above])
            return m
        }
        var markers = [stop("from", DemoRoute.rideStart, "Hirschengraben"), stop("to", DemoRoute.rideEnd, "Bern, Bahnhof")]
        if let you {
            var dot = MapMarker(id: "you", coordinate: you, icon: .you)
            (dot.band, dot.order) = (.user, 1)
            markers.append(dot)
        }
        surface.setMarkers(markers)
        isDrawn = true
    }
}

/// Tram 9 between the two stops, where the film has it.
private final class TourTram: VehicleSource {
    let vehicles: [MapVehicle]
    let layout = VehicleLayout()
    let isStale = false, focusedVehicle: String? = nil, openVehicle: String? = nil, showsAtAnyZoom = false
    /// How far along the track it is.
    var metres = DemoRoute.rideStart

    private static let leaves = 1000.0
    private static let motion = HopMotion(accel: 1, brake: 1, cruise: 11, lenM: DemoRoute.rideEnd - DemoRoute.rideStart)
    /// So long it would take in truth: its own clock runs faster than the film's.
    private static let takes = motion.lenM / motion.cruise + motion.cruise

    init() {
        var line = Kante_V1_Line()
        (line.mode, line.category, line.name, line.operator) = (.tram, "T", "9", TourWay.line.operator)
        func part(_ a: Double, _ b: Double) -> HopWayData {
            HopWayData(path: Polyline.encode(DemoRoute.track.coordinates(from: a, to: b, step: 4), precision: 5),
                       motion: HopMotion(accel: Self.motion.accel, brake: Self.motion.brake, cruise: Self.motion.cruise, lenM: b - a))
        }
        let a = DemoRoute.rideStart, b = DemoRoute.rideEnd
        func at(_ s: Double) -> CLLocationCoordinate2D { DemoRoute.coordinate(DemoRoute.track.at(s)) }
        var hop = VehicleHop(from: at(a), to: at(b), dep: Self.leaves, arr: Self.leaves + Self.takes, nextSeq: 2, frac: 0, t: Self.leaves, way: part(a, b), point: nil,
                             onward: OnwardHop(nextSeq: 3, to: at(DemoRoute.track.total), dep: Self.leaves + 200, arr: Self.leaves + 230, way: part(b, DemoRoute.track.total)), mode: .tram)
        hop.behind = part(0, a)
        hop.lineName = "9"
        vehicles = [MapVehicle(id: "tour", hop: hop, make: .of(mode: .tram, category: "T", operator: TourWay.line.operator, name: "9"),
                               line: ShownLine(line, to: "Wankdorf Bahnhof"), headsign: "", live: true, extra: false)]
    }

    /// The moment at which it is that far, by its own way of driving.
    func engineNow() -> Double {
        let share = (metres - DemoRoute.rideStart) / Self.motion.lenM
        var (low, high) = (0.0, 1.0)
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if VehicleMotion.wayShare(Self.motion, Self.takes, middle) < share { low = middle } else { high = middle }
        }
        return Self.leaves + high * Self.takes
    }
    func sectors(at edge: CLLocationCoordinate2D) -> [(letter: String, coordinate: CLLocationCoordinate2D)] { [] }
    func vehicleTapped(_ id: String) {}
}
