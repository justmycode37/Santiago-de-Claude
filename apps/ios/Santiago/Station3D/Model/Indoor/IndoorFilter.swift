import Foundation

/// Where the filter takes you to be in the station.
nonisolated struct IndoorEstimate: Sendable {
    var x: Double
    var y: Double
    /// The floor: its index in the model and its number.
    var li: Int
    var level: Double
    /// How likely that floor is, and each of them.
    var levelProb: Double
    var levelProbs: [Double: Double]
    /// Metres.
    var sigma: Double
    var confident: Bool
}

/// Your position on a station's walking graph, from steps, heading, air pressure, GPS and signs (indoorloc.ts
/// `FilterImpl`): 1,500 guesses walk along the graph; each piece of evidence weighs them, and the likely ones are kept.
/// Times are in seconds of any one clock.
nonisolated final class IndoorFilter {
    struct Options {
        var particles = 1500, stepLength = 0.7, stepSigma = 0.12, headingSigma = 30.0, escalatorSpeed = 0.5,
            liftSpeed = 1.0, liftRate = 0.08
        var baroSigma = 1.2, baroOutlier = 0.05, baroJump = 2.5, gpsMinSigma = 12.0, gpsOutlier = 0.15,
            resampleEss = 0.5
        /// Metres a step on stairs goes along them (nil: like any other, as in the web app). One tread each: at a level step's length the guesses are at the top long before the person.
        var stairsStep: Double?
        var seed: UInt32?
    }
    struct Candidate: Sendable {
        var x: Double; var y: Double; var li: Int?; var sigma = 10.0; var w = 1.0; var label = ""
    }

    static let metresPerHPa = 8.43 * 1013.25 / 960

    /// A small random generator, the same as the web app's, so that both give the same answers in tests.
    struct Random {
        private var s: UInt32
        init(seed: UInt32) {
            s = seed == 0 ? 0x9e37_79b9 : seed
        }
        mutating func next() -> Double {
            s ^= s << 13
            s ^= s >> 17
            s ^= s << 5
            return Double(s) / 4_294_967_296
        }
        mutating func gauss() -> Double {
            let a = (-2 * log(next())).squareRoot()
            return a * cos(2 * .pi * next())
        }
    }

    private struct Barometer {
        var z0: Double?, lastZ: Double?, lastT: Double?
        var holdUntil: Double?
        var history: [(t: Double, z: Double)] = []
    }

    let model: IndoorModel
    private let o: Options, N: Int
    private var R: Random
    private(set) var initialised = false
    private var t: Double?
    // the guesses: edge, metres along it, way along it, step length factor, heading bias, barometer offset, riding a lift, weight
    private var e: [Int], s: [Double], d: [Double], k: [Double], hb: [Double], bo: [Double], ride: [Bool], w: [Double]
    private var baro = Barometer()
    private var still = 0.0, gpsMiss = 0, lastGpsT: Double?, wSlow: Double?, wFast: Double?
    private lazy var cum: [Double] = { var a = 0.0; return model.elen.map { a += $0; return a } }()
    private(set) var last: IndoorEstimate?

    init(_ model: IndoorModel, _ options: Options = Options()) {
        self.model = model
        o = options
        N = options.particles
        R = Random(seed: options.seed ?? UInt32.random(in: 1 ... UInt32.max))
        e = Array(repeating: 0, count: N); s = Array(repeating: 0, count: N); d = s; k = s; hb = s; bo = s
        ride = Array(repeating: false, count: N); w = Array(repeating: 1 / Double(N), count: N)
    }

    private static func mod(_ a: Double, _ b: Double) -> Double {
        a.truncatingRemainder(dividingBy: b)
    }
    static func angle(_ a: Double, _ b: Double) -> Double {
        mod(a - b + 540, 360) - 180
    }
    private static func gauss(_ d: Double, _ s: Double) -> Double {
        exp(-(d * d) / (2 * s * s))
    }
    private static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        min(hi, max(lo, v))
    }

    private func at(_ i: Int) -> IndoorModel.Point {
        model.at(e[i], s[i])
    }
    private func pick<T>(_ a: [T]) -> T {
        a[min(a.count - 1, Int(R.next() * Double(a.count)))]
    }
    private func bearing(_ e: Int,
                         _ d: Double) -> Double
    {
        d > 0 ? model.ebear[e] : Self.mod(model.ebear[e] + 180, 360)
    }
    private func node(near i: Int,
                      _ tol: Double) -> Int?
    {
        s[i] < tol ? model.ea[e[i]] : model.elen[e[i]] - s[i] < tol ? model.eb[
            e[i]
        ] : nil
    }

    private func takeLift(_ i: Int, _ lifts: [(e: Int, d: Double)]) {
        let f = pick(lifts)
        e[i] = f.e; d[i] = f.d; s[i] = f.d > 0 ? 0 : model.elen[f.e]; ride[i] = true
    }

    private func spawn(_ i: Int, _ cand: [IndoorModel.Place]?) {
        var ne = 0, ns = 0.0
        if let cand, !cand.isEmpty {
            let c = pick(cand)
            ne = c.e
            ns = Self.clamp(c.s + (R.next() - 0.5) * 4, 0, model.elen[c.e])
        } else {
            let r = R.next() * (cum.last ?? 0)
            var hi = cum.count - 1
            while ne < hi { let mid = (ne + hi) >> 1; if cum[mid] < r { ne = mid + 1 } else { hi = mid } }
            ns = R.next() * model.elen[ne]
        }
        let dir: Double = R.next() < 0.5 ? 1 : -1
        e[i] = ne; s[i] = ns; d[i] = model.oneway[ne] ? 1 : dir
        k[i] = 1 + 0.12 * R.gauss()
        hb[i] = 8 * R.gauss()
        ride[i] = false
        bo[i] = if baro.z0 != nil, let z = baro.lastZ { z - at(i).z } else { 0 }
    }

    /// Puts `n` guesses anew where `where` says; nil from it: that one stays.
    private func inject(_ n: Int, _ place: () -> [IndoorModel.Place]??, weight: (Int) -> Double) {
        for _ in 0 ..< n {
            let i = min(N - 1, Int(R.next() * Double(N)))
            guard let cand = place() else { continue }
            spawn(i, cand)
            w[i] = weight(i)
        }
    }

    private static func places(_ hits: [IndoorModel.Hit]) -> [IndoorModel.Place] {
        hits.map { .init(e: $0.e, s: $0.s) }
    }

    /// Starts anew: near a place, on some floors, or anywhere.
    @discardableResult
    func start(x: Double? = nil, y: Double? = nil, r: Double = 20, floors: [Int]? = nil,
               on places: [IndoorModel.Place] = []) -> IndoorEstimate?
    {
        guard !model.elen.isEmpty else { return nil }
        let set = floors.flatMap { $0.isEmpty ? nil : $0 }
        var cand = places
        if !cand.isEmpty {} else if let x, let y {
            cand = (set.map { $0.map(Optional.some) } ?? [nil]).flatMap { Self.places(model.near(x, y, li: $0, r: r)) }
        } else if let set {
            for e in model.ea.indices where set.contains(model.li[model.ea[e]]) {
                for _ in 0 ..< max(1, Int((model.elen[e] / 5).rounded(.up))) { cand.append(.init(
                    e: e,
                    s: model.elen[e] * R.next()
                )) }
            }
        }
        baro = Barometer()
        still = 0; gpsMiss = 0; lastGpsT = nil; wSlow = nil; wFast = nil
        initialised = true
        for i in 0 ..< N { spawn(i, cand.isEmpty ? nil : cand) }
        for i in 0 ..< N { w[i] = 1 / Double(N); bo[i] = 0 }
        return estimate()
    }

    private func move(_ i: Int, _ dist: Double, _ heading: Double?, _ sigma: Double) -> Double {
        var dist = dist, e = e[i], s = s[i], d = d[i], fit = 1.0, guardN = 0
        if model.ek[e] == .elevator { d = s > model.elen[e] / 2 ? 1 : -1; ride[i] = false }
        else if let heading, abs(Self.angle(heading + hb[i], bearing(e, d))) > 100, !model.oneway[e] { d = -d }
        while dist > 1e-6 && guardN < 50 {
            guardN += 1
            let L = model.elen[e], left = d > 0 ? L - s : s
            if dist <= left { s += d * dist; dist = 0; continue }
            let opts = model.out[d > 0 ? model.eb[e] : model.ea[e]].filter { $0.e != e }
            if opts.isEmpty { dist -= left; s = d < 0 ? 0 : L; d = -d; fit *= 0.1; continue }
            let ref = heading.map { $0 + hb[i] } ?? bearing(e, d), sg = heading != nil ? sigma : 50
            let ws = opts.map { o -> Double in
                let lift = model.ek[o.e] == .elevator
                return (lift ? 0.02 : 1) * Self.gauss(lift ? 0 : Self.angle(ref, bearing(o.e, o.d)), sg) + 1e-4
            }
            var r = R.next() * ws.reduce(0, +), j = 0
            while r > ws[j] && j < ws.count - 1 { r -= ws[j]; j += 1 }
            if heading != nil { fit *= min(1, ws[j] * 1.2) }
            dist -= left
            e = opts[j].e; d = opts[j].d
            s = d > 0 ? 0 : model.elen[e]
        }
        self.e[i] = e; self.s[i] = s; self.d[i] = d
        return fit
    }

    /// Time passes: escalators carry, lifts are taken by those who stand still.
    private func pass(_ dt: Double) {
        guard dt > 0 else { return }
        still += dt
        for i in 0 ..< N {
            let e = e[i]
            if model.ek[e] == .escalator {
                if model.oneway[e] { d[i] = 1 }
                _ = move(i, o.escalatorSpeed * dt, nil, 50)
            } else if model.ek[e] == .elevator {
                if !ride[i] {
                    if still > 4, R.next() < o.liftRate * dt { ride[i] = true; d[i] = R.next() < 0.5 ? 1 : -1 }
                    continue
                }
                let rise = abs(model.z[model.ea[e]] - model.z[model.eb[e]])
                s[i] += d[i] * model.elen[e] * (o.liftSpeed * dt / (rise == 0 ? 4 : rise))
                if s[i] <= 0 || s[i] >= model.elen[e] {
                    let next = model.out[s[i] <= 0 ? model.ea[e] : model.eb[e]]
                        .filter { model.ek[$0.e] == .elevator && $0.e != e }
                    if !next.isEmpty, R.next() < 0.5 { takeLift(i, next) } else { s[i] = Self.clamp(
                        s[i],
                        0,
                        model.elen[e]
                    ); ride[i] = false }
                }
            } else if still > 4, let node = node(near: i, 3), R.next() < o.liftRate * dt {
                let lifts = model.out[node].filter { model.ek[$0.e] == .elevator }
                if !lifts.isEmpty { takeLift(i, lifts) }
            }
            bo[i] += 0.04 * dt.squareRoot() * R.gauss()
        }
    }

    private func prepare(_ now: Double, autoStart: Bool = false) -> Bool {
        if !initialised {
            guard autoStart else { return false }
            start()
            guard initialised else { return false }
        }
        if let t, now > t { pass(min(now - t, 30)) }
        if t == nil || now > t! { t = now }
        return true
    }

    // MARK: - Evidence

    /// A step; `heading` nil: the phone is in a pocket, its way is not known.
    @discardableResult
    func step(t: Double, length: Double? = nil, heading: Double? = nil,
              headingSigma: Double? = nil) -> IndoorEstimate?
    {
        guard prepare(t) else { return nil }
        still = 0
        let L = length ?? o.stepLength, sg = headingSigma ?? o.headingSigma
        var lik = 0.0
        for i in 0 ..< N {
            let long = model.ek[e[i]] == .stairs ? min(L, o.stairsStep ?? L) : L, fit = move(
                i,
                max(0.2, long * k[i] + o.stepSigma * R.gauss()),
                heading,
                sg
            ), e = e[i]
            let m: Double
            if let heading {
                let off = model.ek[e] == .elevator ? 0 : Self.angle(heading + hb[i], bearing(e, d[i]))
                m = 0.1 + Self.gauss(off, sg) * (0.2 + 0.8 * fit)
            } else { m = 0.3 + 0.7 * fit }
            lik += w[i] * m
            w[i] *= m
            hb[i] += 1.5 * R.gauss()
            k[i] = Self.clamp(k[i] + 0.01 * R.gauss(), 0.6, 1.5)
        }
        recover(lik)
        return emit()
    }

    /// Steps that fit worse than they used to: some guesses start again around the last position.
    private func recover(_ lik: Double) {
        wSlow = wSlow.map { $0 + 0.02 * (lik - $0) } ?? lik
        wFast = wFast.map { $0 + 0.25 * (lik - $0) } ?? lik
        let p = max(0, 1 - wFast! / (wSlow! * 0.9))
        guard p > 0.05, let last else { return }
        let n = Int(Double(N) * min(0.3, p))
        let same = Self.places(model.near(last.x, last.y, li: last.li, r: 35)), any = Self.places(model.near(
            last.x,
            last.y,
            li: nil,
            r: 35
        ))
        inject(n, {
            let r = R.next()
            return .some(r < 0.6 && !same.isEmpty ? same : r < 0.85 && !any.isEmpty ? any : nil)
        }, weight: { _ in lik / Double(N) })
        wFast = wSlow
    }

    @discardableResult
    func tick(_ t: Double) -> IndoorEstimate? {
        guard prepare(t) else { self.t = t; return nil }
        return estimate()
    }

    /// The air pressure has said how far up or down they have been since it started.
    var knowsHeight: Bool { baro.lastT != nil }

    /// Air pressure: how far up or down since it started. A quick jump (a door, a train in the tunnel) is waited out.
    @discardableResult
    func pressure(t: Double, hPa: Double) -> IndoorEstimate? {
        guard prepare(t) else { return nil }
        let z = -(hPa - 1013.25) * Self.metresPerHPa
        baro.history = baro.history.filter { t - $0.t <= 4 } + [(t, z)]
        let old = baro.history[0], disturbed = t - old.t >= 1.5 && abs(z - old.z) / (t - old.t) > o.baroJump * 0.6
        if disturbed || baro.holdUntil.map({ t < $0 }) ?? false {
            if let until = baro.holdUntil,
               t < until { baro.holdUntil = disturbed ? max(until, t + 10) : until } else { baro.holdUntil = t + 20 }
            return estimate()
        }
        if baro.holdUntil != nil || baro.z0 == nil {
            if baro.holdUntil == nil { baro.z0 = z }
            baro.holdUntil = nil
            baro.lastZ = z
            for i in 0 ..< N { bo[i] = z - at(i).z }
            return estimate()
        }
        let dt = baro.lastT.map { Self.clamp(t - $0, 0.2, 5) } ?? 1, temper = min(1, 0.3 * dt)
        baro.lastT = t
        baro.lastZ = z
        for i in 0 ..< N {
            let p = at(i), r = z - (p.z + bo[i])
            w[i] *= pow(o.baroOutlier + Self.gauss(r, hypot(o.baroSigma, min(model.levels[p.li].sh, 3) * 0.5)), temper)
            bo[i] += 0.01 * dt * r
        }
        return emit()
    }

    /// A good fix is seldom had under ground.
    private func gpsFloor(_ i: Int, _ acc: Double) -> Double {
        if acc >= 50 || !model.indoor[e[i]] { return 1 }
        return abs(at(i).z) < 2.5 ? (acc < 15 ? 0.45 : 0.7) : acc < 15 ? 0.12 : 0.4
    }

    @discardableResult
    func gps(t: Double, x: Double, y: Double, accuracy: Double?) -> IndoorEstimate? {
        let acc = accuracy.flatMap { $0 > 0 ? $0 : nil } ?? 30, open = max(o.gpsMinSigma, acc * 1.2), r0 = min(
            80,
            open * 2
        )
        guard prepare(t) else {
            guard !model.near(x, y, li: nil, r: r0).isEmpty else { return nil }
            start(x: x, y: y, r: r0)
            lastGpsT = t
            for i in 0 ..< N { w[i] *= gpsFloor(i, acc) }
            return emit()
        }
        // (they are below ground by the air pressure since a place that was known: a fix comes through the roof there, tens of metres off and said to be better. It tells roughly where they
        // are, and nothing of the level; a really good one is had only outside)
        let isBelow = acc >= Self.outside && isBelowGround
        let sg = isBelow ? max(Self.throughRoof, 2 * acc) : open
        let temper = min(
            isBelow ? Self.belowWeight : 1,
            lastGpsT.map { Self.clamp((t - $0) / 8, 0.1, 1) } ?? 1
        ), outlier = acc < 15 ? 0.01 : acc < 50 ? 0.05 : o.gpsOutlier
        lastGpsT = t
        var best = 0.0
        for i in 0 ..< N {
            let p = at(i), g = Self.gauss(hypot(p.x - x, p.y - y), sg)
            best = max(best, g)
            w[i] *= pow((outlier + g) * (isBelow ? 1 : gpsFloor(i, acc)), temper)
        }
        gpsMiss = best < 0.01 && acc < 20 && !isBelow ? gpsMiss + 1 : 0
        if gpsMiss >= 3 {
            let mass = w.reduce(0, +), near = Self.places(model.near(x, y, li: nil, r: min(60, sg * 2)))
            if !near.isEmpty { inject(
                Int((Double(N) * 0.3).rounded(.up)),
                { .some(near) },
                weight: { mass / Double(N) * gpsFloor($0, acc) }
            ) }
            gpsMiss = 0
        }
        return emit()
    }

    /// As good (m) no fix is below ground; how far off one there is at least taken to be (m), and how much it counts.
    private static let outside = 12.0, throughRoof = 40.0, belowWeight = 0.15
    private var isBelowGround: Bool {
        guard knowsHeight else { return false }
        return (0 ..< N).reduce(0) { $0 + (at($1).z < -2.5 ? w[$1] : 0) } > 0.7
    }

    /// Something seen that stands at one of these places (a sign).
    @discardableResult
    func landmark(t: Double, _ cands: [Candidate], strength k: Double = 0.8) -> IndoorEstimate? {
        guard prepare(t, autoStart: true), !cands.isEmpty else { return estimate() }
        var best = 0.0
        for i in 0 ..< N {
            let p = at(i)
            var lik = 0.0
            for c in cands { lik = max(
                lik,
                c.w * (c.li == nil || c.li == p.li ? 1 : 0.02) * Self.gauss(hypot(p.x - c.x, p.y - c.y), c.sigma)
            ) }
            best = max(best, lik)
            w[i] *= (1 - k) * (1 - k) + k * lik
        }
        if k >= 0.5 && (k >= 0.7 || best < 0.05) {
            let frac = best < 0.05 ? 0.3 : 0.15,
                each = (best < 0.05 ? 0.5 : 0.2) / (frac * Double(N)) * ((1 - k) * (1 - k) + k)
            let near = cands.map { Self.places(model.near($0.x, $0.y, li: $0.li, r: $0.sigma * 1.5)) }
            inject(Int(Double(N) * frac), {
                let n = near[min(near.count - 1, Int(R.next() * Double(near.count)))]
                return n.isEmpty ? .none : .some(n)
            }, weight: { _ in each })
        }
        return emit()
    }

    /// Where you are known to be: a platform the train arrived at, or what you say.
    @discardableResult
    func prior(li: Int?, x: Double? = nil, y: Double? = nil, r: Double = 40) -> IndoorEstimate? {
        start(
            x: x,
            y: y,
            r: r,
            floors: li.map { [$0] }
        )
    }

    /// Anywhere on these places, and as likely within `r` metres of the one that was said.
    @discardableResult
    func prior(on places: [IndoorModel.Place], li: Int, x: Double, y: Double, r: Double) -> IndoorEstimate? {
        let close = Self.places(model.near(x, y, li: li, r: r))
        return start(on: places + (close.isEmpty ? [] : places.indices.map { close[$0 * close.count / places.count] }))
    }

    /// The app was away for `dt` seconds: you may have walked on.
    @discardableResult
    func gap(t: Double, _ dt: Double) -> IndoorEstimate? {
        guard initialised else { return nil }
        for i in 0 ..< N { _ = move(i, R.next() * min(dt, 120) * 1.2, nil, 60) }
        self.t = t
        return estimate()
    }

    // MARK: - The estimate

    private func emit() -> IndoorEstimate? {
        var sum = 0.0, squares = 0.0
        for i in 0 ..< N { if !(w[i] >= 0) { w[i] = 0 }; sum += w[i] }
        if !(sum > 1e-300) { return last.map { start(x: $0.x, y: $0.y, r: 60) } ?? start() }
        for i in 0 ..< N { w[i] /= sum; squares += w[i] * w[i] }
        if 1 / squares < Double(N) * o.resampleEss { resample() }
        return estimate()
    }

    /// All the guesses, metres and how likely each is.
    var guesses: [SIMD4<Double>] {
        initialised ? (0 ..< N).map { let p = at($0); return .init(p.x, p.y, p.z, w[$0]) } : []
    }

    private func resample() {
        let u0 = R.next() / Double(N)
        var idx = [Int](repeating: 0, count: N), j = 0, c = w[0]
        for i in 0 ..< N {
            while u0 + Double(i) / Double(N) > c && j < N - 1 { j += 1; c += w[j] }
            idx[i] = j
        }
        e = idx.map { e[$0] }; s = idx.map { s[$0] }; d = idx.map { d[$0] }; k = idx.map { k[$0] }
        hb = idx.map { hb[$0] }; bo = idx.map { bo[$0] }; ride = idx.map { ride[$0] }
        for i in 0 ..< N {
            w[i] = 1 / Double(N)
            s[i] = Self.clamp(s[i] + (R.next() - 0.5) * 0.6, 0, model.elen[e[i]])
        }
    }

    @discardableResult
    func estimate() -> IndoorEstimate? {
        guard initialised else { return nil }
        let pts = (0 ..< N).map(at)
        var pl = [Double](repeating: 0, count: model.levels.count)
        for i in 0 ..< N { pl[pts[i].li] += w[i] }
        var li = 0
        for j in pl.indices where pl[j] > pl[li] { li = j }
        var sx = 0.0, sy = 0.0, sw = 0.0, sxx = 0.0
        for i in 0 ..< N where pts[i].li == li {
            let p = pts[i]
            sx += p.x * w[i]; sy += p.y * w[i]; sw += w[i]; sxx += w[i] * (p.x * p.x + p.y * p.y)
        }
        let x = sx / sw, y = sy / sw, sigma = max(0, sxx / sw - x * x - y * y).squareRoot()
        let on = model.nearest(x, y, li: li, r: 40).map { model.at($0.e, $0.s) }
        var probs: [Double: Double] = [:]
        for j in pl.indices where pl[j] > 0.005 { probs[model.levels[j].id] = (pl[j] * 1000).rounded() / 1000 }
        let est = IndoorEstimate(
            x: on?.x ?? x,
            y: on?.y ?? y,
            li: li,
            level: model.levels[li].id,
            levelProb: pl[li],
            levelProbs: probs,
            sigma: sigma,
            confident: pl[li] > 0.8 && sigma < 15
        )
        last = est
        return est
    }
}
