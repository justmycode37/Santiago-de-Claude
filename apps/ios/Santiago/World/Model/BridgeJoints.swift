import CoreLocation
import Foundation
import simd

/// How the decks of roads meet, so that they read as one surface: each end at which another deck goes on either goes on in that one's end, and both have the same edge there, or it comes to the side of a
/// deck that goes through, and opens into it like the mouth of a road: cut at that one's edge, with its sides led round into it.
nonisolated struct BridgeJoints {
    /// A deck of the drawn square: its middle line, how far its slab reaches to each side, and metres its top is drawn below the survey's height.
    /// `rest`: the same line as it comes to the land, for the mesh.
    struct Deck {
        var line: BridgeMesh.Line, half: Double, sink: Double, rest: BridgeMesh.Rest
        /// Metres from what runs on it to its edges, to its left and its right: those are part of `half`.
        var rims = SIMD2<Double>.zero
        /// Where it is cut at its two ends, and which way that is out of it: as far as that it goes on in the one that follows. (Of `drawn` only.)
        var cuts: [(at: SIMD2<Double>, out: SIMD2<Double>)?] = [nil, nil]
        /// Metres from its middle to the edge of what runs on it.
        var road: Double { half - (rims.x + rims.y) / 2 }
    }
    enum End {
        /// The place it ends at, the direction across which it is cut (out of the deck), and metres to its left and right edge there, as its line runs, and of those the `rims` beside its road, over so many metres.
        /// Along the cut they are `bent` times as long, for that may lie aslant: the same for all that meet there, or one would see between them.
        case on(
            SIMD3<Double>,
            out: SIMD2<Double>,
            sides: SIMD2<Double>,
            rims: SIMD2<Double>,
            bent: Double,
            over: Double
        )
        case mouth(Mouth)
    }
    /// The last part of a deck: its two edges, from where the deck is still as wide as ever to the other one's edge, and a strip over that one's own edge, from a little before it to a little further in.
    struct Mouth {
        /// Metres from the end at which it begins.
        var from: Double
        /// … and at which it lies in the other one.
        var cut: Double
        var left: [SIMD3<Double>], right: [SIMD3<Double>], edge: [SIMD3<Double>], lip: [SIMD3<Double>]
        /// Where the other one's edge bends away between the two corners, as from a road that forks: its own last edge, straight from one to the other. What lies between the two is its own, too.
        var gap: [SIMD3<Double>]?
        /// It goes over a pavement or a shoulder up to the road beside that.
        var isOver = false
        /// The sides of the road itself, where it has wide pavements of its own: led round into the other one's as if it had none, `BridgeJoints.kerb` beside it. What is painted along them would else be drawn across faces that get wider, in teeth.
        var road: (left: [SIMD3<Double>], right: [SIMD3<Double>])?
    }

    /// Metres from the middle of the edge to the end of the round, where they meet at a right angle.
    static let round = 4.0
    /// As far as this beyond its end a deck still reaches one it is to join.
    static let reach = 4.0
    /// Metres two of them may lie on each other where they go on: those no map has reach 3 m onto the next.
    static let onto = 6.5
    /// Metres it goes in over the other one: past the line that is painted along that one's edge.
    static let lip = 1.3
    /// Metres the decks that end at one place lie below the survey's height there.
    static let sink = 0.05
    /// Metres it lies above the other one there: at one height they would flicker. (More than the largest `BridgeMesh.step`, 5.7 cm, or it might be rounded to nothing.)
    static let above = 0.06
    /// Metres before its end at which a deck opens into another one, at the most: one that runs along inside it for longer lies beside it, or on it.
    static let far = 40.0
    /// Metres of height two decks may differ where the one opens into the other: what drives there keeps to the survey's height.
    static let step = 0.5

    /// The decks asked for and their two ends: each is asked for by all of its neighbours, a dozen times. (Used by the one thread that makes the mesh.)
    final class Known {
        var decks: [Int: (deck: Deck, ends: [(at: SIMD2<Double>, d: SIMD2<Double>)])] = [:]
        /// … and what goes on at an end, by its piece, its end and how sharp a bend is asked for.
        var partners: [Int: (piece: Int, end: Int)?] = [:]
        /// … and how it opens into another one.
        var mouths: [Int: Mouth?] = [:]
        var free: [Int: Mouth?] = [:]
        /// … and how it runs out beside one (`BridgeLanes`).
        var lanes: [Int: Lane?] = [:]
    }
    let index: BridgeIndex, known = Known()
    private let make: (Int) -> Deck, frame: LocalFrame
    var file: BridgeFile { index.file }

    /// Whether it looks for the slip roads that run out beside a carriageway; else it takes those the index has.
    let isFinding: Bool

    /// - Parameter frame: what the decks' metres are round of
    init(index: BridgeIndex, frame: LocalFrame, isFinding: Bool = false, deck: @escaping (Int) -> Deck) {
        (
            self.index,
            self.frame,
            self.isFinding,
            make
        ) = (index, frame, isFinding, deck)
    }
    func place(on p: SIMD2<Double>) -> CLLocationCoordinate2D {
        frame.place(p)
    }

    private func look(_ i: Int) -> (deck: Deck, ends: [(at: SIMD2<Double>, d: SIMD2<Double>)]) {
        if let k = known.decks[i] { return k }
        let deck = make(i), l = deck.line
        let ends = [0, 1].map { e in
            let a = e == 0 ? l.points.first! : l.points.last!,
                b = l.at(e == 0 ? min(5, l.length) : max(0, l.length - 5)).p, d = SIMD2(
                    b.x - a.x,
                    b.y - a.y
                )
            return (at: SIMD2(a.x, a.y), d: simd_length(d) > 0.01 ? simd_normalize(d) : SIMD2(1, 0))
        }
        known.decks[i] = (deck, ends)
        return (deck, ends)
    }
    func deck(_ i: Int) -> Deck {
        look(i).deck
    }
    /// The same with its edges as they are drawn: where another one goes on both are as wide as each other, and get there within some metres.
    /// - Parameter most: metres of the rims beside its road that count
    func drawn(_ i: Int, rims most: Double = .infinity) -> Deck {
        var d = deck(i)
        let less = simd_max(d.rims - most, .zero)
        if less != .zero { d.line = BridgeMesh.Line(d.line.points, d.line.sides.map { $0 - less }) }
        for e in 0 ..< 2 {
            guard let n = partner(i, e) ?? partner(i, e, 0.35) else { continue }
            let c = cut(i, e, n)
            d.cuts[e] = (SIMD2(c.at.x, c.at.y), c.out)
            if partner(i, e) != nil { d.line.widen(
                Self.turned(c.sides - simd_max(c.rims - most, .zero), e),
                over: c.over,
                atEnd: e == 1
            ) }
        }
        return d
    }

    /// Metres within which two of unlike width come to the same one, at the least; and for each metre that an edge moves to its side.
    static let evens = 6.0, slant = 2.5

    static func has(_ w: BridgeFile.Way) -> Bool {
        w == .motorway || w == .road || w == .lane
    }
    func isOn(_ i: Int, _ e: Int) -> Bool {
        e == 0 ? file.pieces[i].goesOn.first : file.pieces[i].goesOn.last
    }
    private func tip(_ i: Int, _ e: Int) -> BridgeFile
        .Point
    {
        let r = file.pieces[i].points; return file.points[e == 0 ? r.lowerBound : r.upperBound - 1]
    }

    /// The other roads' decks within so many metres of a deck's end, at its height.
    func beside(_ i: Int, _ e: Int, _ room: Double) -> [Int] {
        let p = tip(i, e)
        var out: [Int] = []
        index
            .each(at: BridgeFile.place(p), room: room) { s in
                if s.piece != i, Self.has(file.pieces[s.piece].way),
                   abs(s.height - Double(p.z) / 100) < 1.2 { out.append(s.piece) }
            }
        return out
    }
    /// Which way a deck goes from its end, and that end's place.
    func inward(_ i: Int, _ e: Int) -> (at: SIMD2<Double>, d: SIMD2<Double>) {
        look(i).ends[e]
    }
    /// The end that goes on from this one most nearly straight.
    private func next(_ i: Int, _ e: Int, _ limit: Double) -> (piece: Int, end: Int)? {
        let me = inward(i, e)
        var best: (Int, Int)?, least = limit
        for j in beside(i, e, 1) { for f in 0 ..< 2 where isOn(j, f) {
            let it = inward(j, f)
            guard simd_distance(it.at, me.at) < 1 else { continue }
            let c = simd_dot(it.d, me.d)
            if c < least { (best, least) = ((j, f), c) }
        } }
        return best
    }
    /// The same, if that one has none that is straighter.
    func partner(_ i: Int, _ e: Int, _ limit: Double = -0.35) -> (piece: Int, end: Int)? {
        guard isOn(i, e) else { return nil }
        let key = i * 4 + e * 2 + (limit > 0 ? 1 : 0)
        if let k = known.partners[key] { return k }
        var out = next(i, e, limit)
        if let n = out, next(n.piece, n.end, limit).map({ $0 == (i, e) }) != true { out = nil }
        known.partners[key] = .some(out)
        return out
    }
    /// Whether it lies on a wider slab with others: where it got narrower one would see that, and it has another colour.
    private func isOnBody(_ i: Int) -> Bool {
        file.pieces[i].body != nil
    }
    /// The cut at the end of a deck: the place, the direction out of it, metres to its edges there, to the left and the right as it runs out, of those its rims, and metres before it from which on it comes to that.
    private struct Cut {
        var at: SIMD3<Double>, out: SIMD2<Double>, sides: SIMD2<Double>, rims: SIMD2<Double>, over = BridgeJoints.evens
    }
    /// Left and right as a deck runs out at this end, from those of its line; or the other way round.
    private static func turned(_ s: SIMD2<Double>, _ e: Int) -> SIMD2<Double> {
        e == 1 ? s : SIMD2(s.y, s.x)
    }
    /// Two that go on in each other have one road there, and beside it the same rims, each for itself: a wide pavement of the one is none of the other's road.
    private func cut(_ i: Int, _ e: Int, _ n: (piece: Int, end: Int)?) -> Cut {
        let mine = deck(i), me = inward(i, e), a = e == 0 ? mine.line.points.first! : mine.line.points.last!,
            down = SIMD3(
                0,
                0,
                Self.sink
            ), own = Self.turned(mine.rims, e)
        guard let n else { return Cut(at: a - down, out: -me.d, sides: own + mine.road, rims: own) }
        let other = deck(n.piece), b = n.end == 0 ? other.line.points.first! : other.line.points.last!
        var road = mine.road, rims = own
        switch (isOnBody(i), isOnBody(n.piece)) {
        // (that one runs out the other way: its left is on this one's right)
        case (false, false): (road, rims) = (
                (mine.road + other.road) / 2,
                (own + Self.turned(other.rims, 1 - n.end)) / 2
            )
        // (a road on a slab stays as it is: where it got narrower one would see that, and where it got wider it would hang over the slab's edge)
        case (true, false): break
        case (false, true): road = other.road; if let edges = slab(n.piece, n.end, from: i) { rims = simd_max(
                edges - road,
                .zero
            ) }
        case (true, true): road = max(mine.road, other.road)
        }
        let sides = rims + road, more = simd_abs(sides - own - mine.road)
        return Cut(
            at: (a + b) / 2 - down,
            out: simd_normalize(inward(n.piece, n.end).d - me.d),
            sides: sides,
            rims: rims,
            over: max(Self.evens, max(more.x, more.y) * Self.slant)
        )
    }
    /// Metres from the middle of a road to the edges of the slab it lies on, where that ends with it, to the left and the right as one comes onto it there. nil: that goes on, or has others beside this one,
    /// or others than `n` come to the joint, too: a rim as wide as the slab's would lie between them and this one's road.
    private func slab(_ i: Int, _ e: Int, from n: Int) -> SIMD2<Double>? {
        guard let b = file.pieces[i].body, file.bodies[b].points.count > 1,
              beside(i, e, 1).allSatisfy({ $0 == n }) else { return nil }
        let me = inward(i, e), r = file.bodies[b].points, right = SIMD2(me.d.y, -me.d.x)
        func spine(_ k: Int) -> SIMD2<Double> {
            frame.metres(BridgeFile.place(file.spines[k]))
        }
        for (k, after) in [(r.lowerBound, r.lowerBound + 1), (r.upperBound - 1, r.upperBound - 2)] {
            let p = spine(k), v = p - me.at, x = simd_dot(v, right)
            guard abs(simd_dot(v, me.d)) < 2,
                  simd_dot(BridgeMesh.Line.way(spine(after) - p), me.d) > 0.9 else { continue }
            let given = SIMD2(Double(file.sides[k].x), Double(file.sides[k].y)) / 100,
                s = k == r.lowerBound ? given : SIMD2(
                    given.y,
                    given.x
                ), sides = SIMD2(s.x - x, s.y + x)
            guard min(sides.x, sides.y) > 0 else { return nil }
            // (rails in it are part of it, and so is what it goes on in at its other end)
            let onward = partner(i, 1 - e)?.piece
            var isAlone = true
            index
                .each(at: place(on: me.at), room: max(sides.x, sides.y)) { q in
                    if q.piece != i, q.piece != onward, file.pieces[q.piece].body == b,
                       file.pieces[q.piece].way != .tram { isAlone = false }
                }
            return isAlone ? sides : nil
        }
        return nil
    }
    /// The slab on which the road of a deck that lies on none goes on from this end, what goes on there, and which way that runs.
    func slab(after i: Int, _ e: Int) -> (body: Int, piece: Int, way: SIMD2<Double>)? {
        guard !isOnBody(i), Self.has(file.pieces[i].way), isOn(i, e), let n = partner(i, e) ?? corner(i, e),
              let b = file.pieces[n.piece].body, file.bodies[b].points.count > 1 else { return nil }
        return (b, n.piece, inward(n.piece, n.end).d)
    }
    /// Where an end lies on the cut of a wider deck that goes on beside it: metres its middle is to the right there, seen in the direction in which that one runs out.
    private func aside(_ i: Int, _ e: Int, _ j: Int, _ f: Int) -> Double? {
        let me = inward(i, e), it = inward(j, f), h = deck(i).half, w = deck(j).half
        // (by decimetres, and of two alike the first one: so there is always one that is the widest)
        guard isOn(j, f), simd_dot(it.d, me.d) < -0.9,
              ((w * 10).rounded(), -j) > ((h * 10).rounded(), -i) else { return nil }
        let v = me.at - it.at, m = simd_dot(v, SIMD2(-it.d.y, it.d.x))
        // (metres it reaches onto the other one; less than none: short of it)
        let onto = simd_dot(v, it.d)
        guard onto > -Self.reach, onto < min(Self.onto, deck(i).line.length - 1), min(w, m + h) - max(-w, m - h) > min(
            1.5,
            h
        ) else { return nil }
        // (what is cut off lies on that one: its middle too, or there would be a hole)
        let n = partner(j, f), c = cut(j, f, n), back = max(onto, simd_dot(SIMD2(c.at.x, c.at.y) - me.at, c.out))
        guard back > 0.5 else { return m }
        let mine = deck(i).line, others = Self.parts([deck(j)] + (n.map { [deck($0.piece)] } ?? []), near: me.at, 15)
        let isWhole = stride(from: 0, to: back, by: 0.5)
            .allSatisfy { s in let p = mine.at(e == 0 ? s : mine.length - s).p; return Self.inside(
                SIMD2(p.x, p.y),
                others
            ).deep > 0 }
        return isWhole ? m : nil
    }
    /// The end of a wider deck in which this one goes on, though its middle is not that one's: a carriageway of a road, a lane that begins.
    private func wider(_ i: Int, _ e: Int) -> (piece: Int, end: Int)? {
        guard isOn(i, e) else { return nil }
        var best: (Int, Int)?, least = Double.infinity
        for j in beside(i, e, Self.near) {
            for f in 0 ..< 2 { if let m = aside(i, e, j, f), abs(m) - deck(j).half < least, isCutAcross(
                j,
                f
            ) { (best, least) = ((j, f), abs(m) - deck(j).half) } }
        }
        return best
    }
    /// Metres beside an edge the index knows of a deck.
    private static let near = BridgeIndex.beside.rails
    /// Whether an end is cut as `cut` says: not if it opens into another one, meets one at a corner, or has a part of a wider one's itself.
    private func isCutAcross(_ i: Int,
                             _ e: Int) -> Bool
    {
        partner(i, e) != nil || lane(i, e) == nil && opening(i, e) == nil && corner(
            i,
            e
        ) == nil && wider(i, e) == nil
    }

    /// How it opens into those that go through there.
    private func opening(_ i: Int, _ e: Int) -> Mouth? {
        let key = i * 2 + e
        if let k = known.mouths[key] { return k }
        var out = freely(i, e)
        // (where both ends open and there is no room for both rounds, they share what lies between the two cuts)
        let other = lane(i, 1 - e).map { (from: $0.from, cut: $0.from) } ?? freely(i, 1 - e).map { (
            from: $0.from,
            cut: $0.cut
        ) }
        if let a = out, let b = other, a.from + b.from > deck(i).line.length - 1 {
            let rest = deck(i).line.length - 1 - a.cut - max(0, b.cut)
            out = rest > 0 ? mouth(
                deck(i),
                e,
                through(i, e),
                beside: beside(i, e, Self.reach).map(deck),
                room: a.cut + rest / 2
            ) : nil
        }
        known.mouths[key] = .some(out)
        return out
    }
    /// The same, if its other end did not.
    private func freely(_ i: Int, _ e: Int) -> Mouth? {
        let key = i * 2 + e
        if let k = known.free[key] { return k }
        let decks = isOn(i, e) ? through(i, e) : [], out = decks.isEmpty ? nil : mouth(
            deck(i),
            e,
            decks,
            beside: beside(i, e, Self.reach).map(deck),
            room: min(Self.far, deck(i).line.length - 1)
        )
        known.free[key] = .some(out)
        return out
    }
    /// The decks that go through at an end, or near it.
    private func through(_ i: Int, _ e: Int) -> [Int] {
        let me = inward(i, e), body = file.pieces[i].body
        // None that comes to an end near it, and none it lies beside on one slab.
        func goesThrough(_ j: Int) -> Bool {
            j != i && (body == nil || file.pieces[j].body != body)
        }
        var through: [Int] = []
        for j in beside(i, e, Self.reach)
            where goesThrough(j) && !(0 ..< 2).contains(where: { f in isOn(j, f) && simd_distance(
                inward(j, f).at,
                me.at
            ) < 12 && partner(j, f) == nil }) { through.append(j) }
        for j in through { for f in 0 ..< 2 {
            guard let n = partner(j, f) else { continue }
            // (what goes through comes onto its slab right here: it ends on that, as any other there, and not beside it)
            if !goesThrough(n.piece), n.piece != i, simd_distance(inward(n.piece, n.end).at, me.at) < 1 { return [] }
            if goesThrough(n.piece), !through.contains(n.piece) { through.append(n.piece) }
        } }
        return through
    }

    /// The one it meets at a corner, if neither opens into another one there.
    private func corner(_ i: Int, _ e: Int) -> (piece: Int, end: Int)? {
        guard let n = partner(i, e, 0.35), lane(i, e) == nil, lane(n.piece, n.end) == nil, opening(i, e) == nil,
              opening(
                  n.piece,
                  n.end
              ) == nil else { return nil }
        return n
    }

    /// The decks that go on from an end almost straight, as wide there as this one: their parapets go on, too.
    func followers(_ i: Int, _ e: Int) -> [Int] {
        guard isOn(i, e) else { return [] }
        let way = file.pieces[i].way
        func isStraight(_ n: (piece: Int, end: Int)) -> Bool {
            simd_dot(inward(i, e).d, inward(n.piece, n.end).d) <
                -0.97
        }
        guard Self.has(way) else {
            // (a track or a path: those of its kind that begin where it ends; after a switch there are two)
            let p = tip(i, e), isRail = BridgeFile.Ways.rails.has(way)
            var out: [Int] = []
            index.each(at: BridgeFile.place(p), room: 1) { s in
                let other = file.pieces[s.piece].way
                guard s.piece != i, !Self.has(other), BridgeFile.Ways.rails.has(other) == isRail,
                      abs(s.height - Double(p.z) / 100) < 1.2 else { return }
                if (0 ..< 2).contains(where: { f in isOn(s.piece, f) && simd_distance(
                    inward(s.piece, f).at,
                    inward(i, e).at
                ) < 1 && isStraight((s.piece, f)) }) { out.append(s.piece) }
            }
            return out
        }
        guard lane(i, e) == nil else { return [] }
        if let n = partner(i, e) { return isStraight(n) ? [n.piece] : [] }
        guard opening(i, e) == nil, corner(i, e) == nil else { return [] }
        if let w = wider(i, e) { return isStraight(w) ? [w.piece] : [] }
        return beside(i, e, Self.near)
            .filter { j in (0 ..< 2).contains { f in aside(j, f, i, e) != nil && wider(j, f).map { $0 == (
                i,
                e
            ) } == true && isStraight((j, f)) } }
    }

    /// The same for a slab with these on it, at its end there, which looks that way: what goes on from those of them that end there, too, and what begins beside that on the next slab. (Not what runs along beside this one before it lies on that.)
    /// - Parameter on: the pieces on each slab
    func followers(of all: [Int], at end: SIMD2<Double>, out: SIMD2<Double>, on: [Int: [Int]]) -> [Int] {
        let body = all.first.flatMap { file.pieces[$0].body },
            next = all.flatMap { i in (0 ..< 2).flatMap { e -> [Int] in
                let me = inward(i, e)
                return isOn(i, e) && simd_dot(me.d, out) < -0.9 && simd_dot(me.at - end, out) > -1.5 ? followers(i, e)
                    .filter { file.pieces[$0].body != body } : []
            } }
        return next + Set(next.compactMap { file.pieces[$0].body }).flatMap { on[$0] ?? [] }
            .filter { j in !next.contains(j) && deck(j).line.points.allSatisfy { simd_dot(
                SIMD2($0.x, $0.y) - end,
                out
            ) > -2 } }
    }

    func end(_ i: Int, _ e: Int) -> End? {
        guard isOn(i, e), Self.has(file.pieces[i].way) else { return nil }
        let mine = deck(i), me = inward(i, e)
        func on(_ n: (piece: Int, end: Int)?) -> End {
            let c = cut(i, e, n); return .on(
                c.at,
                out: c.out,
                sides: Self.turned(c.sides, e),
                rims: Self.turned(c.rims, e),
                bent: Self.bent(c.out, -me.d),
                over: c.over
            )
        }
        if let n = partner(i, e) { return on(n) }
        // (that one is in its line already: `led`)
        if lane(i, e) != nil { return nil }
        if let m = opening(i, e) { return .mouth(m) }
        if let n = corner(i, e) { return on(n) }
        // One of several that share the width of a wider one: each has its part of that one's cut, up to the next one's.
        if let w = wider(i, e), let m = aside(i, e, w.piece, w.end) {
            let n = partner(w.piece, w.end), c = cut(w.piece, w.end, n), right = SIMD2(c.out.y, -c.out.x), x = simd_dot(
                me.at - SIMD2(c.at.x, c.at.y),
                right
            )
            var low = isOnBody(i) ? min(-c.sides.x, x - mine.half) : -c.sides.x, up = isOnBody(i) ? max(
                c.sides.y,
                x + mine.half
            ) : c.sides.y
            if n != nil { (low, up) = (
                max(low, min(x - mine.half, c.sides.y - 1)),
                min(up, max(x + mine.half, 1 - c.sides.x))
            ) } else {
                for k in beside(w.piece, w.end, Self.near) where k != i { for g in 0 ..< 2 {
                    guard let o = wider(k, g), o == w, let y = aside(k, g, w.piece, w.end), y != m else { continue }
                    let h = deck(k).half
                    if y < m { low = max(low, (y + h + m - mine.half) / 2) } else { up = min(
                        up,
                        (y - h + m + mine.half) / 2
                    ) }
                } }
            }
            guard up - low > 0.8 else { return on(nil) }
            // (it is cut across that one's direction: a little wider there than across its own; and its line may run the other way)
            let p = c.at + SIMD3(right.x, right.y, 0) * x, bent = Self.bent(c.out, me.d), l = (x - low) / bent,
                r = (up - x) / bent
            // (at that one's edge it has that one's rim, as far as there is room for one beside its road)
            var rims = e == 0 ? mine.rims : SIMD2(mine.rims.y, mine.rims.x)
            if low < 0.01 - c.sides.x { rims.x = min(c.rims.x, max(rims.x, l - mine.road)) }
            if up > c.sides.y - 0.01 { rims.y = min(c.rims.y, max(rims.y, r - mine.road)) }
            return .on(
                p,
                out: -c.out,
                sides: e == 0 ? SIMD2(l, r) : SIMD2(r, l),
                rims: e == 0 ? rims : SIMD2(rims.y, rims.x),
                bent: bent,
                over: 15
            )
        }
        // The wider one itself.
        for j in beside(i, e, Self.near) {
            for f in 0 ..< 2 where aside(j, f, i, e) != nil { if let w = wider(j, f), w == (
                i,
                e
            ) { return on(nil) } }
        }
        return nil
    }
    /// How many times as long a cut is as the deck is wide that runs in this direction.
    private static func bent(_ cut: SIMD2<Double>, _ d: SIMD2<Double>) -> Double {
        min(
            1.5,
            1 / max(0.3, simd_dot(cut, d))
        )
    }

    /// Metres a place lies inside the edge of one of these decks, which way that one's middle is, and its top there.
    private static func inside(_ p: SIMD2<Double>, _ parts: [Part]) -> (deep: Double, to: SIMD2<Double>, top: Double) {
        var best = (deep: -Double.infinity, to: SIMD2(1.0, 0.0), top: 0.0)
        for s in parts {
            let a = simd_dot(p - s.from, s.along) / s.long2, t = min(1, max(0, a)), v = s.from + s.along * t - p,
                l = simd_length(v)
            var deep = s.half + s.more * t - l
            // (past its end it is as wide as there, up to the cut; without one it is round)
            if a != t, let cut = a < 0 ? s.first : s.last {
                let u = p - s.from, long = s.long2.squareRoot(), x = (u.x * s.along.y - u.y * s.along.x) / long,
                    side = s.half + s.more * t - abs(x), left = simd_dot(
                        cut.at - p,
                        cut.out
                    )
                deep = min(side, left)
                if deep > best.deep { best = (
                    deep,
                    left < side ? -cut.out : SIMD2(-s.along.y, s.along.x) / long * (x < 0 ? -1 : 1),
                    s.low + s.up * t
                ) }
            } else if deep > best.deep { best = (
                deep,
                l > 0.01 ? v / l : SIMD2(-s.along.y, s.along.x) / s.long2.squareRoot(),
                s.low + s.up * t
            ) }
        }
        return best
    }
    /// Whether one of these decks lies there. (`inside` takes them to be round at their ends: half their width further than they go.)
    private static func isOver(_ p: SIMD2<Double>, _ parts: [Part]) -> Bool {
        parts.contains { s in
            let long = s.long2.squareRoot(), a = simd_dot(p - s.from, s.along) / long, t = min(1, max(0, a / long))
            return (!s.isFirst || a > -0.3) && (!s.isLast || a < long + 0.3) && simd_distance(s.from + s.along * t, p) <
                s.half + s.more * t
        }
    }
    /// A straight part of a deck, as `inside` asks for it a hundred times: only those near the end that is looked at. Its line is the middle between its two edges, and it may get wider along it.
    private struct Part {
        var from: SIMD2<Double>, along: SIMD2<Double>, long2: Double, low: Double, up: Double, half: Double,
            more: Double, isFirst: Bool, isLast: Bool
        var first: (at: SIMD2<Double>, out: SIMD2<Double>)?, last: (at: SIMD2<Double>, out: SIMD2<Double>)?
    }
    private static func parts(_ decks: [Deck], near p: SIMD2<Double>, _ far: Double) -> [Part] {
        var out: [Part] = []
        for d in decks {
            for k in d.line.points.indices.dropFirst() {
                let a = d.line.points[k - 1], b = d.line.points[k], s = d.line.sides[k - 1], w = d.line.sides[k],
                    half = (s.x + s.y) / 2, way = BridgeMesh.Line.way(SIMD2(
                        b.x - a.x,
                        b.y - a.y
                    )), right = SIMD2(way.y, -way.x)
                let from = SIMD2(a.x, a.y) + right * ((s.y - s.x) / 2),
                    u = SIMD2(b.x, b.y) + right * ((w.y - w.x) / 2) - from, l = max(
                        1e-6,
                        simd_length_squared(u)
                    ), t = min(1, max(0, simd_dot(p - from, u) / l))
                if simd_distance(from + u * t, p) < far { out.append(Part(
                    from: from,
                    along: u,
                    long2: l,
                    low: a.z - d.sink,
                    up: b.z - a.z,
                    half: half,
                    more: (w.x + w.y) / 2 - half,
                    isFirst: k == 1,
                    isLast: k == d.line.points.count - 1,
                    first: k == 1 ? d.cuts[0] : nil,
                    last: k == d.line.points.count - 1 ? d.cuts[1] : nil
                )) }
            }
        }
        return out
    }

    /// Metres of a rim that lie between two roads where one opens into the other: the rest of a wide pavement or shoulder ends there.
    static let kerb = 0.5
    /// Metres of it from which on it is led over that.
    private static let narrowest = 0.9
    /// Metres beside a deck's road, to its left and its right, and whether a piece comes over that to the road at this end of it.
    typealias Rims = (wide: SIMD2<Double>, crosses: (Int, Int) -> Bool)
    /// … of one with a rim that is wide enough for that.
    func rims(_ wide: SIMD2<Double>) -> Rims? {
        guard wide.max() - Self.kerb > Self.narrowest else { return nil }
        func crosses(_ i: Int, _ e: Int) -> Bool {
            if case .mouth(let m)? = end(i, e) { return m.isOver }; return false
        }
        return (wide, crosses)
    }
    /// Metres that the sides of such a road, led round at the road beside the rim, have come away from it at the rim's edge, at the most.
    static func corner(beyond rim: Double) -> Double {
        let far = Self.round * 1.5, t = 1 - (min(far, max(0, rim - Self.kerb)) / far).squareRoot()
        return max(Self.narrow, far * t * t)
    }

    /// - Parameter through: the pieces it opens into
    private func mouth(_ mine: Deck, _ e: Int, _ through: [Int], beside: [Deck], room: Double) -> Mouth? {
        let decks = through.map { drawn($0) }, roads = through.map { drawn($0, rims: Self.kerb) }
        // (each has points of its own where it gets wider)
        let isWide = zip(decks, roads).contains { d, r in
            let places = d.line.along + r.line.along
            return places.contains { s in (d.line.at(s).sides - r.line.at(s).sides).max() > Self.narrowest }
        }
        // (over a pavement up to the road beside that; one too short to come up to its height before it goes on to its end as it is, or it would stop metres before the road)
        if isWide, let m = mouth(mine, e, roads, over: decks, beside: beside, room: room) { return m }
        guard let m = mouth(mine, e, decks, over: nil, beside: beside, room: room) else { return nil }
        guard isWide, let l = m.left.last, let r = m.right.last else { return m }
        let near = Self.parts(roads, near: SIMD2(l.x, l.y), room + 15)
        return max(Self.inside(SIMD2(l.x, l.y), near).deep, Self.inside(SIMD2(r.x, r.y), near).deep) < -1.5 ? nil : m
    }
    /// - Parameter wide: the same decks with the rims it goes over. nil: it ends at their edges.
    private func mouth(_ mine: Deck, _ e: Int, _ decks: [Deck], over wide: [Deck]?, beside: [Deck],
                       room: Double) -> Mouth?
    {
        let whole = mine.line.length, tip = e == 0 ? mine.line.points.first! : mine.line.points.last!,
            others = Self.parts(
                decks,
                near: SIMD2(tip.x, tip.y),
                room + 15
            )
        /// So many metres from the end (less than none: beyond it), `x` to the right as the deck runs out.
        func place(_ s: Double, _ x: Double) -> SIMD3<Double> {
            let at = mine.line.at(e == 0 ? max(0, s) : whole - max(0, s)), d = at.d * (e == 0 ? -1 : 1), side = SIMD2(
                d.y,
                -d.x
            ), q = SIMD2(at.p.x, at.p.y) + side * x + d * max(0, -s)
            return SIMD3(q.x, q.y, at.p.z - mine.sink)
        }
        /// Where a side comes to the other deck's edge, and how far before that the round begins and beyond it it ends.
        func side(_ x: Double, _ others: [Part]) -> (cut: Double, round: Double, end: SIMD2<Double>)? {
            func deep(_ s: Double, _ x: Double) -> Double {
                let p = place(s, x); return Self.inside(
                    SIMD2(p.x, p.y),
                    others
                ).deep
            }
            // (its line may end past that one's middle, or even past its other edge)
            var s = stride(from: 0.0, through: min(room, 6), by: 0.25).first { deep($0, x) > 0 } ?? stride(
                from: 0.0,
                through: -Self.reach - 1,
                by: -0.25
            ).first { deep($0, x) > 0 }
            guard var c = s else { return nil }
            while c + 0.25 < room, deep(c + 0.25, x) > 0 { c += 0.25 }
            // (it never comes out of it)
            guard c + 0.25 < room else { return nil }
            // (to the centimetre)
            var a = c, b = c + 0.25
            for _ in 0 ..< 5 { let m = (a + b) / 2; if deep(m, x) > 0 { a = m } else { b = m } }
            s = (a + b) / 2
            let p = place(s!, x), q = SIMD2(p.x, p.y), far = place(s! + 0.5, x), v = q - SIMD2(far.x, far.y)
            guard simd_length(v) > 0.01 else { return nil }
            let d = simd_normalize(v), to = Self.inside(q, others).to
            var along = SIMD2(to.y, -to.x)
            // (along the edge, away from this deck)
            if simd_dot(along, SIMD2(d.y, -d.x) * x) < 0 { along = -along }
            // The corner between this side and that edge: a wide one is all but straight already.
            let open = acos(max(-1, min(1, simd_dot(-d, along)))), round = min(
                Self.round * 1.5,
                Self.round / max(0.2, tan(open / 2)),
                max(0, room - s!)
            )
            var end = q + along * round
            for _ in 0 ..< 3 { let i = Self.inside(end, others); end -= i.to * i.deep }
            return (s!, round, end)
        }
        guard let l = side(-mine.half, others), let r = side(mine.half, others) else { return nil }
        // (its own road between two wide rims)
        let lane = mine.road + Self.kerb, isApart = mine.half - lane > 0.6,
            sides = isApart ? side(-lane, others).flatMap { a in side(
                lane,
                others
            ).map { (l: a, r: $0) } } : nil
        let round = max(
            l.cut + l.round,
            r.cut + r.round,
            sides.map { max($0.l.cut + $0.l.round, $0.r.cut + $0.r.round) } ?? 0,
            0
        )
        // Where it goes over a rim it is above that from its edge on: it comes to that height before it.
        var from = round, start = round
        if let wide {
            let rims = Self.parts(wide, near: SIMD2(tip.x, tip.y), room + 15)
            guard let a = side(-mine.half, rims), let b = side(mine.half, rims),
                  max(a.cut - l.cut, b.cut - r.cut) > Self.narrowest else { return nil }
            let rim = max(a.cut, b.cut) + 0.1, p = place(max(round, rim), 0), off = abs(Self.inside(
                SIMD2(p.x, p.y),
                others
            ).top - p.z)
            from = min(max(round, rim) + max(0.9, off * 14), room)
            start = min(max(round, rim), from - max(0.3, off * 5))
            guard start >= rim else { return nil }
        }
        // What is cut off has the other one under it, all along its middle and near its height: else there would be a hole, or what drives there would float.
        // (its line may end up to 2 m past that one's other edge; or up to 6 m, if there it lies on others)
        let least = min(l.cut, r.cut), near = Self.parts(beside, near: SIMD2(tip.x, tip.y), 15)
        func lies(_ s: Double, on parts: [Part]) -> Bool {
            let p = place(s, 0), q = SIMD2(p.x, p.y); return Self.isOver(
                q,
                parts
            ) && abs(Self.inside(q, parts).top - p.z) < Self.step
        }
        let first = stride(from: 0.0, through: min(6, max(0, least)), by: 0.25)
            .first { let p = place($0, 0); return Self.isOver(
                SIMD2(p.x, p.y),
                others
            ) } ?? .infinity
        guard least <= 0 || first <= 2 || first <= 6 && stride(from: 0, to: first, by: 0.25).allSatisfy({ lies(
            $0,
            on: near
        ) }) else { return nil }
        let end = place(least, 0)
        guard abs(Self.inside(SIMD2(end.x, end.y), others).top - end.z) < Self.step, least <= 0 || stride(
            from: first,
            to: least,
            by: 0.5
        ).allSatisfy({ lies($0, on: others) }) else { return nil }
        let long = start - ([l, r] + (sides.map { [$0.l, $0.r] } ?? [])).map { $0.cut + $0.round }.min()!, bend = 4
        let straight = max(1, Int((long / 4).rounded(.up))), before = wide == nil ? 0 : max(
            1,
            Int(((from - start) / 4).rounded(.up))
        )
        func outline(_ c: (cut: Double, round: Double, end: SIMD2<Double>), _ x: Double) -> [SIMD3<Double>] {
            let a = c.cut + c.round, p = place(a, x), q = place(c.cut, x)
            var line: [SIMD3<Double>] = []
            for k in 0 ..< before { line.append(place(from + (start - from) * Double(k) / Double(before), x)) }
            for k in 0 ... straight { line.append(place(start + (a - start) * Double(k) / Double(straight), x)) }
            for k in 1 ... bend {
                let t = Double(k) / Double(bend),
                    m = SIMD2(p.x, p.y) * (1 - t) * (1 - t) + SIMD2(q.x, q.y) * 2 * t * (1 - t) + c.end * t * t
                line.append(SIMD3(m.x, m.y, p.z + (q.z - p.z) * t))
            }
            return line
        }
        var left = outline(l, -mine.half), right = outline(r, mine.half)
        // It comes to the other one's height on the way.
        let n = left.count - 1, level = wide == nil ? n : before
        func fit(_ p: SIMD3<Double>, _ k: Int) -> SIMD3<Double> {
            let t = min(1, Double(k) / Double(level)), w = t * t * (3 - 2 * t)
            return SIMD3(p.x, p.y, p.z + (Self.inside(SIMD2(p.x, p.y), others).top + Self.above - p.z) * w)
        }
        for k in 1 ... n { left[k] = fit(left[k], k); right[k] = fit(right[k], k) }
        var road = sides.map { (left: outline($0.l, -lane), right: outline($0.r, lane)) }
        if var r = road {
            for k in 1 ... n { r.left[k] = fit(r.left[k], k); r.right[k] = fit(r.right[k], k) }
            // (always inside its rims, the left one on the left: where there is no room for that it has none of its own)
            func flat(_ p: SIMD3<Double>) -> SIMD2<Double> {
                SIMD2(p.x, p.y)
            }
            road = (0 ... n).allSatisfy { k in
                let across = BridgeMesh.Line.way(flat(right[k] - left[k])), x = [
                    left[k],
                    r.left[k],
                    r.right[k],
                    right[k]
                ].map { simd_dot(flat($0 - left[k]), across) }
                return x[1] > 0.2 && x[2] > x[1] + 2 * Self.narrowest && x[3] > x[2] + 0.2
            } ? r : nil
        }
        let across = right[n] - left[n], long2 = max(0.01, across.x * across.x + across.y * across.y), steps = max(
            2,
            min(12, Int((simd_length(across) / 3).rounded(.up)))
        )
        // (between its own road's corners it goes over the line along the other one's edge; beside them that goes on, up to its own two)
        var places = (0 ... steps).map { Double($0) / Double(steps) }, opens = SIMD2(0.0, 1)
        if let r = road {
            let ends = [r.left[n], r.right[n]]
                .map { (($0.x - left[n].x) * across.x + ($0.y - left[n].y) * across.y) / long2 },
                near = 0.05 / long2.squareRoot()
            opens = SIMD2(ends[0], ends[1])
            places = (places.filter { p in p == 0 || p == 1 || ends.allSatisfy { abs(p - $0) > near * 6 } } + [
                ends[0] - near,
                ends[0],
                ends[1],
                ends[1] + near
            ]).sorted()
        }
        let bulges = places
            .map { p -> Double in
                p < opens.x ? p / opens.x : p > opens
                    .y ? (p - opens.y) / (1 - opens.y) : (p - opens.x) / (opens.y - opens.x)
            }
        // Straight from one corner to the other; and where that lies outside of the other one, for its edge bends away there.
        let own = places.map { left[n] + across * $0 },
            isShort = own.map { Self.inside(SIMD2($0.x, $0.y), others).deep < -0.5 }
        /// Along the other one's edge, so many metres inside it. (A ring's bulges out between the two corners.)
        func strip(_ deep: (Int) -> Double) -> [SIMD3<Double>] {
            own.indices.map { k in
                var q = SIMD2(own[k].x, own[k].y)
                for _ in 0 ..< 2 { let i = Self.inside(q, others); q += i.to * (deep(k) - i.deep) }
                return SIMD3(q.x, q.y, Self.inside(q, others).top + Self.above)
            }
        }
        // (in the corner of two that bend it goes in further, or that would stay open)
        let edge = strip { -0.5 * sin(bulges[$0] * .pi) }
        var out = Mouth(
            from: from,
            cut: max(l.cut, r.cut),
            left: left,
            right: right,
            edge: edge,
            lip: strip {
                isShort[$0] ? 2 * Self.lip : places[$0] < opens.x || places[$0] > opens.y ? Self.kerb / 2 : Self.lip
            }
        )
        if isShort.contains(true) { out.gap = own.indices.map { isShort[$0] ? own[$0] : edge[$0] } }
        out.isOver = wide != nil
        out.road = road
        return out
    }
}
