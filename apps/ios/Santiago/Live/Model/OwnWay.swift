import CoreLocation
import Foundation

/// Renderer resources and ride logs use Swift types. Retain a measured line,
/// including its distance scale, independently of the renderer's cache lifetime.
nonisolated extension OwnWire {
    static func mode(_ m: Kante_V1_Mode) -> Mode {
        Mode(rawValue: ModeWord(m).rawValue) ?? .other
    }

    /// The measured lines as Rust reads them. Most vehicles go the ways they went in the last answer: those are kept, and only those.
    struct Surveys: Sendable {
        /// (all of a survey follows from these)
        private struct Of: Hashable {
            var path: EncodedPath, start: EncodedPath?, end: EncodedPath?, before: Double?, after: Double?
        }
        private var old: [Of: Survey] = [:], new: [Of: Survey] = [:]
        mutating func turn() {
            (old, new) = (new, [:])
        }
        fileprivate mutating func of(_ w: HopWayData) -> Survey? {
            guard let p = w.path, p.side != nil || p.laidLine != nil || w.beyond != nil else { return nil }
            let b = w.beyond, key = Of(path: p, start: b?.start, end: b?.end, before: b?.before, after: b?.after)
            if let s = new[key] { return s }
            let s = old[key] ?? Self.made(p, b)
            new[key] = s
            return s
        }
        private static func made(_ p: EncodedPath, _ b: HopWayData.Beyond?) -> Survey {
            let line = p.line, own = LiveLine(line.points).cum
            var side: [Double]?
            if let s = p.side {
                side = [s.right]
                for spot in [s.from, s.to] {
                    if let spot { side?.append(contentsOf: [1, spot.latitude, spot.longitude]) }
                    else { side?.append(0) }
                }
            }
            let isOwn = !zip(own, line.cum).contains { abs($0 - $1) > 1e-6 }
            return Survey(after: b?.after, before: b?.before, cum: isOwn ? nil : line.cum,
                          lead: b.map { Polyline.encode($0.end.line.points) }, leadLevels: b?.end.line.levels,
                          levels: line.levels, limits: p.survey?.known?.map { Int($0) },
                          passes: p.side?.passes ?? false,
                          points: Polyline.encode(line.points),
                          rope: line.loop.map { [$0.from, $0.to, $0.middle, $0.length] }, side: side,
                          tail: b.map { Polyline.encode($0.start.line.points) }, tailLevels: b?.start.line.levels)
        }
    }

    static func way(_ w: HopWayData, _ known: inout Surveys) -> HopWay {
        HopWay(end: w.end, motion: w.motion.map {
            .init(accel: $0.accel, brake: $0.brake, cruise: $0.cruise, lenM: $0.lenM)
        }, path: w.path?.text, run: w.told, start: w.start, survey: known.of(w))
    }

    static func hop(_ v: VehicleHop) -> Hop {
        var none = Surveys()
        return hop(v, &none)
    }
    static func hop(_ v: VehicleHop, _ known: inout Surveys) -> Hop {
        var onward: Onward?
        if let o = v.onward {
            onward = Onward(
                arr: o.arr,
                dep: o.dep,
                seq: o.nextSeq,
                to: VehicleBodies.point(o.to),
                way: way(o.way, &known)
            )
        }
        let behind = v.behind.map { way($0, &known) }
        let marks = v.marks.count == 3 ? v.marks.map { $0.map(VehicleBodies.point) } : [nil, nil, nil]
        return Hop(arr: v.arr, behind: behind, dep: v.dep, from: VehicleBodies.point(v.from),
                   marks: Marks(from: marks[0], onward: marks[2], to: marks[1]), mode: mode(v.mode), name: v.lineName,
                   onRequest: v.onRequest, onward: onward,
                   seq: v.nextSeq, to: VehicleBodies.point(v.to), way: v.way.map { way($0, &known) } ?? .init())
    }

    static func seen(_ f: LiveFix) -> Seen {
        Seen(accuracy: f.accuracy, at: VehicleBodies.point(f.coordinate), course: f.course,
             speed: f.speed, speedAccuracy: f.speedAccuracy, t: f.time / 1000)
    }
}

