import CoreLocation
import Foundation

/// The trail and the last answer of the on-device hike rule. Neither the fixes nor its state are saved.
nonisolated struct HikeWalk: Sendable {
    let hike: Hike
    private let line: [[Double]]
    private let box: SportBox
    private let length: Double?
    private var state: State?

    init(_ hike: Hike) {
        self.hike = hike
        line = zip(hike.points, hike.walkedKm).map { [$0.at.lon, $0.at.lat, $1] }
        length = hike.starts.isEmpty ? nil : hike.km
        let lon = hike.points.map(\.at.lon), lat = hike.points.map(\.at.lat)
        box = SportBox(lon.min() ?? 0, lat.min() ?? 0, lon.max() ?? 0, lat.max() ?? 0)
    }

    /// Whether to ask the phone for a more accurate position.
    func isAround(_ p: CLLocationCoordinate2D) -> Bool {
        box.contains(SportPoint(p.longitude, p.latitude), margin: 1000 / SportGeo.mPerDeg)
    }

    mutating func forget() {
        state = nil
    }

    private struct Fix: Codable, Sendable {
        let ll: [Double]
        let acc, t: Double

        init(_ fix: LiveFix) {
            ll = [fix.coordinate.longitude, fix.coordinate.latitude]
            acc = fix.accuracy
            t = fix.time
        }
    }

    // Passed back unchanged. Only the rule interprets these fields.
    private struct State: Codable, Sendable {
        struct Place: Codable, Sendable { let km, cost: Double; let dir: Int }
        let places: [Place]
        let dir: Int
        let at: Fix
        let seen, on, unseen: Double
        let off: Double?
    }

    private struct Question: Encodable {
        let line: [[Double]]
        let gap: Double
        let length: Double?
        let recent: [Fix]
        let fix: Fix?
        let state: State?
        let now: Double
        let heights: [[Double]]
        let speed: Double
    }

    private struct Answer: Decodable {
        struct Climb: Decodable { let up, down: Int; let minutes: Double }
        struct Progress: Decodable {
            let fraction, left, gone: Double
            let reverse, arrived: Bool
            let climb: Climb?
        }

        let state: State
        let waiting, off: Bool?
        let progress: Progress?
    }

    mutating func update(
        recent: [LiveFix] = [],
        fix: LiveFix? = nil,
        profile: HikeProfile?,
        walkKmh: Double,
        now: Date
    ) -> HikeNow? {
        guard state != nil || fix != nil || !recent.isEmpty else { return nil }
        let heights = profile.map { zip($0.samples, $0.walkedHeights).map { [$0.km, $1] } } ?? []
        let question = Question(
            line: line,
            gap: hike.starts.isEmpty ? hike.gapKm : 0,
            length: length,
            recent: recent.map(Fix.init),
            fix: fix.map(Fix.init),
            state: state,
            now: now.timeIntervalSince1970 * 1000,
            heights: heights,
            speed: walkKmh
        )
        guard let answer = Rules.ask("hike", question, as: Answer.self) else { return nil }
        state = answer.state
        if answer.waiting == true { return .waiting }
        guard let off = answer.off else { return nil }
        guard let p = answer.progress else { return off ? .off : .unsure }
        let at = p.fraction * (line.last?[2] ?? 0)
        if p.arrived { return .arrived(atEnd: !p.reverse, km: at) }
        let minutes = p.climb?.minutes
        let there = minutes.map {
            Date(timeIntervalSince1970: ((now.timeIntervalSince1970 + $0 * 60) / 300).rounded(.up) * 300)
        }
        return .underway(.init(
            at: at,
            isToEnd: !p.reverse,
            isOff: off,
            km: p.left,
            gone: p.gone,
            up: p.climb?.up,
            down: p.climb?.down,
            minutes: minutes.map { Int($0.rounded()) },
            arrival: there.flatMap { SwissTime.date($0) == SwissTime.date(now) ? $0 : nil }
        ))
    }
}

nonisolated extension HikeProfile {
    /// The marker on the drawn curve uses the original heights, including the steps between parts.
    func sample(at km: Double) -> Sample? {
        guard samples.count > 1 else { return samples.first }
        if let k = starts.last(where: { abs(samples[$0].km - km) < 1e-6 }) { return samples[k] }
        let i = LiveGeo.segAt(samples.map(\.km), km), a = samples[i - 1], b = samples[i]
        if starts.contains(i) { return b }
        let t = b.km > a.km ? min(1, max(0, (km - a.km) / (b.km - a.km))) : 0
        return Sample(
            km: km,
            height: a.height + (b.height - a.height) * t,
            at: SportPoint(a.at.lon + (b.at.lon - a.at.lon) * t, a.at.lat + (b.at.lat - a.at.lat) * t)
        )
    }
}

/// What a hike's page says while you walk it.
nonisolated enum HikeNow: Hashable, Sendable {
    case waiting
    case off
    /// On the trail, but not yet clear where or which way.
    case unsure
    case arrived(atEnd: Bool, km: Double)
    case underway(Ahead)

    struct Ahead: Hashable, Sendable {
        /// Where you are along the profile.
        var at: Double
        var isToEnd: Bool
        /// Beside the trail for a while.
        var isOff: Bool
        var km: Double
        /// From where you set off.
        var gone: Double
        /// nil: the heights are not known (yet).
        var up: Int?, down: Int?
        var minutes: Int?
        /// To five minutes; nil also where it would be another day.
        var arrival: Date?
    }

    /// Where the profile marks you.
    var at: Double? {
        switch self {
        case .arrived(_, let km): km
        case .underway(let a): a.at
        default: nil
        }
    }

    var ahead: Ahead? { if case .underway(let a) = self { a } else { nil } }
}
