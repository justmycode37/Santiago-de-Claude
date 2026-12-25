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
        struct Takes {
            static let chunkShift = 6 // 64 features per skip chunk
            let indices: [Int32]
            /// Per-chunk union bbox in tile coordinates: (minX, minY, maxX, maxY).
            let chunks: [SIMD4<Int32>]
        }
        var takes: [Kind: [Int: Takes]] = [:], used = 0
        var boundPaint: [BoundKey: [Int: BoundPaintPair]] = [:]
        var valueIndices: [String: ValueIndex] = [:]
        struct Parts { var points: [SIMD2<Int32>] = [], lines: [Range<Int>] = [] }
        /// What the decks no map calls a bridge leave of roads and rails, by their number in "transportation", and the parts of underpasses below them, which are open.
        private(set) var left: [Int32: Parts] = [:], open: [Int32: Parts] = [:]
        private var lookedDeckFingerprint: UInt64? = nil
        var bareDeckFingerprint: UInt64? = nil
        var bareCache: [Int32: [Range<Int>]] = [:]
        init(_ t: VectorTile) { tile = t }

        func valueIndex(for name: String, _ layer: VectorTile.Layer) -> ValueIndex {
            if let cached = valueIndices[name] { return cached }
            let made = ValueIndex(layer.values)
            valueIndices[name] = made
            return made
        }

        func look(_ decks: BridgeIndex, _ key: TileKey) {
            let fp = decks.file.fingerprint
            guard lookedDeckFingerprint != fp else { return }
            if lookedDeckFingerprint != nil {
                left.removeAll(keepingCapacity: true); open.removeAll(keepingCapacity: true)
                takes = takes.filter { !$0.key.hasOpen }; boundPaint = boundPaint.filter { !$0.key.hasOpen }
            }
            lookedDeckFingerprint = fp
            guard let layer = tile.layers["transportation"], case let cuts = decks.cuts(in: key), !cuts.isEmpty else { return }
            let filePieces = decks.file.pieces, filePoints = decks.file.points
            var allMinX = Int32.max, allMinY = Int32.max, allMaxX = Int32.min, allMaxY = Int32.min
            var hasOpenBelow = false
            for ci in cuts {
                let piece = filePieces[ci]
                if piece.isOpenBelow { hasOpenBelow = true }
                var lx = Int32.max, ly = Int32.max, hx = Int32.min, hy = Int32.min
                for j in piece.points {
                    let pt = filePoints[j]
                    if pt.x < lx { lx = pt.x }; if pt.x > hx { hx = pt.x }
                    if pt.y < ly { ly = pt.y }; if pt.y > hy { hy = pt.y }
                }
                let room = Double(piece.width) / 2 + BridgeIndex.beside.rails
                let padX = Int32(room / 0.019) &+ 2, padY = Int32(room / 0.0278) &+ 2
                allMinX = min(allMinX, lx &- padX); allMinY = min(allMinY, ly &- padY)
                allMaxX = max(allMaxX, hx &+ padX); allMaxY = max(allMaxY, hy &+ padY)
            }
            let brunnelKey = layer.keys["brunnel"], classKey = layer.keys["class"]
            var coordsBuf: [CLLocationCoordinate2D] = []
            for (k, f) in layer.features.enumerated() where f.kind == .line {
                let kind = layer.value(f, brunnelKey)
                if kind == .text("bridge") { continue }
                let isTunnel = kind == .text("tunnel")
                if isTunnel && !hasOpenBelow { continue }
                let pNW = GroundDrawing.place(f.low, key, layer.extent), pSE = GroundDrawing.place(f.high, key, layer.extent)
                guard allMinX <= GroundDrawing.clampInt32(pSE.longitude * 4e6) &+ 2,
                      allMaxX >= GroundDrawing.clampInt32(pNW.longitude * 4e6) &- 2,
                      allMinY <= GroundDrawing.clampInt32(pNW.latitude * 4e6) &+ 2,
                      allMaxY >= GroundDrawing.clampInt32(pSE.latitude * 4e6) &- 2 else { continue }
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
                func project(_ r: Range<Int>) {
                    coordsBuf.removeAll(keepingCapacity: true)
                    coordsBuf.reserveCapacity(r.count)
                    for idx in r { coordsBuf.append(GroundDrawing.place(layer.points[idx], key, layer.extent)) }
                }
                var rest = Parts(), isCut = false
                if isTunnel {
                    var free = Parts()
                    for r in layer.lines[f.lines] {
                        project(r)
                        var from = 0.0
                        for p in decks.open(below: cuts, r.count, { coordsBuf[$0] }) {
                            if p.lowerBound > from { add(from...p.lowerBound, of: r, to: &rest) }
                            add(p, of: r, to: &free)
                            (from, isCut) = (p.upperBound, true)
                        }
                        if Double(r.count - 1) > from { add(from...Double(r.count - 1), of: r, to: &rest) }
                    }
                    if isCut { (left[Int32(k)], open[Int32(k)]) = (rest, free) }
                    continue
                }
                let cls = layer.value(f, classKey)
                let ways: BridgeFile.Ways = (cls == .text("rail") || cls == .text("transit")) ? .rails : [.roads, .paths]
                for r in layer.lines[f.lines] {
                    project(r)
                    let parts = decks.left(ways, by: cuts, r.count, { coordsBuf[$0] })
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
    private static func bare(_ k: Int32, _ f: VectorTile.Feature, _ layer: VectorTile.Layer, _ read: Read, _ decks: BridgeIndex, _ tile: TileKey) -> [Range<Int>] {
        let fp = decks.file.fingerprint
        if read.bareDeckFingerprint != fp { read.bareDeckFingerprint = fp; read.bareCache.removeAll(keepingCapacity: true) }
        if let cached = read.bareCache[k] { return cached }
        let out: [Range<Int>]
        if f.kind == .area {
            var isThere = false
            decks.each(at: Self.place((f.low &+ f.high) / 2, tile, layer.extent), room: 5) { _ in isThere = true }
            out = isThere ? [] : f.lines.map { layer.lines[$0] }
        } else {
            let ways = ways(f, layer)
            var result: [Range<Int>] = [], coordsBuf: [CLLocationCoordinate2D] = []
            for r in f.lines {
                let points = layer.lines[r]
                guard points.count > 1 else { continue }
                coordsBuf.removeAll(keepingCapacity: true); coordsBuf.reserveCapacity(points.count)
                for idx in points { coordsBuf.append(Self.place(layer.points[idx], tile, layer.extent)) }
                for part in decks.bare(ways, points.count, { coordsBuf[$0] }) {
                    result.append((part.lowerBound + points.lowerBound)..<(part.upperBound + points.lowerBound))
                }
            }
            out = result
        }
        read.bareCache[k] = out
        return out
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
        var lastFillColor: SIMD4<Float>? = nil
        if style.ground.w >= 1.0 && style.ground.x.isFinite && style.ground.y.isFinite && style.ground.z.isFinite {
            let r = UInt32(max(0, min(255, Int((style.ground.x * 255 + 0.5).rounded(.down)))))
            let g = UInt32(max(0, min(255, Int((style.ground.y * 255 + 0.5).rounded(.down)))))
            let b = UInt32(max(0, min(255, Int((style.ground.z * 255 + 0.5).rounded(.down)))))
            var bg: UInt32 = 0xff00_0000 | (r << 16) | (g << 8) | b
            memset_pattern4(to, &bg, n * n * 4)
        } else {
            c.setFillColor(colour(style.ground))
            c.fill(CGRect(x: 0, y: 0, width: n, height: n))
            lastFillColor = style.ground
        }
        // From the north-west down, as the tiles count.
        c.translateBy(x: 0, y: CGFloat(n))
        c.scaleBy(x: 1, y: -1)
        let times = Double(1 << up), cornerX = Double(Int(page.x) & (1 << up - 1)) * side - Double(GroundPages.margin)
        let cornerY = Double(Int(page.y) & (1 << up - 1)) * side - Double(GroundPages.margin), fullD = Double(n)

        var lastStrokeColor: SIMD4<Float>? = nil, lastLineWidth = -1.0, lastDash: [CGFloat] = [], dashBuf: [CGFloat] = []
        dashBuf.reserveCapacity(8)
        // (metres of a pixel of this page)
        let metres = GroundPages.rect(page).width / side * LocalFrame.equatorM / cosh(.pi * (1 - 2 * (Double(page.y) + 0.5) / Double(1 << Int(page.level))))
        let zoomBits = zoom.bitPattern, parentKey = GroundPages.parent(page, up: up)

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
            guard !takes.indices.isEmpty else { continue }
            let scale = side * times / Double(layer.extent), layerRoom = l.isArea ? 2.0 : 40.0
            let minTX = Self.clampInt32(floor((cornerX - layerRoom) / scale) - 1), maxTX = Self.clampInt32(ceil((cornerX + fullD + layerRoom) / scale) + 1)
            let minTY = Self.clampInt32(floor((cornerY - layerRoom) / scale) - 1), maxTY = Self.clampInt32(ceil((cornerY + fullD + layerRoom) / scale) + 1)

            let bKey = Read.BoundKey(dark: dark, zoomBits: zoomBits, hasOpen: hasOpen)
            var pair: BoundPaintPair? = read.boundPaint[bKey]?[i]
            var mainConst = pair?.main.constantPaint(l, metres: metres), openConst = pair?.open?.constantPaint(l, metres: metres)
            if let p = pair, mainConst?.hidden == true, p.open == nil || openConst?.hidden == true { continue }

            var lineStateSet = false
            let bend = l.bend / metres, useBend = bend > 0.7, tight = 3.0 / metres
            let brunnelKey: UInt32? = (decks != nil && isWay && valIdx.hasBridge) ? layer.keys["brunnel"] : nil
            let indices = takes.indices, chunks = takes.chunks, totalTakes = indices.count

            layer.tags.withUnsafeBufferPointer { tagsBuf in
                layer.values.withUnsafeBufferPointer { valsBuf in
                    let tagsP = tagsBuf.baseAddress, tagsCount = tagsBuf.count, valsCount = valsBuf.count
                    var ci = 0
                    chunksLoop: while ci < chunks.count {
                        let ch = chunks[ci]
                        if ch.z >= minTX && ch.w >= minTY && ch.x <= maxTX && ch.y <= maxTY {
                            let start = ci << Read.Takes.chunkShift, end = min(totalTakes, start &+ (1 << Read.Takes.chunkShift))
                            var ti = start
                            while ti < end {
                                let n = indices[ti]; ti &+= 1
                                let isOpen = n < 0, k = isOpen ? ~n : n, f = layer.features[Int(k)]
                                guard f.high.x >= minTX, f.high.y >= minTY, f.low.x <= maxTX, f.low.y <= maxTY else { continue }
                                let lowX = Double(f.low.x) * scale - cornerX, lowY = Double(f.low.y) * scale - cornerY
                                let highX = Double(f.high.x) * scale - cornerX, highY = Double(f.high.y) * scale - cornerY
                                guard highX > -layerRoom, highY > -layerRoom, lowX < fullD + layerRoom, lowY < fullD + layerRoom else { continue }

                                if pair == nil {
                                    let main = BoundPaint(l, zoom: zoom, layer: layer, valIdx: valIdx, hideBrunnel: false)
                                    let openB = hasOpen ? BoundPaint(l, zoom: zoom, layer: layer, valIdx: valIdx, hideBrunnel: true) : nil
                                    let made = BoundPaintPair(main: main, open: openB)
                                    read.boundPaint[bKey, default: [:]][i] = made
                                    pair = made; mainConst = main.constantPaint(l, metres: metres); openConst = openB?.constantPaint(l, metres: metres)
                                    if mainConst?.hidden == true && (openB == nil || openConst?.hidden == true) { break chunksLoop }
                                }
                                let tLo = f.tags.lowerBound, tHi = f.tags.upperBound
                                let okTags = tLo >= 0 && tHi <= tagsCount && tLo <= tHi
                                let safeLo = okTags ? tLo : 0, safeHi = okTags ? tHi : 0

                                var v: SIMD4<Float>, width = 0.0, hasDash = false
                                if let cp = isOpen ? openConst : mainConst {
                                    if cp.hidden { continue }
                                    v = cp.color; width = cp.width
                                    if !l.isArea {
                                        dashBuf.removeAll(keepingCapacity: true)
                                        if !cp.dash.isEmpty { dashBuf.append(contentsOf: cp.dash); hasDash = true }
                                    }
                                } else {
                                    let bl = (isOpen ? pair!.open : nil) ?? pair!.main
                                    guard case var .colour(col) = bl.colour.eval(f, layer, zoom, isOpen, tagsP, safeLo, safeHi, valsBuf) else { continue }
                                    col.w *= Float(bl.opacity.eval(f, layer, zoom, isOpen, tagsP, safeLo, safeHi, valsBuf).number ?? 1)
                                    if !l.isArea {
                                        width = (bl.width.eval(f, layer, zoom, isOpen, tagsP, safeLo, safeHi, valsBuf).number ?? 0) * points
                                        if let wide = bl.metres?.eval(f, layer, zoom, isOpen, tagsP, safeLo, safeHi, valsBuf).number { width = max(l.thinnest, wide / metres + l.more) }
                                        if let rw = bl.roundWidth, bl.roundFilter?.eval(f, layer, zoom, isOpen, tagsP, safeLo, safeHi, valsBuf).isTrue ?? true,
                                           let inner = rw.eval(f, layer, zoom, isOpen, tagsP, safeLo, safeHi, valsBuf).number, inner > 0 { width = inner * points + l.more }
                                        if let widest = l.widest { width = min(width, max(widest / metres, 1.8)) }
                                        let blur = (bl.blur.eval(f, layer, zoom, isOpen, tagsP, safeLo, safeHi, valsBuf).number ?? 0) * points
                                        if blur > 1.5 { col.w *= Float(width / (width + blur)) }
                                        guard width > 0.05 else { continue }
                                    }
                                    guard col.w > 0.01 else { continue }
                                    v = col
                                    if !l.isArea {
                                        dashBuf.removeAll(keepingCapacity: true)
                                        if let dRule = bl.dash, case let .list(d) = dRule.eval(f, layer, zoom, isOpen, tagsP, safeLo, safeHi, valsBuf) {
                                            for item in d { if let num = item.number { dashBuf.append(CGFloat(max(0.1, num * width))) } }
                                            hasDash = !dashBuf.isEmpty
                                        }
                                    }
                                }

                                let hitPad = l.isArea ? 2.0 : width * 1.5 + 3.0
                                guard highX + hitPad >= 0.0, lowX - hitPad < fullD, highY + hitPad >= 0.0, lowY - hitPad < fullD else { continue }

                                // (what a deck carries is painted on that; a bridge that is not drawn for itself stays in the picture, or the road would stop at the river)
                                var lines = layer.lines[f.lines], from = layer.points
                                if let decks, let bk = brunnelKey {
                                    let bvi = BoundRule.findVal(bk, tagsP, safeLo, safeHi, valsCount)
                                    if bvi >= 0 && valsBuf[bvi] == .text("bridge") {
                                        lines = bare(k, f, layer, read, decks, parentKey)[...]
                                        if lines.isEmpty { continue }
                                    } else if let left = isOpen ? read.open[k] : read.left[k] {
                                        (from, lines) = (left.points, left.lines[...]); if lines.isEmpty { continue }
                                    }
                                } else if isWay, let left = isOpen ? read.open[k] : read.left[k] {
                                    (from, lines) = (left.points, left.lines[...]); if lines.isEmpty { continue }
                                }

                                let isRing = f.kind == .area
                                let clipPad = max(40.0, (l.isArea ? 2.0 : width * 2.5) + (useBend ? bend : 0.0) + 4.0)
                                let clipMin = -clipPad, clipMax = fullD + clipPad, checkSubBox = lines.count > 1
                                let segCheck = !isRing && (useBend || hasDash)
                                let sMinX = segCheck ? Self.clampInt32(floor((cornerX - hitPad) / scale) - 1) : 0
                                let sMaxX = segCheck ? Self.clampInt32(ceil((cornerX + fullD + hitPad) / scale) + 1) : 0
                                let sMinY = segCheck ? Self.clampInt32(floor((cornerY - hitPad) / scale) - 1) : 0
                                let sMaxY = segCheck ? Self.clampInt32(ceil((cornerY + fullD + hitPad) / scale) + 1) : 0

                                c.beginPath()
                                var anyEmitted = false
                                from.withUnsafeBufferPointer { fromBuf in
                                    guard let fromP = fromBuf.baseAddress else { return }
                                    let fromCount = fromBuf.count
                                    for pts in lines {
                                        let lo = pts.lowerBound, hi = pts.upperBound
                                        guard lo >= 0, hi <= fromCount, lo < hi else { continue }
                                        if segCheck && !Self.lineSegmentsHitBox(lo, hi, fromP, minTX: sMinX, maxTX: sMaxX, minTY: sMinY, maxTY: sMaxY) { continue }
                                        if !segCheck && checkSubBox && !Self.subpathHitsBox(lo, hi, fromP, scale: scale, cornerX: cornerX, cornerY: cornerY, clipMin: clipMin, clipMax: clipMax) { continue }
                                        if useBend {
                                            if Self.emitBent(lo, hi, fromP, scale: scale, cornerX: cornerX, cornerY: cornerY, bend: bend, tight: tight, isRing: isRing, into: c) {
                                                if isRing { c.closePath() }
                                                anyEmitted = true
                                            }
                                        } else if !isRing && !hasDash {
                                            if Self.emitStraightClipped(lo, hi, fromP, scale: scale, cornerX: cornerX, cornerY: cornerY, clipMin: clipMin, clipMax: clipMax, into: c) {
                                                anyEmitted = true
                                            }
                                        } else {
                                            Self.emitStraightFull(lo, hi, fromP, scale: scale, cornerX: cornerX, cornerY: cornerY, into: c)
                                            if isRing { c.closePath() }
                                            anyEmitted = true
                                        }
                                    }
                                }
                                guard anyEmitted else { continue }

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
                        ci &+= 1
                    }
                }
            }
        }
    }

    @inline(__always) nonisolated private static func clampInt32(_ v: Double) -> Int32 {
        if !v.isFinite { return v < 0 ? .min : .max }
        return v <= Double(Int32.min) ? .min : v >= Double(Int32.max) ? .max : Int32(v)
    }

    private static func buildTakes(
        _ l: GroundStyle.Layer, layer: VectorTile.Layer, read: Read, zoom: Double, hasOpen: Bool,
        mainFilter: BoundRule?, openFilter: BoundRule?
    ) -> Read.Takes {
        if case let .constant(v)? = mainFilter, !v.isTrue, (!hasOpen || { if case let .constant(ov)? = openFilter { !ov.isTrue } else { false } }()) {
            return Read.Takes(indices: [], chunks: [])
        }
        let features = layer.features
        var list: [Int32] = [], chunks: [SIMD4<Int32>] = []
        let est = (mainFilter == nil && !l.isArea && !hasOpen) ? features.count : (features.count / 4)
        list.reserveCapacity(est); chunks.reserveCapacity((est >> Read.Takes.chunkShift) + 1)
        var cMinX = Int32.max, cMinY = Int32.max, cMaxX = Int32.min, cMaxY = Int32.min, inChunk = 0
        @inline(__always) func push(_ idx: Int32, _ f: VectorTile.Feature) {
            list.append(idx)
            if f.low.x < cMinX { cMinX = f.low.x }; if f.low.y < cMinY { cMinY = f.low.y }
            if f.high.x > cMaxX { cMaxX = f.high.x }; if f.high.y > cMaxY { cMaxY = f.high.y }
            inChunk &+= 1
            if inChunk == (1 << Read.Takes.chunkShift) {
                chunks.append(SIMD4(cMinX, cMinY, cMaxX, cMaxY))
                (cMinX, cMinY, cMaxX, cMaxY, inChunk) = (.max, .max, .min, .min, 0)
            }
        }
        layer.tags.withUnsafeBufferPointer { tagsBuf in
            layer.values.withUnsafeBufferPointer { valsBuf in
                let tagsP = tagsBuf.baseAddress, tagsCount = tagsBuf.count
                for k in 0..<features.count {
                    let f = features[k]
                    if l.isArea && f.kind != .area { continue }
                    let tLo = f.tags.lowerBound, tHi = f.tags.upperBound
                    let ok = tLo >= 0 && tHi <= tagsCount && tLo <= tHi
                    let safeLo = ok ? tLo : 0, safeHi = ok ? tHi : 0
                    if mainFilter?.eval(f, layer, zoom, false, tagsP, safeLo, safeHi, valsBuf).isTrue ?? true { push(Int32(k), f) }
                    if hasOpen && read.open[Int32(k)] != nil, openFilter?.eval(f, layer, zoom, true, tagsP, safeLo, safeHi, valsBuf).isTrue ?? true { push(~Int32(k), f) }
                }
            }
        }
        if inChunk > 0 { chunks.append(SIMD4(cMinX, cMinY, cMaxX, cMaxY)) }
        return Read.Takes(indices: list, chunks: chunks)
    }

    // MARK: Pre-bound style rules

    private struct ValueIndex {
        /// MapValue -> unique index in `layer.values`, or `-1` if duplicated.
        let map: [MapValue: Int32], count: Int, hasNone: Bool, hasBridge: Bool
        init(_ values: [MapValue]) {
            count = values.count
            var m: [MapValue: Int32] = [:], foundNone = false, foundBridge = false
            m.reserveCapacity(values.count)
            for i in 0..<values.count {
                let v = values[i]
                if v == .none { foundNone = true } else if v == .text("bridge") { foundBridge = true }
                m[v] = m[v] == nil ? Int32(i) : -1
            }
            (map, hasNone, hasBridge) = (m, foundNone, foundBridge)
        }
    }

    private struct BoundPaintPair { let main: BoundPaint, open: BoundPaint? }
    private struct ConstPaint { let hidden: Bool, color: SIMD4<Float>, width: Double, dash: [CGFloat] }

    private struct BoundPaint {
        let colour, opacity, width, blur: BoundRule
        let dash, metres, roundFilter, roundWidth: BoundRule?
        let allPaintConstant: Bool

        init(_ l: GroundStyle.Layer, zoom: Double, layer: VectorTile.Layer, valIdx: ValueIndex, hideBrunnel: Bool) {
            func b(_ r: GroundStyle.Rule) -> BoundRule { BoundRule.bind(r, zoom: zoom, layer: layer, valIdx: valIdx, hideBrunnel: hideBrunnel) }
            (colour, opacity) = (b(l.colour), b(l.opacity))
            if l.isArea {
                (width, blur, dash, metres, roundFilter, roundWidth) = (.constant(.number(0)), .constant(.number(0)), nil, nil, nil, nil)
                allPaintConstant = colour.isConstant && opacity.isConstant
            } else {
                (width, blur) = (b(l.width), b(l.blur))
                (dash, metres) = (l.dash.map(b), l.metres.map(b))
                (roundFilter, roundWidth) = (l.round?.filter.map(b), l.round.map { b($0.width) })
                allPaintConstant = colour.isConstant && opacity.isConstant && width.isConstant && blur.isConstant
                    && (dash?.isConstant ?? true) && (metres?.isConstant ?? true) && (roundFilter?.isConstant ?? true) && (roundWidth?.isConstant ?? true)
            }
        }

        func constantPaint(_ l: GroundStyle.Layer, metres mPerPx: Double) -> ConstPaint? {
            guard allPaintConstant else { return nil }
            guard case var .constant(.colour(col)) = colour else { return ConstPaint(hidden: true, color: .zero, width: 0, dash: []) }
            if case let .constant(op) = opacity { col.w *= Float(op.number ?? 1) }
            var w = 0.0, dOut: [CGFloat] = []
            if !l.isArea {
                if case let .constant(wv) = width { w = (wv.number ?? 0) * GroundDrawing.points }
                if case let .constant(mv)? = metres, let wide = mv.number { w = max(l.thinnest, wide / mPerPx + l.more) }
                if case let .constant(rwv)? = roundWidth, { if case let .constant(rfv)? = roundFilter { rfv.isTrue } else { true } }(), let inner = rwv.number, inner > 0 {
                    w = inner * GroundDrawing.points + l.more
                }
                if let widest = l.widest { w = min(w, max(widest / mPerPx, 1.8)) }
                if case let .constant(bv) = blur { let b = (bv.number ?? 0) * GroundDrawing.points; if b > 1.5 { col.w *= Float(w / (w + b)) } }
                guard w > 0.05 else { return ConstPaint(hidden: true, color: .zero, width: 0, dash: []) }
                if case let .constant(.list(d))? = dash { dOut = d.compactMap(\.number).map { CGFloat(max(0.1, $0 * w)) } }
            }
            guard col.w > 0.01 else { return ConstPaint(hidden: true, color: .zero, width: 0, dash: []) }
            return ConstPaint(hidden: false, color: col, width: w, dash: dOut)
        }
    }

    private indirect enum BoundRule {
        case constant(MapValue), get(UInt32), has(UInt32)
        case eq(UInt32, Int32, BoundRule, BoundRule)
        case lut(UInt32, [MapValue], MapValue)
        case match(UInt32, [Int32], Int32, [BoundRule])
        case typeMask(UInt8), lerp(BoundRule, BoundRule, Double)
        case all([BoundRule]), any([BoundRule]), not(BoundRule)
        case equal(BoundRule, BoundRule), greater(BoundRule, BoundRule)
        case choice([(BoundRule, BoundRule)], BoundRule), fallback(GroundStyle.Rule)

        private static let maxLUTValues = 256
        var isConstant: Bool { if case .constant = self { true } else { false } }
        var isGuaranteedFlag: Bool {
            switch self {
            case .has, .typeMask, .all, .any, .not, .equal, .greater: return true
            case let .constant(v): if case .flag = v { return true }; return false
            default: return false
            }
        }

        @inline(__always) static func findVal(_ keyID: UInt32, _ tagsP: UnsafePointer<UInt32>?, _ tLo: Int, _ tHi: Int, _ valCount: Int) -> Int {
            guard let p = tagsP else { return -1 }
            var i = tLo
            while i &+ 1 < tHi {
                if p[i] == keyID { let v = Int(p[i &+ 1]); return v < valCount ? v : -1 }
                i &+= 2
            }
            return -1
        }

        static func bind(_ rule: GroundStyle.Rule, zoom: Double, layer: VectorTile.Layer, valIdx: ValueIndex, hideBrunnel: Bool) -> BoundRule {
            func b(_ r: GroundStyle.Rule) -> BoundRule { bind(r, zoom: zoom, layer: layer, valIdx: valIdx, hideBrunnel: hideBrunnel) }
            switch rule {
            case let .value(v): return .constant(v)
            case .zoom: return .constant(.number(zoom))
            case let .get(k):
                if hideBrunnel && k == "brunnel" { return .constant(.none) }
                return layer.keys[k].map(BoundRule.get) ?? .constant(.none)
            case let .has(k):
                if hideBrunnel && k == "brunnel" { return .constant(.flag(false)) }
                guard let keyID = layer.keys[k] else { return .constant(.flag(false)) }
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
                if case .type = a, case let .constant(vb) = bb { return .typeMask(typeMaskFor(vb)) }
                if case .type = rhs, case let .constant(va) = ba { return .typeMask(typeMaskFor(va)) }
                if case let .get(k) = ba, case let .constant(t) = bb { return bindEqualKey(k, t, layer: layer, valIdx: valIdx) }
                if case let .get(k) = bb, case let .constant(t) = ba { return bindEqualKey(k, t, layer: layer, valIdx: valIdx) }
                return .equal(ba, bb)
            case let .greater(a, rhs):
                let ba = b(a), bb = b(rhs)
                if case let .constant(va) = ba, case let .constant(vb) = bb {
                    return .constant(.flag((va.number != nil && vb.number != nil) ? va.number! > vb.number! : false))
                }
                if case let .get(k) = ba, case let .constant(.number(v)) = bb, valIdx.count <= maxLUTValues {
                    let t = layer.values.map { MapValue.flag($0.number.map { $0 > v } ?? false) }
                    return t.contains(.flag(true)) ? .lut(k, t, .flag(false)) : .constant(.flag(false))
                }
                if case let .constant(.number(v)) = ba, case let .get(k) = bb, valIdx.count <= maxLUTValues {
                    let t = layer.values.map { MapValue.flag($0.number.map { v > $0 } ?? false) }
                    return t.contains(.flag(true)) ? .lut(k, t, .flag(false)) : .constant(.flag(false))
                }
                return .greater(ba, bb)
            case let .choice(list, otherwise):
                var pairs: [(BoundRule, BoundRule)] = []
                for (t, v) in list {
                    let bt = b(t)
                    if case let .constant(tv) = bt {
                        if tv.isTrue { let bv = b(v); return pairs.isEmpty ? bv : .choice(pairs, bv) }
                        continue
                    }
                    pairs.append((bt, b(v)))
                }
                let bo = b(otherwise)
                return pairs.isEmpty ? bo : .choice(pairs, bo)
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

        private static func bindEqualKey(_ k: UInt32, _ target: MapValue, layer: VectorTile.Layer, valIdx: ValueIndex) -> BoundRule {
            if target == .none {
                if !valIdx.hasNone { return .not(.has(k)) }
                return valIdx.count <= maxLUTValues ? .lut(k, layer.values.map { .flag($0 == .none) }, .flag(true)) : .equal(.get(k), .constant(.none))
            }
            guard let idx = valIdx.map[target] else { return .constant(.flag(false)) }
            if idx >= 0 { return .eq(k, idx, .constant(.flag(true)), .constant(.flag(false))) }
            return valIdx.count <= maxLUTValues ? .lut(k, layer.values.map { .flag($0 == target) }, .flag(false)) : .equal(.get(k), .constant(target))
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
            if case let .lut(ka, la, ma) = ba, case let .constant(vb) = bb {
                return .lut(ka, la.map { evalLerp($0, vb, t) }, evalLerp(ma, vb, t))
            }
            if case let .constant(va) = ba, case let .lut(kb, lb, mb) = bb {
                return .lut(kb, lb.map { evalLerp(va, $0, t) }, evalLerp(va, mb, t))
            }
            if case let .eq(ka, ia, ha, ma) = ba, case let .eq(kb, ib, hb, mb) = bb, ka == kb, ia == ib {
                return .eq(ka, ia, mergeLerp(ha, hb, t), mergeLerp(ma, mb, t))
            }
            return .lerp(ba, bb, t)
        }

        private static func typeMaskFor(_ v: MapValue) -> UInt8 {
            guard case let .text(s) = v else { return 0 }
            return s == "Point" ? 1 << 1 : s == "LineString" ? 1 << 2 : s == "Polygon" ? 1 << 3 : 0
        }

        @inline(__always) private static func evalLerp(_ a: MapValue, _ b: MapValue, _ t: Double) -> MapValue {
            switch (a, b) {
            case let (.number(p), .number(q)): return .number(p + (q - p) * t)
            case let (.colour(p), .colour(q)): return .colour(p + (q - p) * Float(t))
            default: return a
            }
        }

        func eval(
            _ f: VectorTile.Feature, _ layer: VectorTile.Layer, _ zoom: Double, _ isOpen: Bool,
            _ tagsP: UnsafePointer<UInt32>?, _ tLo: Int, _ tHi: Int, _ vals: UnsafeBufferPointer<MapValue>
        ) -> MapValue {
            switch self {
            case let .constant(v): return v
            case let .get(k): let vi = Self.findVal(k, tagsP, tLo, tHi, vals.count); return vi >= 0 ? vals[vi] : .none
            case let .has(k): return .flag(Self.findVal(k, tagsP, tLo, tHi, vals.count) >= 0)
            case let .eq(k, idx, hit, miss):
                return (Self.findVal(k, tagsP, tLo, tHi, vals.count) == Int(idx) ? hit : miss).eval(f, layer, zoom, isOpen, tagsP, tLo, tHi, vals)
            case let .lut(k, table, miss):
                let vi = Self.findVal(k, tagsP, tLo, tHi, vals.count); return vi >= 0 ? table[vi] : miss
            case let .match(k, idxLUT, miss, branches):
                let vi = Self.findVal(k, tagsP, tLo, tHi, vals.count)
                return branches[Int(vi >= 0 ? idxLUT[vi] : miss)].eval(f, layer, zoom, isOpen, tagsP, tLo, tHi, vals)
            case let .typeMask(m): return .flag((m & (1 << f.kind.rawValue)) != 0)
            case let .lerp(a, b, t):
                return Self.evalLerp(a.eval(f, layer, zoom, isOpen, tagsP, tLo, tHi, vals), b.eval(f, layer, zoom, isOpen, tagsP, tLo, tHi, vals), t)
            case let .all(l):
                for r in l where !r.eval(f, layer, zoom, isOpen, tagsP, tLo, tHi, vals).isTrue { return .flag(false) }
                return .flag(true)
            case let .any(l):
                for r in l where r.eval(f, layer, zoom, isOpen, tagsP, tLo, tHi, vals).isTrue { return .flag(true) }
                return .flag(false)
            case let .not(r): return .flag(!r.eval(f, layer, zoom, isOpen, tagsP, tLo, tHi, vals).isTrue)
            case let .equal(a, b):
                return .flag(a.eval(f, layer, zoom, isOpen, tagsP, tLo, tHi, vals) == b.eval(f, layer, zoom, isOpen, tagsP, tLo, tHi, vals))
            case let .greater(a, b):
                if let p = a.eval(f, layer, zoom, isOpen, tagsP, tLo, tHi, vals).number,
                   let q = b.eval(f, layer, zoom, isOpen, tagsP, tLo, tHi, vals).number { return .flag(p > q) }
                return .flag(false)
            case let .choice(list, otherwise):
                for (t, v) in list where t.eval(f, layer, zoom, isOpen, tagsP, tLo, tHi, vals).isTrue {
                    return v.eval(f, layer, zoom, isOpen, tagsP, tLo, tHi, vals)
                }
                return otherwise.eval(f, layer, zoom, isOpen, tagsP, tLo, tHi, vals)
            case let .fallback(orig): return orig.value(GroundStyle.Scene(zoom: zoom, layer: layer, feature: f, isOpen: isOpen))
            }
        }
    }

    // MARK: Direct path emission & culling

    @inline(__always) private static func subpathHitsBox(
        _ lo: Int, _ hi: Int, _ fromP: UnsafePointer<SIMD2<Int32>>,
        scale: Double, cornerX: Double, cornerY: Double, clipMin: Double, clipMax: Double
    ) -> Bool {
        var rMinX = Int32.max, rMaxX = Int32.min, rMinY = Int32.max, rMaxY = Int32.min, j = lo
        while j < hi {
            let p = fromP[j]
            if p.x < rMinX { rMinX = p.x }; if p.x > rMaxX { rMaxX = p.x }
            if p.y < rMinY { rMinY = p.y }; if p.y > rMaxY { rMaxY = p.y }
            j &+= 1
        }
        return Double(rMaxX) * scale - cornerX >= clipMin && Double(rMinX) * scale - cornerX <= clipMax
            && Double(rMaxY) * scale - cornerY >= clipMin && Double(rMinY) * scale - cornerY <= clipMax
    }

    /// True if at least one segment of `[lo, hi)` intersects `[minTX, maxTX] × [minTY, maxTY]` in tile coordinates.
    @inline(__always) private static func lineSegmentsHitBox(
        _ lo: Int, _ hi: Int, _ fromP: UnsafePointer<SIMD2<Int32>>,
        minTX: Int32, maxTX: Int32, minTY: Int32, maxTY: Int32
    ) -> Bool {
        guard lo < hi else { return false }
        var prev = fromP[lo]
        if hi - lo == 1 { return prev.x >= minTX && prev.x <= maxTX && prev.y >= minTY && prev.y <= maxTY }
        var j = lo &+ 1
        while j < hi {
            let cur = fromP[j]
            if (prev.x > cur.x ? prev.x : cur.x) >= minTX && (prev.x < cur.x ? prev.x : cur.x) <= maxTX
                && (prev.y > cur.y ? prev.y : cur.y) >= minTY && (prev.y < cur.y ? prev.y : cur.y) <= maxTY { return true }
            prev = cur; j &+= 1
        }
        return false
    }

    @inline(__always) private static func emitStraightFull(
        _ lo: Int, _ hi: Int, _ fromP: UnsafePointer<SIMD2<Int32>>,
        scale: Double, cornerX: Double, cornerY: Double, into c: CGContext
    ) {
        let p0 = fromP[lo]
        c.move(to: CGPoint(x: Double(p0.x) * scale - cornerX, y: Double(p0.y) * scale - cornerY))
        var last = p0, j = lo &+ 1
        let lastIdx = hi &- 1
        while j < hi {
            let p = fromP[j]
            if j < lastIdx {
                let dx = (p.x &- last.x).magnitude, dy = (p.y &- last.y).magnitude
                if Double(dx > dy ? dx : dy) * scale < 0.35 { j &+= 1; continue }
            }
            c.addLine(to: CGPoint(x: Double(p.x) * scale - cornerX, y: Double(p.y) * scale - cornerY))
            last = p; j &+= 1
        }
    }

    /// Emits only segments of an unclosed undashed straight line intersecting `[clipMin, clipMax]^2`.
    @inline(__always) private static func emitStraightClipped(
        _ lo: Int, _ hi: Int, _ fromP: UnsafePointer<SIMD2<Int32>>,
        scale: Double, cornerX: Double, cornerY: Double, clipMin: Double, clipMax: Double, into c: CGContext
    ) -> Bool {
        let p0 = fromP[lo]
        var last = p0, px = Double(p0.x) * scale - cornerX, py = Double(p0.y) * scale - cornerY
        let lastIdx = hi &- 1
        var j = lo &+ 1, inRun = false, emitted = false
        while j < hi {
            let p = fromP[j]
            if j < lastIdx {
                let dx = (p.x &- last.x).magnitude, dy = (p.y &- last.y).magnitude
                if Double(dx > dy ? dx : dy) * scale < 0.35 { j &+= 1; continue }
            }
            let qx = Double(p.x) * scale - cornerX, qy = Double(p.y) * scale - cornerY
            if (px > qx ? px : qx) >= clipMin && (px < qx ? px : qx) <= clipMax
                && (py > qy ? py : qy) >= clipMin && (py < qy ? py : qy) <= clipMax {
                if !inRun { c.move(to: CGPoint(x: px, y: py)); inRun = true }
                c.addLine(to: CGPoint(x: qx, y: qy)); emitted = true
            } else { inRun = false }
            px = qx; py = qy; last = p; j &+= 1
        }
        return emitted
    }

    private static func emitBent(
        _ lo: Int, _ hi: Int, _ all: UnsafePointer<SIMD2<Int32>>,
        scale: Double, cornerX: Double, cornerY: Double, bend: Double, tight: Double, isRing: Bool, into c: CGContext
    ) -> Bool {
        let n = hi - lo
        guard n > (isRing ? 2 : 1) else { return false }
        @inline(__always) func pt(_ idx: Int) -> SIMD2<Double> { let q = all[idx]; return SIMD2(Double(q.x) * scale - cornerX, Double(q.y) * scale - cornerY) }
        let first = pt(lo), tightBend = min(tight, bend)
        var a = isRing ? pt(hi &- 1) : first, p = isRing ? first : pt(lo &+ 1)
        let start = isRing ? (a + p) * 0.5 : first
        c.move(to: CGPoint(x: start.x, y: start.y))
        for j in (isRing ? 0 : 1)..<(isRing ? n : n &- 1) {
            let b = j &+ 1 < n ? pt(lo &+ j &+ 1) : first
            let u = a - p, v = b - p, lu = simd_length(u), lv = simd_length(v)
            if lu < 0.3 || lv < 0.3 { if lu >= 0.3 { c.addLine(to: CGPoint(x: p.x, y: p.y)); a = p }; p = b; continue }
            let turn = -simd_dot(u, v) / (lu * lv), d = min(turn < 0.26 ? tightBend : bend, lu * 0.5, lv * 0.5)
            if turn > 0.9999 || d < 0.4 { c.addLine(to: CGPoint(x: p.x, y: p.y)) } else {
                let from = p + u / lu * d, to = p + v / lv * d
                c.addLine(to: CGPoint(x: from.x, y: from.y))
                c.addQuadCurve(to: CGPoint(x: to.x, y: to.y), control: CGPoint(x: p.x, y: p.y))
            }
            (a, p) = (p, b)
        }
        if !isRing { c.addLine(to: CGPoint(x: p.x, y: p.y)) }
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
        var i = 0
        if (Int(bitPattern: to) & 15) == 0 {
            let n4 = n >> 2, px4 = to.bindMemory(to: SIMD4<UInt32>.self, capacity: n4)
            let mask = SIMD4<UInt32>(repeating: 0x00ff_ffff), wantV = SIMD4<UInt32>(repeating: want), alphaV = SIMD4<UInt32>(repeating: 0xff00_0000)
            var k = 0
            while k < n4 { let v = px4[k] & mask; px4[k] = v.replacing(with: v | alphaV, where: v .== wantV); k &+= 1 }
            i = n4 << 2
        }
        while i < n { let v = px[i] & 0xffffff; px[i] = v == want ? v | 0xff000000 : v; i &+= 1 }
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
        let total = n * n
        var i = 0
        if (Int(bitPattern: to) & 15) == 0 {
            let n4 = total >> 2, px4 = to.bindMemory(to: SIMD4<UInt32>.self, capacity: n4)
            let mask = SIMD4<UInt32>(repeating: 0x00ff_ffff)
            var k = 0; while k < n4 { px4[k] &= mask; k &+= 1 }
            i = n4 << 2
        }
        while i < total { px[i] &= 0xffffff; i &+= 1 }
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9
    }
}
