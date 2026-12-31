import CoreLocation
import QuartzCore
import simd
import UIKit

/// How high the traveller's dot stands in the world in 3D (`Footing`), in each frame: on the bridge they go over, on their journey's line, in the station's level they are on, else on the land.
final class DotStand {
    private weak var host: MapHost?
    /// What it stands on, and as it was before the last fix: that one is looked at again as more of the world comes.
    private var footing = Footing(), before = Footing(), fix: Footing.Fix?, version = 0
    private var height = SteadyHeight()
    /// Which way they go, metres east and north; zero: not known.
    private var toward = SIMD2<Double>.zero, last: CLLocationCoordinate2D?
    private var seen: (at: CLLocationCoordinate2D, version: Int)?

    init(_ host: MapHost) {
        self.host = host
    }

    /// Another fix. → where the dot goes: beside the bridge or the line it stands on it would hang in the air.
    func take(_ f: Footing.Fix) -> CLLocationCoordinate2D {
        (before, fix) = (footing, f)
        return look()
    }

    private func look() -> CLLocationCoordinate2D {
        guard var fix else { return CLLocationCoordinate2D() }
        guard let host, let world = host.world else { footing.leave(); return fix.at }
        (footing, version, seen) = (before, world.standVersion, nil)
        // (in a station it is known what they do there, and no ride counts: `MapModel.stands(inside:)`)
        let way = fix.goes == nil ? host.lead?.spot(fix.at, now: fix.time, within: max(20, min(fix.accuracy, 60))) : nil
        turn(fix, way)
        if let way {
            fix.goes = way.line.kind == .ride ? .rides(way.line.way) : .walks(under: way.line.isUnder(at: way.point))
        }
        var all = world.footings(at: fix.at, toward: toward)
        if let way, way.line.kind == .ride, let sea = Self.sea(way, world) { all.append(.init(
            on: .ride,
            way: way.line.way,
            sea: sea,
            at: way.at
        )) }
        return footing.take(fix, all)?.at ?? fix.at
    }

    private func turn(_ f: Footing.Fix, _ way: JourneyLead.Spot?) {
        defer { if last.map({ LiveGeo.distM($0, f.at) > 8 }) ?? true { last = f.at } }
        if let way { toward = way.toward; return }
        if let c = f.course, (f.speed ?? 0) > 1 { toward = SIMD2(sin(c * .pi / 180), cos(c * .pi / 180)); return }
        guard let last, case let v = LocalFrame(last).metres(f.at), simd_length(v) > max(8, f.accuracy) else { return }
        toward = v
    }

    private static func sea(_ s: JourneyLead.Spot, _ world: MapWorld) -> Double? {
        if s.line.isOnRope { return world.stand(at: s.at, toward: s.toward, .cableway, under: false)?.sea }
        guard let mode = s.line.ride else { return world.land(at: s.at) }
        return world.height(along: s.line.coordinates, mode, metres: (s.km - s.line.from) * 1000, at: s.at) ?? world
            .stand(
                at: s.at,
                toward: s.toward,
                mode,
                under: false
            )?.sea
    }

    /// Metres above the sea where the dot is this moment; nil: nothing is known there.
    func sea(at c: CLLocationCoordinate2D) -> Double? {
        guard let host, let world = host.world else { return nil }
        let now = CACurrentMediaTime(), version = world.standVersion &* 31 &+ (host.model.levels.floor ?? -1)
        // (the dot, its foot and its cone are at one place)
        if let seen, seen.at.latitude == c.latitude, seen.at.longitude == c.longitude,
           seen.version == version { return height.seen(now) }
        seen = (c, version)
        if fix == nil { fix = host.model.fix }
        if world.standVersion != self.version, fix != nil {
            // (the land, its bridges or the line came after the fix)
            let at = look()
            DispatchQueue.main.async { [weak host] in host?.model.stands(at: at) }
            seen = (c, version)
        }
        return height.set(
            raw(c, world, now),
            isCalm: UIAccessibility.isReduceMotionEnabled || host.model.isAsleep,
            now: now
        )
    }

    private func raw(_ c: CLLocationCoordinate2D, _ world: MapWorld, _ now: Double) -> Double? {
        if let level = host?.model.levels.height(at: c) { return level }
        switch footing.on {
        case nil: return world.land(at: c)
        case let p? where p.on == .land: return world.land(at: c) ?? p.sea
        case let p?
            where p.on == .ride: return host?.lead?.spot(c, now: now, within: 60).flatMap { Self.sea($0, world) } ?? p
            .sea
        case let p?: return Footing.same(p, among: world.footings(at: c, toward: toward))?.sea ?? p.sea
        }
    }

    func isMoving(_ now: Double) -> Bool {
        height.isMoving(now)
    }
}
