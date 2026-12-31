import CoreLocation
import SwiftUI

/// The chosen journey on the map (apps/web/src/app/journey-map.ts): rides along their rails and roads in the colour the line is
/// known by, walks as dots, their stops, the platform where each ride is boarded, a pin at the end. It is there while the sheet
/// shows the journeys, a journey or its tracking. The map's engine draws it, and chooses what of it is seen
/// (engine/rust/crates/map/src/transit/route.rs); here it hears which journey, how far the traveller is, and which step they look at.
final class JourneyMapLayer: MapLayer {
    private let app: AppModel, tracking: TrackingStore, search: SearchStore?
    private var surface: MapSurface?
    private var drawing = JourneyMapDrawing()
    private var parts: JourneyMapParts? { drawing.parts }
    /// What is drawn is the journey they are on.
    private var isFollowed = false
    /// Of `drawing.builds`: the ways of it that are loaded ahead.
    private var kept: Int?
    /// How long a ride's line is waited for at most until it is known which tracks it goes on. The survey is read in a tenth of a second; an unoptimised build takes some four.
    private var patience: Task<Void, Never>?
    private static let waits = Duration.seconds(6)
    /// Where the traveller is on the lines in each frame.
    private let lead = JourneyLead()
    private var focus: Int?
    private var endName = ""
    /// The stops on the way that were asked for, and the trip of the friend who is joined.
    private var vias: [(i: Int, place: JourneyEnd)] = []
    private var friend: [[CLLocationCoordinate2D]] = []
    /// What the map's model has been told (read there, this layer would draw again for its own news).
    private var isShowing = false
    /// A pin that was let go at another place, and those that can be.
    private var moved: MovedPin?, movable: Set<TripEnd> = []

    /// - Parameter search: sets the trip's places as its pins are moved; without it they stay where they are
    init(app: AppModel, tracking: TrackingStore, search: SearchStore? = nil) {
        self.app = app
        self.tracking = tracking
        self.search = search
    }

    func attach(to surface: MapSurface) {
        self.surface = surface
        lead.dot = { [weak self] in self?.surface?.dot }
        lead.isCalm = { UIAccessibility.isReduceMotionEnabled }
        lead.went = { [weak self] in self?.send(progress: $0) }
        surface.observe { [weak self] in self?.read() }
        // (by itself as well: they go on every second, the journey stays)
        surface.observe { [weak self] in self?.advance() }
        surface.observe { [weak self] in // (by itself: another level of the station)
            guard let self else { return }
            _ = app.map.levels.level
            if parts != nil { draw() }
        }
        surface.observe { [weak self] in // (read by itself: a new position draws nothing else again)
            guard let self, isShowing, let here = app.location.location?.coordinate else { return }
            engine?.transit("location", here.pair)
        }
    }
    private var engine: MapEngineView? { surface?.engine }

    func detach() {
        engine?.transit("route", [TransitLeg]())
        engine?.transit("endpoints", [TransitPin]())
        surface?.setLead(nil)
        (surface, sent, said) = (nil, [], nil)
    }
    func cameraSettled(_ viewport: MapViewport) {
        tell()
    }

    /// The chosen journey while the sheet shows journeys; the followed one over its own screen, and whatever else the sheet shows.
    private var shown: Journey? {
        let selected = app.journeys.selected, path = app.mapPath
        if let followed = tracking.trip?.journey,
           Self.showsFollowed(path, hasSelected: selected != nil) { return followed }
        return path.contains { route in if case .tracking = route { true } else { route.isTrip } } ? selected : nil
    }

    /// While a trip is followed its line stays on the map, whatever else is open but journeys of the planner's.
    nonisolated static func showsFollowed(_ path: [SheetRoute], hasSelected: Bool) -> Bool {
        let top = path.last { route in if case .tracking = route { true } else { route.isTrip } }
        return top?.isTrip != true || !hasSelected
    }

