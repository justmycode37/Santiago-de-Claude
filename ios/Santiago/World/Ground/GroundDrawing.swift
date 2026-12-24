import CoreGraphics
import CoreLocation
import Foundation
import ImageIO
import simd

/// Draws a page of the ground, away from the main thread.
actor GroundDrawing {
    /// A tile read, and which of its areas and lines each layer of the style takes: light and dark have layers of their own.
    private final class Read {
        let tile: VectorTile
        /// For the pages with and without bridges.
        struct Kind: Hashable { var dark: Bool, bare: Bool }
        var takes: [Kind: [Int: [Int32]]] = [:], used = 0
        struct Parts { var points: [SIMD2<Int32>] = [], lines: [Range<Int>] = [] }
        /// What the decks no map calls a bridge leave of roads and rails, by their number in "transportation", and the parts of underpasses below them, which are open.
        private(set) var left: [Int32: Parts] = [:], open: [Int32: Parts] = [:]
        private var isLookedAt = false
        init(_ t: VectorTile) { tile = t }

        func look(_ decks: BridgeIndex, _ key: TileKey) {
            guard !isLookedAt else { return }
            isLookedAt = true
            guard let layer = tile.layers["transportation"], case let cuts = decks.cuts(in: key), !cuts.isEmpty else { return }
            for (k, f) in layer.features.enumerated() where f.kind == .line {
                let kind = layer.value(f, "brunnel")
                if kind == .text("bridge") { continue }
                func at(_ r: Range<Int>) -> (Int) -> CLLocationCoordinate2D { { GroundDrawing.place(layer.points[r.lowerBound + $0], key, layer.extent) } }
                func add(_ p: ClosedRange<Double>, of r: Range<Int>, to out: inout Parts) {
                    guard r.count > 1 else { return }
                    let from = out.points.count
                    func add(_ v: Double) {
                        let i = min(r.count - 2, Int(v)), a = SIMD2<Double>(layer.points[r.lowerBound + i]), b = SIMD2<Double>(layer.points[r.lowerBound + i + 1]), q = a + (b - a) * (v - Double(i))
                        out.points.append(SIMD2<Int32>(q.rounded(.toNearestOrEven)))
                    }
                    add(p.lowerBound)
                    for i in stride(from: Int(p.lowerBound) + 1, to: Int(p.upperBound.rounded(.up)), by: 1) { out.points.append(layer.points[r.lowerBound + i]) }
                    add(p.upperBound)
                    out.lines.append(from..<out.points.count)
                }
                var rest = Parts(), isCut = false
                if kind == .text("tunnel") {
                    var free = Parts()
                    for r in layer.lines[f.lines] {
                        var from = 0.0
                        for p in decks.open(below: cuts, r.count, at(r)) {
                            if p.lowerBound > from { add(from...p.lowerBound, of: r, to: &rest) }
                            add(p, of: r, to: &free)
                            (from, isCut) = (p.upperBound, true)
                        }
                        if Double(r.count - 1) > from { add(from...Double(r.count - 1), of: r, to: &rest) }
                    }
                    if isCut { (left[Int32(k)], open[Int32(k)]) = (rest, free) }
                    continue
                }
                let ways = GroundDrawing.ways(f, layer)
                for r in layer.lines[f.lines] {
                    let parts = decks.left(ways, by: cuts, r.count, at(r))
                    isCut = isCut || parts != nil
                    for p in parts ?? [0...Double(r.count - 1)] { add(p, of: r, to: &rest) }
                }
                if isCut { left[Int32(k)] = rest }
            }
        }
    }
    private struct Name: Hashable { var key: TileKey, relief: Bool }

    /// By whether it is the dark one; read when first needed.
    private var styles: [Bool: GroundStyle]
    private var read: [Name: Read] = [:]
    private var count = 0
    private static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    init(_ styles: [Bool: GroundStyle] = [:]) { self.styles = styles }

    /// Pixels of a page for a point of the flat map, and how much the map's zoom is below the page's level: a page is seen where one of its pixels covers one or two of
    /// the screen's, this is between the two.
    static let points = 1.5 * 2.0.squareRoot(), below = log2(points)

    /// A style of the flat map, as the app has it.
    static func file(_ name: String) -> Data? {
        let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "Data/Map") ?? Bundle.main.url(forResource: name, withExtension: "json") ?? folder?.appending(path: "\(name).json")
        return url.flatMap { try? Data(contentsOf: $0) }
    }

    private static func style(dark: Bool) -> GroundStyle? {
        guard let data = file(dark ? "ground-dark" : "ground-light") else { return nil }
        return try? GroundStyle(data).world(dark: dark)
    }
    /// Where the styles are when there is no app round this: tests and tools.
    nonisolated(unsafe) static var folder: URL?

    func map(_ page: TileKey, dark: Bool, decks: BridgeIndex? = nil, base: TileBlob?, relief: TileBlob?, _ memory: GroundMaker.Memory) -> Double {
        let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        if styles[dark] == nil { styles[dark] = Self.style(dark: dark) }
        guard let style = styles[dark] else { memset(memory.to, dark ? 0x15 : 0xF8, GroundPages.full * GroundPages.full * 4); return 0 }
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
        if let decks, page.level >= BridgePart.level { tiles["base"]??.look(decks, key) }
        // 4 parallel workers × 2 tiles = 8 parsed tiles across all workers, matching the original single-worker memory ceiling.
        while read.count > 2, let old = read.min(by: { $0.value.used < $1.value.used })?.key { read[old] = nil }
        Self.draw(page, up: up, style, dark, decks: page.level >= BridgePart.level ? decks : nil, memory.to) { tiles[$0] ?? nil }
        Self.water(memory.to, style.water)
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9
    }

    /// Frees parsed vector tiles cached on this worker (called on memory pressure or backgrounding).
    func clear() { read = [:] }

    nonisolated private static func place(_ p: SIMD2<Int32>, _ tile: TileKey, _ extent: Int) -> CLLocationCoordinate2D {
        let n = Double(1 << Int(tile.level))
        return CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - 2 * (Double(tile.y) + Double(p.y) / Double(extent)) / n))) * 180 / .pi, longitude: (Double(tile.x) + Double(p.x) / Double(extent)) / n * 360 - 180)
    }
    nonisolated private static func ways(_ f: VectorTile.Feature, _ layer: VectorTile.Layer) -> BridgeFile.Ways { [.text("rail"), .text("transit")].contains(layer.value(f, "class")) ? .rails : [.roads, .paths] }

    /// What of a bridge of the flat map no deck carries, as ranges of the layer's points.
    private static func bare(_ f: VectorTile.Feature, _ layer: VectorTile.Layer, _ decks: BridgeIndex, _ page: TileKey, _ up: Int) -> [Range<Int>] {
        let tile = GroundPages.parent(page, up: up)
        func place(_ p: SIMD2<Int32>) -> CLLocationCoordinate2D { Self.place(p, tile, layer.extent) }
        if f.kind == .area {
            var isThere = false
            decks.each(at: place((f.low &+ f.high) / 2), room: 5) { _ in isThere = true }
            return isThere ? [] : f.lines.map { layer.lines[$0] }
        }
        let ways = ways(f, layer)
        return f.lines.flatMap { r in
            let points = layer.lines[r]
            guard points.count > 1 else { return [Range<Int>]() }
            return decks.bare(ways, points.count) { place(layer.points[points.lowerBound + $0]) }.map { $0.lowerBound + points.lowerBound..<$0.upperBound + points.lowerBound }
        }
    }

    private static func draw(_ page: TileKey, up: Int, _ style: GroundStyle, _ dark: Bool, decks: BridgeIndex?, _ to: UnsafeMutableRawPointer, _ tile: (String) -> Read?) {
        let n = GroundPages.full, side = Double(GroundPages.side), zoom = Double(page.level) - below, space = Self.srgbSpace
        guard let c = CGContext(data: to, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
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
        let cornerY = Double(Int(page.y) & (1 << up - 1)) * side - Double(GroundPages.margin)
        let fullD = Double(n)

        var lastFillColor: SIMD4<Float>? = style.ground
        var lastStrokeColor: SIMD4<Float>? = nil
        var lastLineWidth = -1.0
        var lastDash: [CGFloat] = []
        var dashBuf: [CGFloat] = []
        dashBuf.reserveCapacity(8)

        // (metres of a pixel of this page)
        let metres = GroundPages.rect(page).width / side * LocalFrame.equatorM / cosh(.pi * (1 - 2 * (Double(page.y) + 0.5) / Double(1 << Int(page.level))))
        for (i, l) in style.layers.enumerated() where zoom >= l.least && zoom < l.most {
            if Task.isCancelled { return }
            guard let read = tile(l.source), let layer = read.tile.layers[l.from] else { continue }
            let isWay = decks != nil && l.from == "transportation", kind = Read.Kind(dark: dark, bare: decks != nil)
            let takes = read.takes[kind]?[i] ?? {
                // (the open part of an underpass is a thing of its own beside the rest of it: `~k`)
                let list = layer.features.indices.flatMap { k -> [Int32] in
                    let f = layer.features[k]
                    if l.isArea, f.kind != .area { return [] }
                    return (isWay && read.open[Int32(k)] != nil ? [Int32(k), ~Int32(k)] : [Int32(k)]).filter { n in l.filter.map { $0.value(GroundStyle.Scene(zoom: zoom, layer: layer, feature: f, isOpen: n < 0)).isTrue } ?? true }
                }
                read.takes[kind, default: [:]][i] = list
                return list
            }()
            guard !takes.isEmpty else { continue }
            let scale = side * times / Double(layer.extent)
            if !l.isArea {
                c.setLineCap(l.cap == "round" ? .round : l.cap == "square" ? .square : .butt)
                c.setLineJoin(l.join == "round" ? .round : l.join == "bevel" ? .bevel : .miter)
                c.setMiterLimit(2)
            }
            let bend = l.bend / metres
            let useBend = bend > 0.7
            let tight = 3.0 / metres
            for n in takes {
                let isOpen = n < 0, k = isOpen ? ~n : n, f = layer.features[Int(k)]
                let lowX = Double(f.low.x) * scale - cornerX, lowY = Double(f.low.y) * scale - cornerY
                let highX = Double(f.high.x) * scale - cornerX, highY = Double(f.high.y) * scale - cornerY
                let room = 40.0
                guard highX > -room, highY > -room, lowX < fullD + room, lowY < fullD + room else { continue }
                // (what a deck carries is painted on that; a bridge that is not drawn for itself stays in the picture, or the road would stop at the river)
                var lines = layer.lines[f.lines], from = layer.points
                if let decks, isWay, layer.value(f, "brunnel") == .text("bridge") {
                    lines = bare(f, layer, decks, page, up)[...]
                    if lines.isEmpty { continue }
                } else if isWay, let left = isOpen ? read.open[k] : read.left[k] {
                    (from, lines) = (left.points, left.lines[...])
                    if lines.isEmpty { continue }
                }
                let scene = GroundStyle.Scene(zoom: zoom, layer: layer, feature: f, isOpen: isOpen)
                guard case var .colour(v) = l.colour.value(scene) else { continue }
                v.w *= Float(l.opacity.value(scene).number ?? 1)
                var width = 0.0
                if !l.isArea {
                    width = (l.width.value(scene).number ?? 0) * points
                    if let wide = l.metres?.value(scene).number { width = max(l.thinnest, wide / metres + l.more) }
                    if let r = l.round, r.filter?.value(scene).isTrue ?? true, let inner = r.width.value(scene).number, inner > 0 { width = inner * points + l.more }
                    // (never thinner for it than a line that is still seen: from afar it stays as the flat map has it)
                    if let widest = l.widest { width = min(width, max(widest / metres, 1.8)) }
                    // (a soft line is as much lighter as it is wider)
                    let blur = (l.blur.value(scene).number ?? 0) * points
                    if blur > 1.5 { v.w *= Float(width / (width + blur)) }
                    guard width > 0.05 else { continue }
                }
                guard v.w > 0.01 else { continue }

                var hasDash = false
                if !l.isArea {
                    dashBuf.removeAll(keepingCapacity: true)
                    if case let .list(d)? = l.dash?.value(scene) {
                        for item in d {
                            if let num = item.number { dashBuf.append(CGFloat(max(0.1, num * width))) }
                        }
                        hasDash = !dashBuf.isEmpty
                    }
                }

                let isRing = f.kind == .area
                let clipPad = max(40.0, (l.isArea ? 2.0 : width * 2.5) + (useBend ? bend : 0.0) + 4.0)
                let clipMin = -clipPad, clipMax = fullD + clipPad
                let checkSubBox = lines.count > 1

                c.beginPath()
                var anyEmitted = false
                from.withUnsafeBufferPointer { fromBuf in
                    guard let fromP = fromBuf.baseAddress else { return }
                    let fromCount = fromBuf.count
                    for pts in lines {
                        let lo = pts.lowerBound, hi = pts.upperBound
                        guard lo >= 0, hi <= fromCount, lo < hi else { continue }
                        if checkSubBox && !Self.subpathHitsBox(lo, hi, fromP, scale: scale, cornerX: cornerX, cornerY: cornerY, clipMin: clipMin, clipMax: clipMax) {
                            continue
                        }
                        if isRing {
                            if useBend {
                                if Self.emitBentRing(lo, hi, fromP, scale: scale, cornerX: cornerX, cornerY: cornerY, bend: bend, tight: tight, into: c) {
                                    c.closePath()
                                    anyEmitted = true
                                }
                            } else {
                                Self.emitStraightRing(lo, hi, fromP, scale: scale, cornerX: cornerX, cornerY: cornerY, into: c)
                                c.closePath()
                                anyEmitted = true
                            }
                        } else if useBend {
                            if Self.emitBentLineFull(lo, hi, fromP, scale: scale, cornerX: cornerX, cornerY: cornerY, bend: bend, tight: tight, into: c) {
                                anyEmitted = true
                            }
                        } else if !hasDash {
                            if Self.emitStraightLineClipped(lo, hi, fromP, scale: scale, cornerX: cornerX, cornerY: cornerY, clipMin: clipMin, clipMax: clipMax, into: c) {
                                anyEmitted = true
                            }
                        } else {
                            Self.emitStraightLineFull(lo, hi, fromP, scale: scale, cornerX: cornerX, cornerY: cornerY, into: c)
                            anyEmitted = true
                        }
                    }
                }
                guard anyEmitted else { continue }

                if l.isArea {
                    if lastFillColor != v {
                        c.setFillColor(colour(v))
                        lastFillColor = v
                    }
                    c.fillPath()
                } else {
                    if lastStrokeColor != v {
                        c.setStrokeColor(colour(v))
                        lastStrokeColor = v
                    }
                    if lastLineWidth != width {
                        c.setLineWidth(width)
                        lastLineWidth = width
                    }
                    if dashBuf != lastDash {
                        c.setLineDash(phase: 0, lengths: dashBuf)
                        lastDash = dashBuf
                    }
                    c.strokePath()
                }
            }
        }
    }

    @inline(__always)
    private static func subpathHitsBox(
        _ lo: Int, _ hi: Int, _ fromP: UnsafePointer<SIMD2<Int32>>,
        scale: Double, cornerX: Double, cornerY: Double, clipMin: Double, clipMax: Double
    ) -> Bool {
        var rMinX = Int32.max, rMaxX = Int32.min, rMinY = Int32.max, rMaxY = Int32.min
        var j = lo
        while j < hi {
            let p = fromP[j]
            if p.x < rMinX { rMinX = p.x }; if p.x > rMaxX { rMaxX = p.x }
            if p.y < rMinY { rMinY = p.y }; if p.y > rMaxY { rMaxY = p.y }
            j &+= 1
        }
        return Double(rMaxX) * scale - cornerX >= clipMin && Double(rMinX) * scale - cornerX <= clipMax
            && Double(rMaxY) * scale - cornerY >= clipMin && Double(rMinY) * scale - cornerY <= clipMax
    }

    @inline(__always)
    private static func emitStraightRing(
        _ lo: Int, _ hi: Int, _ fromP: UnsafePointer<SIMD2<Int32>>,
        scale: Double, cornerX: Double, cornerY: Double, into c: CGContext
    ) {
        let p0 = fromP[lo]
        c.move(to: CGPoint(x: Double(p0.x) * scale - cornerX, y: Double(p0.y) * scale - cornerY))
        var last = p0
        let lastIdx = hi &- 1
        var j = lo &+ 1
        while j < hi {
            let p = fromP[j]
            if j < lastIdx {
                let dx = (p.x &- last.x).magnitude, dy = (p.y &- last.y).magnitude
                if Double(dx > dy ? dx : dy) * scale < 0.35 { j &+= 1; continue }
            }
            c.addLine(to: CGPoint(x: Double(p.x) * scale - cornerX, y: Double(p.y) * scale - cornerY))
            last = p
            j &+= 1
        }
    }

    @inline(__always)
    private static func emitStraightLineFull(
        _ lo: Int, _ hi: Int, _ fromP: UnsafePointer<SIMD2<Int32>>,
        scale: Double, cornerX: Double, cornerY: Double, into c: CGContext
    ) {
        emitStraightRing(lo, hi, fromP, scale: scale, cornerX: cornerX, cornerY: cornerY, into: c)
    }

    /// Emits only segments of an unclosed undashed straight line whose bbox intersects `[clipMin, clipMax]^2`.
    /// Every artificial start/end lies strictly outside `[clipMin, clipMax]^2`, preserving exact pixels inside `[0, full)`.
    @inline(__always)
    private static func emitStraightLineClipped(
        _ lo: Int, _ hi: Int, _ fromP: UnsafePointer<SIMD2<Int32>>,
        scale: Double, cornerX: Double, cornerY: Double,
        clipMin: Double, clipMax: Double, into c: CGContext
    ) -> Bool {
        let p0 = fromP[lo]
        var last = p0
        var px = Double(p0.x) * scale - cornerX, py = Double(p0.y) * scale - cornerY
        let lastIdx = hi &- 1
        var j = lo &+ 1
        var inRun = false, emitted = false
        while j < hi {
            let p = fromP[j]
            if j < lastIdx {
                let dx = (p.x &- last.x).magnitude, dy = (p.y &- last.y).magnitude
                if Double(dx > dy ? dx : dy) * scale < 0.35 { j &+= 1; continue }
            }
            let qx = Double(p.x) * scale - cornerX, qy = Double(p.y) * scale - cornerY
            let hit = (px > qx ? px : qx) >= clipMin && (px < qx ? px : qx) <= clipMax
                   && (py > qy ? py : qy) >= clipMin && (py < qy ? py : qy) <= clipMax
            if hit {
                if !inRun {
                    c.move(to: CGPoint(x: px, y: py))
                    inRun = true
                }
                c.addLine(to: CGPoint(x: qx, y: qy))
                emitted = true
            } else {
                inRun = false
            }
            px = qx; py = qy; last = p
            j &+= 1
        }
        return emitted
    }

    private static func emitBentRing(
        _ lo: Int, _ hi: Int, _ all: UnsafePointer<SIMD2<Int32>>,
        scale: Double, cornerX: Double, cornerY: Double,
        bend: Double, tight: Double, into c: CGContext
    ) -> Bool {
        let n = hi - lo
        guard n > 2 else { return false }
        @inline(__always) func pt(_ idx: Int) -> SIMD2<Double> {
            let q = all[idx]
            return SIMD2(Double(q.x) * scale - cornerX, Double(q.y) * scale - cornerY)
        }
        let first = pt(lo)
        var a = pt(hi &- 1), p = first
        let start = (a + p) * 0.5
        c.move(to: CGPoint(x: start.x, y: start.y))
        let tightBend = min(tight, bend)
        for j in 0..<n {
            let b = j &+ 1 < n ? pt(lo &+ j &+ 1) : first
            let u = a - p, v = b - p, lu = simd_length(u), lv = simd_length(v)
            if lu < 0.3 || lv < 0.3 {
                if lu >= 0.3 { c.addLine(to: CGPoint(x: p.x, y: p.y)); a = p }
                p = b
                continue
            }
            let turn = -simd_dot(u, v) / (lu * lv), d = min(turn < 0.26 ? tightBend : bend, lu * 0.5, lv * 0.5)
            if turn > 0.9999 || d < 0.4 {
                c.addLine(to: CGPoint(x: p.x, y: p.y))
            } else {
                let from = p + u / lu * d, to = p + v / lv * d
                c.addLine(to: CGPoint(x: from.x, y: from.y))
                c.addQuadCurve(to: CGPoint(x: to.x, y: to.y), control: CGPoint(x: p.x, y: p.y))
            }
            (a, p) = (p, b)
        }
        return true
    }

    private static func emitBentLineFull(
        _ lo: Int, _ hi: Int, _ all: UnsafePointer<SIMD2<Int32>>,
        scale: Double, cornerX: Double, cornerY: Double,
        bend: Double, tight: Double, into c: CGContext
    ) -> Bool {
        let n = hi - lo
        guard n > 1 else { return false }
        @inline(__always) func pt(_ idx: Int) -> SIMD2<Double> {
            let q = all[idx]
            return SIMD2(Double(q.x) * scale - cornerX, Double(q.y) * scale - cornerY)
        }
        var a = pt(lo), p = pt(lo &+ 1)
        c.move(to: CGPoint(x: a.x, y: a.y))
        let tightBend = min(tight, bend)
        if n > 2 {
            for j in 1..<(n &- 1) {
                let b = pt(lo &+ j &+ 1)
                let u = a - p, v = b - p, lu = simd_length(u), lv = simd_length(v)
                if lu < 0.3 || lv < 0.3 {
                    if lu >= 0.3 { c.addLine(to: CGPoint(x: p.x, y: p.y)); a = p }
                    p = b
                    continue
                }
                let turn = -simd_dot(u, v) / (lu * lv), d = min(turn < 0.26 ? tightBend : bend, lu * 0.5, lv * 0.5)
                if turn > 0.9999 || d < 0.4 {
                    c.addLine(to: CGPoint(x: p.x, y: p.y))
                } else {
                    let from = p + u / lu * d, to = p + v / lv * d
                    c.addLine(to: CGPoint(x: from.x, y: from.y))
                    c.addQuadCurve(to: CGPoint(x: to.x, y: to.y), control: CGPoint(x: p.x, y: p.y))
                }
                (a, p) = (p, b)
            }
        }
        c.addLine(to: CGPoint(x: p.x, y: p.y))
        return true
    }

    /// A line or a ring whose corners are bends, of at most `bend` pixels before and after each; where it turns by more than some 75° of `tight`: that is a corner, and only its tip goes.
    nonisolated static func bent(_ range: Range<Int>, _ all: [SIMD2<Int32>], _ bend: Double, tight: Double, isRing: Bool, _ c: CGMutablePath, _ at: (SIMD2<Int32>) -> CGPoint) {
        guard range.count > (isRing ? 2 : 1) else { return }
        func point(_ i: Int) -> SIMD2<Double> { let p = at(all[i]); return SIMD2(p.x, p.y) }
        let first = point(range.lowerBound), n = range.count
        var a = isRing ? point(range.upperBound - 1) : first, p = isRing ? first : point(range.lowerBound + 1)
        let start = isRing ? (a + p) / 2 : first
        c.move(to: CGPoint(x: start.x, y: start.y))
        for j in (isRing ? 0 : 1)..<(isRing ? n : n - 1) {
            let b = j + 1 < n ? point(range.lowerBound + j + 1) : first
            let u = a - p, v = b - p, lu = simd_length(u), lv = simd_length(v)
            if lu < 0.3 || lv < 0.3 { if lv >= 0.3 || lu >= 0.3, lu >= 0.3 { c.addLine(to: CGPoint(x: p.x, y: p.y)); a = p }; p = b; continue }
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

    /// The fourth byte of each pixel says "water": those that have its colour.
    private static func water(_ to: UnsafeMutableRawPointer, _ colour: SIMD4<Float>) {
        let n = GroundPages.full * GroundPages.full, px = to.bindMemory(to: UInt32.self, capacity: n)
        let c = SIMD3<UInt32>(SIMD3<Float>(colour.x, colour.y, colour.z) * 255 + 0.5), want = c.x << 16 | c.y << 8 | c.z
        for i in 0..<n { let v = px[i] & 0xffffff; px[i] = v == want ? v | 0xff000000 : v }
    }

    @concurrent nonisolated static func photos(_ parts: [(blob: TileBlob, x: Int, y: Int)], _ memory: GroundMaker.Memory) async -> Double {
        let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let n = GroundPages.full, m = GroundPages.margin, side = GroundPages.side / 2, to = memory.to
        memset(to, 0xF4, n * n * 4)
        guard let c = CGContext(data: to, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return 0 }
        c.interpolationQuality = .none
        c.setBlendMode(.copy)
        func draw(_ p: (blob: TileBlob, x: Int, y: Int)) {
            let data = p.blob.read(0, as: UInt8.self) { Data($0) }
            guard let s = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return }
            c.draw(image, in: CGRect(x: m + p.x * side, y: n - m - (p.y + 1) * side, width: side, height: side))
        }
        for p in parts where (0...1).contains(p.x) && (0...1).contains(p.y) { draw(p) }
        // The margin: the page's own edge drawn out, and over it the neighbours that are there.
        let px = to.bindMemory(to: UInt32.self, capacity: n * n)
        for y in m..<n - m { for x in 0..<m { px[y * n + x] = px[y * n + m]; px[y * n + n - 1 - x] = px[y * n + n - 1 - m] } }
        for y in 0..<m { memcpy(px + y * n, px + m * n, n * 4); memcpy(px + (n - 1 - y) * n, px + (n - 1 - m) * n, n * 4) }
        for p in parts where !(0...1).contains(p.x) || !(0...1).contains(p.y) { draw(p) }
        // (no water is known in a photo)
        for i in 0..<n * n { px[i] &= 0xffffff }
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9
    }
}
