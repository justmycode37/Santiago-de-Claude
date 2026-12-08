import CoreLocation
import MapKit
import Observation
import SwiftUI

/// The live vehicles on the map (src/app/live-vehicles.ts): from zoom 14 when Settings has them on, the engine's stream
/// (`StreamVehicles`) when it has one, else `Vehicles` every 15 s; while a journey is tracked, only the vehicles of its rides
/// at any zoom. Each vehicle is moved on every fraction of a second along its hop's way (`VehicleMotion`), so it glides
/// between the engine's answers.
@Observable
final class LiveVehiclesStore {
    /// What the map draws for a vehicle.
    struct Marker: Identifiable, Equatable {
        var id: String
        var coordinate: CLLocationCoordinate2D
        /// The way it drives in (degrees, true north), nil where it stands.
        var heading: Double?
        var line: ShownLine
        var headsign: String
        /// The live data has not come for a while: drawn faded.
        var dim: Bool
        var followed: Bool

        static func == (a: Marker, b: Marker) -> Bool {
            a.id == b.id && a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude
                && a.heading == b.heading && a.dim == b.dim && a.followed == b.followed
        }
    }

    /// The vehicles to draw now, nearest the map's middle first.
    private(set) var markers: [Marker] = []
    /// The vehicle whose card is open (`tripID|serviceDate`).
    var selectedKey: String?
    /// The vehicle the camera follows.
    private(set) var followedKey: String?
    /// The vehicle you are on while a trip is followed: ringed like the followed one, without moving the camera.
    var mineKey: String?
    /// How the map is turned (degrees), for the arrows: a vehicle's heading is drawn relative to it.
    var mapHeading = 0.0
    /// A followed trip is on (the tracking owns the camera): a vehicle is not followed meanwhile.
    var cameraTaken = false
    /// How many vehicles are known (for the card's "not on the map").
    var knownCount: Int { entries.count }

    // MARK: Tuning

    /// From here in (the map's width in degrees: about zoom 14) vehicles are shown.
    static let minZoomSpan = 0.04
    /// Labels join the dots from about zoom 16.
    static let pillSpan = 0.0105
    /// At most this many are asked for and shown (the nearest the middle of the view).
    static let cap = 250
    static let drawCap = 160
    static let pollSeconds = 15.0
    static let dimAfter = 45.0, dropAfter = 120.0
    /// How often the vehicles are moved on: once a second, each gliding there over the next second (a lighter load on the main
    /// thread than moving 160 annotations five times a second).
    static let tickSeconds = 1.0

    // MARK: Internals

    private struct Entry {
        var vehicle: Kante_V1_Vehicle
        var hop: VehicleHop
        var line: ShownLine
        var shown: VehicleMotion.Shown?
        var shownAt: Double
    }

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let kante: KanteClient
    @ObservationIgnored private var entries: [String: Entry] = [:]
    @ObservationIgnored private let paths = HopPaths()
    /// engine time − this device's clock (s), as the last answer says it; the engine's clock never goes back.
    @ObservationIgnored private let clock: EngineClock
    @ObservationIgnored private var lastAnswer: Date?
    /// The last time the stream itself said something (the polls meanwhile do not count: they would hide a silent stream).
    @ObservationIgnored private var lastStreamAnswer: Date?
    @ObservationIgnored private var watched: Set<String>?
    @ObservationIgnored private var watchedView: LiveBox?
    @ObservationIgnored private var box: LiveBox?
    @ObservationIgnored private var mode = ""
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastFollowMove = Date.distantPast
    @ObservationIgnored private var active = true

    init(app: AppModel, kante: KanteClient = .shared, clock: EngineClock = EngineClock()) {
        self.clock = clock
        self.app = app
        self.kante = kante
    }

    // MARK: What is wanted

    /// Whether the map shows them now: Settings has them on and the map is close enough, or a journey's rides are watched.
    private var wanted: Bool {
        guard active else { return false }
        if watched != nil { return true }
        guard app.settings.settings.liveVehicles, let r = app.visibleRegion else { return false }
        return r.span.longitudeDelta <= Self.minZoomSpan
    }

    /// How close the map is: the labels show from `pillSpan`.
    var showsLabels: Bool { (app.visibleRegion?.span.longitudeDelta ?? 1) <= Self.pillSpan }

