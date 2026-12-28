import CoreLocation
import Foundation
import simd

/// The bridges of one square as triangles: a deck for each line of the survey, one body under those that lie side by side, what it stands on, and how it goes over into the land.
///
/// Known are the deck's middle line with its height, its width, what runs on it, how the bridge is built and, where the survey has them, its piers. The rest is what such bridges usually have, and as plain as that:
/// `BridgeDeck` has the deck and its joints, `BridgeEnds` where it begins and ends and its parapets, `BridgeStand` what holds it. Edges are round for the light as those of the houses are.
nonisolated struct BridgeMesh {
    /// 16 bytes; `BridgeShader` has the same.
    struct Vertex: BitwiseCopyable, Sendable {
        /// In `step` metres, round the square's middle.
        var x: Int16, y: Int16, z: Int16
        /// Centimetres to the right of the middle of what runs there (where a road gets wider: of its two sides), and from there to its edge (of a mouth: `size`). Of a rope: how thick it is to this side of its middle.
        var beside: Int16
        /// Which way it looks; of a rope: which way it runs. What lies on the land (`laid`) looks up: `nx` is how much its lines have faded. A mouth looks to the side: `nz` is how far it is through to the other end (`deep`).
        var nx: Int8, ny: Int8, nz: Int8
        /// A `Way`, or one of those below.
        var tone: UInt8
        /// … Of a parapet: centimetres above its deck, out of which it grows as one comes nearer.
        var edge: UInt16
        /// Decimetres above the land. Of what lies on it (`laid`): how much of it there is, a hundredth each.
        var high: Int16
    }
    /// Concrete and stone; a parapet; a rope, or a handrail (with `edge`, as a parapet); the slope of a bank; the shade under a deck; a railing; an opening in a covered bridge's wall (`mouths`).
    static let body: UInt8 = 8, fence: UInt8 = 9, rope: UInt8 = 10, earth: UInt8 = 11, shade: UInt8 = 12,
               railing: UInt8 = 13, mouth: UInt8 = 14
    /// Added to a tone: it lies on the land and goes over into it.
    static let laid: UInt8 = 16

    /// What is drawn from everywhere; only near by, for that is what has no size from afar; what one sees through; what lies on the land.
    enum Layer: Int, CaseIterable, Sendable { case solid, near, veil, laid }

    let frame: LocalFrame
    /// Metres above the sea of the square's middle, and of a vertex's unit.
    private(set) var base = 0.0, step = 0.05
    private(set) var vertices: [Vertex] = []
    /// One layer after the other.
    private(set) var indices: [UInt32] = []
    /// Where each layer is in `indices`: first of all that is always there, then of each that something else may stand for (`Swap`).
    private(set) var runs: [[Range<Int>]] = []
    /// A bridge a landmark may stand for: it is in the mesh, and so is what there is without it. So one takes the other's place in the very frame in which the landmark comes or goes.
    /// How its road goes over into the land is in neither: that is the same behind both, and always there.
    struct Swap: Sendable {
        var ids: Set<UInt32>
        /// Which of the `runs` it is, and which is there without it.
        var plain: Int, gone: Int
    }
    private(set) var swaps: [Swap] = []
    /// What is drawn while something else stands for these.
    static func shown(_ runs: [[Range<Int>]], _ swaps: [Swap],
                      without: Set<UInt32>) -> [[Range<Int>]]
    {
        runs.prefix(1) + swaps
            .map { runs[$0.ids.isDisjoint(with: without) ? $0.plain : $0.gone] }
    }
    /// Metres round the square's middle, and above the sea: what it fills.
    private(set) var low = SIMD3<Double>(repeating: .infinity), high = SIMD3<Double>(repeating: -.infinity)
    var isEmpty: Bool { indices.isEmpty }
    func part(_ l: Layer) -> Range<Int> {
        runs.first?[l.rawValue] ?? 0 ..< 0
    }

    /// Metres above the sea of the land at a place of Mercator's square.
    typealias Land = (_ x: Double, _ y: Double) -> Double?

    /// Metres from which on a bridge is drawn from further away than the others.
    static let long = 45.0

    let index: BridgeIndex
    private let land: Land
    /// The tunnels' mouths; and how many metres the land may be off at a place, nil: not at all (`BridgeHills`).
    let tunnels: TunnelIndex?
    private let rough: Land?
    /// Straight pieces an arch is made of; nil: as many as the map needs.
    let arcs: Int?
    /// (28 bytes, to a tenth of a millimetre: there are ten thousands of them, and they are copied as their list grows)
    struct Corner {
        private var x: Float, y: Float, z: Float
        private(set) var beside: Float, edge: Float, high: Float
        private(set) var nx: Int8, ny: Int8, nz: Int8, tone: UInt8
        init(p: SIMD3<Double>, n: SIMD3<Double>, tone: UInt8, beside: Double = 0, edge: Double = 0, high: Double = 0) {
            (x, y, z, self.tone) = (Float(p.x), Float(p.y), Float(p.z), tone)
            (self.beside, self.edge, self.high) = (Float(beside), Float(edge), Float(high))
            // (no direction at all, as that of a line without a length, looks up)
            let n = (n.x + n.y + n.z).isFinite ? simd_clamp(n, SIMD3(repeating: -1), SIMD3(repeating: 1)) * 127 : SIMD3(
                0,
                0,
                127
            )
            (nx, ny, nz) = (Int8(n.x), Int8(n.y), Int8(n.z))
        }
        var p: SIMD3<Double> { SIMD3(Double(x), Double(y), Double(z)) }
        /// It is somewhere.
        var isThere: Bool { (x + y + z).isFinite }
    }
    var corners: [Corner] = []
    /// Where the triangles go that are made now.
    var layer = Layer.solid
    /// What a landmark stands for, or may.
    private var modelled: Set<UInt32> = []
    /// The decks that others have beside them (`runs`), by piece.
    var others: [Int: Beside] = [:]
    /// What is drawn over the land so far, of these bodies and pieces.
    var covers: [Cover] = []
    /// The slip roads that run out beside a carriageway of this square (`BridgeJoints.Lane`): much further than the survey's line goes, so they are looked for once for all.
    var laned: [(piece: Int, deck: Beside)] = []
    /// The ends drawn here that leave the survey's line, and so many metres before them (for the test that no joint leaves a hole).
    private(set) var hooks: [(piece: Int, end: Int, from: Double)] = []
    private var made = [[UInt32]](repeating: [], count: Layer.allCases.count)
    /// What was made up to here is one of the `runs`.
    private mutating func close() {
        var at = indices.count
        runs.append(made.map { l in defer { at += l.count }; return at ..< at + l.count })
        for l in made.indices { indices += made[l]; made[l].removeAll(keepingCapacity: true) }
    }

    /// - Parameters:
    ///   - isLong: the long ones, or the others
    ///   - swaps: what something else may stand for, the first eight digits of the ids: these are there both ways (`Swap`)
    ///   - without: what it stands for from the beginning
    ///   - ends: where the decks of the models that do so end, by `LandmarkIndex.End.key`
    ///   - isWhole: false: only its first layer, which is all there is to see from afar, and in that all is as plain as it looks there
    ///   - arcs: how many straight pieces an arch is made of (a film comes nearer than the map)
    ///   - tunnels: whose mouths end a way
    ///   - rough: metres the land may be off
    ///   - mouths: the openings of covered bridges in this square; those of a house in `swaps` come and go with it
    init(
        _ index: BridgeIndex,
        _ key: TileKey,
        isLong: Bool,
        swaps: Set<UInt32> = [],
        without: Set<UInt32> = [],
        ends: [UInt64: LandmarkIndex.End] = [:],
        isWhole: Bool = true,
        arcs: Int? = nil,
        tunnels: TunnelIndex? = nil,
        rough: Land? = nil,
        mouths: [BridgeMouths.Mouth] = [],
        land: @escaping Land
    ) {
        let n = Double(1 << Int(key.level)), y = (Double(key.y) + 0.5) / n
        frame = LocalFrame(CLLocationCoordinate2D(
            latitude: atan(sinh(.pi * (1 - 2 * y))) * 180 / .pi,
            longitude: (Double(key.x) + 0.5) / n * 360 - 180
        ))
        (self.index, self.land, self.isWhole, self.arcs, self.tunnels, self.rough) = (
            index,
            land,
            isWhole,
            arcs,
            tunnels,
            rough
        )
        guard let cell = index.cells[key] else { return }
        let file = index.file
        modelled = swaps.union(without)
        let bare = self
        // (a body and what lies on it are in one square; rails in a road lie on that, also where both go over into the land)
        let pieces = cell.pieces.map(Int.init),
            order = pieces.filter { file.pieces[$0].way != .tram } + pieces.filter { file.pieces[$0].way == .tram }
        var on: [Int: [Int]] = [:]
        for i in order { if let b = file.pieces[i].body { on[b, default: []].append(i) } }
        // (asked for by all of their neighbours, too: once is enough)
        let joints = BridgeJoints(index: index, frame: frame) { i in
            let p = file.pieces[i], m = Self.margins(p)
            let given = Line(
                p.points.map { bare.point(file.points[$0]) },
                [SIMD2(Double(p.width) / 2 + m.x, Double(p.width) / 2 + m.y)]
            ), rest = bare.settled(
                given,
                p.goesOn,
                stays: file.stays(i),
                chains: (0 ..< 2).map { index.chains[i * 2 + $0] }
            )
            return BridgeJoints.Deck(
                line: rest.line,
                half: Double(p.width) / 2 + (m.x + m.y) / 2,
                sink: bare.sink(i, p),
                rest: rest,
                rims: m
            )
        }
        let plan = Plan(joints: joints, on: on, isLong: isLong)
        if isWhole { findLanes(pieces, joints) }
        func has(_ ids: Set<UInt32>, _ i: Int) -> Bool {
            !ids.isEmpty && ids.contains(file.pieces[i].id)
        }
        // Each that may be swapped is on its own, with the body it lies on and what else does.
        var groups: [(body: Int?, pieces: [Int])] = [], isIn: Set<Int> = [], bodies: Set<Int> = []
        for i in order where has(swaps, i) && !has(without, i) && !isIn.contains(i) {
            let b = file.pieces[i].body, all = b.flatMap { on[$0] } ?? [i]
            if let b { guard !all.contains(where: { has(without, $0) }) else { continue }; bodies.insert(b) }
            groups.append((b, all))
            isIn.formUnion(all)
        }
        add(
            cell.bodies.map(Int.init).filter { !bodies.contains($0) },
            order.filter { !isIn.contains($0) },
            plan,
            without: without
        )
        if isWhole, !modelled.isEmpty {
            covers = []
            for i in order where modelled.contains(file.pieces[i].id) { onTheLand(i, plan, ends) }
        }
        let mouths = isWhole ? mouths
            .filter { $0.floor > cell.low - Self.off && $0.floor < cell.high + Self.off && !without.contains($0.house)
            } : []
        self.mouths(mouths.filter { !swaps.contains($0.house) })
        close()
        for g in groups {
            let first = runs.count, body = g.body.map { [$0] } ?? []
            for gone in [[], swaps] { add(body, g.pieces, plan, without: gone); close() }
            // (it may all be in the other mesh, of the long ones or of the others)
            if runs[first...].contains(where: { $0.contains { !$0.isEmpty } }) { self.swaps.append(Swap(
                ids: swaps.intersection(g.pieces.map { file.pieces[$0].id }),
                plain: first,
                gone: first + 1
            )) }
        }
        for house in Set(mouths.map(\.house)).intersection(swaps).sorted() {
            self.swaps.append(Swap(ids: [house], plain: runs.count, gone: runs.count + 1))
            self.mouths(mouths.filter { $0.house == house })
            for _ in 0 ..< 2 { close() }
        }
        pack()
    }

    private mutating func findLanes(_ pieces: [Int], _ joints: BridgeJoints) {
        var (low, high) = (SIMD2(repeating: Double.infinity), SIMD2(repeating: -Double.infinity))
        for i in pieces
            where BridgeJoints
            .has(index.file.pieces[i].way) && (index.file.pieces[i].goesOn.first || index.file.pieces[i].goesOn.last)
        {
            for k in index.file.pieces[i].points { let p = point(index.file.points[k]), q = SIMD2(p.x, p.y); (
                low,
                high
            ) = (simd_min(low, q), simd_max(high, q)) }
        }
        guard low.x <= high.x else { return }
        // (a lane's own box is known: only its parapet is asked about from beside it)
        let far = SIMD2(repeating: 10.0)
        for i in index.lanes(from: frame.place(low - far), to: frame.place(high + far))
            where (0 ..< 2).contains(where: { joints.lane(
                i,
                $0
            ) != nil })
        {
            let r = joints.led(i), p = index.file.pieces[i]
            // (up to its nose nobody falls between the two where they are that near; beyond it only its outer edge matters)
            var line = r.line
            for (e, lane) in r.lanes.enumerated() {
                guard let lane else { continue }
                var last = line
                if last.cut(last.length - lane.tip, atEnd: e == 0), line.cut(lane.tip, atEnd: e == 1) { laned.append((
                    i,
                    Beside(last, room: 0)
                )) }
            }
            var b = Beside(line, room: BridgeJoints.narrow)
            for (e, isOn) in [p.goesOn.first, p.goesOn.last].enumerated() where isOn && r.lanes[e] == nil { b.open(e) }
            laned.append((i, b))
        }
    }

    /// What is the same for all bridges of the square.
    private struct Plan { var joints: BridgeJoints, on: [Int: [Int]], isLong: Bool }
    /// Whether what is only seen near by is made, too: parapets, how a road goes over into the land, the shade under a deck.
    let isWhole: Bool

    /// These bodies and pieces, but for those something else stands for: with a piece its whole body goes, and what else lies on that is a deck of its own.
    private mutating func add(_ bodies: [Int], _ pieces: [Int], _ plan: Plan, without: Set<UInt32>) {
        let file = index.file, joints = plan.joints
        var lengths: [Int: Double] = [:], gone: Set<Int> = []
        covers = []
        for i in bodies {
            let b = file.bodies[i], all = plan.on[i] ?? []
            guard without.isEmpty || !all.contains(where: { without.contains(file.pieces[$0].id) })
            else { gone.insert(i); continue }
            let given = Line(
                b.points.map { point(file.spines[$0]) },
                b.points.map { SIMD2(Double(file.sides[$0].x), Double(file.sides[$0].y)) / 100 }
            )
            lengths[i] = given.length
            guard (given.length >= Self.long) == plan.isLong else { continue }
            let kind = Kind(all.map { file.pieces[$0].way }, wide: given.widest)
            var rest = settled(given, b.goesOn, stays: b.isFunicular)
            if isWhole { rest.walls = walls(rest.line, all) }
            let after: [[Int]] = !isWhole ? [[], []] : (0 ..< 2).map { e -> [Int] in
                let a = given.at(e == 0 ? 0 : given.length)
                return joints.followers(of: all, at: SIMD2(a.p.x, a.p.y), out: e == 0 ? -a.d : a.d, on: plan.on)
            }
            whole(
                rest,
                b.structure,
                b.goesOn,
                kind,
                build: b.build,
                tone: Self.body,
                width: given.widest,
                margins: .zero,
                painted: 0,
                thick: min(1.4, 0.45 + given.length * 0.03),
                sink: Self.lower,
                after: after,
                fades: !all.contains { modelled.contains(file.pieces[$0].id) }
            ) { file.pieces[$0].body == i }
        }
        for i in pieces {
            let p = file.pieces[i], on = p.body.flatMap { gone.contains($0) ? nil : $0 }
            guard !without.contains(p.id),
                  ((on.map { lengths[$0] ?? 0 } ?? joints.deck(i).line.length) >= Self.long) == plan.isLong
            else { continue }
            var rest = joints.led(i)
            if p.way == .path || p.way == .stairs { rest.walls = walls(rest.line, []) }
            let m = Self.margins(p), painted = Self.painted(p), width = Double(p.width)
            for e in 0 ..< 2 { if let l = joints.lane(i, e) { hooks.append((i, e, l.from)) } }
            let thick = min(Self.thick(p.way), 0.25 + rest.line.length * 0.04), sink = self.sink(i, p)
            // (where two of them meet they overlap: never at one height, or they would flicker; rails in a road stay on top)
            let ends = [joints.end(i, 0), joints.end(i, 1)]
            if on == nil {
                whole(
                    rest,
                    p.structure,
                    p.goesOn,
                    Kind([p.way], wide: width),
                    build: p.build,
                    tone: p.way.rawValue,
                    width: width,
                    margins: m,
                    painted: painted,
                    thick: thick,
                    sink: sink,
                    ends: ends,
                    after: isWhole ? [joints.followers(i, 0), joints.followers(i, 1)] : [[], []],
                    fades: !modelled.contains(p.id),
                    over: isWhole ? joints.rims(m) : nil
                ) { $0 == i }
                for e in 0 ..< 2 where isWhole {
                    // (not where something else stands for that slab)
                    guard let next = joints.slab(after: i, e), !gone.contains(next.body),
                          !without.contains(file.pieces[next.piece].id) else { continue }
                    let b = file.bodies[next.body]
                    var top = settled(
                        Line(b.points.map { point(file.spines[$0]) }, b.points.map { SIMD2(
                            Double(file.sides[$0].x),
                            Double(file.sides[$0].y)
                        ) / 100 }),
                        b.goesOn,
                        stays: b.isFunicular
                    ).line
                    guard top.points.count > 1 else { continue }
                    for k in top.points.indices { top.points[k].z -= Self.lower }
                    pavements(ends[e], e, onto: top, next.way)
                }
            } else {
                // (on a body its edge goes down into that: they are not all of one height)
                let d = deck(
                    rest,
                    p.goesOn,
                    tone: p.way.rawValue,
                    width: width,
                    margins: m,
                    painted: painted,
                    under: nil,
                    thick: p.way == .tram ? thick : 1.2,
                    sink: sink,
                    ends: ends
                )
                for e in 0 ..< 2 where !modelled.contains(p.id) { apron(
                    d,
                    e,
                    tone: p.way.rawValue,
                    width: width,
                    margins: m,
                    painted: painted,
                    fades: rest.lands[e]
                ) }
            }
        }
    }

    /// How the road of a bridge that a landmark stands for, or may, goes over into the land: from the end of the survey's line, on which the model's deck lies too, and as wide as that is. Where another piece goes on there is none:
    /// but often that is one of two metres, up to where the survey cuts the road, and the land is right behind it.
    private mutating func onTheLand(_ i: Int, _ plan: Plan, _ ends: [UInt64: LandmarkIndex.End]) {
        let p = index.file.pieces[i], rest = plan.joints.deck(i).rest, m = Self.margins(p), painted = Self.painted(p),
            width = Double(p.width)
        guard (rest.line.length >= Self.long) == plan.isLong else { return }
        for e in 0 ..< 2 {
            if let model = ends[LandmarkIndex.End.key(p.id, e)], rest.lands[e] || isNear(rest.line, e) {
                apron(
                    Line(p.points.map { point(index.file.points[$0]) }, [.zero]),
                    e,
                    model,
                    p.way,
                    painted: painted,
                    under: road(over: p, e, model, ends)
                )
                continue
            }
            guard rest.lands[e] else { continue }
            var d = Drawn(line: rest.line)
            fit(&d.line, rest, painted: painted, width: width)
            // (a model's deck ends in its own way: nothing lies on that)
            apron(d, e, tone: p.way.rawValue, width: width, margins: m, painted: painted, over: 0)
        }
    }
    /// The land is as high as the deck behind an end where another piece goes on, or a tunnel begins there.
    private func isNear(_ line: Line, _ e: Int) -> Bool {
        let at = line.at(e == 0 ? 0 : line.length),
            up = [3.0, 6]
            .map { s in ground(SIMD2(at.p.x, at.p.y) + at.d * (e == 0 ? -s : s)).map { $0 - at.p.z } ?? -.infinity }
        return up.allSatisfy { abs($0) < 0.7 } || up.allSatisfy { $0 > 1.5 }
    }

    /// What one bridge is made of, from its deck to the land: a body, or a piece on its own.
    private mutating func whole(
        _ rest: Rest,
        _ structure: BridgeFile.Structure,
        _ goesOn: BridgeFile.Ends,
        _ kind: Kind,
        build: Int?,
        tone: UInt8,
        width: Double,
        margins: SIMD2<Double>,
        painted: Double,
        thick: Double,
        sink: Double,
        ends: [BridgeJoints.End?] = [nil, nil],
        after: [[Int]] = [[], []],
        fades: Bool = true,
        over: BridgeJoints.Rims? = nil,
        own: (Int) -> Bool
    ) {
        if structure == .ramp { return ramp(
            rest,
            goesOn,
            tone: tone,
            width: width,
            margins: margins,
            painted: painted,
            sink: sink,
            ends: ends
        ) }
        let stand = plan(rest, structure, build, kind, thick: thick, own: own)
        let d = deck(
            rest,
            goesOn,
            tone: tone,
            width: width,
            margins: margins,
            painted: painted,
            under: stand,
            thick: thick,
            sink: sink,
            ends: ends
        )
        for e in 0 ..< 2
            where fades &&
            (rest.lands[e] && (tone < Self.body || !kind.isRail) || tone == BridgeFile.Way.tram.rawValue)
        { apron(
            d,
            e,
            tone: tone,
            width: width,
            margins: margins,
            painted: painted,
            fades: rest.lands[e]
        ) }
        guard structure != .dam else { return walls(rest.line, thick: thick + sink) }
        for e in 0 ..< 2 where rest.lands[e] {
            var line = d.line
            // (a short one may be all mouth but for its last metres: it is held as if that were still its deck)
            if d.mouths[1 - e], line.length < rest.line.length / 2 {
                let half = width / 2 + (margins.x + margins.y) / 2, own = rest.line,
                    more = own.points.indices
                    .filter { (e == 0 ? own.along[$0] : own.length - own.along[$0]) > line.length + 0.05 }
                let points = more.map { own.points[$0] - SIMD3(0, 0, sink) },
                    sides = more.map { _ in SIMD2(half, half) }
                line = e == 0 ? Line(line.points + points, line.sides + sides) : Line(
                    points + line.points,
                    sides + line.sides
                )
            }
            abutment(line, e, stand, level: rest.walls[e], isBlock: structure != .arch)
        }
        for e in 0 ..< 2 where rest.hangs[e] { cone(rest.line, e, thick: thick) }
        fences(d, rest, kind, structure, after: after, isSlab: tone == Self.body, over: over, own: own)
        hold(stand, rest.line, kind, sink: sink, own: own)
        contact(rest.line, stand)
    }

    /// What kind of bridge it is, for all that is only known of its kind.
    struct Kind {
        /// Only trains go there; or only people on foot.
        var isRail: Bool, isPath: Bool
        /// Its parapet is a wall; else a slim railing.
        var isWalled: Bool
        init(_ ways: [BridgeFile.Way], wide: Double) {
            isRail = !ways.isEmpty && ways.allSatisfy { $0 == .rail || $0 == .narrow }
            isPath = !ways.isEmpty && ways.allSatisfy { $0 == .path || $0 == .stairs }
            isWalled = ways.contains { $0 == .motorway || $0 == .road } || !isRail && !isPath && wide > 6
        }
    }

    /// Metres it is drawn below the survey's height, so that no two lie at one height where they overlap. (A model's deck is at that height.)
    private func sink(_ i: Int,
                      _ p: BridgeFile.Piece) -> Double
    {
        p.way == .tram || modelled.contains(p.id) ? 0 : Double(i % 3) * 0.05
    }
    /// Metres a deck is drawn wider on each side than it was measured.
    static func margin(_ w: BridgeFile.Way) -> Double {
        switch w {
        case .rail: 0.8; case .narrow: 0.6; case .motorway: 0.5; case .road: 0.45; case .lane: 0.35; case .path: 0.15; case .stairs: 0.1; case .tram: 0.3
        }
    }
    /// The same for this one, to its left and to its right. (On a body only what is painted: that one has the concrete, and beside another track or lane a rim of its own would lie on that.)
    static func margins(_ p: BridgeFile.Piece) -> SIMD2<Double> {
        let m = SIMD2<Double>(p.margins)
        return p.body == nil || p.way == .tram ? m : simd_min(m, SIMD2(repeating: 0.25))
    }
    private static func thick(_ w: BridgeFile.Way) -> Double {
        switch w { case .rail: 1.2; case .narrow: 1; case .motorway: 1.4; case .road: 1; case .lane: 0.7; case .path,
             .stairs: 0.4; case .tram: 0.3 }
    }
    /// Metres the ground's picture has it wide where it goes on on the land. (What the file does not know yet is as `GroundStyle` has it at level 18.)
    static func painted(_ p: BridgeFile.Piece) -> Double {
        if p.painted > 0 { return Double(p.painted) }
        switch p.way {
        case .motorway: return 7.3
        case .road: return Double(min(max(p.width, 5.3), 7))
        case .lane: return 5.3
        default: return 0
        }
    }

    /// Metres round the square's middle, and above the sea.
    func point(_ p: BridgeFile.Point) -> SIMD3<Double> {
        let m = frame.metres(BridgeFile.place(p)); return SIMD3(
            m.x,
            m.y,
            Double(p.z) / 100
        )
    }
    func ground(_ p: SIMD2<Double>) -> Double? {
        land(frame.x + p.x * frame.metre, frame.y - p.y * frame.metre)
    }
    /// Metres the land may be off there.
    func off(_ p: SIMD2<Double>) -> Double {
        rough?(frame.x + p.x * frame.metre, frame.y - p.y * frame.metre) ?? 0
    }
    /// Metres above the land.
    func clear(_ p: SIMD3<Double>) -> Double {
        ground(SIMD2(p.x, p.y)).map { p.z - $0 } ?? 3
    }

    mutating func quad(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
        let l = layer.rawValue
        // (one of its sides may be a corner)
        if a != c { triangle(a, b, c, l) }
        if b != d { triangle(c, b, d, l) }
    }
    private mutating func triangle(_ a: Int, _ b: Int, _ c: Int, _ l: Int) {
        made[l].append(UInt32(truncatingIfNeeded: a))
        made[l].append(UInt32(truncatingIfNeeded: b))
        made[l].append(UInt32(truncatingIfNeeded: c))
    }
    /// A face of four corners that all look the same way, the first two at one side, the others across from them.
    mutating func face(
        _ a: SIMD3<Double>,
        _ b: SIMD3<Double>,
        _ c: SIMD3<Double>,
        _ d: SIMD3<Double>,
        _ n: SIMD3<Double>,
        tone: UInt8 = body,
        high: (Double, Double, Double, Double)
    ) {
        let k = corners.count
        corners.append(Corner(p: a, n: n, tone: tone, high: high.0))
        corners.append(Corner(p: b, n: n, tone: tone, high: high.1))
        corners.append(Corner(p: c, n: n, tone: tone, high: high.2))
        corners.append(Corner(p: d, n: n, tone: tone, high: high.3))
        quad(k, k + 1, k + 2, k + 3)
    }

    // MARK: A line

    /// The middle line, and how far what lies on it reaches to the left and to the right.
    struct Line {
        var points: [SIMD3<Double>], sides: [SIMD2<Double>], along: [Double] = [0]
        var length: Double { along.last! }
        /// Metres across, where it is widest.
        var widest: Double { sides.reduce(0) { max($0, $1.x + $1.y) } }

        init(_ p: [SIMD3<Double>], _ s: [SIMD2<Double>]) {
            (points, sides) = ([p[0]], [s[0]])
            for i in p.indices.dropFirst() {
                let l = simd_distance(SIMD2(p[i].x, p[i].y), SIMD2(points.last!.x, points.last!.y))
                // (twice the same point has no direction)
                guard l > 0.05 else { continue }
                points.append(p[i])
                sides.append(s.count == 1 ? s[0] : s[i])
                along.append(along.last! + l)
            }
        }

        /// The place so many metres along it, its direction (of one metre) and its sides.
        func at(_ s: Double) -> (p: SIMD3<Double>, d: SIMD2<Double>, sides: SIMD2<Double>) {
            guard points.count > 1 else { return (points[0], SIMD2(1, 0), sides[0]) }
            var low = 0, up = points.count - 1
            while up - low > 1 { let m = (low + up) / 2; if along[m] <= s { low = m } else { up = m } }
            let l = along[up] - along[low], t = l > 1e-6 ? min(1, max(0, (s - along[low]) / l)) : 0,
                d = points[up] - points[low]
            return (points[low] + d * t, Self.way(SIMD2(d.x, d.y)), sides[low] + (sides[up] - sides[low]) * t)
        }
        /// A direction, of one metre; between two points at one place there is none: to the east.
        static func way(_ v: SIMD2<Double>) -> SIMD2<Double> {
            let l = simd_length(v); return l > 1e-6 ? v / l : SIMD2(
                1,
                0
            )
        }

        /// The line without its first or last so many metres.
        /// - Returns: false when it is not that long
        mutating func cut(_ s: Double, atEnd: Bool) -> Bool {
            guard s > 0.01 else { return true }
            guard s < length - 0.5 else { return false }
            let to = atEnd ? length - s : s, new = at(to),
                keep = points.indices.filter { atEnd ? along[$0] < to - 0.05 : along[$0] > to + 0.05 }
            points = atEnd ? keep.map { points[$0] } + [new.p] : [new.p] + keep.map { points[$0] }
            sides = atEnd ? keep.map { sides[$0] } + [new.sides] : [new.sides] + keep.map { sides[$0] }
            measure()
            return true
        }
        /// Its first or last point is there now. (One next to it at the same place goes: between the two there is no direction.)
        mutating func move(_ p: SIMD3<Double>, atEnd: Bool) {
            points[atEnd ? points.count - 1 : 0] = p
            while points.count > 2, case let k = atEnd ? points.count - 2 : 1, simd_distance(
                SIMD2(points[k].x, points[k].y),
                SIMD2(p.x, p.y)
            ) < 0.05 { points.remove(at: k); sides.remove(at: k) }
            measure()
        }
        private mutating func measure() {
            along = [0]
            for i in points.indices.dropFirst() { along.append(along.last! + simd_distance(
                SIMD2(points[i].x, points[i].y),
                SIMD2(points[i - 1].x, points[i - 1].y)
            )) }
        }
        /// As wide as this at its first or last point, and as before a little further on.
        mutating func widen(_ to: SIMD2<Double>, over: Double, atEnd: Bool) {
            guard simd_length(to - sides[atEnd ? sides.count - 1 : 0]) > 0.05 else { return }
            let from = min(over, length / 2), was = sides
            add([atEnd ? length - from : from])
            for i in sides
                .indices
            {
                let s = atEnd ? length - along[i] : along[i]; if s <
                    from { sides[i] += (to - (atEnd ? was.last! : was[0])) * (1 - s / from) }
            }
        }

        /// The same line without the points it does not need: neither it nor its edges are anywhere further from where they were than so many metres to a side, and up or down. (Metres along it stay what they were.)
        mutating func thin(flat: Double, high: Double) {
            let n = points.count
            guard n > 2 else { return }
            var keep = [Bool](repeating: false, count: n), parts = [(0, n - 1)]
            (keep[0], keep[n - 1]) = (true, true)
            while let (a, b) = parts.popLast() {
                guard b - a > 1 else { continue }
                let p = points[a], d = points[b] - p, s = sides[a], w = sides[b] - s, long = along[b] - along[a]
                var worst = 1.0, at = 0
                for k in a + 1 ..< b {
                    let t = (along[k] - along[a]) / long, v = points[k] - p - d * t, u = simd_abs(sides[k] - s - w * t),
                        off = max(
                            simd_length(SIMD2(v.x, v.y)) / flat,
                            abs(v.z) / high,
                            max(u.x, u.y) / flat
                        )
                    if off > worst { (worst, at) = (off, k) }
                }
                if at > 0 { keep[at] = true; parts.append((a, at)); parts.append((at, b)) }
            }
            guard keep.contains(false) else { return }
            let left = points.indices.filter { keep[$0] }
            (points, sides, along) = (left.map { points[$0] }, left.map { sides[$0] }, left.map { along[$0] })
        }
        /// The same line with points at these distances, too.
        mutating func add(_ at: [Double]) {
            let new = at.filter { $0 > 0.05 && $0 < length - 0.05 }.sorted()
            guard !new.isEmpty else { return }
            let (p, s, l) = (points, sides, along)
            (points, sides, along) = ([p[0]], [s[0]], [0])
            var k = 0
            for i in p.indices.dropFirst() {
                while k < new.count, new[k] < l[i] {
                    let x = new[k]
                    k += 1
                    // (never two at one place)
                    guard l[i] - x > 0.05, x - along.last! > 0.05 else { continue }
                    let t = (x - l[i - 1]) / (l[i] - l[i - 1])
                    points.append(p[i - 1] + (p[i] - p[i - 1]) * t)
                    sides.append(s[i - 1] + (s[i] - s[i - 1]) * t)
                    along.append(x)
                }
                points.append(p[i])
                sides.append(s[i])
                along.append(l[i])
            }
        }
    }

    // MARK: For the graphics chip

    private mutating func pack() {
        made = []
        // (a file may have what no bridge has, as an arch between two feet at one place: nothing is drawn of what is nowhere)
        if corners.contains(where: { !$0.isThere }) {
            let any = corners.firstIndex { $0.isThere }
            for t in stride(from: 0, to: indices.count, by: 3)
                where (0 ..< 3)
                .contains(where: { !corners[Int(indices[t + $0])].isThere })
            {
                for k in 0 ..< 3 { indices[t + k] = UInt32(any ?? 0) }
            }
            if let any { for i in corners.indices where !corners[i].isThere { corners[i] = corners[any] } } else { (
                indices,
                runs,
                swaps
            ) = ([], [], []) }
        }
        guard !indices.isEmpty else { return }
        for c in corners { low = simd_min(low, c.p); high = simd_max(high, c.p) }
        base = ((low.z + high.z) / 2).rounded()
        let far = max(
            simd_reduce_max(simd_max(simd_abs(SIMD2(low.x, low.y)), simd_abs(SIMD2(high.x, high.y)))),
            (high.z - low.z) / 2 + 1
        )
        step = max(0.02, far / 32_000)
        let per = 1 / step, base = base
        func small(_ v: Double) -> Int16 {
            Int16(max(-32_767, min(32_767, v.rounded())))
        }
        vertices = corners.map { c in
            let p = c.p
            return Vertex(
                x: small(p.x * per),
                y: small(p.y * per),
                z: small((p.z - base) * per),
                beside: small(Double(c.beside) * 100),
                nx: c.nx,
                ny: c.ny,
                nz: c.nz,
                tone: c.tone,
                edge: UInt16(min(65_535, max(0, (c.edge * 100).rounded()))),
                high: small(Double(c.high) * (c.tone >= Self.laid ? 100 : 10))
            )
        }
        (corners, others, laned, covers) = ([], [:], [], [])
    }
}

