import CoreGraphics
import CoreLocation
import Foundation
import ImageIO
import simd

/// Draws a page of the ground, away from the main thread.
actor GroundDrawing {
    /// Raised whenever 3D ground page drawing logic changes without editing `ground-*.json` (3: cableways, 4: bridge-shape road caps, 5: ASTC/loading merge, 6: water without gaps between its areas) so rendered page caches invalidate cleanly.
    nonisolated static let drawVersion = 6
    /// A tile read, and which of its areas and lines each layer of the style takes: light and dark have layers of their own.
    private final class Read {
        let tile: VectorTile
        /// For the pages with and without open underpasses. `takes` does not key on zoom because no layer filter depends on zoom.
        struct Kind: Hashable { var dark: Bool, hasOpen: Bool }
        struct PaintKey: Hashable { var dark: Bool, zoomBits: UInt64, hasOpen: Bool }
        var takes: [Kind: [Int: [Int32]]] = [:], used = 0
        var paintMemo: [PaintKey: [Int: PaintMemoPair]] = [:]
        var hasBridge: Bool?
        struct Parts { var points: [SIMD2<Int32>] = [], lines: [Range<Int>] = [] }
        /// What the decks no map calls a bridge leave of roads and rails, by their number in "transportation", and the parts of underpasses below them, which are open; so are those of tunnels before their front.
        private(set) var left: [Int32: Parts] = [:], open: [Int32: Parts] = [:]
        /// Which ends of a way's lines are at a bridge that is drawn for itself: for each line 1 for its first, 2 for its last, added up.
        private(set) var ends: [Int32: [UInt8]] = [:]
        /// Where the front of a tunnel cuts a way: it keeps its round end, of which only the half before the front is painted.
        private var fronts: Set<SIMD2<Int32>> = []
        /// The fronts a way ends at, by its number; those of its open part by `~` of that.
        private(set) var walls: [Int32: [TunnelGround.Wall]] = [:]
        private var isLookedAt = false
        init(_ t: VectorTile) {
            tile = t
        }

        func transportHasBridge(_ layer: VectorTile.Layer) -> Bool {
            if let h = hasBridge { return h }
            let h = layer.values.contains(.text("bridge"))
            hasBridge = h
            return h
        }

        func look(_ decks: BridgeIndex, _ tunnels: TunnelIndex?, _ key: TileKey) {
            guard !isLookedAt else { return }
            isLookedAt = true
            defer { if let layer = tile.layers["transportation"] { lookAtEnds(layer, decks, key) } }
            let cuts = decks.cuts(in: key), mouths = tunnels.map { TunnelGround($0, in: GroundPages.rect(key)) }
            guard let layer = tile.layers["transportation"], !cuts.isEmpty || mouths?.isEmpty == false else { return }
            let all = mouths?.walls(on: key, layer.extent) ?? []
            /// The fronts one of these lines ends at.
            func note(_ k: Int32, _ lines: some Sequence<Range<Int>>, of points: [SIMD2<Int32>]) {
                guard !all.isEmpty else { return }
                var some: [TunnelGround.Wall] = []
                for r in lines where r.count > 1 {
                    let (a, b) = (r.lowerBound, r.upperBound - 1)
                    some += all.filter { $0.ends(points[a], from: points[a + 1]) || $0.ends(
                        points[b],
                        from: points[b - 1]
                    ) }
                }
                if !some.isEmpty { walls[k] = some }
            }
            for (k, f) in layer.features.enumerated() where f.kind == .line {
                let kind = layer.value(f, "brunnel")
                if kind == .text("bridge") { continue }
                func at(_ r: Range<Int>) -> (Int) -> CLLocationCoordinate2D {
                    { GroundDrawing.place(
                        layer.points[r.lowerBound + $0],
                        key,
                        layer.extent
                    ) }
                }
                func add(_ p: ClosedRange<Double>, of r: Range<Int>, to out: inout Parts) {
                    guard r.count > 1 else { return }
                    let from = out.points.count
                    func add(_ v: Double) {
                        let i = min(r.count - 2, Int(v)), a = SIMD2<Double>(layer.points[r.lowerBound + i]),
                            b = SIMD2<Double>(layer.points[r.lowerBound + i + 1]), q = a + (b - a) * (v - Double(i))
                        out.points.append(SIMD2<Int32>(q.rounded(.toNearestOrEven)))
                    }
                    add(p.lowerBound)
                    for i in stride(from: Int(p.lowerBound) + 1, to: Int(p.upperBound.rounded(.up)), by: 1) {
                        out.points.append(layer.points[r.lowerBound + i])
                    }
                    add(p.upperBound)
                    out.lines.append(from ..< out.points.count)
                }
                func keep(_ p: ClosedRange<Double>, _ gone: [ClosedRange<Double>], _ out: Parts) {
                    guard let l = out.lines.last, !l.isEmpty else { return }
                    if gone
                        .contains(where: { abs($0.upperBound - p.lowerBound) < 1e-6 })
                    {
                        fronts.insert(out.points[l.lowerBound])
                    }
                    if gone
                        .contains(where: { abs($0.lowerBound - p.upperBound) < 1e-6 })
                    {
                        fronts.insert(out.points[l.upperBound - 1])
                    }
                }
                var rest = Parts(), isCut = false
                if kind == .text("tunnel") {
                    var free = Parts()
                    for r in layer.lines[f.lines] {
                        let isOpen = TunnelGround.joined(decks.open(below: cuts, r.count, at(r)) + (mouths?.parts(
                            .tunnelBefore,
                            r.count,
                            at(r)
                        ) ?? [])), behind = mouths?.parts(.tunnelBehind, r.count, at(r)) ?? []
                        isCut = isCut || !isOpen.isEmpty || !behind.isEmpty
                        for p in isOpen { add(p, of: r, to: &free) }
                        for p in TunnelGround.without(
                            [0 ... Double(max(0, r.count - 1))],
                            TunnelGround.joined(isOpen + behind)
                        ) { add(p, of: r, to: &rest); keep(p, behind, rest) }
                    }
                    if isCut { (left[Int32(k)], open[Int32(k)]) = (rest, free); note(
                        ~Int32(k),
                        free.lines,
                        of: free.points
                    ) }
                    continue
                }
                let ways = GroundDrawing.ways(f, layer)
                for r in layer.lines[f.lines] {
                    let parts = decks.left(ways, by: cuts, r.count, at(r)), inside = mouths?.parts(
                        .wayBehind,
                        r.count,
                        at(r)
                    ) ?? []
                    isCut = isCut || parts != nil || !inside.isEmpty
                    for p in TunnelGround.without(parts ?? [0 ... Double(max(0, r.count - 1))], inside) { add(
                        p,
                        of: r,
                        to: &rest
                    ); keep(p, inside, rest) }
                }
                if isCut { left[Int32(k)] = rest; note(Int32(k), rest.lines, of: rest.points) } else { note(
                    Int32(k),
                    layer.lines[f.lines],
                    of: layer.points
                ) }
            }
        }

        /// Where a way ends because a deck goes on: at a bridge of the flat map's, and where a deck no map has cuts it. (Where another way goes on there, too, both keep their round ends, or there would be a notch between them.)
        private func lookAtEnds(_ layer: VectorTile.Layer, _ decks: BridgeIndex, _ key: TileKey) {
            var at: [SIMD2<Int32>: Int] = [:]
            func tips(_ r: Range<Int>) -> [Int] {
                r.count > 1 ? [r.lowerBound, r.upperBound - 1] : []
            }
            func isBridge(_ f: VectorTile.Feature) -> Bool {
                layer.value(f, "brunnel") == .text("bridge")
            }
            if transportHasBridge(layer) {
                for f in layer.features where f.kind == .line && isBridge(f) {
                    let bare = GroundDrawing.bare(f, layer, decks, key, 0)
                    for r in layer
                        .lines[f.lines]
                    {
                        for i in tips(r) where !bare.contains(where: { $0.contains(i) }) { at[layer.points[i]] = 0 }
                    }
                }
                guard !at.isEmpty || !left.isEmpty else { return }
                for f in layer.features
                    where f
                    .kind == .line &&
                    !isBridge(f)
                {
                    for r in layer
                        .lines[f.lines]
                    { for i in r { if let n = at[layer.points[i]] { at[layer.points[i]] = n + 1 } }
                    }
                }
            }
            guard !at.isEmpty || !left.isEmpty else { return }
            for (k, f) in layer.features.enumerated() where f.kind == .line && !isBridge(f) {
                let own = layer.lines[f.lines], part = left[Int32(k)]
                func isEnd(_ i: Int,
                           _ points: [SIMD2<Int32>]) -> Bool
                {
                    at[points[i]] == 1 || part != nil && !fronts
                        .contains(points[i]) && !own
                        .contains { r in tips(r).contains { layer.points[$0] == points[i] } }
                }
                func marks(_ lines: some Sequence<Range<Int>>, _ points: [SIMD2<Int32>]) -> [UInt8] {
                    lines.map { r in
                        r.count < 2 ? 0 : (isEnd(
                            r.lowerBound,
                            points
                        ) ? 1 : 0) + (isEnd(r.upperBound - 1, points) ? 2 : 0)
                    }
                }
                let all = part.map { marks($0.lines, $0.points) } ?? marks(own, layer.points)
                if all.contains(where: { $0 > 0 }) { ends[Int32(k)] = all }
            }
        }
    }

    /// Lines that end so much earlier, at the ends that are marked (`Read.ends`): with a round end they come to just where they came to before, and not half their width further, under the bridge that goes on there.
    nonisolated static func shortened(
        _ points: [SIMD2<Int32>],
        _ lines: some Sequence<Range<Int>>,
        _ ends: [UInt8],
        by: Double
    ) -> (points: [SIMD2<Int32>], lines: [Range<Int>]) {
        var out: [SIMD2<Int32>] = [], runs: [Range<Int>] = []
        for (n, r) in lines.enumerated() {
            var p = points[r].map { SIMD2<Double>($0) }
            let long = zip(p, p.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
            func cut() {
                // (a short one keeps a part of it)
                var rest = min(by, long * 0.4)
                while p.count > 2, case let l = simd_distance(p[0], p[1]), l <= rest { rest -= l; p.removeFirst() }
                let l = simd_distance(p[0], p[1])
                if l > 0 { p[0] += (p[1] - p[0]) * min(0.9, rest / l) }
            }
            if p.count > 1, n < ends.count {
                if ends[n] & 1 > 0 { cut() }
                if ends[n] & 2 > 0 { p.reverse(); cut(); p.reverse() }
            }
            runs.append(out.count ..< out.count + p.count)
            out += p.map { SIMD2<Int32>($0.rounded(.toNearestOrEven)) }
        }
        return (out, runs)
    }
    private struct Name: Hashable { var key: TileKey, relief: Bool }

    /// By whether it is the dark one; read when first needed.
    private var styles: [Bool: GroundStyle]
    private var read: [Name: Read] = [:]
    private var count = 0
    private static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    init(_ styles: [Bool: GroundStyle] = [:]) {
        self.styles = styles
    }

    /// Pixels of a page for a point of the flat map, and how much the map's zoom is below the page's level: a page is seen where one of its pixels covers one or two of
    /// the screen's, this is between the two.
    static let points = 1.5 * 2.0.squareRoot(), below = log2(points)

    /// A style of the flat map, as the app has it.
    static func file(_ name: String) -> Data? {
        let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "Data/Map") ?? Bundle.main
            .url(
                forResource: name,
                withExtension: "json"
            ) ?? folder?.appending(path: "\(name).json")
        return url.flatMap { try? Data(contentsOf: $0) }
    }

    private static func style(dark: Bool) -> GroundStyle? {
        guard let data = file(dark ? "ground-dark" : "ground-light") else { return nil }
        return try? GroundStyle(data).world(dark: dark)
    }
    /// Where the styles are when there is no app round this: tests and tools.
    nonisolated(unsafe) static var folder: URL?

    func map(
        _ page: TileKey,
        dark: Bool,
        decks: BridgeIndex? = nil,
        ropes: CablewayIndex? = nil,
        tunnels: TunnelIndex? = nil,
        base: TileBlob?,
        relief: TileBlob?,
        _ memory: GroundMaker.Memory
    ) -> Double {
        let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        if styles[dark] == nil { styles[dark] = Self.style(dark: dark) }
        guard let style = styles[dark] else { memset(
            memory.to,
            dark ? 0x15 : 0xF8,
            GroundPages.full * GroundPages.full * 4
        ); return 0 }
        count += 1
        let up = max(0, Int(page.level) - 14), key = GroundPages.parent(page, up: up)
        func open(_ blob: TileBlob?, _ isRelief: Bool) -> Read? {
            guard let blob else { return nil }
            let name = Name(key: key, relief: isRelief)
            if read[name] == nil { read[name] = VectorSource.tile(blob, names: style.names).map(Read.init) }
            read[name]?.used = count
            return read[name]
        }
        let tiles = ["base": open(base, false), "relief": open(relief, true)]
        if let decks, page.level >= BridgePart.level { tiles["base"]??.look(decks, tunnels, key) }
        // 4 parallel workers × 2 tiles = 8 parsed tiles across all workers, matching the original single-worker memory ceiling.
        while read.count > 2, let old = read.min(by: { $0.value.used < $1.value.used })?.key { read[old] = nil }
        Self.draw(
            page,
            up: up,
            style,
            dark,
            decks: page.level >= BridgePart.level ? decks : nil,
            ropes: page.level > GroundPages.cableways ? ropes : nil,
            memory.to
        ) { tiles[$0] ?? nil }
        Self.water(memory.to, style.water)
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9
    }

    /// Frees parsed vector tiles cached on this worker (called on memory pressure or backgrounding).
    func clear() {
        read = [:]
    }

    nonisolated private static func place(_ p: SIMD2<Int32>, _ tile: TileKey, _ extent: Int) -> CLLocationCoordinate2D {
        let n = Double(1 << Int(tile.level))
        return CLLocationCoordinate2D(
            latitude: atan(sinh(.pi * (1 - 2 * (Double(tile.y) + Double(p.y) / Double(extent)) / n))) * 180 / .pi,
            longitude: (Double(tile.x) + Double(p.x) / Double(extent)) / n * 360 - 180
        )
    }
    private static let hanging: Set<MapValue> = [.text("cable_car"), .text("chair_lift"), .text("gondola")]
    nonisolated private static func ways(_ f: VectorTile.Feature, _ layer: VectorTile.Layer) -> BridgeFile.Ways {
        [
            .text("rail"),
            .text("transit")
        ].contains(layer.value(f, "class")) ? .rails : [.roads, .paths]
    }

    /// What of a bridge of the flat map no deck carries, as ranges of the layer's points.
    nonisolated private static func bare(
        _ f: VectorTile.Feature,
        _ layer: VectorTile.Layer,
        _ decks: BridgeIndex,
        _ page: TileKey,
        _ up: Int
    ) -> [Range<Int>] {
        let tile = GroundPages.parent(page, up: up)
        func place(_ p: SIMD2<Int32>) -> CLLocationCoordinate2D {
            Self.place(p, tile, layer.extent)
        }
        if f.kind == .area {
            var isThere = false
            decks.each(at: place((f.low &+ f.high) / 2), room: 5) { _ in isThere = true }
            return isThere ? [] : f.lines.map { layer.lines[$0] }
        }
        let ways = ways(f, layer)
        return f.lines.flatMap { r in
            let points = layer.lines[r]
            guard points.count > 1 else { return [Range<Int>]() }
            return decks.bare(ways, points.count) { place(layer.points[points.lowerBound + $0]) }
                .map { $0.lowerBound + points.lowerBound ..< $0.upperBound + points.lowerBound }
        }
    }

    /// What of a cableway of the flat map no rope of the world goes along: the lifts beyond the border.
    /// - Parameter lines: its lines, or what a deck has left of them, as ranges of `all`
    private static func roped(
        _ lines: ArraySlice<Range<Int>>,
        of all: [SIMD2<Int32>],
        _ extent: Int,
        _ ropes: CablewayIndex,
        _ tile: TileKey
    ) -> [Range<Int>] {
        lines.filter { r in ropes.line(along: all[r].map { place($0, tile, extent) }) == nil }
    }

    private static func draw(
        _ page: TileKey,
        up: Int,
        _ style: GroundStyle,
        _ dark: Bool,
        decks: BridgeIndex?,
        ropes: CablewayIndex?,
        _ to: UnsafeMutableRawPointer,
        _ tile: (String) -> Read?
    ) {
        let n = GroundPages.full, side = Double(GroundPages.side), zoom = Double(page.level) - below,
            space = Self.srgbSpace
        guard let c = CGContext(
            data: to,
            width: n,
            height: n,
            bitsPerComponent: 8,
            bytesPerRow: n * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return }
        var colorCache: [SIMD4<Float>: CGColor] = [:]
        colorCache.reserveCapacity(32)
        @inline(__always) func colour(_ v: SIMD4<Float>) -> CGColor {
            if let cached = colorCache[v] { return cached }
            let made = CGColor(colorSpace: space, components: [CGFloat(v.x), CGFloat(v.y), CGFloat(v.z), CGFloat(v.w)])!
            colorCache[v] = made
            return made
        }
        c.setFillColor(colour(style.ground))
        c.fill(CGRect(x: 0, y: 0, width: n, height: n))
        // From the north-west down, as the tiles count.
        c.translateBy(x: 0, y: CGFloat(n))
        c.scaleBy(x: 1, y: -1)
        let times = Double(1 << up), cornerX = Double(Int(page.x) & (1 << up - 1)) * side - Double(GroundPages.margin)
        let cornerY = Double(Int(page.y) & (1 << up - 1)) * side - Double(GroundPages.margin), fullD = Double(n)
        var lastFillColor: SIMD4<Float>? = style.ground, lastStrokeColor: SIMD4<Float>? = nil, lastLineWidth = -1.0
        var lastDash: [CGFloat] = [], dashBuf: [CGFloat] = []
        dashBuf.reserveCapacity(8)
        // (metres of a pixel of this page)
        let metres = GroundPages.rect(page).width / side * LocalFrame
            .equatorM / cosh(.pi * (1 - 2 * (Double(page.y) + 0.5) / Double(1 << Int(page.level))))
        let zoomBits = zoom.bitPattern

        for (i, l) in style.layers.enumerated() where zoom >= l.least && zoom < l.most {
            if Task.isCancelled { return }
            guard let read = tile(l.source), let layer = read.tile.layers[l.from] else { continue }
            let isWay = decks != nil && l.from == "transportation", hasOpen = isWay && !read.open.isEmpty
            let kind = Read.Kind(dark: dark, hasOpen: hasOpen)
            let takes = read.takes[kind]?[i] ?? {
                let built = Self.buildTakes(l, layer: layer, read: read, zoom: zoom, hasOpen: hasOpen)
                read.takes[kind, default: [:]][i] = built
                return built
            }()
            guard !takes.isEmpty else { continue }
            let scale = side * times / Double(layer.extent), room = 40.0
            let pKey = Read.PaintKey(dark: dark, zoomBits: zoomBits, hasOpen: hasOpen)
            var pair: PaintMemoPair? = read.paintMemo[pKey]?[i]
            if let p = pair, p.isConstantSkip { continue }

            var lineStateSet = false
            let bend = l.bend / metres, tight = 3.0 / metres
            let ropes = l.from == "transportation" && l.name.contains("aerialway") ? ropes : nil
            let brunnelKey: UInt32? = (decks != nil && isWay && read.transportHasBridge(layer)) ? layer
                .keys["brunnel"] : nil
            @inline(__always) func at(_ p: SIMD2<Int32>) -> CGPoint {
                CGPoint(
                    x: Double(p.x) * scale - cornerX,
                    y: Double(p.y) * scale - cornerY
                )
            }

            // Pin shared polygon vertices, T-junctions, and tile-edge vertices on bent area layers (`water`, `landcover`)
            // so corner rounding softens real shorelines without tearing concave gaps where adjacent polygons meet.
            var pinned: Set<SIMD2<Int32>> = []
            if l.isArea, bend > 0.7 {
                var visible: [Int32] = []
                for n in takes {
                    let k = n < 0 ? ~n : n, f = layer.features[Int(k)]
                    let lowX = Double(f.low.x) * scale - cornerX, lowY = Double(f.low.y) * scale - cornerY
                    let highX = Double(f.high.x) * scale - cornerX, highY = Double(f.high.y) * scale - cornerY
                    if highX > -room, highY > -room, lowX < fullD + room, lowY < fullD + room { visible.append(k) }
                }
                if !visible.isEmpty { pinned = Self.pinnedAreaVertices(layer: layer, features: visible) }
            }
            // Batch consecutive same-color `water` polygons into a single fill pass so CoreGraphics never anti-aliases
            // background hairlines along shared water seams (which also preserves `alpha = 0xff` in `GroundDrawing.water`).
            let batchWater = l.isArea && l.from == "water"
            var waterBatch: CGMutablePath? = nil
            var waterBatchColor: SIMD4<Float>? = nil
            func flushWaterBatch() {
                guard let path = waterBatch, let color = waterBatchColor else { return }
                c.beginPath()
                c.addPath(path)
                if lastFillColor != color { c.setFillColor(colour(color)); lastFillColor = color }
                c.fillPath()
                waterBatch = nil
                waterBatchColor = nil
            }

            layer.tags.withUnsafeBufferPointer { tagsBuf in
                layer.values.withUnsafeBufferPointer { valsBuf in
                    let tagsP = tagsBuf.baseAddress, tagsCount = tagsBuf.count, valsCount = valsBuf.count
                    for n in takes {
                        let isOpen = n < 0, k = isOpen ? ~n : n, f = layer.features[Int(k)]
                        let lowX = Double(f.low.x) * scale - cornerX, lowY = Double(f.low.y) * scale - cornerY
                        let highX = Double(f.high.x) * scale - cornerX, highY = Double(f.high.y) * scale - cornerY
                        guard highX > -room, highY > -room, lowX < fullD + room, lowY < fullD + room else { continue }

                        if pair == nil {
                            let rules = Self.paintRules(l)
                            let main = RuleMemo<RawPaint>(rules: rules, zoom: zoom, layer: layer, isOpen: false)
                            let openM = hasOpen ? RuleMemo<RawPaint>(
                                rules: rules,
                                zoom: zoom,
                                layer: layer,
                                isOpen: true
                            ) : nil
                            let made = PaintMemoPair(main: main, open: openM)
                            read.paintMemo[pKey, default: [:]][i] = made; pair = made
                        }
                        let okTags = f.tags.lowerBound >= 0 && f.tags.upperBound <= tagsCount && f.tags.lowerBound <= f
                            .tags.upperBound
                        let safeLo = okTags ? f.tags.lowerBound : 0, safeHi = okTags ? f.tags.upperBound : 0

                        // (what a deck carries is painted on that; a bridge that is not drawn for itself stays in the picture, or the road would stop at the river)
                        var lines = layer.lines[f.lines], from = layer.points
                        if let decks, let bk = brunnelKey {
                            let bvi = Self.findVal(bk, tagsP, safeLo, safeHi, valsCount)
                            if bvi >= 0 && valsBuf[bvi] == .text("bridge") {
                                lines = bare(f, layer, decks, page, up)[...]
                                if lines.isEmpty { continue }
                            } else if let left = isOpen ? read.open[k] : read.left[k] {
                                (from, lines) = (left.points, left.lines[...]); if lines.isEmpty { continue }
                            }
                        } else if isWay, let left = isOpen ? read.open[k] : read.left[k] {
                            (from, lines) = (left.points, left.lines[...]); if lines.isEmpty { continue }
                        }
                        // (and what hangs in the air is not painted on the land)
                        if let ropes, Self.hanging.contains(layer.value(f, "class")) { lines = roped(
                            lines,
                            of: from,
                            layer.extent,
                            ropes,
                            GroundPages.parent(page, up: up)
                        )[...]; if lines.isEmpty { continue } }

                        let memo = (isOpen ? pair!.open : nil) ?? pair!.main
                        let rp = memo.get(f, tagsP: tagsP, tLo: safeLo, tHi: safeHi, valCount: valsCount) {
                            Self.evalRawPaint(
                                l,
                                GroundStyle.Scene(zoom: zoom, layer: layer, feature: f, isOpen: isOpen)
                            )
                        }
                        if rp.skip {
                            if pair!.isConstantSkip { break }
                            continue
                        }
                        var v = rp.colour, width = 0.0
                        if !l.isArea {
                            width = rp.baseWidth
                            if let wide = rp.metres { width = max(l.thinnest, wide / metres + l.more) }
                            if let inner = rp.roundInner { width = inner * points + l.more }
                            // (never thinner for it than a line that is still seen: from afar it stays as the flat map has it)
                            if let widest = l.widest { width = min(width, max(widest / metres, 1.8)) }
                            // (a soft line is as much lighter as it is wider)
                            if rp.blur > 1.5 { v.w *= Float(width / (width + rp.blur)) }
                            guard width > 0.05, v.w > 0.01 else { continue }
                            dashBuf.removeAll(keepingCapacity: true)
                            if let d = rp.dash { for num in d { dashBuf.append(CGFloat(max(0.1, num * width))) } }
                        }

                        // (a bridge goes on there: its road lies on the last metres of this one)
                        if isWay, !isOpen, !l.isArea, l.cap == "round", let ends = read.ends[k] {
                            let short = Self.shortened(from, lines, ends, by: width / 2 / scale)
                            (from, lines) = (short.points, short.lines[...])
                        }
                        if batchWater {
                            if waterBatchColor !=
                                v { flushWaterBatch(); waterBatch = CGMutablePath(); waterBatchColor = v }
                            let target = waterBatch!
                            for points in lines {
                                guard !points.isEmpty else { continue }
                                if bend > 0.7 {
                                    Self.bent(
                                        points,
                                        from,
                                        bend,
                                        tight: tight,
                                        isRing: f.kind == .area,
                                        target,
                                        pinned: pinned,
                                        at
                                    )
                                    if f.kind == .area { target.closeSubpath() }
                                } else {
                                    target.move(to: at(from[points.lowerBound]))
                                    var last = from[points.lowerBound]
                                    for j in points.dropFirst() {
                                        let p = from[j], d = p &- last
                                        if j < points.upperBound - 1,
                                           Double(max(d.x.magnitude, d.y.magnitude)) * scale < 0.35 { continue }
                                        target.addLine(to: at(p))
                                        last = p
                                    }
                                    if f.kind == .area { target.closeSubpath() }
                                }
                            }
                            continue
                        }
                        // (at a front a way ends as that does: not with a round end on the land behind it)
                        let walls = isWay && !l.isArea && l.cap == "round" ? read.walls[n] : nil, was = (
                            lineStateSet,
                            lastStrokeColor,
                            lastLineWidth,
                            lastDash
                        )
                        if let walls {
                            c.saveGState()
                            for w in walls { Self.clip(
                                c,
                                SIMD2(w.at.x * scale - cornerX, w.at.y * scale - cornerY),
                                w.inward,
                                width + 2,
                                page: fullD
                            ) }
                        }
                        c.beginPath()
                        let soft = bend > 0.7 ? CGMutablePath() : nil
                        for points in lines {
                            if let soft { Self.bent(
                                points,
                                from,
                                bend,
                                tight: tight,
                                isRing: f.kind == .area,
                                soft,
                                pinned: pinned,
                                at
                            ); if f.kind == .area { soft.closeSubpath() }; continue }
                            c.move(to: at(from[points.lowerBound]))
                            // (what is nearer than a third of a pixel is the same point)
                            var last = from[points.lowerBound]
                            for j in points.dropFirst() {
                                let p = from[j], d = p &- last
                                if j < points.upperBound - 1,
                                   Double(max(d.x.magnitude, d.y.magnitude)) * scale < 0.35 { continue }
                                c.addLine(to: at(p))
                                last = p
                            }
                            if f.kind == .area { c.closePath() }
                        }
                        if let soft { c.addPath(soft) }
                        if l.isArea {
                            if lastFillColor != v { c.setFillColor(colour(v)); lastFillColor = v }
                            c.fillPath()
                        } else {
                            if !lineStateSet {
                                lineStateSet = true
                                c.setLineCap(l.cap == "round" ? .round : l.cap == "square" ? .square : .butt)
                                c.setLineJoin(l.join == "round" ? .round : l.join == "bevel" ? .bevel : .miter)
                                c.setMiterLimit(2)
                            }
                            if lastStrokeColor != v { c.setStrokeColor(colour(v)); lastStrokeColor = v }
                            if lastLineWidth != width { c.setLineWidth(width); lastLineWidth = width }
                            if dashBuf != lastDash { c.setLineDash(phase: 0, lengths: dashBuf); lastDash = dashBuf }
                            c.strokePath()
                        }
                        if walls !=
                            nil { c.restoreGState(); (lineStateSet, lastStrokeColor, lastLineWidth, lastDash) = was }
                    }
                    flushWaterBatch()
                }
            }
        }
    }

    /// Nothing is painted right behind a front, over the width of a way: that is a line's round end.
    /// - Parameters:
    ///   - at, inward: pixels from the page's north-west corner, and the way in across the front
    private static func clip(
        _ c: CGContext,
        _ at: SIMD2<Double>,
        _ inward: SIMD2<Double>,
        _ width: Double,
        page: Double
    ) {
        let side = SIMD2(-inward.y, inward.x) * width * 1.5, deep = inward * width
        c.beginPath()
        c.addRect(CGRect(x: 0, y: 0, width: page, height: page))
        c
            .addLines(between: [at - side, at + side, at + side + deep, at - side + deep]
                .map { CGPoint(x: $0.x, y: $0.y) })
        c.closePath()
        c.clip(using: .evenOdd)
    }

    private static func buildTakes(
        _ l: GroundStyle.Layer,
        layer: VectorTile.Layer,
        read: Read,
        zoom: Double,
        hasOpen: Bool
    ) -> [Int32] {
        let features = layer.features
        let mainMemo = l.filter.map { RuleMemo<Bool>(rules: [$0], zoom: zoom, layer: layer, isOpen: false) }
        let openMemo = hasOpen ? l.filter
            .map { RuleMemo<Bool>(rules: [$0], zoom: zoom, layer: layer, isOpen: true) } : nil
        var list: [Int32] = []
        list.reserveCapacity((l.filter == nil && !l.isArea && !hasOpen) ? features.count : (features.count / 4))
        layer.tags.withUnsafeBufferPointer { tagsBuf in
            let tagsP = tagsBuf.baseAddress, tagsCount = tagsBuf.count, valCount = layer.values.count
            for k in 0 ..< features.count {
                let f = features[k]
                if l.isArea && f.kind != .area { continue }
                let ok = f.tags.lowerBound >= 0 && f.tags.upperBound <= tagsCount && f.tags.lowerBound <= f.tags
                    .upperBound
                let lo = ok ? f.tags.lowerBound : 0, hi = ok ? f.tags.upperBound : 0
                let keepMain = mainMemo?.get(f, tagsP: tagsP, tLo: lo, tHi: hi, valCount: valCount) {
                    l.filter!.value(GroundStyle.Scene(zoom: zoom, layer: layer, feature: f, isOpen: false)).isTrue
                } ?? true
                if keepMain { list.append(Int32(k)) }
                if !keepMain && !hasOpen && (mainMemo?.isConstant ?? false) { break }
                if hasOpen && read.open[Int32(k)] != nil {
                    let keepOpen = openMemo?.get(f, tagsP: tagsP, tLo: lo, tHi: hi, valCount: valCount) {
                        l.filter!.value(GroundStyle.Scene(zoom: zoom, layer: layer, feature: f, isOpen: true)).isTrue
                    } ?? true
                    if keepOpen { list.append(~Int32(k)) }
                }
            }
        }
        return list
    }

    // MARK: Rule memoization (calls GroundStyle.Rule.value on cache misses)

    nonisolated static func findVal(
        _ keyID: UInt32,
        _ tagsP: UnsafePointer<UInt32>?,
        _ tLo: Int,
        _ tHi: Int,
        _ valCount: Int
    ) -> Int {
        guard let p = tagsP else { return -1 }
        var i = tLo
        while i &+ 1 < tHi { if p[i] == keyID { let v = Int(p[i &+ 1]); return v < valCount ? v : -1 }; i &+= 2 }
        return -1
    }

    nonisolated struct RawPaint: Equatable {
        var skip = false
        var colour: SIMD4<Float> = .zero
        var baseWidth = 0.0, blur = 0.0
        var metres: Double? = nil, roundInner: Double? = nil
        var dash: [Double]? = nil
        static let skipped = RawPaint(skip: true)
    }

    private struct PaintMemoPair {
        let main: RuleMemo<RawPaint>, open: RuleMemo<RawPaint>?
        var isConstantSkip: Bool {
            main
                .isConstant && (main.cachedConstant?.skip ?? false) &&
                (open.map { $0.isConstant && ($0.cachedConstant?.skip ?? false) } ?? true)
        }
    }

    nonisolated static func paintRules(_ l: GroundStyle.Layer) -> [GroundStyle.Rule] {
        var rules = [l.colour, l.opacity]
        if !l.isArea {
            rules.append(l.width); rules.append(l.blur)
            if let d = l.dash { rules.append(d) }
            if let m = l.metres { rules.append(m) }
            if let r = l.round { if let f = r.filter { rules.append(f) }; rules.append(r.width) }
        }
        return rules
    }

    nonisolated static func evalRawPaint(_ l: GroundStyle.Layer, _ scene: GroundStyle.Scene) -> RawPaint {
        guard case var .colour(v) = l.colour.value(scene) else { return .skipped }
        v.w *= Float(l.opacity.value(scene).number ?? 1)
        guard v.w > 0.01 else { return .skipped }
        if l.isArea { return RawPaint(colour: v) }
        let baseWidth = (l.width.value(scene).number ?? 0) * points
        let wide = l.metres?.value(scene).number
        let roundInner: Double? = if let r = l.round, r.filter?.value(scene).isTrue ?? true,
                                     let inner = r.width.value(scene).number, inner > 0 { inner } else { nil }
        let blur = (l.blur.value(scene).number ?? 0) * points
        var dash: [Double]? = nil
        if case let .list(d)? = l.dash?.value(scene) { dash = d.compactMap(\.number) }
        return RawPaint(colour: v, baseWidth: baseWidth, blur: blur, metres: wide, roundInner: roundInner, dash: dash)
    }

    /// Memoizes `GroundStyle.Rule.value` by the tag value indices of only the keys the rules read (and `feature.kind` if `$type` is used).
    nonisolated final class RuleMemo<Value> {
        private struct Key8: Hashable { var a = SIMD4<Int32>(repeating: -1), b = SIMD4<Int32>(repeating: -1),
                                            kind: UInt8 = 0
        }
        private enum Mode: UInt8 { case constant, one, small, many }
        private static var maxFlatValues: Int { 256 }
        private static var maxDictEntries: Int { 4096 }

        private let mode: Mode, key0: UInt32, usesType: Bool
        private let keys: [UInt32], slots: [Int8]
        private var constVal: Value?
        private var flat: [Value?] = []
        private var dict8: [Key8: Value] = [:]
        private var dictN: [[Int32]: Value] = [:]

        var isConstant: Bool { mode == .constant }
        var cachedConstant: Value? { constVal }

        init(rules: [GroundStyle.Rule], zoom: Double, layer: VectorTile.Layer, isOpen: Bool) {
            var seenKeys: Set<UInt32> = [], collected: [UInt32] = [], needsType = false
            for r in rules { Self.collect(
                r,
                zoom: zoom,
                layer: layer,
                hideBrunnel: isOpen,
                seen: &seenKeys,
                keys: &collected,
                usesType: &needsType
            ) }
            (keys, usesType, key0) = (collected, needsType, collected.first ?? 0)
            if collected.isEmpty && !needsType {
                (mode, slots) = (.constant, [])
            } else if collected.count == 1 && !needsType && layer.values.count <= Self.maxFlatValues {
                (mode, slots, flat) = (.one, [], [Value?](repeating: nil, count: layer.values.count + 1))
            } else if collected.count <= 8 && (collected.isEmpty || Int(collected.max()!) < 64) {
                mode = .small
                if collected.isEmpty {
                    slots = []
                } else {
                    var s = [Int8](repeating: -1, count: Int(collected.max()!) + 1)
                    for (idx, kid) in collected.enumerated() { s[Int(kid)] = Int8(idx) }
                    slots = s
                }
            } else {
                (mode, slots) = (.many, [])
            }
        }

        private static func collect(
            _ rule: GroundStyle.Rule,
            zoom: Double,
            layer: VectorTile.Layer,
            hideBrunnel: Bool,
            seen: inout Set<UInt32>,
            keys: inout [UInt32],
            usesType: inout Bool
        ) {
            func walk(_ r: GroundStyle.Rule) {
                collect(
                    r,
                    zoom: zoom,
                    layer: layer,
                    hideBrunnel: hideBrunnel,
                    seen: &seen,
                    keys: &keys,
                    usesType: &usesType
                )
            }
            func walkCurve(_ list: [(Double, GroundStyle.Rule)]) {
                guard let first = list.first, let last = list.last else { return }
                if zoom <= first.0 { walk(first.1) }
                else if zoom >= last.0 { walk(last.1) }
                else {
                    let i = list.lastIndex { $0.0 <= zoom } ?? 0; walk(list[i].1); if i + 1 < list
                        .count { walk(list[i + 1].1) }
                }
            }
            switch rule {
            case .value, .zoom: break
            case .type: usesType = true
            case let .get(k), let .has(k):
                if !(hideBrunnel && k == "brunnel"), let kid = layer.keys[k],
                   seen.insert(kid).inserted { keys.append(kid) }
            case let .match(v, table, otherwise): walk(v); for r in table.values { walk(r) }; walk(otherwise)
            case let .choice(list, otherwise): for (test, v) in list { walk(test); walk(v) }; walk(otherwise)
            case let .steps(x, list):
                if case .zoom = x { if let active = (list.last { $0.0 <= zoom } ?? list.first)?.1 { walk(active) } }
                else { walk(x); for (_, r) in list { walk(r) } }
            case let .curve(x, _, list):
                if case .zoom = x { walkCurve(list) } else { walk(x); for (_, r) in list { walk(r) } }
            case let .bent(x, _, list):
                if case .zoom = x {
                    if let k = list.lastIndex(where: { $0.0 <= zoom }),
                       k + 1 < list.count { walk(list[k].1); walk(list[k + 1].1) } else { walkCurve(list) }
                } else { walk(x); for (_, r) in list { walk(r) } }
            case let .all(l), let .any(l), let .join(l): for r in l { walk(r) }
            case let .not(r), let .toNumber(r), let .toText(r), let .kind(r), let .length(r): walk(r)
            case let .equal(a, b), let .greater(a, b), let .rest(a, b): walk(a); walk(b)
            }
        }

        @inline(__always) func get(
            _ f: VectorTile.Feature,
            tagsP: UnsafePointer<UInt32>?,
            tLo: Int,
            tHi: Int,
            valCount: Int,
            compute: () -> Value
        ) -> Value {
            switch mode {
            case .constant:
                if let v = constVal { return v }
                let v = compute(); constVal = v; return v
            case .one:
                let slot = GroundDrawing.findVal(key0, tagsP, tLo, tHi, valCount) &+ 1
                if let v = flat[slot] { return v }
                let v = compute(); flat[slot] = v; return v
            case .small:
                var k = Key8(kind: usesType ? f.kind.rawValue : 0)
                if !slots.isEmpty, let p = tagsP {
                    let sc = slots.count
                    var seen: UInt8 = 0, i = tLo
                    while i &+ 1 < tHi {
                        let kid = Int(p[i])
                        if kid < sc {
                            let s = Int(slots[kid])
                            if s >= 0 {
                                let bit = UInt8(1) &<< UInt8(s)
                                if (seen & bit) == 0 {
                                    seen |= bit
                                    let vi = Int(p[i &+ 1]), val: Int32 = vi < valCount ? Int32(vi) : -1
                                    if s < 4 { k.a[s] = val } else { k.b[s &- 4] = val }
                                }
                            }
                        }
                        i &+= 2
                    }
                }
                if let v = dict8[k] { return v }
                let v = compute(); if dict8.count < Self.maxDictEntries { dict8[k] = v }; return v
            case .many:
                var key = [Int32](repeating: -1, count: keys.count + (usesType ? 1 : 0))
                for s in 0 ..< keys.count { key[s] = Int32(GroundDrawing.findVal(keys[s], tagsP, tLo, tHi, valCount)) }
                if usesType { key[keys.count] = Int32(f.kind.rawValue) }
                if let v = dictN[key] { return v }
                let v = compute(); if dictN.count < Self.maxDictEntries { dictN[key] = v }; return v
            }
        }
    }

    /// Area vertices that must remain sharp when rounding polygon corners: vertices shared by two or more polygons,
    /// tile-border vertices (`<= 0` or `>= extent`), and T-junction vertices lying within 2 MVT units of another polygon's edge.
    nonisolated static func pinnedAreaVertices(layer: VectorTile.Layer, features: [Int32]) -> Set<SIMD2<Int32>> {
        let extent = Int32(layer.extent), tol: Int64 = 2, tolSq = Double(tol * tol)
        var owner: [SIMD2<Int32>: Int32] = [:], pinned: Set<SIMD2<Int32>> = []
        owner.reserveCapacity(features.count * 16)
        for k in features {
            let f = layer.features[Int(k)]
            for r in layer.lines[f.lines] {
                for j in r {
                    let p = layer.points[j]
                    if p.x <= 0 || p.x >= extent || p.y <= 0 || p.y >= extent {
                        pinned.insert(p)
                    } else if let prev = owner[p] {
                        if prev != k { pinned.insert(p) }
                    } else {
                        owner[p] = k
                    }
                }
            }
        }
        guard features.count > 1 else { return pinned }
        // T-junction pass over bounding-box overlapping polygon pairs (using Int64/Double math to stay overflow-safe).
        func touchesSegment(_ p: SIMD2<Int32>, _ a: SIMD2<Int32>, _ b: SIMD2<Int32>) -> Bool {
            let px = Int64(p.x), py = Int64(p.y)
            let minX = Int64(min(a.x, b.x)) - tol, maxX = Int64(max(a.x, b.x)) + tol
            guard px >= minX, px <= maxX else { return false }
            let minY = Int64(min(a.y, b.y)) - tol, maxY = Int64(max(a.y, b.y)) + tol
            guard py >= minY, py <= maxY else { return false }
            let ab = SIMD2<Double>(Double(b.x) - Double(a.x), Double(b.y) - Double(a.y))
            let lenSq = simd_length_squared(ab)
            let ap = SIMD2<Double>(Double(p.x) - Double(a.x), Double(p.y) - Double(a.y))
            if lenSq < 1e-6 { return simd_length_squared(ap) <= tolSq }
            let t = max(0, min(1, simd_dot(ap, ab) / lenSq))
            let d = ap - ab * t
            return simd_length_squared(d) <= tolSq
        }
        func touchedSegment(_ p: SIMD2<Int32>, _ other: VectorTile.Feature,
                            _ work: inout Int) -> (SIMD2<Int32>, SIMD2<Int32>)?
        {
            for r in layer.lines[other.lines] where r.count >= 2 {
                var prev = layer.points[r.upperBound - 1]
                for j in r {
                    work += 1
                    if work > 40_000 { return nil }
                    let cur = layer.points[j]
                    if cur != prev, touchesSegment(p, prev, cur) { return (prev, cur) }
                    prev = cur
                }
            }
            return nil
        }
        var work = 0
        outer: for i in 0 ..< features.count {
            let ki = features[i], fi = layer.features[Int(ki)]
            for m in 0 ..< features.count where m != i {
                let km = features[m], fm = layer.features[Int(km)]
                guard Int64(fi.low.x) - tol <= Int64(fm.high.x), Int64(fi.high.x) + tol >= Int64(fm.low.x),
                      Int64(fi.low.y) - tol <= Int64(fm.high.y),
                      Int64(fi.high.y) + tol >= Int64(fm.low.y) else { continue }
                for r in layer.lines[fi.lines] {
                    for j in r {
                        let p = layer.points[j]
                        guard !pinned.contains(p),
                              Int64(p.x) >= Int64(fm.low.x) - tol, Int64(p.x) <= Int64(fm.high.x) + tol,
                              Int64(p.y) >= Int64(fm.low.y) - tol,
                              Int64(p.y) <= Int64(fm.high.y) + tol else { continue }
                        if let seg = touchedSegment(p, fm, &work) {
                            pinned.insert(p)
                            pinned.insert(seg.0)
                            pinned.insert(seg.1)
                        }
                        if work > 40_000 { break outer }
                    }
                }
            }
        }
        return pinned
    }

    /// A line or a ring whose corners are bends, of at most `bend` pixels before and after each; where it turns by more than some 75° of `tight`: that is a corner, and only its tip goes.
    /// Vertices in `pinned` stay sharp so adjacent area polygons never pull apart at shared seams or tile borders.
    nonisolated static func bent(
        _ range: Range<Int>,
        _ all: [SIMD2<Int32>],
        _ bend: Double,
        tight: Double,
        isRing: Bool,
        _ c: CGMutablePath,
        pinned: Set<SIMD2<Int32>> = [],
        _ at: (SIMD2<Int32>) -> CGPoint
    ) {
        guard range.count > (isRing ? 2 : 1) else { return }
        func point(_ i: Int) -> SIMD2<Double> {
            let p = at(all[i]); return SIMD2(p.x, p.y)
        }
        let first = point(range.lowerBound), n = range.count
        var a = isRing ? point(range.upperBound - 1) : first, p = isRing ? first : point(range.lowerBound + 1)
        let start = isRing ? (a + p) / 2 : first
        c.move(to: CGPoint(x: start.x, y: start.y))
        for j in (isRing ? 0 : 1) ..< (isRing ? n : n - 1) {
            let b = j + 1 < n ? point(range.lowerBound + j + 1) : first
            if !pinned.isEmpty, pinned.contains(all[range.lowerBound + j]) {
                c.addLine(to: CGPoint(x: p.x, y: p.y))
                (a, p) = (p, b)
                continue
            }
            let u = a - p, v = b - p, lu = simd_length(u), lv = simd_length(v)
            if lu < 0.3 || lv <
                0.3
            { if lv >= 0.3 || lu >= 0.3,
                 lu >= 0.3 { c.addLine(to: CGPoint(x: p.x, y: p.y)); a = p }; p = b; continue
            }
            let turn = -simd_dot(u, v) / (lu * lv), d = min(turn < 0.26 ? min(tight, bend) : bend, lu / 2, lv / 2)
            // (as good as straight on)
            if turn > 0.9999 || d < 0.4 { c.addLine(to: CGPoint(x: p.x, y: p.y)) } else {
                let from = p + u / lu * d, to = p + v / lv * d
                c.addLine(to: CGPoint(x: from.x, y: from.y))
                c.addQuadCurve(to: CGPoint(x: to.x, y: to.y), control: CGPoint(x: p.x, y: p.y))
            }
            (a, p) = (p, b)
        }
        if !isRing { c.addLine(to: CGPoint(x: p.x, y: p.y)) }
    }

    /// The fourth byte of each pixel says "water": those that have its colour, or are a step beside it, as along the seam of two areas that are filled together.
    private static func water(_ to: UnsafeMutableRawPointer, _ colour: SIMD4<Float>) {
        let n = GroundPages.full * GroundPages.full, px = to.bindMemory(to: UInt32.self, capacity: n)
        let c = SIMD3<UInt32>(SIMD3<Float>(colour.x, colour.y, colour.z) * 255 + 0.5), want = c.x << 16 | c.y << 8 | c.z
        // (red, green and blue at once: each is one less to two more, or a higher bit is set)
        for i in 0 ..<
            n { let v = px[i] & 0xffffff; px[i] = (v &+ 0x010101 &- want) & 0xfffcfcfc == 0 ? v | 0xff000000 : v }
    }

    @concurrent nonisolated static func photos(
        _ parts: [(blob: TileBlob, x: Int, y: Int)],
        _ memory: GroundMaker.Memory
    ) async -> Double {
        let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let n = GroundPages.full, m = GroundPages.margin, side = GroundPages.side / 2, to = memory.to
        memset(to, 0xF4, n * n * 4)
        guard let c = CGContext(
            data: to,
            width: n,
            height: n,
            bitsPerComponent: 8,
            bytesPerRow: n * 4,
            space: Self.srgbSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return 0 }
        c.interpolationQuality = .none
        c.setBlendMode(.copy)
        func draw(_ p: (blob: TileBlob, x: Int, y: Int)) {
            let data = p.blob.read(0, as: UInt8.self) { Data($0) }
            guard let s = PhotoSource.imageSource(data),
                  let image = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return }
            c.draw(image, in: CGRect(x: m + p.x * side, y: n - m - (p.y + 1) * side, width: side, height: side))
        }
        for p in parts where (0 ... 1).contains(p.x) && (0 ... 1).contains(p.y) { draw(p) }
        // The margin: the page's own edge drawn out, and over it the neighbours that are there.
        let px = to.bindMemory(to: UInt32.self, capacity: n * n)
        for y in m ..< n -
            m { for x in 0 ..< m { px[y * n + x] = px[y * n + m]; px[y * n + n - 1 - x] = px[y * n + n - 1 - m] } }
        for y in 0 ..< m { memcpy(px + y * n, px + m * n, n * 4); memcpy(
            px + (n - 1 - y) * n,
            px + (n - 1 - m) * n,
            n * 4
        ) }
        for p in parts where !(0 ... 1).contains(p.x) || !(0 ... 1).contains(p.y) { draw(p) }
        // (no water is known in a photo)
        for i in 0 ..< n * n { px[i] &= 0xffffff }
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9
    }
}