nonisolated extension OwnWire.HopWay {
    /// As the map draws it. A way that the app has told of is the app's own one again (`known`, by its text), with all that is measured along it; only one that Rust has joined of two parts is made anew.
    func display(_ known: [String: HopWayData]) -> HopWayData {
        var w = path.flatMap { known[$0] } ?? HopWayData(path: path)
        (w.start, w.end) = (start, end)
        w.motion = motion.map { .init(accel: $0.accel, brake: $0.brake, cruise: $0.cruise, lenM: $0.lenM) }
        guard let s = survey, let path else { return w }
        let points = Polyline.decode(s.points)
        var line = s.cum.map { LiveLine(points, cum: $0) } ?? LiveLine(points)
        if let r = s.rope, r.count == 4 { line.loop = .init(from: r[0], to: r[1], middle: r[2], length: r[3]) }
        line.levels = s.levels
        var side: TrackSide?
        if let data = s.side, let right = data.first {
            var values = data.dropFirst().makeIterator()
            func spot() -> TrackSide.Spot? {
                guard values.next() == 1, let lat = values.next(), let lon = values.next() else { return nil }
                return .init(.init(latitude: lat, longitude: lon))
            }
            side = TrackSide(from: spot(), to: spot(), right: right, passes: s.passes)
        }
        w.path = EncodedPath(path, side: side, laid: line)
        func extra(_ text: String, _ levels: [Int]?) -> EncodedPath {
            let p = Polyline.decode(text)
            return EncodedPath(Polyline.encode(p, precision: Polyline.hopPrecision), laid: LiveLine(p, levels: levels))
        }
        if let a = s.tail, let b = s.lead {
            w.beyond = .init(
                start: extra(a, s.tailLevels),
                end: extra(b, s.leadLevels),
                before: s.before,
                after: s.after
            )
        }
        return w
    }
}

nonisolated extension OwnWire.Hop {
    func vehicle(_ known: [String: HopWayData] = [:]) -> VehicleHop {
        let m = (0 ... 11).compactMap(Kante_V1_Mode.init(rawValue:)).first { OwnWire.mode($0) == mode }
        var v = VehicleHop(from: VehicleBodies.coordinate(from), to: VehicleBodies.coordinate(to),
                           dep: dep, arr: arr, nextSeq: seq, way: way.display(known), onward: onward.map {
                               .init(nextSeq: $0.seq, to: VehicleBodies.coordinate($0.to),
                                     dep: $0.dep, arr: $0.arr, way: $0.way.display(known))
                           }, mode: m ?? .unspecified)
        (v.behind, v.goesOn, v.lineName, v.onRequest) = (behind?.display(known), onward != nil, name ?? "", onRequest)
        return v
    }
}

/// A view onto the shared track, also used to drive simulated rides.
nonisolated struct OwnWay: Sendable {
    let session: OwnSession
    var mode: Kante_V1_Mode = .unspecified
    init(mode: Kante_V1_Mode) {
        self.mode = mode; session = OwnSession()
    }
    init(session: OwnSession) {
        self.session = session
    }
    func take(_ hop: VehicleHop) {
        take([hop])
    }
    func take(_ hops: [VehicleHop]) {
        _ = OwnWire.geometry(.init(hops: hops.map { OwnWire.hop($0) }, mode: OwnWire.mode(mode), tracker: session.id))
        session.keep(hops)
    }
    var end: Double { OwnWire.geometry(.init(tracker: session.id))?.end ?? 0 }
    var stops: [Double] { OwnWire.geometry(.init(tracker: session.id))?.stops ?? [] }
    var runCount: Int { OwnWire.geometry(.init(tracker: session.id))?.runs ?? 0 }
    func run(at s: Double) -> Int {
        OwnWire.geometry(.init(metres: s, tracker: session.id))?.run ?? 0
    }
    func timed(at t: Double) -> Double? {
        OwnWire.geometry(.init(timed: t, tracker: session.id))?.s
    }
    func mark(at s: Double) -> (seq: Int, share: Double)? {
        guard let x = OwnWire.geometry(.init(metres: s, tracker: session.id)), let n = x.seq else { return nil }
        return (n, x.share)
    }
    struct Hit { var s: Double }
    func project(_ p: CLLocationCoordinate2D, run: Int, in range: ClosedRange<Double>? = nil) -> Hit? {
        OwnWire.geometry(.init(high: range?.upperBound, low: range?.lowerBound, point: VehicleBodies.point(p),
                               run: run, tracker: session.id))?.s.map { Hit(s: $0) }
    }
    func point(at s: Double, run: Int? = nil) -> CLLocationCoordinate2D? {
        OwnWire.geometry(.init(metres: s, run: run, tracker: session.id))?.point.map(VehicleBodies.coordinate)
    }
    func hop(at s: Double) -> (hop: VehicleHop, f: Double, before: VehicleHop?)? {
        guard let (p, share) = session.piece(at: s) else { return nil }
        return (p.hop, min(1, max(0, share)), p.before)
    }
}
