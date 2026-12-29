import Foundation
import simd

/// Which squares of the ground's picture are kept, and where: the logic of the page pool, without pictures.
///
/// A page is a square of Mercator's map, 512 pixels wide. At each place the page of the level the screen needs is wanted, all of them in a fixed number of
/// layers of one texture. `table` says for every page there might be round the camera which layer holds it, or else the nearest one above it that is there:
/// so the shader finds the best picture there is with one look, and what is not loaded yet is seen a little coarser, never empty.
nonisolated struct GroundPages: Sendable {
    /// Pixels of a page, and of the margin round it that belongs to its neighbours.
    static let side = 512, margin = 8
    static let full = side + 2 * margin
    /// The coarsest level, and the finest there are pictures of.
    static let first = 6, last = 19
    /// Pages the table has on each side of the camera's own, at each level.
    static let reach = 16
    static let window = reach * 2
    static let levels = last - first + 1
    /// So many levels coarser, or more, is what comes in the place of a page that cannot be had.
    static let stead = 2
    /// Seconds a page takes to show.
    static let fade = 0.25

    /// Bytes of a page with its smaller pictures (BGRA8 fallback, and ASTC 4×4 GPU-compressed: 4.0× smaller).
    static let bytes = full * full * 4 * 85 / 64
    static let astcBytes = 370_528

    struct Page: Sendable {
        var key: TileKey
        /// Its picture is there, since when. nil: the layer is only taken.
        var born: Double?
        /// The frame it was last of use.
        var used: Int
        /// What it shows (light, dark, satellite), and the frame that copied it.
        var look = 0, made = 0
        /// The last frame it was seen in the place of one that is missing, whether it came where finer ones were seen, and whether it is an uncounted coarse cover.
        var held = 0, isUnder = false, isCover = false
        /// True when drawn with `base` only on a still bare page while `relief` is still downloading (awaiting upgrade).
        var isInterim = false
    }
    struct Wish: Sendable { var key: TileKey, rank: Float }

    /// What the pages are to show. Those that show something else stay until their own picture has come, each in its place.
    private(set) var look = 0
    /// What those above a level show, where that is not the same: bridges are left out of the fine ones only.
    private var coarse = (below: 0, look: 0)
    private func look(of k: TileKey) -> Int {
        Int(k.level) < coarse.below ? coarse.look : look
    }

    /// By layer.
    private(set) var layers: [Page?]
    private var home: [TileKey: Int] = [:]
    /// Pages to be made, the most urgent first.
    private(set) var wishes: [Wish] = []
    /// Pages the picture is made of, and those of them where nothing is seen yet, or only something far too coarse.
    private(set) var wanted = 0, bare = 0
    /// How many of them are not there yet (including interim `base`-only pages awaiting `relief`), and how many of those already have an interim `base` picture.
    private(set) var lacking = 0, interim = 0
    /// Bare page keys in the latest `choose` (no loaded ancestor within 3 levels).
    private var bareKeys: Set<TileKey> = []
    /// Grows while there are more pages wanted than layers: everything a little less sharp, instead of something missing.
    private(set) var strain = 1.0
    /// The last one that was too little for this view, and how many pages were wanted just above it.
    private var tight = (strain: 0.0, wanted: 0, view: SIMD8<Double>.zero)
    /// Metres from the eye within which level 0 would be wanted sharper, in this frame.
    private(set) var near = 0.0
    /// A page is still fading in.
    private(set) var moving = false

    /// For each level the page in the north-west of the table's part, and the table: layer + 1 (8 bits), the level it really is of (8), how much it shows (8).
    private(set) var corners = [SIMD2<Int32>](repeating: .zero, count: levels)
    private(set) var table = [UInt32](repeating: 0, count: levels * window * window)
    private var filled: (corners: [SIMD2<Int32>], version: Int) = (Array(repeating: .zero, count: levels), -1)
    /// The finest level of a page that is there, counted from `first`: the table is filled down to it, and nobody looks further.
    private(set) var finest = 0
    private var version = 0
    private var stack: [TileKey] = [], missing: [TileKey] = [], empty: [(key: TileKey, rank: Float)] = []
    /// Of the wishes those that cannot be had for now; what is to come in the place of such a one; and all of those there may be a layer for.
    private var lost: [TileKey: Float] = [:], steads: [TileKey: TileKey] = [:], coming: Set<TileKey> = []
    /// Uncounted coarse cover pages wished this frame, and scratch buffers reused across frames.
    private var covers: Set<TileKey> = [], coverRanks: [TileKey: Float] = [:], coarseCounts: [TileKey: Int] = [:],
                coarseRanks: [TileKey: Float] = [:], coverList: [(
                    key: TileKey,
                    rank: Float
                )] = []
    /// There are pages of another look.
    private var isMixed = false

    init(count: Int) {
        layers = Array(repeating: nil, count: min(254, count))
    }

    static func parent(_ k: TileKey,
                       up: Int = 1) -> TileKey
    {
        TileKey(Int(k.level) - up, Int(k.x) >> up, Int(k.y) >> up)
    }
    static func child(_ k: TileKey, _ q: Int) -> TileKey {
        TileKey(
            Int(k.level) + 1,
            Int(k.x) * 2 + q & 1,
            Int(k.y) * 2 + q >> 1
        )
    }
    static func rect(_ k: TileKey) -> MercatorRect {
        let n = Double(1 << Int(k.level))
        return MercatorRect(
            west: Double(k.x) / n,
            north: Double(k.y) / n,
            east: Double(k.x + 1) / n,
            south: Double(k.y + 1) / n
        )
    }
    /// Metres from the eye within which level 0 would be sharp enough: half of it for each level more.
    static func distance(_ frame: WorldFrame,
                         sharp: Double) -> Double
    {
        frame.focal * frame.scale / sharp / Double(side) / frame.anchor.metre
    }

    /// The finest level whose pages show cableways as painted lines: nearer, their ropes are there themselves (`CablewayPart`).
    static let cableways = 13
    /// Metres from the eye from which on it is mostly such pages that are seen: a finer one reaches on for up to its own width, on the average for half of what they are cut from.
    static func painted(_ frame: WorldFrame,
                        sharp: Double) -> Double
    {
        distance(frame, sharp: sharp) / Double(1 << cableways) + 1700
    }

    /// Which pages this frame is made of and which are missing. `fill` comes after it, once the frame has taken a layer for what is ready.
    /// - Parameters:
    ///   - sharp: pixels of the screen a pixel of the ground may cover
    ///   - count: the frame's number
    ///   - bounds: where there are pictures
    ///   - most: the finest level there is
    ///   - nothing: pages there is no picture of
    ///   - lacks: whether a page cannot be had for now: something of it was asked for in vain, and will be again
    ///   - covers: whether to wish uncounted coarse cover pages above bare pages while free/idle layers exist
    ///   - coverFloor: coarsest zoom level allowed for coarse covers (14 for vector maps so covers reuse `z14` tiles without extra server downloads; `first` for photos)
    ///   - heights: the lowest and the highest land in a page, metres above the sea
    mutating func choose(
        _ frame: WorldFrame,
        sharp: Double,
        count: Int,
        bounds: MercatorRect,
        most: Int = last,
        nothing: Set<TileKey> = [],
        lacks: (TileKey) -> Bool = { _ in false },
        covers allowCovers: Bool = true,
        coverFloor: Int = GroundPages.first,
        heights: (TileKey) -> (Double, Double)
    ) {
        wishes.removeAll(keepingCapacity: true)
        (wanted, bare, interim, moving) = (0, 0, 0, false)
        missing.removeAll(keepingCapacity: true)
        empty.removeAll(keepingCapacity: true)
        bareKeys.removeAll(keepingCapacity: true)
        if !covers.isEmpty { covers.removeAll(keepingCapacity: true) }
        near = Self.distance(frame, sharp: sharp * strain)
        let near = near, eye = frame.eye, anchor = frame.anchor
        let n = Double(1 << Self.first)
        for y in Int(bounds.north * n) ...
            Int(bounds.south * n)
        { for x in Int(bounds.west * n) ... Int(bounds.east * n) { stack.append(TileKey(
            Self.first,
            x,
            y
        )) } }
        while let k = stack.popLast() {
            let r = Self.rect(k)
            guard r.west < bounds.east, r.east > bounds.west, r.north < bounds.south,
                  r.south > bounds.north else { continue }
            let (l, h) = heights(k)
            let low = SIMD3((r.west - anchor.x) / anchor.metre, (anchor.y - r.south) / anchor.metre, frame.up(l)),
                high = SIMD3(
                    (r.east - anchor.x) / anchor.metre,
                    (anchor.y - r.north) / anchor.metre,
                    frame.up(h)
                )
            guard frame.sees(low: low, high: high) else { continue }
            let away = simd_length(simd_max(simd_max(low - eye, eye - high), .zero)), level = Int(k.level)
            let isRoot = level == Self.first
            let splits = level < most && away < near / Double(1 << level) && !nothing.contains(k)
            if splits { for q in 0 ..< 4 { stack.append(Self.child(k, q)) } }
            guard isRoot || !splits, !nothing.contains(k) else { continue }
            wanted += 1
            if !splits,
               !(home[k].map { layers[$0]!.born.map { frame.time - $0 >= Self.fade } ?? false } ?? false)
            {
                missing.append(k)
            }
            let rank = TileQueue.rank(away: away)
            if let i = home[k] {
                layers[i]!.used = count
                layers[i]!.isCover = false
                if let b = layers[i]!
                    .born { if frame.time - b < Self.fade { moving = true; hold(k, count, frame.time) } } else if !hold(
                    k,
                    count,
                    frame.time
                ) { empty.append((k, rank)) }
                // (another look or an interim `base`-only page awaiting `relief`: there is something to be seen, so the nearest first)
                if layers[i]!.look != look(of: k) {
                    wishes.append(Wish(key: k, rank: rank))
                } else if layers[i]!.isInterim {
                    interim += 1
                    wishes.append(Wish(key: k, rank: rank))
                }
            } else {
                let bareHere = !hold(k, count, frame.time)
                if bareHere { empty.append((k, rank)); bareKeys.insert(k) }
                wishes.append(Wish(key: k, rank: rank * (isRoot ? 0.05 : bareHere ? 0.5 : 1)))
            }
        }
        lost.removeAll(keepingCapacity: true)
        for w in wishes where lacks(w.key) { lost[w.key] = w.rank }
        steads.removeAll(keepingCapacity: true)
        for (k, _) in empty where lost[k] != nil { steads[k] = stead(for: k, lacks, nothing) }
        // (all has become coarser, or the eye went away: until that has come, or something in its place, the finer ones are seen. If nothing more comes they are seen only
        // as long as nobody needs their layers: they would else keep them for good)
        missing.removeAll { lost[$0] != nil && steads[$0] == nil }
        if !missing
            .isEmpty { for i in layers.indices where layers[i].map({ p in
            p.born != nil && p.used < count && missing.contains { Self.isUnder(
                p.key,
                $0
            ) } }) ?? false { hold(i, count, frame.time) } }
        // (all that is seen is there: what still has the old look must not come up later)
        if isMixed, wishes.isEmpty {
            isMixed = false
            for i in layers.indices where layers[i].map({ $0.look != look(of: $0.key) }) ?? false { free(i) }
        }
        // (what cannot be had for now comes last: it is asked for again, but takes nobody's turn)
        (lacking, bare) = (wishes.count, empty.count)
        // No layer is free, and all that could go is still seen: only those are made that take the place of what is seen there itself (or reclaim their own last-child cover), making room for the others.
        var isBlocked = false
        if lacking > 0,
           !layers.indices
               .contains(where: { layers[$0].map { $0.used < count && ($0.held < count || falls($0.key)) } ?? true })
        {
            wishes.removeAll { w in
                // A page that already owns its layer (e.g. an interim `base`-only page upgrading with `relief`, or a look switch) updates in place without needing a free layer.
                if home[w.key] != nil { return false }
                let canTake = layers.contains { $0.map { p in
                    p.used < count && p.held == count && (Self.isUnder(p.key, w.key) || Self.isSoloCover(
                        p,
                        for: w.key,
                        missing: missing,
                        lost: lost,
                        home: home,
                        layers: layers
                    ))
                } ?? false }
                if !canTake, lost[w.key] == nil { isBlocked = true }
                return !canTake
            }
        }
        // (of two as near the one that is wanted for itself comes first)
        coming.removeAll(keepingCapacity: true)
        for (k, _) in empty { if let a = steads[k], let rank = lost[k], !coming.contains(a) {
            if layers.contains(where: { mayTake($0, for: a, count) }) { coming.insert(a); wishes.append(Wish(
                key: a,
                rank: rank * 1.01 + 1
            )) } else { isBlocked = true }
        } }
        // Uncounted coarse covers (up to 3 levels above bare pages): wish when the pool has room (`wanted < layers.count`) or is at least half empty (cold start / leap / zoom-out), keeping >= 1 layer free for fine pages and capping cover slots so overloaded views never thrash.
        // With `coverFloor > first` (vector maps at z14), `> coverFloor` pages reuse their `z14` ancestor for free, while `<= coverFloor` pages only request a 3-levels-coarser cover when >= 4 bare pages share it (e.g. zooming out to z12).
        if allowCovers, !empty.isEmpty {
            let freeIdle = layers.count { $0.map { $0.used < count && $0.held < count } ?? true }
            let coverBudget = (wanted < layers.count || freeIdle * 2 >= layers.count) ? min(
                freeIdle - 1,
                max(1, layers.count / 4)
            ) : 0
            if coverBudget > 0 {
                coverRanks.removeAll(keepingCapacity: true)
                coarseCounts.removeAll(keepingCapacity: true)
                coarseRanks.removeAll(keepingCapacity: true)
                for (k, r) in empty where lost[k] == nil {
                    if coverFloor > Self.first {
                        if Int(k.level) > coverFloor {
                            let a = Self.parent(k, up: min(3, Int(k.level) - coverFloor))
                            guard home[a] == nil, !coming.contains(a), !nothing.contains(a) else { continue }
                            coverRanks[a] = min(coverRanks[a] ?? .infinity, r)
                        } else if Int(k.level) - 3 > Self.first {
                            let a = Self.parent(k, up: 3)
                            guard home[a] == nil, !coming.contains(a), !nothing.contains(a) else { continue }
                            coarseCounts[a, default: 0] += 1
                            coarseRanks[a] = min(coarseRanks[a] ?? .infinity, r)
                        }
                    } else {
                        guard Int(k.level) - 3 > Self.first else { continue }
                        let a = Self.parent(k, up: 3)
                        guard home[a] == nil, !coming.contains(a), !nothing.contains(a) else { continue }
                        coverRanks[a] = min(coverRanks[a] ?? .infinity, r)
                    }
                }
                for (a, n) in coarseCounts where n >= 4 {
                    if let r = coarseRanks[a] { coverRanks[a] = min(coverRanks[a] ?? .infinity, r) }
                }
                if !coverRanks.isEmpty {
                    coverList.removeAll(keepingCapacity: true)
                    for (a, r) in coverRanks where !lacks(a) { coverList.append((a, r)) }
                    if !coverList.isEmpty {
                        coverList.sort { ($0.rank, $0.key.level, $0.key.x, $0.key.y) < (
                            $1.rank,
                            $1.key.level,
                            $1.key.x,
                            $1.key.y
                        ) }
                        for (a, r) in coverList.prefix(coverBudget) {
                            covers.insert(a)
                            wishes.append(Wish(key: a, rank: r * 0.01))
                        }
                    }
                }
            }
        }
        sort()
        // There is room for all that is wanted, but what is still seen keeps it, and what could come has none: that would stay so until the map moves.
        let isLocked = isBlocked && wishes.allSatisfy { lost[$0.key] != nil } && !moving
        let load = Double(wanted) / Double(layers.count)
        let view = SIMD8(eye.x, eye.y, eye.z, anchor.x, anchor.y, frame.bearing, frame.pitch, frame.zoom)
        let isStill = view == tight.view
        if !isStill { tight = (0, 0, view) }
        if load > 1 || isLocked {
            (tight.strain, tight.wanted) = (strain, 0)
            strain = min(4, strain * 1.03)
            moving = moving || strain < 4
        } else if load < 0.75 || isStill, strain > 1 {
            // (while the map moves only with room to spare, or it would go to and fro all the time. One that stands still tries each step: how many are wanted says nothing
            // about the next one, the same place at Berne wants 27 of 33 at 1.04 and 32 at 1)
            // (not back to where it was too much, or a map at rest would go to and fro between the two; but if less is wanted by now, the land being better known, it is tried again)
            if strain * 0.99 > tight.strain { (strain, moving) = (max(1, strain * 0.99), true) }
            else if tight.wanted == 0 { tight.wanted = wanted } else if tight.wanted != wanted { (
                tight.strain,
                moving
            ) = (0, true) }
        }
    }

    /// The land is better known than when there was too much: what was too little then need not be now. (As long as nothing is known of it, it may be anywhere up to the highest
    /// mountain, and far more pages are wanted.) - Returns: whether that is to be tried, in another frame
    mutating func landIsKnown() -> Bool {
        tight = (0, 0, tight.view); return strain > 1
    }

    private mutating func sort() {
        wishes.sort { (lost[$0.key] == nil ? 0 : 1, $0.rank) < (
            lost[$1.key] == nil ? 0 : 1,
            $1.rank
        ) }
    }

    /// What comes in the place of a page that cannot be had, with nothing above it but something far too coarse: the next one above it that can. nil: that is there.
    private func stead(for k: TileKey, _ lacks: (TileKey) -> Bool, _ nothing: Set<TileKey>) -> TileKey? {
        for up in stride(from: Int(k.level) - Self.stead, through: Self.first, by: -1) {
            let a = Self.parent(k, up: Int(k.level) - up)
            if home[a].map({ layers[$0]!.born != nil }) ?? false { return nil }
            if !nothing.contains(a), !lacks(a) { return a }
        }
        return nil
    }
    /// The layer of one in the place of another: a free one, or that of a page nobody sees or that it covers itself. (Of two such pages each would else take the other's, for ever.)
    private func mayTake(_ p: Page?, for k: TileKey,
                         _ count: Int) -> Bool
    {
        p.map { $0.used < count && ($0.held < count || Self.isUnder(
            $0.key,
            k
        )) } ?? true
    }

    /// What is seen where a page is missing or still fades in, the next one above it that is there, is the last to go.
    /// - Returns: whether there is one that is not much coarser: a town is still a town in it
    @discardableResult private mutating func hold(_ k: TileKey, _ count: Int, _ time: Double) -> Bool {
        var up = k
        while Int(up.level) > Self.first {
            up = Self.parent(up)
            if let i = home[up], layers[i]!.born != nil { layers[i]!.used = max(layers[i]!.used, count - 1); hold(
                i,
                count,
                time
            ); return k.level - up.level <= 3 }
        }
        return false
    }
    /// (one that fades in still does so to its end, wanted for itself or not: the table would else keep its first step)
    private mutating func hold(_ i: Int, _ count: Int, _ time: Double) {
        layers[i]!.held = count
        if let b = layers[i]!.born, time - b < Self.fade { moving = true }
    }
    /// Without that page there would still be one that is not much coarser.
    private func falls(_ k: TileKey) -> Bool {
        (1 ... 3).contains { up in
            Int(k.level) - up >= Self.first && home[Self.parent(
                k,
                up: up
            )].map { layers[$0]!.born != nil } ?? false
        }
    }
    private static func isUnder(_ k: TileKey, _ up: TileKey) -> Bool {
        k.level > up.level && parent(
            k,
            up: Int(k.level) - Int(up.level)
        ) == up
    }
    /// Whether `cover` is a held coarse cover whose only remaining uncovered descendant is `k` (no other missing or lost-uncovered sibling lives off it).
    private static func isSoloCover(
        _ cover: Page,
        for k: TileKey,
        missing: [TileKey],
        lost: [TileKey: Float],
        home: [TileKey: Int],
        layers: [Page?]
    ) -> Bool {
        cover.isCover
            && isUnder(k, cover.key)
            && !missing.contains(where: { $0 != k && isUnder($0, cover.key) })
            && !lost.keys
            .contains(where: {
                $0 != k && isUnder($0, cover.key) && (home[$0].map { layers[$0]!.born == nil } ?? true)
            })
    }

    private mutating func free(_ i: Int) {
        guard let p = layers[i] else { return }
        home[p.key] = nil
        layers[i] = nil
        version += 1
    }

    /// A layer for a page whose picture is copied in this frame: its own if it shows another look, a free one, or that of the page that was of no use for
    /// longest. nil: all of them are on the screen. Always before `fill`: then the frame's table does not name the page that had it any more.
    mutating func take(_ k: TileKey, count: Int) -> Int? {
        if let i = home[k] { return (layers[i]!.look == look(of: k) && !layers[i]!.isInterim) ? nil : i }
        var best: Int?, least = (0, 0)
        let isCover = covers.contains(k), isStead = coming.contains(k)
        for i in layers.indices {
            guard let p = layers[i] else { best = i; break }
            guard p.used < count else { continue }
            if isCover { guard p.held < count else { continue } }
            else if isStead { guard mayTake(p, for: k, count) else { continue } }
            // Only reclaim a held coarse cover when `k` is its sole remaining uncovered descendant so no sibling ever drops to z6.
            let soloCover = !isCover && !isStead && Self.isSoloCover(
                p,
                for: k,
                missing: missing,
                lost: lost,
                home: home,
                layers: layers
            )
            let rank = (p.held < count ? 0 : Self.isUnder(p.key, k) ? 1 : soloCover ? 2 : 3, p.used)
            if best == nil || rank < least, rank.0 <= 2 || falls(p.key) { (best, least) = (i, rank) }
        }
        guard let i = best else { return nil }
        // A page taking its own coarse cover's layer appears immediately (as `isUnder` pages do) so it never fades in from z6 over 0.25 s.
        let takesOwnCover = !isCover && (layers[i].map { $0.born != nil && Self.isUnder(k, $0.key) } ?? false)
        let isUnder = !isCover &&
            (takesOwnCover || layers.contains { $0.map { $0.born != nil && $0.held == count && Self.isUnder(
                $0.key,
                k
            ) } ?? false })
        if let old = layers[i] { home[old.key] = nil }
        layers[i] = Page(key: k, born: nil, used: count, look: look(of: k), isUnder: isUnder, isCover: isCover)
        home[k] = i
        version += 1
        return i
    }

    /// A page that was taken for a frame that did not come to copy it: its layer is free again.
    mutating func leave(_ k: TileKey) {
        if let i = home[k], layers[i]!.born == nil { free(i) }
    }

    /// Its picture is in the layer from the frame of this time on; one that was there in another look, or arrived while nothing of the world is seen, does not fade in.
    mutating func made(_ k: TileKey, at time: Double, count: Int = 0, immediate: Bool = false,
                       isInterim: Bool = false)
    {
        guard let i = home[k] else { return }
        // (nor does one that comes where finer ones are seen: they go, and nothing is above it)
        layers[i]!.born = layers[i]!.born ?? (immediate || layers[i]!.isUnder ? time - Self.fade : time)
        (layers[i]!.look, layers[i]!.made, layers[i]!.isInterim) = (look(of: k), count, isInterim)
        version += 1
    }

    /// A frame was lost, and what it was to copy with it: those pages are made again.
    mutating func lost(_ count: Int) {
        for i in layers.indices where layers[i].map({ $0.born != nil && $0.made == count }) ?? false { free(i) }
    }

    /// The pages are to show something else now. - Parameter coarse: what those of a level below this one show
    mutating func show(_ look: Int, coarse: (below: Int, look: Int)? = nil) {
        (self.look, self.coarse) = (look, coarse ?? (0, look))
        isMixed = true
    }

    func has(_ k: TileKey) -> Bool {
        home[k] != nil
    }
    /// Whether `k` currently has no loaded ancestor within 3 levels (bare).
    func isBarePage(_ k: TileKey) -> Bool {
        bareKeys.contains(k)
    }
    /// Pages still missing any picture (excluding interim `base`-only pages already painted on screen).
    var lackingWithoutInterim: Int { max(0, lacking - interim) }
    /// Whether `k` is currently wished as an uncounted coarse cover.
    func isCoverWish(_ k: TileKey) -> Bool {
        covers.contains(k)
    }
    /// Pages are missing that can be had, as far as is known. (Uncounted coarse covers never keep the map awake on their own.)
    var isWaiting: Bool { wishes.contains { lost[$0.key] == nil && !covers.contains($0.key) } }

    /// Writes the table for this frame.
    mutating func fill(_ frame: WorldFrame) {
        let x = frame.anchor.x + frame.eye.x * frame.anchor.metre, y = frame.anchor.y - frame.eye.y * frame.anchor.metre
        for i in 0 ..< Self.levels {
            let n = Double(1 << (Self.first + i))
            corners[i] = SIMD2(
                Int32((x * n).rounded(.down)) - Int32(Self.reach),
                Int32((y * n).rounded(.down)) - Int32(Self.reach)
            )
        }
        finest = layers.reduce(0) { max($0, $1?.born == nil ? 0 : Int($1!.key.level) - Self.first) }
        let least = layers.reduce(Self.levels - 1) { min(
            $0,
            $1?.born == nil ? Self.levels - 1 : Int($1!.key.level) - Self.first
        ) }
        guard moving || filled.version != version || filled.corners[0 ... finest] != corners[0 ... finest]
        else { return }
        // (after the last step of a fade once more)
        filled = (corners, moving ? -1 : version)
        let side = Self.window, corners = corners, finest = finest
        table.withUnsafeMutableBufferPointer { t in
            t.baseAddress!.update(repeating: 0, count: (finest + 1) * side * side)
            for i in layers.indices {
                guard let p = layers[i], let born = p.born else { continue }
                let l = Int(p.key.level) - Self.first, c = SIMD2(p.key.x, p.key.y) &- corners[l]
                guard c.x >= 0, c.y >= 0, c.x < side, c.y < side else { continue }
                let f = min(1, max(0, (frame.time - born) / Self.fade)), shown = UInt32(max(
                    1,
                    f * f * (3 - 2 * f) * 255
                ))
                t[(l * side + Int(c.y)) * side + Int(c.x)] = UInt32(i + 1) | UInt32(p.key.level) << 8 | shown << 16
            }
            // What is missing has what is above it.
            for l in min(least, finest) ... finest where l > least {
                let c = corners[l], up = corners[l - 1]
                for y in 0 ..< side {
                    let v = Int((c.y + Int32(y)) >> 1 - up.y)
                    guard v >= 0, v < side else { continue }
                    for x in 0 ..< side where t[(l * side + y) * side + x] == 0 {
                        let u = Int((c.x + Int32(x)) >> 1 - up.x)
                        if u >= 0, u < side { t[(l * side + y) * side + x] = t[((l - 1) * side + v) * side + u] }
                    }
                }
            }
        }
    }

    /// The same look into the table as the shader's, for tests: the layer that is seen at a place of Mercator's map when `level` is wanted there.
    func look(_ x: Double, _ y: Double, level: Int) -> (layer: Int, key: TileKey, shown: Double)? {
        for l in stride(from: min(level, Self.last), through: Self.first, by: -1) where l - Self.first <= finest {
            let n = Double(1 << l),
                c = SIMD2(Int32((x * n).rounded(.down)), Int32((y * n).rounded(.down))) &- corners[l - Self.first]
            guard c.x >= 0, c.y >= 0, c.x < Self.window, c.y < Self.window else { continue }
            let e = table[((l - Self.first) * Self.window + Int(c.y)) * Self.window + Int(c.x)]
            guard e != 0 else { return nil }
            let real = Int(e >> 8 & 0xff), m = Double(1 << real)
            return (Int(e & 0xff) - 1, TileKey(real, Int(x * m), Int(y * m)), Double(e >> 16) / 255)
        }
        return nil
    }
}
