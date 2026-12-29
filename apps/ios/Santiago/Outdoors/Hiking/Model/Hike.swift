import CoreLocation
import Foundation

// Hikes and their figures (apps/web/src/extensions/hiking/hikes.ts).

nonisolated struct HikePoint: Hashable, Sendable {
    var at: SportPoint
    /// The file's own height (m).
    var height: Double?

    init(_ lon: Double, _ lat: Double, _ height: Double? = nil) {
        at = SportPoint(lon, lat); self.height = height
    }

    /// A height from outside; nil where there is no such place on Earth, as with a watch's "1e20".
    static func height(_ h: Double?) -> Double? {
        h.flatMap { SportGeo.heights.contains($0) ? $0 : nil }
    }
}

/// A row of the list: a signed route, or one of yours.
nonisolated struct HikeRow: Identifiable, Hashable, Sendable {
    /// "s:" and swisstopo's id ("s:38.01"), or "g:" and one of its own.
    var id: String
    var name: String
    /// "Plaffeien (Zollhaus) – Gurnigelbad"
    var stretch: String

    var isYours: Bool { id.hasPrefix("g:") }
    var sign: Sign? { Sign(id) }

    /// The number on a signed route's green field.
    struct Sign: Hashable, Sendable {
        enum Kind: Sendable { case national, regional, local }
        var number: Int
        var kind: Kind { number < 10 ? .national : number < 100 ? .regional : .local }
        var label: String {
            switch kind {
            case .national: return String(localized: "National route \(number)")
            case .regional: return String(localized: "Regional route \(number)")
            case .local: return String(localized: "Local route \(number)")
            }
        }

        init?(_ id: String) {
            guard id.hasPrefix("s:"), let dot = id.firstIndex(of: "."), let n = Int(id[id.index(
                id.startIndex,
                offsetBy: 2
            ) ..< dot]), n > 0 else { return nil }
            number = n
        }
    }

    /// "Gantrisch-Panoramaweg (Plaffeien (Zollhaus) - Gurnigelbad)" → the name, and the stretch in the brackets.
    static func split(_ label: String) -> (name: String, stretch: String) {
        let t = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasSuffix(")") else { return (t, "") }
        var depth = 0, i = t.endIndex
        while i > t.startIndex {
            i = t.index(before: i)
            if t[i] == ")" { depth += 1 } else if t[i] == "(" { depth -= 1 } else { continue }
            guard t[i] == "(", depth == 0 else { continue }
            let name = t[..<i].trimmingCharacters(in: .whitespacesAndNewlines),
                inside = t[t.index(after: i)...].dropLast()
            guard !name.isEmpty, inside.firstMatch(of: #/\s-\s/#) != nil else { return (t, "") }
            return (name, dashed(inside))
        }
        return (t, "")
    }

    /// "A  -  B" → "A – B", in one pass: a name comes from a file, and may be long.
    private static func dashed(_ s: Substring) -> String {
        var out = "", part = "", i = s.startIndex
        while i < s.endIndex {
            let next = s.index(after: i)
            if s[i] == "-", part.last?.isWhitespace == true, next < s.endIndex, s[next].isWhitespace {
                while part.last?.isWhitespace == true { part.removeLast() }
                out += part + " – "
                part = ""
                i = s[next...].firstIndex { !$0.isWhitespace } ?? s.endIndex
            } else {
                part.append(s[i])
                i = next
            }
        }
        return out + part
    }
}

nonisolated struct Hike: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var stretch: String
    var points: [HikePoint]
    /// The way between the parts of a file, which nobody walked.
    var gapKm = 0.0
    /// Where the parts after the first one begin, in `points`. (Hikes kept before the app wrote this have only `gapKm`.)
    var starts: [Int] = []

    /// Points kept of a file.
    static let maxPoints = 1500
    static let maxFileBytes = 50_000_000

    var row: HikeRow { HikeRow(id: id, name: name, stretch: stretch) }
    var isYours: Bool { row.isYours }
    var coordinates: [CLLocationCoordinate2D] { points.map(\.at.coordinate) }
    var start: SportPoint { points[0].at }
    var km: Double { Self.km(points, gap: gapKm) }
    /// The points of each part.
    var parts: [ArraySlice<HikePoint>] { zip([0] + starts, starts + [points.count]).map { points[$0 ..< $1] } }

    /// How far each point is along the way, without the gaps between the parts.
    var walkedKm: [Double] {
        var km = LiveGeo.cumKm(coordinates), gap = 0.0, next = starts[...]
        for i in km.indices {
            if i == next.first {
                gap = km[i] - km[i - 1]
                next.removeFirst()
            }
            km[i] -= gap
        }
        return km
    }

    /// The points of its height profile, of `points`: swisstopo is asked along the line through them, which cuts the bends.
    var outline: [Int] {
        let line = coordinates
        return Self.thinInParts(Array(points.indices), starts: starts, HikeProfile.maxSamples) { line[$0] }.all
    }

    /// "Plaffeien – Gurnigelbad · 12.3 km"
    var line: String { [stretch, String(format: "%.1f km", km)].filter { !$0.isEmpty }.joined(separator: " · ") }

    /// Walked the other way.
    var reversed: Hike {
        var h = self
        h.points.reverse()
        h.starts = starts.reversed().map { points.count - $0 }
        h.stretch = stretch.components(separatedBy: " – ").reversed().joined(separator: " – ")
        return h
    }

    static func km(_ points: [HikePoint], gap: Double = 0) -> Double {
        max(
            0,
            LiveGeo.lengthKm(points.map(\.at.coordinate)) - gap
        )
    }

    /// The gaps to take off a thinned hike, so that it stays as long as the file's own parts (those with next to no gap between them are one).
    static func keptGap(_ points: [HikePoint], gap: Double, kept: [HikePoint]) -> Double {
        gap == 0 ? 0 : max(
            0,
            km(kept) - km(points, gap: gap)
        )
    }

    /// `max` of them, evenly, the first and the last included.
    static func thin<T>(_ xs: [T], _ max: Int) -> [T] {
        xs.count <= max ? xs : max <= 1 ? Array(xs.prefix(Swift.max(max, 0))) : (0 ..< max)
            .map { xs[Int((Double($0) * Double(xs.count - 1) / Double(max - 1)).rounded())] }
    }

    /// The same of a hike's points; one without a height takes that of a point beside it that is left out.
    static func thinned(_ points: [HikePoint], _ max: Int) -> [HikePoint] {
        guard points.count > max, max > 1 else { return thin(points, max) }
        let step = Double(points.count - 1) / Double(max - 1), reach = Int((step / 2).rounded(.up))
        return (0 ..< max).map { n in
            let j = Int((Double(n) * step).rounded())
            var p = points[j]
            for d in 0 ... reach where p.height == nil {
                p
                    .height = (j - d >= 0 ? points[j - d].height : nil) ??
                    (j + d < points.count ? points[j + d].height : nil)
            }
            return p
        }
    }

    /// The same of what lies along a way in parts: each part keeps its first and its last, and the longer ones more between them, so
    /// that a way with many pauses stays as long as it is. No part begins where there is no gap; where there are too many parts,
    /// those with the smallest gaps between them become one.
    static func thinInParts<T>(
        _ xs: [T],
        starts: [Int],
        _ max: Int,
        at: (T) -> CLLocationCoordinate2D,
        thin: ([T], Int) -> [T] = Hike.thin
    ) -> (all: [T], starts: [Int]) {
        guard !starts.isEmpty else { return (thin(xs, max), []) }
        let gaps = starts.map { (start: $0, km: LiveGeo.distKm(at(xs[$0 - 1]), at(xs[$0]))) }
            .filter { $0.km >= leastGapKm }
        let most = xs.count > max ? Swift.max(max / 3, 1) - 1 : gaps.count
        let kept = gaps.sorted { $0.km > $1.km }.prefix(most).map(\.start).sorted()
        let parts = zip([0] + kept, kept + [xs.count]).map { Array(xs[$0 ..< $1]) }
        guard xs.count > max else { return (xs, kept) }
        let shares = shares(parts.map { ($0.count, LiveGeo.lengthKm($0.map(at))) }, max)
        var out: [T] = [], begins: [Int] = []
        for (part, share) in zip(parts, shares) {
            if !out.isEmpty { begins.append(out.count) }
            out += thin(part, share)
        }
        return (out, begins)
    }

    /// Nearer than this, the end of one part and the start of the next are one place.
    static let leastGapKm = 0.005

    /// How many of `max` points each part keeps: two, and of the rest its share by length, but never more than it has.
    private static func shares(_ parts: [(count: Int, km: Double)], _ max: Int) -> [Int] {
        var out = parts.map { min($0.count, 2) }, open = parts.indices.filter { parts[$0].count > 2 }
        while !open.isEmpty {
            let rest = Double(max - out.reduce(0, +) + open.count * 2), km = open.reduce(0) { $0 + parts[$1].km }
            func share(_ i: Int) -> Int {
                2 +
                    Int((rest - Double(open.count * 2)) * (km > 0 ? parts[i].km / km : 1 / Double(open.count)))
            }
            let full = open.filter { share($0) >= parts[$0].count }
            if full.isEmpty {
                // (what is lost in rounding down goes to the first ones)
                for i in open { out[i] = share(i) }
                for i in open.prefix(Swift.max(0, max - out.reduce(0, +))) { out[i] += 1 }
                break
            }
            for i in full { out[i] = parts[i].count }
            open.removeAll(where: Set(full).contains)
        }
        return out
    }

    /// The parts of a route as one line, each at the end it is nearest to.
    static func join(_ parts: [[SportPoint]]) -> [SportPoint] {
        var left = parts.filter { !$0.isEmpty }
        guard !left.isEmpty else { return [] }
        var out = left.removeFirst()
        func d2(_ a: SportPoint,
                _ b: SportPoint) -> Double
        {
            (a.lon - b.lon) * (a.lon - b.lon) + (a.lat - b.lat) * (a.lat - b.lat)
        }
        while !left.isEmpty {
            var best = (d: Double.infinity, i: 0, how: 0)
            for (i, p) in left.enumerated() {
                let first = p[0], last = p[p.count - 1]
                for (how, d) in [
                    d2(out[out.count - 1], first),
                    d2(out[out.count - 1], last),
                    d2(out[0], last),
                    d2(out[0], first)
                ].enumerated() where d < best.d { best = (d, i, how) }
            }
            let p = left.remove(at: best.i), part = best.how % 2 == 1 ? p.reversed() : p
            out = best.how < 2 ? out + part : part + out
        }
        return out
    }

    // MARK: Figures

    /// Metres up and down; what goes up and down by less than `noise` is the measuring.
    static func climb(_ heights: [Double], noise: Double = 3) -> (up: Int, down: Int) {
        var up = 0.0, down = 0.0, ref: Double?
        for h in heights where h.isFinite {
            guard let r = ref else { ref = h; continue }
            if abs(h - r) >= noise {
                up += max(0, h - r)
                down += max(0, r - h)
                ref = h
            }
        }
        return (Int(up.rounded()), Int(down.rounded()))
    }

    /// The walking time by the rule of the hiking signs (DIN 33466): 4 km, 300 m up or 500 m down an hour.
    static func minutes(km: Double, up: Int, down: Int) -> Int {
        let flat = km * 15, steep = (Double(up) / 300 + Double(down) / 500) * 60
        return Int((max(flat, steep) + min(flat, steep) / 2).rounded())
    }

    /// To five minutes: "2 h 30 min".
    static func duration(_ minutes: Int) -> String {
        SwissTime.shortDuration(max(5, Int((Double(minutes) / 5).rounded()) * 5) * 60)
    }
}

