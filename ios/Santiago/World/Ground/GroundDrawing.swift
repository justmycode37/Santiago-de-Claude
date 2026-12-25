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
        /// For the pages with and without open underpasses.
        struct Kind: Hashable { var dark: Bool, hasOpen: Bool }
        struct BoundKey: Hashable { var dark: Bool, zoomBits: UInt64, hasOpen: Bool }
        var takes: [Kind: [Int: [Int32]]] = [:], used = 0
        var boundPaint: [BoundKey: [Int: BoundPaintPair]] = [:]
        var valueIndices: [String: ValueIndex] = [:]
        struct Parts { var points: [SIMD2<Int32>] = [], lines: [Range<Int>] = [] }
        /// What the decks no map calls a bridge leave of roads and rails, by their number in "transportation", and the parts of underpasses below them, which are open.
        private(set) var left: [Int32: Parts] = [:], open: [Int32: Parts] = [:]
        private var isLookedAt = false
        init(_ t: VectorTile) { tile = t }

        func valueIndex(for name: String, _ layer: VectorTile.Layer) -> ValueIndex {
            if let cached = valueIndices[name] { return cached }
            let made = ValueIndex(layer.values)
            valueIndices[name] = made
            return made
        }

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
        let cornerY = Double(Int(page.y) & (1 << up - 1)) * side - Double(GroundPages.margin), fullD = Double(n)
        var lastFillColor: SIMD4<Float>? = style.ground, lastStrokeColor: SIMD4<Float>? = nil, lastLineWidth = -1.0
        var lastDash: [CGFloat] = [], dashBuf: [CGFloat] = []
        dashBuf.reserveCapacity(8)
        // (metres of a pixel of this page)
        let metres = GroundPages.rect(page).width / side * LocalFrame.equatorM / cosh(.pi * (1 - 2 * (Double(page.y) + 0.5) / Double(1 << Int(page.level))))
        let zoomBits = zoom.bitPattern

        for (i, l) in style.layers.enumerated() where zoom >= l.least && zoom < l.most {
            if Task.isCancelled { return }
            guard let read = tile(l.source), let layer = read.tile.layers[l.from] else { continue }
            let isWay = decks != nil && l.from == "transportation", hasOpen = isWay && !read.open.isEmpty
            let kind = Read.Kind(dark: dark, hasOpen: hasOpen), valIdx = read.valueIndex(for: l.from, layer)
            let takes = read.takes[kind]?[i] ?? {
                let mf = l.filter.map { BoundRule.bind($0, zoom: zoom, layer: layer, valIdx: valIdx, hideBrunnel: false) }
                let of = hasOpen ? l.filter.map { BoundRule.bind($0, zoom: zoom, layer: layer, valIdx: valIdx, hideBrunnel: true) } : nil
                let built = Self.buildTakes(l, layer: layer, read: read, zoom: zoom, hasOpen: hasOpen, mainFilter: mf, openFilter: of)
                read.takes[kind, default: [:]][i] = built
                return built
            }()
            guard !takes.isEmpty else { continue }
            let scale = side * times / Double(layer.extent), room = 40.0
            let bKey = Read.BoundKey(dark: dark, zoomBits: zoomBits, hasOpen: hasOpen)
            var pair: BoundPaintPair? = read.boundPaint[bKey]?[i]
            if let p = pair, p.main.isZeroOpacity && (p.open?.isZeroOpacity ?? true) { continue }

            var lineStateSet = false
            let bend = l.bend / metres, tight = 3.0 / metres
            let brunnelKey: UInt32? = (decks != nil && isWay && valIdx.hasBridge) ? layer.keys["brunnel"] : nil
            @inline(__always) func at(_ p: SIMD2<Int32>) -> CGPoint { CGPoint(x: Double(p.x) * scale - cornerX, y: Double(p.y) * scale - cornerY) }

            layer.tags.withUnsafeBufferPointer { tagsBuf in
                layer.values.withUnsafeBufferPointer { valsBuf in
                    let tagsP = tagsBuf.baseAddress, tagsCount = tagsBuf.count, valsCount = valsBuf.count
                    for n in takes {
                        let isOpen = n < 0, k = isOpen ? ~n : n, f = layer.features[Int(k)]
                        let lowX = Double(f.low.x) * scale - cornerX, lowY = Double(f.low.y) * scale - cornerY
                        let highX = Double(f.high.x) * scale - cornerX, highY = Double(f.high.y) * scale - cornerY
                        guard highX > -room, highY > -room, lowX < fullD + room, lowY < fullD + room else { continue }

                        if pair == nil {
                            let main = BoundPaint(l, zoom: zoom, layer: layer, valIdx: valIdx, hideBrunnel: false)
                            let openB = hasOpen ? BoundPaint(l, zoom: zoom, layer: layer, valIdx: valIdx, hideBrunnel: true) : nil
                            let made = BoundPaintPair(main: main, open: openB)
                            read.boundPaint[bKey, default: [:]][i] = made; pair = made
                            if main.isZeroOpacity && (openB?.isZeroOpacity ?? true) { break }
                        }
                        let okTags = f.tags.lowerBound >= 0 && f.tags.upperBound <= tagsCount && f.tags.lowerBound <= f.tags.upperBound
                        let safeLo = okTags ? f.tags.lowerBound : 0, safeHi = okTags ? f.tags.upperBound : 0

                        // (what a deck carries is painted on that; a bridge that is not drawn for itself stays in the picture, or the road would stop at the river)
                        var lines = layer.lines[f.lines], from = layer.points
                        if let decks, let bk = brunnelKey {
                            let bvi = BoundRule.findVal(bk, tagsP, safeLo, safeHi, valsCount)
                            if bvi >= 0 && valsBuf[bvi] == .text("bridge") {
                                lines = bare(f, layer, decks, page, up)[...]
                                if lines.isEmpty { continue }
                            } else if let left = isOpen ? read.open[k] : read.left[k] {
                                (from, lines) = (left.points, left.lines[...]); if lines.isEmpty { continue }
                            }
                        } else if isWay, let left = isOpen ? read.open[k] : read.left[k] {
                            (from, lines) = (left.points, left.lines[...]); if lines.isEmpty { continue }
                        }

                        let bl = (isOpen ? pair!.open : nil) ?? pair!.main
                        let ctx = EvalCtx(f: f, layer: layer, zoom: zoom, isOpen: isOpen, tagsP: tagsP, tLo: safeLo, tHi: safeHi, vals: valsBuf)
                        guard case var .colour(v) = bl.colour.eval(ctx) else { continue }
                        v.w *= Float(bl.opacity.eval(ctx).number ?? 1)
                        var width = 0.0
                        if !l.isArea {
                            width = (bl.width.eval(ctx).number ?? 0) * points
                            if let wide = bl.metres?.eval(ctx).number { width = max(l.thinnest, wide / metres + l.more) }
                            if let rw = bl.roundWidth, bl.roundFilter?.eval(ctx).isTrue ?? true,
                               let inner = rw.eval(ctx).number, inner > 0 { width = inner * points + l.more }
                            // (never thinner for it than a line that is still seen: from afar it stays as the flat map has it)
                            if let widest = l.widest { width = min(width, max(widest / metres, 1.8)) }
                            // (a soft line is as much lighter as it is wider)
                            let blur = (bl.blur.eval(ctx).number ?? 0) * points
                            if blur > 1.5 { v.w *= Float(width / (width + blur)) }
                            guard width > 0.05 else { continue }
                        }
                        guard v.w > 0.01 else { continue }
                        if !l.isArea {
                            dashBuf.removeAll(keepingCapacity: true)
                            if let dRule = bl.dash, case let .list(d) = dRule.eval(ctx) {
                                for item in d { if let num = item.number { dashBuf.append(CGFloat(max(0.1, num * width))) } }
                            }
                        }

                        c.beginPath()
                        let soft = bend > 0.7 ? CGMutablePath() : nil
                        for points in lines {
                            if let soft { Self.bent(points, from, bend, tight: tight, isRing: f.kind == .area, soft, at); if f.kind == .area { soft.closeSubpath() }; continue }
                            c.move(to: at(from[points.lowerBound]))
                            // (what is nearer than a third of a pixel is the same point)
                            var last = from[points.lowerBound]
                            for j in points.dropFirst() {
                                let p = from[j], d = p &- last
                                if j < points.upperBound - 1, Double(max(abs(d.x), abs(d.y))) * scale < 0.35 { continue }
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
                    }
                }
            }
        }
    }

    private static func buildTakes(_ l: GroundStyle.Layer, layer: VectorTile.Layer, read: Read, zoom: Double, hasOpen: Bool, mainFilter: BoundRule?, openFilter: BoundRule?) -> [Int32] {
        if case let .constant(v)? = mainFilter, !v.isTrue, (!hasOpen || { if case let .constant(ov)? = openFilter { !ov.isTrue } else { false } }()) { return [] }
        let features = layer.features
        var list: [Int32] = []
        list.reserveCapacity((mainFilter == nil && !l.isArea && !hasOpen) ? features.count : (features.count / 4))
        layer.tags.withUnsafeBufferPointer { tagsBuf in
            layer.values.withUnsafeBufferPointer { valsBuf in
                let tagsP = tagsBuf.baseAddress, tagsCount = tagsBuf.count
                for k in 0..<features.count {
                    let f = features[k]
                    if l.isArea && f.kind != .area { continue }
                    let ok = f.tags.lowerBound >= 0 && f.tags.upperBound <= tagsCount && f.tags.lowerBound <= f.tags.upperBound
                    let lo = ok ? f.tags.lowerBound : 0, hi = ok ? f.tags.upperBound : 0
                    if mainFilter?.eval(EvalCtx(f: f, layer: layer, zoom: zoom, isOpen: false, tagsP: tagsP, tLo: lo, tHi: hi, vals: valsBuf)).isTrue ?? true { list.append(Int32(k)) }
                    if hasOpen && read.open[Int32(k)] != nil, openFilter?.eval(EvalCtx(f: f, layer: layer, zoom: zoom, isOpen: true, tagsP: tagsP, tLo: lo, tHi: hi, vals: valsBuf)).isTrue ?? true { list.append(~Int32(k)) }
                }
            }
        }
        return list
    }

    // MARK: Pre-bound style rules

    private struct ValueIndex {
        /// MapValue -> unique index in `layer.values`, or `-1` if duplicated.
        let map: [MapValue: Int32], count: Int, hasNone: Bool, hasBridge: Bool
        init(_ values: [MapValue]) {
            var m: [MapValue: Int32] = [:], foundNone = false, foundBridge = false
            m.reserveCapacity(values.count)
            for (i, v) in values.enumerated() {
                if v == .none { foundNone = true } else if v == .text("bridge") { foundBridge = true }
                m[v] = m[v] == nil ? Int32(i) : -1
            }
            (map, count, hasNone, hasBridge) = (m, values.count, foundNone, foundBridge)
        }
    }

    private struct BoundPaintPair { let main: BoundPaint, open: BoundPaint? }

    private struct BoundPaint {
        let colour, opacity, width, blur: BoundRule
        let dash, metres, roundFilter, roundWidth: BoundRule?
        let isZeroOpacity: Bool
        init(_ l: GroundStyle.Layer, zoom: Double, layer: VectorTile.Layer, valIdx: ValueIndex, hideBrunnel: Bool) {
            func b(_ r: GroundStyle.Rule) -> BoundRule { BoundRule.bind(r, zoom: zoom, layer: layer, valIdx: valIdx, hideBrunnel: hideBrunnel) }
            (colour, opacity) = (b(l.colour), b(l.opacity))
            if l.isArea { (width, blur, dash, metres, roundFilter, roundWidth) = (.constant(.number(0)), .constant(.number(0)), nil, nil, nil, nil) }
            else { (width, blur, dash, metres, roundFilter, roundWidth) = (b(l.width), b(l.blur), l.dash.map(b), l.metres.map(b), l.round?.filter.map(b), l.round.map { b($0.width) }) }
            if case let .constant(op) = opacity, (op.number ?? 1) <= 0.01 { isZeroOpacity = true }
            else if case let .constant(.colour(col)) = colour, col.w <= 0.01 { isZeroOpacity = true }
            else { isZeroOpacity = false }
        }
    }

    private struct EvalCtx {
        let f: VectorTile.Feature, layer: VectorTile.Layer, zoom: Double, isOpen: Bool
        let tagsP: UnsafePointer<UInt32>?, tLo: Int, tHi: Int, vals: UnsafeBufferPointer<MapValue>
    }

    private indirect enum BoundRule {
        case constant(MapValue), get(UInt32), has(UInt32), eq(UInt32, Int32, BoundRule, BoundRule)
        case lut(UInt32, [MapValue], MapValue), match(UInt32, [Int32], Int32, [BoundRule])
        case typeMask(UInt8), lerp(BoundRule, BoundRule, Double)
        case all([BoundRule]), any([BoundRule]), not(BoundRule), equal(BoundRule, BoundRule), fallback(GroundStyle.Rule)

        private static let maxLUTValues = 256
        var isConstant: Bool { if case .constant = self { true } else { false } }
        var isGuaranteedFlag: Bool {
            switch self { case .has, .typeMask, .all, .any, .not, .equal: true; case let .constant(v): if case .flag = v { true } else { false }; default: false }
        }

        @inline(__always) static func findVal(_ keyID: UInt32, _ tagsP: UnsafePointer<UInt32>?, _ tLo: Int, _ tHi: Int, _ valCount: Int) -> Int {
            guard let p = tagsP else { return -1 }
            var i = tLo
            while i &+ 1 < tHi { if p[i] == keyID { let v = Int(p[i &+ 1]); return v < valCount ? v : -1 }; i &+= 2 }
            return -1
        }

        static func bind(_ rule: GroundStyle.Rule, zoom: Double, layer: VectorTile.Layer, valIdx: ValueIndex, hideBrunnel: Bool) -> BoundRule {
            func b(_ r: GroundStyle.Rule) -> BoundRule { bind(r, zoom: zoom, layer: layer, valIdx: valIdx, hideBrunnel: hideBrunnel) }
            switch rule {
            case let .value(v): return .constant(v)
            case .zoom: return .constant(.number(zoom))
            case let .get(k):
                return (hideBrunnel && k == "brunnel") ? .constant(.none) : (layer.keys[k].map(BoundRule.get) ?? .constant(.none))
            case let .has(k):
                guard !(hideBrunnel && k == "brunnel"), let keyID = layer.keys[k] else { return .constant(.flag(false)) }
                if !valIdx.hasNone { return .has(keyID) }
                return valIdx.count <= maxLUTValues ? .lut(keyID, layer.values.map { .flag($0 != .none) }, .flag(false)) : .not(.equal(.get(keyID), .constant(.none)))
            case let .not(sub):
                let r = b(sub)
                if case let .constant(v) = r { return .constant(.flag(!v.isTrue)) }
                if case let .typeMask(m) = r { return .typeMask(m ^ 0b1110) }
                if case let .lut(k, t, m) = r { return .lut(k, t.map { .flag(!$0.isTrue) }, .flag(!m.isTrue)) }
                return .not(r)
            case let .all(list):
                var out: [BoundRule] = []
                for sub in list {
                    let r = b(sub)
                    if case let .constant(v) = r { if !v.isTrue { return .constant(.flag(false)) }; continue }
                    out.append(r)
                }
                return out.isEmpty ? .constant(.flag(true)) : (out.count == 1 && out[0].isGuaranteedFlag ? out[0] : .all(out))
            case let .any(list):
                var out: [BoundRule] = []
                for sub in list {
                    let r = b(sub)
                    if case let .constant(v) = r { if v.isTrue { return .constant(.flag(true)) }; continue }
                    out.append(r)
                }
                return out.isEmpty ? .constant(.flag(false)) : (out.count == 1 && out[0].isGuaranteedFlag ? out[0] : .any(out))
            case let .equal(a, rhs):
                let ba = b(a), bb = b(rhs)
                if case let .constant(va) = ba, case let .constant(vb) = bb { return .constant(.flag(va == vb)) }
                func mask(_ v: MapValue) -> UInt8 { guard case let .text(s) = v else { return 0 }; return s == "Point" ? 2 : s == "LineString" ? 4 : s == "Polygon" ? 8 : 0 }
                if case .type = a, case let .constant(vb) = bb { return .typeMask(mask(vb)) }
                if case .type = rhs, case let .constant(va) = ba { return .typeMask(mask(va)) }
                func eqKey(_ k: UInt32, _ t: MapValue) -> BoundRule {
                    if t == .none {
                        if !valIdx.hasNone { return .not(.has(k)) }
                        return valIdx.count <= maxLUTValues ? .lut(k, layer.values.map { .flag($0 == .none) }, .flag(true)) : .equal(.get(k), .constant(.none))
                    }
                    guard let idx = valIdx.map[t] else { return .constant(.flag(false)) }
                    if idx >= 0 { return .eq(k, idx, .constant(.flag(true)), .constant(.flag(false))) }
                    return valIdx.count <= maxLUTValues ? .lut(k, layer.values.map { .flag($0 == t) }, .flag(false)) : .equal(.get(k), .constant(t))
                }
                if case let .get(k) = ba, case let .constant(t) = bb { return eqKey(k, t) }
                if case let .get(k) = bb, case let .constant(t) = ba { return eqKey(k, t) }
                return .equal(ba, bb)
            case let .steps(x, list):
                guard case let .constant(xv) = b(x) else { return .fallback(rule) }
                let at = xv.number ?? 0
                return (list.last { $0.0 <= at } ?? list.first).map { b($0.1) } ?? .constant(.none)
            case let .curve(x, base, list):
                guard let first = list.first, let last = list.last else { return .constant(.none) }
                guard case let .constant(xv) = b(x) else { return .fallback(rule) }
                let at = xv.number ?? 0
                if at <= first.0 { return b(first.1) }
                if at >= last.0 { return b(last.1) }
                let i = list.lastIndex { $0.0 <= at } ?? 0, (a, s) = (list[i], list[i + 1]), wide = s.0 - a.0
                let t = base == 1 ? (at - a.0) / wide : (pow(base, at - a.0) - 1) / (pow(base, wide) - 1)
                return mergeLerp(b(a.1), b(s.1), t)
            case let .match(x, table, otherwise):
                let bx = b(x)
                if case let .constant(xv) = bx { return b(table[xv] ?? otherwise) }
                if case let .get(k) = bx { return bindMatchKey(k, origRule: rule, table: table, otherwise: otherwise, zoom: zoom, layer: layer, valIdx: valIdx, hideBrunnel: hideBrunnel) }
                return .fallback(rule)
            default:
                return .fallback(rule)
            }
        }

        private static func bindMatchKey(
            _ k: UInt32, origRule: GroundStyle.Rule, table: [MapValue: GroundStyle.Rule], otherwise: GroundStyle.Rule,
            zoom: Double, layer: VectorTile.Layer, valIdx: ValueIndex, hideBrunnel: Bool
        ) -> BoundRule {
            func b(_ r: GroundStyle.Rule) -> BoundRule { bind(r, zoom: zoom, layer: layer, valIdx: valIdx, hideBrunnel: hideBrunnel) }
            var hits: [(idx: Int32, key: MapValue, rule: GroundStyle.Rule)] = []
            for (tk, tr) in table { if let idx = valIdx.map[tk] { hits.append((idx, tk, tr)) } }
            let noneRule = table[.none]
            if hits.isEmpty && noneRule == nil { return b(otherwise) }
            if hits.count == 1 && noneRule == nil && hits[0].idx >= 0 {
                let bh = b(hits[0].rule), bm = b(otherwise)
                if case let .constant(hv) = bh, case let .constant(mv) = bm, hv == mv { return .constant(mv) }
                return .eq(k, hits[0].idx, bh, bm)
            }
            guard valIdx.count <= maxLUTValues else { return .fallback(origRule) }
            let bOther = b(otherwise), bMiss = noneRule.map(b) ?? bOther
            var boundHits: [(idx: Int32, key: MapValue, rule: BoundRule)] = []
            boundHits.reserveCapacity(hits.count)
            var allConst = bOther.isConstant && bMiss.isConstant
            for h in hits { let br = b(h.rule); if !br.isConstant { allConst = false }; boundHits.append((h.idx, h.key, br)) }
            let n = valIdx.count
            if allConst, case let .constant(ov) = bOther, case let .constant(mv) = bMiss {
                var tableOut = [MapValue](repeating: ov, count: n), allSame = (ov == mv)
                for h in boundHits {
                    guard case let .constant(bv) = h.rule else { continue }
                    if allSame && bv != mv { allSame = false }
                    if h.idx >= 0 { tableOut[Int(h.idx)] = bv } else { for vi in 0..<n where layer.values[vi] == h.key { tableOut[vi] = bv } }
                }
                return allSame ? .constant(mv) : .lut(k, tableOut, mv)
            }
            var branches: [BoundRule] = [bOther]
            let missIdx: Int32 = noneRule != nil ? { branches.append(bMiss); return 1 }() : 0
            var idxLUT = [Int32](repeating: 0, count: n)
            for h in boundHits {
                let bi = Int32(branches.count); branches.append(h.rule)
                if h.idx >= 0 { idxLUT[Int(h.idx)] = bi } else { for vi in 0..<n where layer.values[vi] == h.key { idxLUT[vi] = bi } }
            }
            return .match(k, idxLUT, missIdx, branches)
        }

        private static func mergeLerp(_ ba: BoundRule, _ bb: BoundRule, _ t: Double) -> BoundRule {
            if case let .constant(va) = ba, case let .constant(vb) = bb { return .constant(evalLerp(va, vb, t)) }
            if case let .lut(ka, la, ma) = ba, case let .lut(kb, lb, mb) = bb, ka == kb, la.count == lb.count {
                return .lut(ka, (0..<la.count).map { evalLerp(la[$0], lb[$0], t) }, evalLerp(ma, mb, t))
            }
            if case let .lut(ka, la, ma) = ba, case let .constant(vb) = bb { return .lut(ka, la.map { evalLerp($0, vb, t) }, evalLerp(ma, vb, t)) }
            if case let .constant(va) = ba, case let .lut(kb, lb, mb) = bb { return .lut(kb, lb.map { evalLerp(va, $0, t) }, evalLerp(va, mb, t)) }
            return .lerp(ba, bb, t)
        }

        @inline(__always) private static func evalLerp(_ a: MapValue, _ b: MapValue, _ t: Double) -> MapValue {
            switch (a, b) {
            case let (.number(p), .number(q)): return .number(p + (q - p) * t)
            case let (.colour(p), .colour(q)): return .colour(p + (q - p) * Float(t))
            default: return a
            }
        }

        func eval(_ c: EvalCtx) -> MapValue {
            switch self {
            case let .constant(v): return v
            case let .get(k): let vi = Self.findVal(k, c.tagsP, c.tLo, c.tHi, c.vals.count); return vi >= 0 ? c.vals[vi] : .none
            case let .has(k): return .flag(Self.findVal(k, c.tagsP, c.tLo, c.tHi, c.vals.count) >= 0)
            case let .eq(k, idx, hit, miss):
                return (Self.findVal(k, c.tagsP, c.tLo, c.tHi, c.vals.count) == Int(idx) ? hit : miss).eval(c)
            case let .lut(k, table, miss):
                let vi = Self.findVal(k, c.tagsP, c.tLo, c.tHi, c.vals.count); return vi >= 0 ? table[vi] : miss
            case let .match(k, idxLUT, miss, branches):
                let vi = Self.findVal(k, c.tagsP, c.tLo, c.tHi, c.vals.count)
                return branches[Int(vi >= 0 ? idxLUT[vi] : miss)].eval(c)
            case let .typeMask(m): return .flag((m & (1 << c.f.kind.rawValue)) != 0)
            case let .lerp(a, b, t): return Self.evalLerp(a.eval(c), b.eval(c), t)
            case let .all(l): for r in l where !r.eval(c).isTrue { return .flag(false) }; return .flag(true)
            case let .any(l): for r in l where r.eval(c).isTrue { return .flag(true) }; return .flag(false)
            case let .not(r): return .flag(!r.eval(c).isTrue)
            case let .equal(a, b): return .flag(a.eval(c) == b.eval(c))
            case let .fallback(orig): return orig.value(GroundStyle.Scene(zoom: c.zoom, layer: c.layer, feature: c.f, isOpen: c.isOpen))
            }
        }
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
        guard let c = CGContext(data: to, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: Self.srgbSpace,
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