    /// Called whenever the map has moved, Settings changed or the app came back: the stream or poll is kept, moved to the
    /// new box, or stopped.
    func update() {
        guard wanted else {
            if box != nil || !entries.isEmpty { stop() }
            return
        }
        let trips = watched, view: LiveBox
        if let trips, !trips.isEmpty, let v = watchedView { view = v } else if let r = app.visibleRegion {
            view = LiveBox(LiveRegion(latitude: r.center.latitude, longitude: r.center.longitude, latitudeDelta: r.span.latitudeDelta, longitudeDelta: r.span.longitudeDelta))
        } else { return }
        let mode = trips.map { "trips:" + $0.sorted().joined(separator: ",") } ?? "map"
        if mode == self.mode, let box, box.contains(view) { return } // still covered: the stream or poll goes on as it is
        if mode != self.mode { stop() } else { cancelFetching() }
        self.mode = mode
        let padded = VehicleMotion.pad(view, trips != nil ? 0.3 : 0.35)
        guard padded.isAskable else { box = nil; return }
        box = padded
        generation += 1
        let id = generation
        streamTask = Task { [weak self] in await self?.runStream(padded, id) }
        startTicking()
    }

    /// The app goes to the background (no point in moving vehicles nobody sees) or comes back.
    func setActive(_ on: Bool) {
        active = on
        if on { update() } else { stop() }
    }

    /// Only the vehicles of these trips (`tripID|serviceDate`), at any zoom, in or around `view`; nil: the map's again.
    func watch(trips: Set<String>?, view: LiveBox? = nil) {
        guard watched != trips || watchedView != view else { return }
        watched = trips
        watchedView = view
        if trips == nil { mode = ""; stop() }
        update()
    }

    private func cancelFetching() {
        streamTask?.cancel()
        pollTask?.cancel()
        streamTask = nil
        pollTask = nil
    }

    func stop() {
        cancelFetching()
        tickTask?.cancel()
        tickTask = nil
        generation += 1
        entries = [:]
        markers = []
        box = nil
        mode = ""
        lastAnswer = nil
        lastStreamAnswer = nil
    }

    // MARK: The stream, and polling while it is down

