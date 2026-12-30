import CoreLocation
import Foundation

/// The station views of a journey: which walks and changes can be shown in 3D, with both ends, the trains there and the
/// trains before and after them (apps/web/src/app/station-walk.ts, apps/web/src/extensions/station-3d/index.ts).
///
///     let stations = JourneyStations(timeline, user: here, destination: app.to?.coordinate)
///     if let r = stations.request(forStep: i) { … }          // the "3D view" button of a walk or a change
///     stations.platform(uic: "8507000", ref: "7", at: …)     // the button of a platform
nonisolated struct JourneyStations: Sendable {
    typealias Point = Station3DPoint
    let timeline: JourneyTimeline?
    private let allowsFormation: Bool
    /// Where you are, unless the trip starts somewhere you chose.
    var user: CLLocationCoordinate2D?
    var startIsChosen = false
    /// Where the trip goes.
    var destination: CLLocationCoordinate2D?

    static let nearKm = 0.5, platformNearKm = 0.8

    init(
        _ t: JourneyTimeline?,
        allowsFormation: Bool = false,
        user: CLLocationCoordinate2D? = nil,
        startIsChosen: Bool = false,
        destination: CLLocationCoordinate2D? = nil
    ) {
        self.allowsFormation = allowsFormation
        timeline = t; self.user = user; self.startIsChosen = startIsChosen; self.destination = destination
    }

    private func km(_ a: CLLocationCoordinate2D,
                    _ b: CLLocationCoordinate2D) -> Double
    {
        GuidanceMath.distance(a, b) / 1000
    }
    private static func key(_ c: Kante_V1_StopCall) -> String? {
        Station3DCatalog.modelKey(for: c.uic)
    }

    // MARK: - Steps

    /// The station view of a walk or a change: in the station's model, else in its layout. Nil: there is none.
    func request(forStep i: Int) -> Station3DRequest? {
        guard let t = timeline, t.steps.indices.contains(i), t.steps[i].isFoot else { return nil }
        let st = t.steps[i], day = st.t0.map { SwissTime.date(Date(timeIntervalSince1970: $0)) }
        if let c = core(i, from: user) {
            let board = c.board ? st.nextRide.flatMap { train($0, .board) } : nil
            let alight = c.alight ? st.prevRide.flatMap { train($0, .alight) } : nil
            return Station3DRequest(
                stationID: c.key,
                from: c.from,
                to: c.to,
                board: board,
                alight: alight,
                day: day,
                step: i
            )
        }
        return layoutEnd(st, in: t).map { Station3DRequest(
            stationID: $0.key,
            title: $0.call.stopName,
            to: Self.edge($0.call),
            walk: walk(st, boarding: $0.boarding),
            day: day,
            step: i
        ) }
    }

    /// Whether a walk or a change has a station view, without working it out: where you are makes no difference to that.
    func offers(step i: Int) -> Bool {
        guard let t = timeline, t.steps.indices.contains(i), t.steps[i].isFoot else { return false }
        return core(i) != nil || layoutEnd(t.steps[i], in: t) != nil
    }
    /// The end of a walk that is at a station with a layout: where you get on, else where you got off.
    private func layoutEnd(_ st: JourneyStep,
                           in t: JourneyTimeline) -> (key: String, call: Kante_V1_StopCall, boarding: Bool)?
    {
        for boarding in [true, false] {
            guard let n = boarding ? st.next : st.from else { continue }
            let ride = t.rides[n], call = boarding ? ride.from : ride.to,
                mode = (boarding ? ride.legs.first : ride.legs.last)?.line.mode
            if mode == .rail || mode == .rack, let key = Station3DCatalog.layoutKey(for: call.uic) { return (
                key,
                call,
                boarding
            ) }
        }
        return nil
    }

    /// The step of a journey's part: a walk or the change it belongs to, or the change without a walk before a ride.
    static func step(ofPart p: Int, in t: JourneyTimeline) -> Int? {
        let parts = t.journey.parts
        guard parts.indices.contains(p) else { return nil }
        let n = parts[..<p].count { $0.ride != nil }
        return t.steps.firstIndex { $0.isFoot && ($0.next == n || ($0.next == nil && $0.from == n - 1)) }
    }
    /// The journey's part a step is.
    static func part(ofStep i: Int, in t: JourneyTimeline) -> Int? {
        guard t.steps.indices.contains(i) else { return nil }
        let st = t.steps[i], parts = t.journey.parts
        func ride(_ n: Int) -> Int? {
            parts.indices.filter { parts[$0].ride != nil }.dropFirst(n).first
        }
        switch st.kind {
        case .ride: return st.ride.flatMap(ride)
        case .walk, .change:
            let at = st.next.flatMap(ride) ?? parts.count
            return at > 0 && parts[at - 1].ride == nil ? at - 1 : at < parts.count ? at : nil
        default: return nil
        }
    }

    private static func edge(_ c: Kante_V1_StopCall) -> Point? {
        c.quay.label.isEmpty ? nil : .platform(
            uic: c.uic,
            ref: c.quay.label
        )
    }

    /// The walk as the journey has it, for a layout.
    private func walk(_ st: JourneyStep, boarding: Bool) -> StationJourneyWalk {
        guard let p = st.parts else { return .init(
            parts: st.lines.map { .init(coords: $0, approx: true) },
            boarding: boarding
        ) }
        return Self.walk(p, boarding: boarding)
    }
    static func walk(_ p: WalkParts, boarding: Bool) -> StationJourneyWalk {
        .init(
            parts: [.init(
                coords: p.coordinates,
                levels: p.levels,
                directions: p.directions.map { .init(coords: $0.coordinates, text: $0.text, connector: $0.connector) },
                approx: p.approximate || p.noPath,
                approxFrom: p.approxFrom,
                approxTo: p.approxTo
            )],
            boarding: boarding
        )
    }

    // MARK: - Platforms

    enum PlatformView: Hashable, Sendable {
        /// "3D view": find your way from here.
        case explore(Station3DRequest)
        /// "3D route": the journey's own walk.
        case route(Station3DRequest)
        /// "3D station layout", or the journey's walk through it.
        case layout(Station3DRequest, inJourney: Bool)

        var request: Station3DRequest { switch self { case .explore(let r), .route(let r), .layout(let r, _): r } }
        var title: String {
            switch self {
            case .explore: String(localized: "3D view")
            case .route: String(localized: "3D route")
            case .layout(_, let inJourney): inJourney ? String(localized: "3D view") :
                String(localized: "3D station layout")
            }
        }
    }

    /// The 3D view a platform (or, with `whole`, a station) offers. `step`: the journey's step you are at, looked at first.
    func platform(
        uic: String,
        name: String,
        ref: String,
        at c: CLLocationCoordinate2D?,
        level: Double? = nil,
        whole: Bool = false,
        step: Int? = nil
    ) -> PlatformView? {
        let visit = visit(uic, ref, step),
            near = whole ? nil : c.flatMap { c in user.flatMap { km($0, c) < Self.platformNearKm ? $0 : nil } }
        let here = near.map { Point.coordinate(latitude: $0.latitude, longitude: $0.longitude) }
        if let key = Station3DCatalog.modelKey(for: uic) {
            if let visit, let r = request(forStep: visit.step), r.stationID == key { return .route(r) }
            let to = whole ? nil : ref.isEmpty ? c.map { Point.coordinate(
                latitude: $0.latitude,
                longitude: $0.longitude,
                level: level
            ) } : Point.platform(uic: uic, ref: ref, at: c, level: level)
            return .explore(Station3DRequest(stationID: key, from: to == nil ? nil : here, to: to, explore: true))
        }
        guard let key = Station3DCatalog.layoutKey(for: uic) else { return nil }
        var r = Station3DRequest(
            stationID: key,
            title: name,
            to: ref.isEmpty ? nil : .platform(uic: Station3DCatalog.uic(of: uic) ?? uic, ref: ref, at: c, level: level)
        )
        if let visit, let t = timeline {
            r.walk = walk(t.steps[visit.step], boarding: visit.boarding)
            r.step = visit.step
            r.day = t.steps[visit.step].t0.map { SwissTime.date(Date(timeIntervalSince1970: $0)) }
        } else { r.walkFrom = here }
        return .layout(r, inJourney: visit != nil)
    }

    /// The walk of the journey that uses a platform.
    private func visit(_ uic: String, _ ref: String, _ step: Int?) -> (step: Int, boarding: Bool)? {
        guard let t = timeline, let uic = Station3DCatalog.uic(of: uic) else { return nil }
        let pk = StationRouter.platformKey
        for i in [step].compactMap({ $0 }).filter(t.steps.indices.contains) + Array(t.steps.indices)
            where t.steps[i].isFoot
        {
            for boarding in [true, false] {
                guard let n = boarding ? t.steps[i].next : t.steps[i].from else { continue }
                let call = boarding ? t.rides[n].from : t.rides[n].to
                if call.uic == uic, ref.isEmpty || pk(call.quay.label) == pk(ref) { return (i, boarding) }
            }
        }
        return nil
    }

    /// The stations of the journey's walks, to be read ahead.
    var keys: Set<String> { Set((timeline?.steps.indices).map(Array.init)?.compactMap { core($0)?.key } ?? []) }

    // MARK: - The two ends of a walk

    /// The model and both ends of a walk or a change, as the journey has it: what `StationWalks` is asked for it. From where the traveller was when it was planned,
    /// to the metre: the walk's line begins at the next way, and from there the station can be entered on another floor.
    func ends(ofWalk i: Int) -> (key: String, from: Point, to: Point)? {
        core(i, from: plannedFrom(i)).map { (
            $0.key,
            $0.from,
            $0.to
        ) }
    }
    private func plannedFrom(_ i: Int) -> CLLocationCoordinate2D? {
        guard let t = timeline, let p = Self.part(ofStep: i, in: t), let w = t.journey.plannedParts[p].walk,
              w.from.hasPos else { return nil }
        return w.from.pos.coordinate
    }

    private struct Core {
        var key: String, from: Point, to: Point
        var alight: Bool, board: Bool
    }

    private struct End: Encodable {
        var key: String?
        var platform: Bool, position: Bool, edge: Bool, outside: Bool
    }
    private struct Selection: Decodable {
        enum Source: String, Decodable { case outside, position, platform, spot }
        var key: String, from: Source, to: Source
    }

    private func at(_ c: CLLocationCoordinate2D, _ label: String?) -> Point {
        .coordinate(
            latitude: c.latitude,
            longitude: c.longitude,
            label: label
        )
    }
    private func end(_ c: Kante_V1_StopCall, _ p: PlatformPoint?) -> Point {
        let ref = QuayText.label(c) ?? p?.edge?.ref ?? "",
            pos = p?.coordinate ?? (c.quay.hasPos ? c.quay.pos.coordinate : nil), level = p?.edge?.level
        if ref.isEmpty { return Point(latitude: pos?.latitude, longitude: pos?.longitude, level: level) }
        return Point.platform(uic: c.uic, ref: ref, at: pos, level: level)
    }
    private func rideStep(_ n: Int?) -> JourneyStep? {
        n.flatMap { n in
            timeline?.steps.first { $0.kind == .ride && $0.ride == n }
        }
    }

    /// `from`: where the traveller is, for the walk at the start. Nil: that walk begins where its line does, as it does where the start was chosen.
    private func core(_ i: Int, from user: CLLocationCoordinate2D? = nil) -> Core? {
        guard let t = timeline else { return nil }
        let st = t.steps[i]
        guard st.isFoot else { return nil }
        let change = st.kind == .change
        let a = change || st.next == nil ? st.from.map { t.rides[$0].to } : nil
        let b = st.next.map { t.rides[$0].from }
        let off = a.map { end($0, rideStep(st.prevRide)?.arrAt) }
        let on = b.map { end($0, rideStep(st.nextRide)?.depAt) }
        let here = startIsChosen || st.via != nil ? nil : user
        let start = change ? st.off : here ?? st.lines.first?.first
        let goal = change ? st.on : (st.via == .to ? t.vias(at: st).first.map {
            CLLocationCoordinate2D(latitude: $0.place.latitude, longitude: $0.place.longitude)
        } ?? st.end : destination) ?? st.lines.last?.last
        func facts(_ call: Kante_V1_StopCall?, _ p: Point?, _ outside: CLLocationCoordinate2D?) -> End {
            End(key: call.flatMap(Self.key), platform: p?.ref != nil, position: p?.coordinate != nil,
                edge: call?.quay.precision == .edge, outside: outside != nil)
        }
        let ends = ["from": facts(a, off, start), "to": facts(b, on, goal)]
        guard let choice = Rules.ask(.ways, ["transfer": ends], as: Selection.self) else { return nil }
        func selected(_ source: Selection.Source, _ point: Point?, _ outside: CLLocationCoordinate2D?,
                      _ label: @autoclosure () -> String?) -> Point?
        {
            if source == .outside { return outside.map { at($0, label()) } }
            guard var point else { return nil }
            point.isSpot = source == .spot
            return point
        }
        func startLabel() -> String? {
            if change { return a?.stopName }
            if let start, let to = on?.coordinate,
               km(start, to) > Self.nearKm { return String(localized: "the way in") }
            if here != nil { return nil }
            if st.via != nil { return t.vias(at: st).first?.place.title ?? String(localized: "Via") }
            return String(localized: "the start")
        }
        guard let from = selected(choice.from, off, start, startLabel()),
              let to = selected(choice.to, on, goal, change ? b?.stopName : st.toName) else { return nil }
        return Core(key: choice.key, from: from, to: to, alight: choice.from != .outside, board: choice.to != .outside)
    }

    // MARK: - Trains

    /// The way along the first (or last) 40 m of a line, degrees from north.
    static func bearing(_ line: [CLLocationCoordinate2D], atEnd: Bool, metres m: Double = 40) -> Double? {
        let p = atEnd ? line.reversed() : line
        guard let first = p.first else { return nil }
        var to: CLLocationCoordinate2D?, run = 0.0
        for (a, b) in zip(p, p.dropFirst()) {
            let d = GuidanceMath.distance(a, b)
            if d > 0, run + d >= m {
                let k = (m - run) / d
                to = .init(
                    latitude: a.latitude + (b.latitude - a.latitude) * k,
                    longitude: a.longitude + (b.longitude - a.longitude) * k
                )
                break
            }
            run += d; to = b
        }
        guard let to, GuidanceMath.distance(first, to) >= 1e-6 else { return nil }
        return (LiveGeo.bearing(first, to) + (atEnd ? 180 : 0)).truncatingRemainder(dividingBy: 360)
    }

    /// A ride as the coach planning knows it, without the walks at its ends.
    func ride(_ n: Int, _ role: StationTrain.Role) -> StationTrain? {
        guard let t = timeline, t.rides.indices.contains(n), let step = rideStep(n), let first = t.rides[n].legs.first,
              let last = t.rides[n].legs.last else { return nil }
        let r = t.rides[n], mode: StationTrain.Mode
        switch first.line
            .mode { case .rail: mode = .train; case .tram: mode = .tram; case .bus: mode = .bus; default: return nil }
        let bc = r.from, ac = r.to
        var bh = first.straightHops.contains(0) ? nil : Self.bearing(Polyline.decode(first.path), atEnd: false)
        var ah = last.straightHops.contains(UInt32(last.intermediate.count)) ? nil : Self.bearing(
            Polyline.decode(last.path),
            atEnd: true
        )
        if mode != .train {
            func line(_ a: CLLocationCoordinate2D?, _ b: CLLocationCoordinate2D?) -> Double? {
                a.flatMap { a in
                    b.flatMap { a.isSame(as: $0) ? nil : LiveGeo.bearing(
                        a,
                        $0
                    ) }
                }
            }
            let g0 = Polyline.decode(first.geometry), g1 = Polyline.decode(last.geometry)
            bh = bh ?? (first.hasBearing ? Double(first.bearing) : line(g0.first, g0.dropFirst().first))
            ah = ah ?? line(g1.dropLast().last, g1.last)
        }
        func end(_ c: Kante_V1_StopCall, _ p: PlatformPoint?, _ h: Double?) -> StationTrain.End {
            .init(
                uic: c.uic,
                ref: c.quay.label,
                sectors: c.quay.hasSectors ? c.quay.sectors : "",
                name: c.stopName,
                at: p?.coordinate,
                heading: h
            )
        }
        let board = end(bc, step.depAt, bh), alight = end(ac, step.arrAt, ah), leg = role == .board ? first : last,
            section = TrainSplit(legs: r.legs)?.destination
        var out = StationTrain(
            id: [first.tripID, first.serviceDate, board.uic, alight.uic, section ?? ""].joined(separator: "|"),
            mode: mode,
            role: role,
            board: board,
            alight: alight
        )
        out.fromPublicPlan = allowsFormation && t.journey.fromPublicPlan
        out.through = r.legs.count == 1
        out.number = leg.hasNumber ? leg.number : ""
        out.operatorName = leg.line.operator; out.category = leg.line.category; out.line = leg.line.name; out
            .headsign = first.headsign
        out.section = section; out.day = leg.serviceDate.isEmpty ? first.serviceDate : leg.serviceDate
        out.departure = (bc.timetabledDep ?? bc.expectedDep).map(Double.init)
        out.occupancy = TrainCrowd.forecast(bc)
        if bc.live, let d = bc.expectedDep, let a = bc.timetabledDep { out.delayS = Double(d) - Double(a) }
        return out
    }

    /// The same with the walks at both ends, the train you come from and the trains in a row. (Which coach is best is asked for the platform as a whole.)
    func train(_ n: Int, _ role: StationTrain.Role, inChain: Bool = false) -> StationTrain? {
        guard let t = timeline, var out = ride(n, role), out.mode != .train || !out.ref.isEmpty,
              let i = t.steps.firstIndex(where: { $0.kind == .ride && $0.ride == n }) else { return nil }
        let before = i > 0 ? i - 1 : nil, after = i + 1 < t.steps.count ? i + 1 : nil
        out.board.key = Self.key(t.rides[n].from)
        out.alight.key = Self.key(t.rides[n].to)
        if let c = before.flatMap({ foot($0) }), c.key == out.board.key { out.board.walk = c.from.anywhere }
        if let c = after.flatMap({ foot($0) }), c.key == out.alight.key { out.alight.walk = c.to.anywhere }
        if role == .board, !inChain, let before, t.steps[before].kind == .change,
           let p = t.steps[before].prevRide
        { out.board.via = train(
            p,
            .alight,
            inChain: true
        ) }
        if !inChain, out.mode == .train {
            let row = chain(i).map { train(t.steps[$0].ride!, .board, inChain: true) }
            if row.count > 1, !row.contains(where: { $0 == nil }) { out.chain = row.compactMap { $0 } }
        }
        return out
    }
    private func foot(_ i: Int) -> Core? {
        timeline!.steps[i].isFoot ? core(i) : nil
    }

    /// The trains that follow each other with only a change between.
    private func chain(_ i: Int) -> [Int] {
        let s = timeline!.steps, rides = timeline!.rides
        func isTrain(_ k: Int) -> Bool {
            s.indices.contains(k) && s[k].kind == .ride && rides[s[k].ride!].legs.first?
                .line.mode == .rail
        }
        func isChange(_ k: Int) -> Bool {
            s.indices.contains(k) && s[k].kind == .change
        }
        var out = [i], j = i
        while isChange(j - 1), isTrain(j - 2) { j -= 2; out.insert(j, at: 0) }
        j = i
        while isChange(j + 1), isTrain(j + 2) { j += 2; out.append(j) }
        return out
    }
}
