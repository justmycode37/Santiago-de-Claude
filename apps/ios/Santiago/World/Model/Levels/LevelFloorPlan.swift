import Foundation

/// A station as the map of its floors draws it: the walls with gaps where one walks through, and where the tracks run.
/// Pure geometry in model metres.
nonisolated final class LevelFloorPlan {
    typealias XY = Station3D.XY
    typealias Solid = Station3D.Solid

    let solid: Solid
    let levels: [Station3D.Level]
    let trackLevels: Set<Double>
    let walls: [Double: [[XY]]]
    private var grids: [Double: SegmentGrid] = [:]
    private var slabBoxes: [Double: [(slab: Solid.Slab, box: Plane.Box)]] = [:]

    private struct Walls: Decodable {
        let level: Double, lines: [[XY]]
        init(from decoder: any Decoder) throws {
            var row = try decoder.unkeyedContainer()
            level = try row.decode(Double.self)
            lines = try row.decode([[XY]].self)
        }
    }

    init(_ model: Station3D.Model, _ solid: Solid) {
        self.solid = solid
        levels = solid.levels.sorted { $0.id < $1.id }
        let rows = (try? model.drawn(with: solid)).flatMap { Triangulation.ask("walls", $0, as: [Walls].self) } ?? []
        walls = Dictionary(rows.map { ($0.level, $0.lines) }, uniquingKeysWith: { a, _ in a })
        trackLevels = Set(solid.tracks.filter { $0.kind != "tram" }.map(\.level))
    }

    func slabs(at level: Double) -> [Solid.Slab] {
        solid.slabs(at: level)
    }
    func tracks(on level: Double) -> SegmentGrid {
        if let g = grids[level] { return g }
        let g = SegmentGrid()
        for t in solid.tracks where t.level == level { g.add(line: t.line) }
        grids[level] = g
        return g
    }
    func isOnFloor(_ level: Double, _ p: XY) -> Bool {
        if slabBoxes[level] == nil { slabBoxes[level] = slabs(at: level).map { ($0, Plane.Box($0.rings[0])) } }
        return slabBoxes[level]!.contains { $0.box.contains(p) && Plane.isInside(p, $0.slab.rings[0]) }
    }

    /// Pieces of the floors' edges, about 2 m each, for which a test holds.
    func edgeRuns(_ level: Double, where test: (XY) -> Bool) -> [[XY]] {
        var out: [[XY]] = [], run: [XY] = []
        func flush() {
            if run.count > 1 { out.append(run) }
            run = []
        }
        for slab in slabs(at: level) {
            let line = Plane.loop(slab.rings[0])
            for (a, b) in zip(line, line.dropFirst()) {
                let l = Plane.length(a, b)
                if l < 0.05 { continue }
                let n = max(1, Int((l / 2).rounded(.up)))
                for j in 0 ..< n {
                    let f0 = Double(j) / Double(n), f1 = Double(j + 1) / Double(n)
                    if test(a + (b - a) * ((f0 + f1) / 2)) {
                        if run.isEmpty { run.append(a + (b - a) * f0) }
                        run.append(a + (b - a) * f1)
                    } else { flush() }
                }
            }
            flush()
        }
        return out
    }
}

nonisolated extension Station3D.Solid {
    func slabs(at level: Double) -> [Slab] {
        slabs.filter { $0.level == level && !$0.rings.isEmpty }
    }
    func level(ofHeight z: Double) -> Double {
        levels.min { abs($0.z - z) < abs($1.z - z) }?.id ?? 0
    }
    func bedDepth(_ level: Double) -> Double {
        trackBedDepths[Int(level.rounded())] ?? 1.1
    }
}
