import CoreLocation
import Foundation
import simd

/// The few tiles of the land that are needed beside the picture.
///
/// `LandTree` asks for each place in the picture at once as finely as it is seen, and for nothing else: beside the picture the land stays as the app brings it along, up to 100 m off. Some of what
/// is in the picture takes a height there all the same: a platform that reaches out of it, a line that goes on, a page of the ground whose middle lies outside, and the eye, which keeps clear of the
/// land under it. For those a tile or two are asked for that do for all of them, after everything that is seen.
nonisolated struct LandAround: Sendable {
    /// The land round the picture is known to this level: so far from the eye, and so far beside what is seen, metres. (Stops stand up to 800 m away.)
    private struct Ring { let level: Int, reach: Double, beside: Double }
    private static let rings = [Ring(level: 13, reach: 800, beside: 200), Ring(level: 15, reach: 400, beside: 50)]
    /// What is seen is looked for in squares of this level.
    private static let cell = 15
    /// At which tilts the land under the eye is looked at, for the one it may tilt to (`WorldAnchor.highest`), degrees; and at which shares of its way, for the one it goes back on (`WorldAnchor.back`).
    private static let tilts = stride(from: WorldFrame.risen, through: MapZoom.pitch, by: 5).map { $0 }, shares = [
        1,
        0.7,
        0.5,
        0.35,
        0.25,
        0.125
    ]
    /// Before all that is seen: coarse land lifts the eye now.
    static let urgent: Float = 40

    /// What is missing.
    private(set) var wishes: [TileQueue.Wish] = []
    /// What is there and must stay: nobody draws it.
    private(set) var held: Set<TileKey> = []

    /// Metres from the eye within which the land beside the picture counts.
    static func reach(_ frame: WorldFrame) -> Double {
        rings[0].reach * min(
            1.5,
            max(1, frame.focal / StationDetail.focal)
        )
    }

    /// - Parameters:
    ///   - slots: the tiles that are there
    ///   - empty: tiles that do not exist
    mutating func choose(_ frame: WorldFrame, slots: [TileKey: LandSlot], empty: Set<TileKey>) {
        wishes.removeAll(keepingCapacity: true)
        held.removeAll(keepingCapacity: true)
        let reach = Self.reach(frame), far = reach / Self.rings[0].reach
        // (from higher up nothing near the eye is seen that lies on the land)
        guard frame.eye.z < 2 * reach else { return }
        let day = DatedSet.land.now, table = WorldIndex.app?.landTable(day: day.day, version: day.version),
            anchor = frame.anchor
        func exists(_ k: TileKey) -> Bool {
            !empty.contains(k) && LandGrid
                .exists(k) && (k.level < 10 || table?.contains(k) != false)
        }
        /// Where there is nothing so fine: the finest there is. (The coarsest are the tree's own, from the app.)
        func finest(_ key: TileKey) -> TileKey? {
            var k = key
            while k.level > LandSource.inside, !exists(k) { k = LandGrid.parent(k) }
            return k.level > LandSource.inside ? k : nil
        }
        func ask(_ key: TileKey, _ rank: Float) {
            guard let k = finest(key) else { return }
            if slots[k] != nil { held.insert(k) }
            else if let i = wishes.firstIndex(where: { $0.key == k }) { wishes[i].rank = min(
                wishes[i].rank,
                rank
            ) } else { wishes.append(TileQueue.Wish(key: k, rank: rank)) }
        }

        // Under the eye: where it is, where it would be at other tilts, and nearer.
        let middle = anchor.metres(frame.middle), b = frame.bearing * .pi / 180, away = frame.focal / (512 * pow(
            2,
            frame.zoom
        ) * anchor.metre)
        func look(_ pitch: Double, _ share: Double) {
            let p = pitch * .pi / 180, back = away * share * sin(p), up = away * share * cos(p),
                rise = WorldFrame.rise(pitch: pitch)
            let at = SIMD2(middle.x - sin(b) * back, middle.y - cos(b) * back), place = anchor.place(at)
            guard let (s, h) = Self.finest(place, slots) else { return }
            if s.level >= Self.rings[0].level { held.insert(s) }
            // (what lies in the picture itself is on its way)
            let isSeen = [h, frame.shift].allSatisfy { let p = SIMD3(at.x, at.y, frame.up($0)); return frame.sees(
                low: p,
                high: p
            ) }
            guard !isSeen else { return }
            guard s.level < Self.rings[1].level else { return }
            let room = max(WorldAnchor.clearance, min(WorldAnchor.roomBehind, up / 4))
            // (however much it is off, the eye stays clear of it)
            guard (h + LandGrid.nominal(Int(s.level)) + room - frame.shift) * rise > up else { return }
            let isLifted = share == 1 && pitch == frame.pitch && (h + WorldAnchor.clearance - frame.shift) * rise > up
            ask(
                LandGrid.key(Self.rings[s.level < Self.rings[0].level ? 0 : 1].level, place),
                isLifted ? Self.urgent : TileQueue.lateRank
            )
        }
        for s in Self.shares { look(frame.pitch, s) }
        for p in Self.tilts { look(p, 1) }

        // Round what is seen.
        let eye = SIMD2(frame.eye.x, frame.eye.y), low = LandGrid.key(Self.cell, anchor.place(eye - reach)),
            high = LandGrid.key(
                Self.cell,
                anchor.place(eye + reach)
            )
        guard low.x <= high.x, low.y <= high.y else { return }
        for y in low.y ... high.y { for x in low.x ... high.x {
            let cell = TileKey(level: low.level, x: x, y: y), r = LandGrid.rect(cell),
                west = (r.west - anchor.x) / anchor.metre, east = (r.east - anchor.x) / anchor.metre,
                south = (anchor.y - r.south) / anchor.metre, north = (anchor.y - r.north) / anchor.metre
            let flat = simd_distance(simd_clamp(eye, SIMD2(west, south), SIMD2(east, north)), eye)
            var box: (low: SIMD3<Double>, high: SIMD3<Double>)?
            for ring in Self.rings {
                let key = LandGrid.parent(cell, up: Self.cell - ring.level)
                // (never nearer than this)
                guard flat < ring.reach * far else { continue }
                if held.contains(key) || wishes.contains(where: { $0.key == key }) { continue }
                // (What is there stays while it is in reach. By its own heights it may lie outside the picture, by those of the coarse one above it, for which it was asked for, in it: given back it would be asked for again, and so on without end.)
                if let k = finest(key), slots[k] != nil { held.insert(k); continue }
                if box == nil {
                    let n = Double(1 << Self.cell), w = Double(x) / n * 180 - 180, s = Double(y) / n * 180 - 90
                    guard let h = LandStore
                        .cellHeights(west: w, south: s, east: w + 180 / n, north: s + 180 / n, slots) else { break }
                    box = (SIMD3(west, south, frame.up(h.low)), SIMD3(east, north, frame.up(h.high)))
                }
                guard let seen = box else { break }
                // (as far away as in the middle between the lowest and the highest it may be: coarse land may be anywhere)
                let near = simd_clamp(frame.eye, seen.low, seen.high), d = simd_distance(
                    SIMD3(near.x, near.y, (seen.low.z + seen.high.z) / 2),
                    frame.eye
                ), beside = SIMD3(ring.beside, ring.beside, 0)
                guard d < ring.reach * far,
                      frame.sees(low: seen.low - beside, high: seen.high + beside) else { continue }
                ask(key, TileQueue.lateRank + Float(d))
            }
        } }
    }

    /// The finest tile at a place that says how high it is there, and that, metres above the sea.
    private static func finest(_ p: CLLocationCoordinate2D,
                               _ slots: [TileKey: LandSlot]) -> (key: TileKey, height: Double)?
    {
        var k = LandGrid.key(LandTree.last, p)
        while k.level >= LandTree.first {
            if let s = slots[k]?
                .sheet
            { return s.spot(mercator: LocalFrame.x(p.longitude), LocalFrame.y(p.latitude)).map { (
                k,
                Double($0.height)
            ) } }
            k = LandGrid.parent(k)
        }
        return nil
    }
}
