import CoreLocation
import Foundation
@testable import Santiago
import Testing

/// Stands in for the tracker in its own tests, writes down what they tell it, and then goes through that once more by itself, half second by half second: `OWN_GOLDEN=<folder>` gets a file for each ride, which the shared rules in Rust go through too (`engine/rust/crates/rules/src/own/golden.rs`; README.md beside this file).
nonisolated struct OwnTracker: Sendable {
    typealias Near = OwnCore.Near
    typealias Plan = OwnCore.Plan
    typealias GotOff = OwnCore.GotOff
    private var core = OwnCore()
    private let log = GoldenLog()

    var ride: OwnRide? { core.ride }
    var out: OwnRide.Out? { core.out }
    var plan: Plan? { core.plan }
    var trial: OwnStart.Trial? { core.trial }
    var isDoubtful: Bool { core.isDoubtful }
    var isLooking: Bool { core.isLooking }
    var gotOff: GotOff? { core.gotOff }
    var gotOffEarly: (id: String, t: Double)? { core.gotOffEarly }
    func isAboard(at now: Double) -> Bool { core.isAboard(at: now) }
    var debugSaid: String { core.debugSaid }
    func isGoing(at now: Double) -> Bool { core.isGoing(at: now) }
    func isUnderWay(at now: Double) -> Bool { core.isUnderWay(at: now) }
    func isNearExit(at now: Double) -> Bool { core.isNearExit(at: now) }
    func looksAt(_ v: Near) -> Bool { core.looksAt(v) }
    func place(at now: Double, ahead s: Double = 0) -> CLLocationCoordinate2D? { core.place(at: now, ahead: s) }

    mutating func times(at now: Double) -> [OwnRide.Times] { log.now(now); return core.times(at: now) }
    mutating func show(at now: Double) -> OwnRide.Now? { log.now(now); return core.show(at: now) }
    mutating func walks(at now: Double, steps: Int? = nil, isProven: Bool = false) -> Bool {
        log.add(now, .walks(steps, isProven))
        return core.walks(at: now, steps: steps, isProven: isProven)
    }

    func stands(at now: Double) -> (id: String, seq: Int)? { core.stands(at: now) }
    mutating func know(_ all: [Near], at now: Double) { log.add(now, .know(all)); core.know(all, at: now) }
    mutating func plan(_ p: Plan?) { log.add(nil, .plan(p)); core.plan(p) }
    mutating func step(_ n: Int, up: Double? = nil, at t: Double) { log.add(t, .step(n, up)); core.step(n, up: up, at: t) }
    mutating func leave(_ t: Double, _ why: OwnRide.Out) { log.isOther = true; core.leave(t, why) }
    mutating func take(
        _ fix: LiveFix,
        stands: (String, OwnWay, Double, Double) -> Double = { $3 },
        shown: (String) -> (seq: Int, share: Double)? = { _ in nil },
        dot: CLLocationCoordinate2D? = nil
    ) {
        var asked: [String: GoldenLog.Shown] = [:]
        core.take(fix, stands: stands, shown: { id in
            let s = shown(id)
            asked[id] = s.map { .init(seq: $0.seq, share: $0.share) }
            return s
        }, dot: dot)
        log.add(nil, .fix(fix, asked))
    }
}