    private func runStream(_ box: LiveBox, _ id: Int) async {
        var fails = 0
        while id == generation, !Task.isCancelled {
            let started = Date()
            let consumer = Task { [weak self] in
                guard let self else { return }
                var request = Kante_V1_StreamVehiclesRequest()
                request.bbox = box.proto
                do {
                    for try await answer in kante.streamVehicles(request) {
                        guard id == generation else { return }
                        fails = 0
                        stopPolling()
                        lastStreamAnswer = Date()
                        apply(answer)
                    }
                } catch {
                    // (refused or failed: polled meanwhile, and asked again)
                }
            }
            // a stream that is open but brings nothing for `StreamWatch.stallAfter` counts as broken
            let watchdog = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard let self, !Task.isCancelled else { return }
                    if StreamWatch.stalled(lastStream: lastStreamAnswer, started: started, now: Date()) { consumer.cancel(); return }
                }
            }
            await withTaskCancellationHandler { await consumer.value } onCancel: { consumer.cancel() }
            watchdog.cancel()
            guard id == generation, !Task.isCancelled else { return }
            fails += 1
            startPolling(box, id) // (stopped again by the stream's first answer)
            try? await Task.sleep(for: .seconds(min(60, 2 * pow(2, Double(min(fails - 1, 5))))))
        }
    }

    private func startPolling(_ box: LiveBox, _ id: Int) {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, id == generation else { return }
                var request = Kante_V1_VehiclesRequest()
                request.bbox = box.proto
                if let answer = try? await kante.vehicles(request), id == generation, !Task.isCancelled { apply(answer) }
                try? await Task.sleep(for: .seconds(Self.pollSeconds))
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    // MARK: Answers

    private func apply(_ answer: Kante_V1_VehiclesResponse) {
        let now = Date()
        lastAnswer = now
        let t = answer.t > 0 ? Double(answer.t) : now.timeIntervalSince1970
        clock.note(engine: t, device: now.timeIntervalSince1970)
        var list = answer.vehicles.filter { watched == nil || watched!.contains($0.tripKey) }
        // the nearest the view's middle first, as many as a phone draws smoothly (the one followed is never left out)
        if list.count > Self.cap, let c = app.visibleRegion?.center {
            let kx = cos(c.latitude * .pi / 180)
            func near(_ v: Kante_V1_Vehicle) -> Double {
                if v.tripKey == followedKey || v.tripKey == selectedKey { return -1 }
                let p = (v.hasPoint && !v.point.isZero ? v.point : v.from).coordinate
                return pow((p.longitude - c.longitude) * kx, 2) + pow(p.latitude - c.latitude, 2)
            }
            list = list.sorted { near($0) < near($1) }.prefix(Self.cap).map { $0 }
        }
        var next: [String: Entry] = [:]
        for v in list {
            let key = v.tripKey
            let hop = VehicleHop(v, t: t)
            var e = entries[key] ?? Entry(vehicle: v, hop: hop, line: ShownLine(v.line, to: v.headsign), shown: nil, shownAt: now.timeIntervalSince1970)
            e.vehicle = v
            e.hop = hop
            e.line = ShownLine(v.line, to: v.headsign)
            next[key] = e
        }
        entries = next
        tick()
    }

    // MARK: Moving

    private func startTicking() {
        guard tickTask == nil else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.tickSeconds))
                guard let self, !Task.isCancelled else { return }
                tick()
            }
        }
    }

    /// The engine's clock now (unix s), never going back.
    private func engineNow(_ now: Date = Date()) -> Double { clock.now(device: now.timeIntervalSince1970) }

    private func tick() {
        let now = Date()
        guard let last = lastAnswer else { markers = []; return }
        let age = now.timeIntervalSince(last)
        if age > Self.dropAfter { entries = [:]; markers = []; return }
        // (placed where it will be a tick on, and glided there meanwhile)
        let tNow = engineNow(now) + Self.tickSeconds, clock = now.timeIntervalSince1970
        for key in Array(entries.keys) {
            guard var e = entries[key] else { continue }
            e.shown = VehicleMotion.show(e.shown, answer: e.hop, at: tNow, dt: clock - e.shownAt, paths: paths)
            e.shownAt = clock
            entries[key] = e
        }
        let dim = age > Self.dimAfter
        let centre = app.visibleRegion?.center
        // only what the map shows (and a little around it), and the vehicles that matter wherever they are
        let view = app.visibleRegion.map { r in
            VehicleMotion.pad(LiveBox(LiveRegion(latitude: r.center.latitude, longitude: r.center.longitude, latitudeDelta: r.span.latitudeDelta, longitudeDelta: r.span.longitudeDelta)), 0.15)
        }
        var list = entries.compactMap { key, e -> (Double, Marker)? in
            guard let s = e.shown else { return nil }
            let matters = key == followedKey || key == selectedKey || key == mineKey
            if let view, !matters, !view.contains(point: s.coordinate) { return nil }
            let d = centre.map { LiveGeo.distM($0, s.coordinate) } ?? 0
            let m = Marker(id: key, coordinate: s.coordinate, heading: s.heading, line: e.line, headsign: e.vehicle.headsign,
                           dim: dim, followed: key == followedKey || key == mineKey)
            return (key == followedKey || key == selectedKey ? -1 : d, m)
        }
        list.sort { $0.0 < $1.0 }
        let next = list.prefix(Self.drawCap).map(\.1)
        if next != markers { withAnimation(.linear(duration: Self.tickSeconds)) { markers = Array(next) } }
        followCamera()
    }

    // MARK: A vehicle

    /// The vehicle as the engine last said it, for its card.
    func vehicle(_ key: String) -> Kante_V1_Vehicle? { entries[key]?.vehicle }

    /// Where it is shown now.
    func coordinate(of key: String) -> CLLocationCoordinate2D? { entries[key]?.shown?.coordinate }

    /// Follows a vehicle with the camera ("Follow" on its card) until `stopFollowing()` or the traveller moves the map.
    func follow(_ key: String) {
        guard !cameraTaken else { return }
        followedKey = key
        lastFollowMove = .distantPast
        // it may be outside the box the map asks for: it is asked for too, as it stands
        followCamera()
    }

    func stopFollowing() { followedKey = nil }

    private func followCamera() {
        guard let key = followedKey else { return }
        // the traveller moved the map themselves: the camera is theirs
        if app.camera.positionedByUser { followedKey = nil; return }
        guard let c = coordinate(of: key), Date().timeIntervalSince(lastFollowMove) > 0.9 else { return }
        lastFollowMove = Date()
        let distance = max(600, (app.camera.camera?.distance ?? 1500))
        withAnimation(.linear(duration: 1)) {
            app.camera = .camera(MapCamera(centerCoordinate: c, distance: min(distance, 4000), heading: 0, pitch: 0))
        }
    }
}