    private func read() {
        let journey = shown
        if isShowing != (journey != nil) {
            isShowing.toggle()
            app.map.showsJourney = isShowing
        }
        // (what the planner has beside the followed journey may be another trip's by now)
        isFollowed = journey != nil && journey?.id == tracking.trip?.journey.id
        let isPlanned = journey.flatMap { app.journeys.journey(id: $0.id) } != nil
        focus = app.journeys.selected?.id == journey?.id ? app.journeys.focusedPart : nil
        endName = (isFollowed ? tracking.trip?.destination : app.journeys.plannedTo?.shownName) ??
            String(localized: "Destination")
        let steps = journey.flatMap { app.journeys.timelines[$0.id] }
        // (a via they get on or off at has that stop's mark: no pin beside it)
        vias = !isPlanned ? [] : app.journeys.vias.enumerated()
            .filter { _, v in steps?.via?.numbered(v.number)?.place != v.place || steps?.viaHost(v.number) == nil }
            .map { (
                $0.offset,
                $0.element.place
            ) }
        moved = search?.movedPin
        movable = search == nil ? [] : !isFollowed && !isPlanned ? Set(moved.map { [$0.end] } ?? []) : Set(([
            .from,
            .to
        ] + vias.map { .via($0.i) }).filter { tracking.canMovePin($0, isFollowed: isFollowed) })
        friend = !isPlanned ? [] : app.journeys.join?.friend.rides.map(JourneyGeometry.ridePath)
            .filter { $0.count > 1 } ?? []
        if let journey {
            var progress: JourneyMapParts.Progress?, rerouted: [Int: JourneyMapParts.Moved] = [:]
            // (not `mapProgress`, which would have all of this read again every second: `advance` follows that)
            if isFollowed {
                (progress, rerouted) = (tracking.follower?.mapProgress(now: tracking.now), tracking.mapWays)
            }
            drawing.show(journey, rerouted: rerouted, fromTraveller: isFollowed ? tracking.mapFromTraveller : [])
            lead.show(parts?.lines ?? [])
            lead.go(to: progress, now: CACurrentMediaTime())
            // (also when the same journey goes another way: a walk from where they are, another platform)
            if isFollowed, let parts, kept != drawing.builds {
                kept = drawing.builds
                app.map.keeper.journey(parts)
            }
        } else { drawing.show(nil) }
        if kept != nil, tracking.trip == nil {
            kept = nil
            app.map.keeper.journey(nil)
        }
        findTracks()
        surface?.setLead(isFollowed ? lead : nil)
        surface?.setStops(parts != nil ? .edges : nil) // (the journey's own stops have the names)
        draw()
    }

    /// The way behind them is pale up to where they are.
    private func advance() {
        // (behind another page the map would not come to rest, and in the background nothing is drawn)
        let p = tracking.mapProgress, isAway = app.map.isAway,
            isBehind = app.map.isBehind // (all read each time, or their news would not come)
        guard isFollowed, !isAway, !isBehind, let surface else { return }
        lead.go(to: p, now: CACurrentMediaTime())
        surface.linesMoved()
        tell()
    }

    private struct Progress: Encodable { var step: Int?, km: Double?, fraction: Double?, focus: Int? }
    /// What the engine heard of it last.
    private(set) var went: JourneyMapParts.Progress?
    /// - Parameter at: where the lines are pale up to; nil: nobody goes along them
    private func send(progress at: JourneyMapParts.Progress?) {
        went = at
        // (a ride's line that was led over the points is measured as the engine's is not: it hears the share)
        let ride = at.flatMap { p in parts?.lines.first { $0.step == p.step && $0.kind == .ride }?.measure.cum.last }
        engine?.transit("progress", Progress(
            step: at?.step,
            km: ride == nil ? at?.km : nil,
            fraction: at.flatMap { p in ride.map { $0 > 0 ? min(1, p.km / $0) : 0 } },
            focus: focus
        ))
    }

    /// All of it, as the engine has it.
    private func draw() {
        let waiting = drawing.waiting
        var legs = friend.map { TransitLeg(step: 0, kind: "friend", path: $0) }
        for var l in parts?.legs ?? [] {
            if l.kind == "ride" { l.waiting = waiting.contains(l.step) } else { l.raised = elsewhere(l) }
            legs.append(l)
        }
        let words = TransitWords()
        if words != said { said = words; engine?.transit("words", words) }
        if legs != sent { sent = legs; engine?.transit("route", legs) }
        send(progress: isFollowed ? lead.at(CACurrentMediaTime()) : nil)
        sendPins()
        tell()
    }
    private var sent: [TransitLeg] = [], said: TransitWords?

    /// The stretches of a walk on another level of a station than the one looked at: they are not seen.
    private func elsewhere(_ l: TransitLeg) -> [[Int]] {
        let levels = app.map.levels
        guard let scene = levels.scene, levels.level != nil else { return [] }
        // (a walk of which no levels are known is on the street)
        let floors = l.floors.count == l.path.count ? l.floors : Array(repeating: 0, count: l.path.count)
        let isOff = zip(floors, l.path).map { floor, p in
            let c = CLLocationCoordinate2D(pair: p)
            return scene.holds(c) && !levels.isOn(scene.level(numbered: floor, at: c))
        }
        var out: [[Int]] = []
        for i in isOff.indices.dropFirst() where isOff[i - 1] && isOff[i] {
            if out.last?[1] == i - 1 { out[out.count - 1][1] = i } else { out.append([i - 1, i]) }
        }
        return out
    }