final nonisolated class GoldenLog: @unchecked Sendable {
    struct Shown { var seq: Int, share: Double }
    enum What { case know([OwnCore.Near]), plan(OwnCore.Plan?), fix(LiveFix, [String: Shown]), step(Int, Double?), walks(Int?, Bool) }
    static let folder = ProcessInfo.processInfo.environment["OWN_GOLDEN"]
    private var events: [(t: Double, what: What)] = [], last = -Double.infinity, until = -Double.infinity
    private var paths: [String] = [], pathAt: [String: Int] = [:], hops: [String] = [], hopAt: [String: Int] = [:]
    var isOther = false
    private let name = Test.current.map { String($0.name.prefix { $0 != "(" }) } ?? "drawn"

    func now(_ t: Double) {
        guard Self.folder != nil else { return }
        last = t; until = max(until, t)
    }

    func add(_ t: Double?, _ what: What) {
        guard Self.folder != nil else { return }
        if let t { now(t) }
        var t = Self.r(t ?? last, 2)
        // (a wrong clock is part of some rides: a fix comes about when it was taken)
        if case let .fix(f, _) = what { let at = f.time / 1000; t = Self.r(min(max(last, at), at + 10), 2) }
        if !t.isFinite { t = events.last?.t ?? .nan }
        events.append((t, tidy(what)))
    }

    // MARK: What is told, as it is written (a file has only so many digits)

    static func r(_ x: Double, _ digits: Int) -> Double { x.isFinite ? Double(String(format: "%.\(digits)f", x))! : x }
    private func r(_ p: CLLocationCoordinate2D, _ n: Int) -> CLLocationCoordinate2D {
        .init(latitude: Self.r(p.latitude, n), longitude: Self.r(p.longitude, n))
    }

    private func tidy(_ w: What) -> What {
        switch w {
        case let .know(all): return .know(all.map { v in var v = v; v.hop = tidy(v.hop); v.length = Self.r(v.length, 2); return v })
        case let .plan(p): return .plan(p.map { p in var q = p; q.hops = p.hops.map(tidy); q.length = Self.r(p.length, 2); return q })
        case let .fix(f, shown): return .fix(LiveFix(
                coordinate: r(f.coordinate, 7), accuracy: Self.r(f.accuracy, 2), time: f.time.rounded(),
                speed: f.speed.map { Self.r($0, 3) }, course: f.course.map { Self.r($0, 2) },
                speedAccuracy: f.speedAccuracy.map { Self.r($0, 3) }
            ), shown.mapValues { .init(seq: $0.seq, share: Self.r($0.share, 6)) })
        case let .step(n, up): return .step(n, up.map { Self.r($0, 2) })
        case .walks: return w
        }
    }

    private func tidy(_ h: VehicleHop) -> VehicleHop {
        var h = h
        (h.from, h.to, h.dep, h.arr) = (r(h.from, 6), r(h.to, 6), Self.r(h.dep, 2), Self.r(h.arr, 2))
        if var o = h.onward { (o.to, o.dep, o.arr) = (r(o.to, 6), Self.r(o.dep, 2), Self.r(o.arr, 2)); h.onward = o }
        return h
    }

    // MARK: How it is written

    private func s(_ x: Double) -> String { x == x.rounded() && abs(x) < 1e15 ? "\(Int(x))" : "\(x)" }
    private func s(_ x: Double?) -> String { x.map(s) ?? "null" }
    private func s(_ x: Int?) -> String { x.map { "\($0)" } ?? "null" }
    private func s(_ x: String?) -> String { x.map { "\"\($0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\"" } ?? "null" }
    private func s(_ p: CLLocationCoordinate2D) -> String { "[\(s(p.latitude)),\(s(p.longitude))]" }
    private func way(_ w: HopWayData) -> String {
        var all: [String] = []
        if let p = w.path {
            if p.side != nil || p.laidLine != nil { isOther = true }
            let n = pathAt[p.text] ?? paths.count
            if n == paths.count { paths.append(p.text); pathAt[p.text] = n }
            all.append("\"path\":\(n)")
        }
        if w.beyond != nil || w.motion?.run != nil { isOther = true }
        if w.start != 0 || w.end != 1 { all.append("\"start\":\(s(w.start)),\"end\":\(s(w.end))") }
        if let m = w.motion { all.append("\"motion\":{\"accel\":\(s(m.accel)),\"brake\":\(s(m.brake)),\"cruise\":\(s(m.cruise)),\"lenM\":\(s(m.lenM))}") }
        return "{\(all.joined(separator: ","))}"
    }

    private func hop(_ h: VehicleHop) -> Int {
        var t = "{\"from\":\(s(h.from)),\"to\":\(s(h.to)),\"dep\":\(s(h.dep)),\"arr\":\(s(h.arr)),\"seq\":\(h.nextSeq),\"mode\":\"\("\(h.mode)".lowercased())\""
        if let w = h.way { t += ",\"way\":\(way(w))" }
        if let w = h.behind { t += ",\"behind\":\(way(w))" }
        if let o = h.onward { t += ",\"onward\":{\"seq\":\(o.nextSeq),\"to\":\(s(o.to)),\"dep\":\(s(o.dep)),\"arr\":\(s(o.arr)),\"way\":\(way(o.way))}" }
        if h.onRequest { t += ",\"onRequest\":true" }
        t += "}"
        let n = hopAt[t] ?? hops.count
        if n == hops.count { hops.append(t); hopAt[t] = n }
        return n
    }

    private func written(_ w: What) -> String {
        switch w {
        case let .know(all): return "{\"know\":[\(all.map { "[\(s($0.id)),\(hop($0.hop)),\(s($0.length)),\($0.isLive)]" }.joined(separator: ","))]}"
        case .plan(nil): return "{\"plan\":null}"
        case let .plan(p?): return "{\"plan\":{\"id\":\(s(p.id)),\"hops\":[\(p.hops.map { "\(hop($0))" }.joined(separator: ","))],\"length\":\(s(p.length)),\"isLive\":\(p.isLive),\"follows\":\(s(p.follows)),\"isSure\":\(p.isSure),\"from\":\(s(p.from)),\"to\":\(s(p.to))}}"
        case let .fix(f, shown): return "{\"fix\":[[\(s(f.coordinate.latitude)),\(s(f.coordinate.longitude)),\(s(f.accuracy)),\(s(f.time)),\(s(f.speed)),\(s(f.course)),\(s(f.speedAccuracy))],{\(shown.sorted { $0.key < $1.key }.map { "\(s($0.key)):[\($0.value.seq),\(s($0.value.share))]" }.joined(separator: ","))}]}"
        case let .step(n, up): return "{\"step\":[\(n),\(s(up))]}"
        case let .walks(n, isProven): return "{\"walks\":[\(s(n)),\(isProven)]}"
        }
    }

    // MARK: Once more, and what is thought at each moment

    private func word(_ a: OwnCore, _ t: Double) -> String {
        let flags: [(String, Bool)] = [
            ("t", a.trial != nil), ("s", a.isSure(at: t)), ("l", a.isLooking), ("g", a.isGoing(at: t)),
            ("v", a.ride?.isSeen(t) == true), ("u", a.isUnderWay(at: t)), ("x", a.isNearExit(at: t)), ("d", a.isDoubtful),
            ("h", a.stands(at: t) != nil), ("b", a.isAboard(at: t)), ("e", a.gotOffEarly != nil),
        ]
        return "\(a.ride?.id ?? "-") \(flags.filter(\.1).map(\.0).joined()) w\(a.ride?.waits.map { "\($0.seq)" } ?? "") r\(a.rival?.id ?? "") \(a.out.map { "\($0)" } ?? "") \(a.gotOff.map { "\($0.seq)@\(Int($0.t.rounded()))" } ?? "")"
    }

    private func says(_ end: Double) -> [String] {
        var a = OwnCore(), dot: CLLocationCoordinate2D?, next = 0, out: [String] = [], was = "", since = -Double.infinity
        var t = events[0].t.rounded(.down)
        while t < end {
            t += 0.5
            while next < events.count, events[next].t <= t {
                let (at, what) = events[next]
                next += 1
                switch what {
                case let .know(all): a.know(all, at: at)
                case let .plan(p): a.plan(p)
                case let .fix(f, shown):
                    a.take(f, shown: { shown[$0].map { ($0.seq, $0.share) } }, dot: dot)
                    if a.ride == nil { dot = f.coordinate }
                case let .step(n, up): a.step(n, up: up, at: at)
                case let .walks(n, isProven): _ = a.walks(at: at, steps: n, isProven: isProven)
                }
            }
            let on = a.show(at: t)
            if on != nil { dot = a.place(at: t) ?? dot }
            let word = word(a, t)
            if word == was, t - since < 10 { continue }
            var n: [Double] = []
            if let on, let r = a.ride {
                n += [on.s, on.v, on.seat, r.late ?? -9999, r.doubt]
                if let p = a.place(at: t) { n += [p.latitude * 1e5, p.longitude * 1e5] }
                for x in a.times(at: t) { n += [Double(x.seq), x.arr, x.dep ?? 0] }
            }
            out.append("{\"t\":\(s(t)),\"is\":\(s(word)),\"n\":[\(n.map { s(Self.r($0, 3)) }.joined(separator: ","))]}")
            (was, since) = (word, t)
        }
        return out
    }

    deinit {
        guard let folder = Self.folder, events.count > 20, let first = events.first(where: { $0.t.isFinite })?.t else { return }
        // (what was told before the first moment)
        for k in events.indices where events[k].t.isNaN { events[k].t = first }
        let last = events.map(\.t).max()!, end = (until.isFinite ? min(until, last + 900) : last + 5).rounded(.up)
        let all = events.map { "[\(s($0.t)),\(written($0.what))]" }
        guard !isOther else { FileHandle.standardError.write("GOLDEN \(name): not written, it uses what only the iPhone knows\n".data(using: .utf8)!); return }
        let text = "{\"paths\":[\n\(paths.map { s($0) }.joined(separator: ",\n"))],\n\"hops\":[\n\(hops.joined(separator: ",\n"))],\n\"events\":[\n\(all.joined(separator: ",\n"))],\n\"until\":\(s(end)),\n\"says\":[\n\(says(end).joined(separator: ",\n"))]}\n"
        var h: UInt32 = 2_166_136_261
        for b in text.utf8 { h = (h ^ UInt32(b)) &* 16_777_619 }
        try! text.write(toFile: "\(folder)/\(name)-\(String(h, radix: 16)).json", atomically: true, encoding: .utf8)
    }
}