/// The land under a square's bridges: the tiles that are there, the finest first.
nonisolated struct BridgeLand: Sendable {
    private var tiles: [TileKey: LandSheet] = [:], first = 0, last = 0
    /// Those that have a finer one over a part of them.
    private var under: Set<TileKey> = []
    init(_ sheets: [LandSheet]) {
        for s in sheets { tiles[s.key] = s }
        (first, last) = (sheets.map { Int($0.key.level) }.min() ?? 0, sheets.map { Int($0.key.level) }.max() ?? -1)
        for s in sheets {
            var k = s.key; while k.level > first { k = LandGrid.parent(k); if !under.insert(k).inserted { break } }
        }
    }
    var isEmpty: Bool { tiles.isEmpty }
    /// Metres above the sea, and how far off that may be.
    func spot(_ p: CLLocationCoordinate2D) -> (sea: Double, off: Double)? {
        guard last >= first else { return nil }
        var k = LandGrid.key(last, p)
        while k.level >= first {
            if let s = tiles[k] { return s.spot(mercator: LocalFrame.x(p.longitude), LocalFrame.y(p.latitude)).map { (
                Double($0.height),
                LandGrid.nominal(Int(k.level)) * LandTree.share
            ) } }
            k = LandGrid.parent(k)
        }
        return nil
    }
    /// Metres above the sea, at a place of Mercator's square.
    func height(_ x: Double, _ y: Double) -> Double? {
        sheet(x, y)?.spot(mercator: x, y).map { Double($0.height) }
    }
    private func sheet(_ x: Double, _ y: Double) -> LandSheet? {
        guard last >= first else { return nil }
        var k = LandGrid.key(
            last,
            CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - 2 * y))) * 180 / .pi, longitude: x * 360 - 180)
        )
        while k.level >= first {
            if let s = tiles[k] { return s }
            k = LandGrid.parent(k)
        }
        return nil
    }
    /// The same for one thread that asks for one place after the other near by, as a mesh does ten thousand times: most lie on the tile the last one was on, and that one is found without a search.
    func reader() -> BridgeMesh.Land {
        var held: LandSheet?
        return { x, y in
            if let s = held, x > s.rect.west, x < s.rect.east, y > s.rect.north, y < s.rect.south { return s.spot(
                mercator: x,
                y
            ).map { Double($0.height) } }
            let s = sheet(x, y)
            // (one with finer ones over it does not say which of them is there)
            held = s.flatMap { under.contains($0.key) ? nil : $0 }
            return s?.spot(mercator: x, y).map { Double($0.height) }
        }
    }
}