    /// Its trains go over the points to their platforms, and the line with them: looked up away from the main thread, once for each way.
    private func findTracks() {
        let rides = drawing.takeNew()
        guard !rides.isEmpty else { return }
        patience?.cancel()
        patience = drawing.waiting.isEmpty ? nil : Task { [weak self] in
            guard (try? await Task.sleep(for: Self.waits)) != nil, let self, drawing.stopWaiting() else { return }
            draw()
        }
        Task { [weak self] in
            let lines = await TrackWays.app.lines(rides)
            guard let self, drawing.lay(lines, of: rides) else { return }
            draw()
        }
    }

    /// The platforms of the station near by that have a board here (told only when they are others: the levels' own signs are drawn anew for it).
    private func tell() {
        var boards: Set<String> = []
        if let scene = app.map.levels.scene, let parts, (surface?.camera.zoom ?? 0) >= 13 {
            let p = isFollowed ? tracking.mapProgress : nil
            for l in parts.legs where l.mode == .train {
                guard let c = l.calls.first, !c.platform.isEmpty,
                      p.map({ l.step > $0.step || l.step == $0.step && $0.km <= 0 }) ?? true,
                      scene.holds(CLLocationCoordinate2D(pair: c.at)) else { continue }
                boards.insert(c.platform)
            }
        }
        guard boards != told else { return }
        told = boards
        app.map.levels.boards = boards
    }
    private var told: Set<String> = []

    // MARK: Its pins

    /// Those the engine has.
    private(set) var pins: [TransitPin] = []

    private func sendPins() {
        pins = []
        // (where one was moved to, it has no name until journeys go there)
        func add(_ end: TripEnd, _ at: [Double]?, name: String = "", spoken: String = "") {
            let to = moved?.end == end ? moved?.place.coordinate.pair : nil
            guard let at = to ?? at else { return }
            var pin = TransitPin(Self.id(end), at, name: to == nil ? name : "")
            (pin.spoken, pin.movable) = (spoken, movable.contains(end))
            pins.append(pin)
        }
        if let legs = parts?.legs {
            if legs.first?.kind == "walk" {
                add(.from, legs.first?.path.first, spoken: String(localized: "Starting point"))
            }
            for (i, via) in vias { add(.via(i), via.coordinate.pair, name: via.title) }
            add(.to, legs.last?.path.last, name: endName,
                spoken: moved?.end == .to ? String(localized: "Destination") : "")
        } else if let moved { // (no journeys go there, or not yet: it is there already)
            add(moved.end, nil, spoken: moved.end == .from ? String(localized: "Starting point") :
                moved.end == .to ? String(localized: "Destination") : "")
        }
        engine?.transit("endpoints", pins)
    }

    func grip(at point: CGPoint) -> (id: String, at: CLLocationCoordinate2D)? {
        surface?.mark(at: point).flatMap { $0.movable ? ($0.id, $0.coordinate) : nil }
    }
    func held(_ id: String, at coordinate: CLLocationCoordinate2D?) {
        engine?.transit("drag", coordinate.map { TransitPin(id, $0.pair) })
    }

    private static func id(_ end: TripEnd)
        -> String
    {
        switch end { case .from: "start"; case .via(let i): "via\(i)"; case .to: "end" }
    }

    func moved(_ id: String, to coordinate: CLLocationCoordinate2D) -> Bool {
        guard let search, let end = movable.first(where: { Self.id($0) == id }) else { return false }
        guard tracking.movePin(end, to: coordinate, isFollowed: isFollowed, search) else { return false }
        // (at once: it is let go in this very frame)
        moved = search.movedPin
        sendPins()
        return true
    }

    /// Shows a journey, or one step of it, in the free part of the map.
    static func fit(_ journey: Journey, app: AppModel, part: Int? = nil) {
        let segments = JourneyGeometry.segments(of: journey)
        let step = part.map { p in segments.filter { $0.index == p }.flatMap(\.coordinates) } ?? []
        if step.isEmpty { app.map.fit(segments.flatMap(\.coordinates), maxZoom: 17, padding: padding(app)) }
        else { app.map.fit(
            step,
            maxZoom: 17
        ) }
    }

    /// A trip that is not planned yet: its ends, with room for a way that goes round.
    static func fit(ends: [CLLocationCoordinate2D], app: AppModel) {
        app.map.fit(ends, maxZoom: 17, padding: padding(app) + 24)
    }

    /// The whole journey is seen well already.
    static func shows(_ journey: Journey, app: AppModel) -> Bool {
        app.map.shows(JourneyGeometry.segments(of: journey).flatMap(\.coordinates), maxZoom: 17, padding: padding(app))
    }

    /// Between the trip's card and the sheet the free part is low, and nothing stands in it: the way fills it, with room for the pin and the names.
    /// Without the card the whole journey stays clear of the buttons at the side.
    private static func padding(_ app: AppModel) -> CGFloat {
        app.showsTrip ? 38 : 72
    }
}
