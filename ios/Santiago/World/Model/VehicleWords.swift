import CoreGraphics
import CoreLocation
import simd

/// Which of the vehicles' badges and signs are seen where they would lie over each other.
nonisolated enum VehicleWords {
    struct Label {
        var id: String, box: CGRect, isFirst = false
        /// The badge a sign stands over: it goes with it, and is not in its way.
        var over = ""
    }

    /// Where one is drawn, worked out as `wordsVertex` in `VehicleShader` does it.
    struct Place {
        /// Of the vehicle, and metres above the sea under it.
        var at: CLLocationCoordinate2D, up: Double
        /// The vehicle's height and width, metres; whether the words lie on the place itself.
        var height: Double, width: Double, isOn: Bool
        /// Points: how large, and how far its middle is over the vehicle.
        var size: CGSize, lift: Double

        /// - Parameters:
        ///   - least: points a vehicle is wide at least
        ///   - scale: how large it is drawn, of its size
        func box(_ f: WorldFrame, least: Double, scale: Double) -> CGRect? {
            var p = f.metres(at, height: up)
            let points = f.focal / max(simd_distance(p, f.eye), 1), wide = max(1, least / (width * points))
            if !isOn { p.z += height * min(wide, 2) * f.rise }
            guard let q = f.point(p) else { return nil }
            let edge = width / 2 * wide * points, over = isOn ? 0 : edge + (2 - edge) * min(max(f.rise * 2, 0), 1) + lift * scale
            let w = size.width * scale, h = size.height * scale
            return CGRect(x: q.x - w / 2, y: q.y - over - h / 2, width: w, height: h)
        }
    }

    /// Badges go before signs, the chosen vehicle before all, then what is seen already, then what is nearer. One that is not seen yet needs a
    /// little more room than itself: nothing comes and goes at every step.
    /// - Parameters:
    ///   - allBadges: badges may lie over each other, as on the flat map; signs never
    ///   - taken: what of the map's own goes before all vehicles but the chosen one
    static func free(_ badges: [Label], _ signs: [Label], shown: Set<String>, allBadges: Bool, taken first: [CGRect] = []) -> Set<String> {
        var out: Set<String> = [], taken = first.map { (id: "", box: $0) }
        func rank(_ l: Label) -> Int { l.isFirst ? 0 : shown.contains(l.id) ? 1 : 2 }
        func sorted(_ all: [Label]) -> [Label] { all.sorted { (rank($0), -$0.box.maxY, $0.id) < (rank($1), -$1.box.maxY, $1.id) } }
        func add(_ l: Label, always: Bool) {
            let room = shown.contains(l.id) ? l.box : l.box.insetBy(dx: -8, dy: -4)
            guard always || !taken.contains(where: { ($0.id.isEmpty || $0.id != l.over) && $0.box.intersects(room) }) else { return }
            out.insert(l.id)
            taken.append((l.id, l.box))
        }
        for l in sorted(badges) { add(l, always: allBadges || l.isFirst) }
        for l in sorted(signs) where out.contains(l.over) { add(l, always: l.isFirst) }
        return out
    }
}