/// A hike's heights along its way, to draw and to touch: each with where it is.
nonisolated struct HikeProfile: Hashable, Sendable {
    struct Sample: Hashable, Sendable { var km: Double, height: Double, at: SportPoint }
    static let maxSamples = 300
    /// Their `km` leave out the gaps between the parts of the hike.
    var samples: [Sample]
    /// Where the parts after the first one begin, in `samples`.
    var starts: [Int] = []

    var low: Double { samples.map(\.height).min() ?? 0 }
    var high: Double { samples.map(\.height).max() ?? 0 }
    var parts: [ArraySlice<Sample>] { zip([0] + starts, starts + [samples.count]).map { samples[$0 ..< $1] } }

    /// What goes up or down in a gap was not walked: each part goes on at the height where the one before it ended.
    var walkedHeights: [Double] {
        var heights = samples.map(\.height), jump = 0.0
        let begins = Set(starts)
        for i in samples.indices {
            if begins.contains(i) { jump += samples[i].height - samples[i - 1].height }
            heights[i] -= jump
        }
        return heights
    }

    var climb: (up: Int, down: Int) { Hike.climb(walkedHeights) }

    var label: String {
        String(localized: "Height profile from \(String(Int(low.rounded()))) m to \(String(Int(high.rounded()))) m")
    }

    /// The sample nearest to a distance along the way.
    func nearest(km: Double) -> Sample? {
        samples.min { abs($0.km - km) < abs($1.km - km) }
    }

    var reversed: HikeProfile {
        let end = samples.last?.km ?? 0
        return HikeProfile(
            samples: samples.reversed().map { Sample(km: end - $0.km, height: $0.height, at: $0.at) },
            starts: starts.reversed().map { samples.count - $0 }
        )
    }

    /// The file's own heights; none when they are all the same (planners write 0 for "unknown").
    static func own(_ hike: Hike, max: Int = maxSamples) -> HikeProfile? {
        let km = hike.walkedKm
        let all = hike.points.indices.compactMap { i in hike.points[i].height.map { (
            i: i,
            sample: Sample(km: km[i], height: $0, at: hike.points[i].at)
        ) } }
        guard let first = all.first?.sample,
              all.contains(where: { $0.sample.height != first.height }) else { return nil }
        let few = Hike.thinInParts(
            all.map(\.sample),
            starts: begins(hike.starts, in: all.map(\.i)),
            max,
            at: \.at.coordinate
        )
        return HikeProfile(samples: few.all, starts: few.starts)
    }

    /// Where the parts that begin at `starts` do so among the points `kept`; one without any of them is none.
    private static func begins(_ starts: [Int], in kept: [Int]) -> [Int] {
        var i = 0
        return starts.reduce(into: []) { out, start in
            while i < kept.count, kept[i] < start { i += 1 }
            if i > 0, i < kept.count, i != out.last { out.append(i) }
        }
    }

    /// Whether the file's own heights are enough: more than 80 % of its points have one.
    static func isEnough(_ hike: Hike) -> Bool {
        Double(hike.points.count { $0.height != nil }) >
            Double(hike.points.count) * 0.8
    }

    /// swisstopo's heights, each at a share of the hike's `outline` (those in a gap between two parts are left out); nil: too few.
    static func measured(_ heights: [(share: Double, height: Double)], along hike: Hike) -> HikeProfile? {
        let line = hike.coordinates, km = LiveGeo.cumKm(line), walked = hike.walkedKm, gaps = Set(hike.starts)
        let outline = hike.outline, short = LiveGeo.cumKm(outline.map { line[$0] })
        guard outline.count > 1 else { return nil }
        let found = heights.filter { $0.height.isFinite && $0.share.isFinite }.compactMap { h -> (
            i: Int,
            sample: Sample
        )? in
            // (from the outline to the same place on the whole way)
            let shortKm = h.share * short[short.count - 1], k = LiveGeo.segAt(short, shortKm),
                span = short[k] - short[k - 1]
            let from = km[outline[k - 1]], to = km[outline[k]], at = from + (to - from) * (span > 0 ? min(
                1,
                (shortKm - short[k - 1]) / span
            ) : 0)
            let i = LiveGeo.segAt(km, at)
            guard !gaps.contains(i) else { return nil }
            return (
                i,
                Sample(km: at - km[i] + walked[i], height: h.height, at: SportPoint(LiveGeo.pointAt(line, km, km: at)))
            )
        }
        return found.count > 1 ? HikeProfile(
            samples: found.map(\.sample),
            starts: begins(hike.starts, in: found.map(\.i))
        ) : nil
    }
}

// MARK: Kept

nonisolated extension Hike: Codable {
    private enum Key: String, CodingKey { case id, name, stretch, points, gapKm, starts }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        stretch = try c.decode(String.self, forKey: .stretch)
        gapKm = max(0, try c.decodeIfPresent(Double.self, forKey: .gapKm) ?? 0)
        points = try c.decode([[Double]].self, forKey: .points).map { p in
            guard p.count == 2 || p.count == 3, SportPoint(p[0], p[1]).isValid else { throw SportParsing.Bad() }
            return HikePoint(p[0], p[1], p.count == 3 ? HikePoint.height(p[2]) : nil)
        }
        guard isYours, points.count > 1 else { throw SportParsing.Bad() }
        let starts = try c.decodeIfPresent([Int].self, forKey: .starts) ?? []
        self.starts = zip([0] + starts, starts + [points.count]).allSatisfy { $0 < $1 } ? starts : []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(stretch, forKey: .stretch)
        if gapKm != 0 { try c.encode(gapKm, forKey: .gapKm) }
        if !starts.isEmpty { try c.encode(starts, forKey: .starts) }
        try c.encode(points.map { [$0.at.lon, $0.at.lat] + ($0.height.map { [$0] } ?? []) }, forKey: .points)
    }

    /// Kept hikes; one that is damaged is left out.
    static func list(_ data: Data) -> (hikes: [Hike], isWhole: Bool) {
        struct Lossy: Decodable {
            var hike: Hike?
            init(from decoder: Decoder) throws {
                hike = try? Hike(from: decoder)
            }
        }
        guard let all = try? JSONDecoder().decode([Lossy].self, from: data) else { return ([], false) }
        let hikes = all.compactMap(\.hike)
        return (hikes, hikes.count == all.count)
    }

    /// A GPX file as a hike to keep: thinned, its positions to a decimetre. `fileName` names it where the file does not.
    init?(gpx data: Data, fileName: String, id: String) {
        guard let gpx = Gpx(data) else { return nil }
        let title = HikeRow.split(gpx.name.isEmpty ? fileName.replacing(#/\.gpx$/#.ignoresCase(), with: "") : gpx.name)
        func round(_ v: Double, _ k: Double) -> Double {
            (v * k).rounded() / k
        }
        let few = Hike.thinInParts(
            gpx.points,
            starts: gpx.starts,
            Hike.maxPoints,
            at: \.at.coordinate,
            thin: Hike.thinned
        )
        let kept = few.all
            .map { HikePoint(round($0.at.lon, 1e6), round($0.at.lat, 1e6), $0.height.map { round($0, 10) }) }
        self.init(
            id: "g:" + id,
            name: title.name.isEmpty ? String(localized: "Hike") : title.name,
            stretch: title.stretch,
            points: kept,
            gapKm: round(Hike.keptGap(gpx.points, gap: gpx.gapKm, kept: kept), 1000),
            starts: few.starts
        )
    }
}
