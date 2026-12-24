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
        struct BoundKey: Hashable { var dark: Bool, zoomBits: UInt64, hasOpen: Bool }
        var takes: [Kind: [Int: [Int32]]] = [:], used = 0
        var boundPaint: [BoundKey: [Int: BoundPaintPair]] = [:]
        struct Parts { var points: [SIMD2<Int32>] = [], lines: [Range<Int>] = [] }
        /// What the decks no map calls a bridge leave of roads and rails, by their number in "transportation", and the parts of underpasses below them, which are open.
        private(set) var left: [Int32: Parts] = [:], open: [Int32: Parts] = [:]
        private var lookedDeckFingerprint: UInt64? = nil
        var bareDeckFingerprint: UInt64? = nil
        var bareCache: [Int32: [Range<Int>]] = [:]
        init(_ t: VectorTile) { tile = t }

        func look(_ decks: BridgeIndex, _ key: TileKey) {
            let fp = decks.file.fingerprint
            guard lookedDeckFingerprint != fp else { return }
            if lookedDeckFingerprint != nil {
                left.removeAll(keepingCapacity: true)
                open.removeAll(keepingCapacity: true)
                takes = takes.filter { !$0.key.bare }
                boundPaint = boundPaint.filter { !$0.key.hasOpen }
            }
            lookedDeckFingerprint = fp
            guard let layer = tile.layers["transportation"], case let cuts = decks.cuts(in: key), !cuts.isEmpty else { return }
            let filePieces = decks.file.pieces
            let filePoints = decks.file.points
            struct CutBox { var minX, minY, maxX, maxY: Int32 }
            var allBoxes: [CutBox] = []
            allBoxes.reserveCapacity(cuts.count)
            var openBoxes: [CutBox] = []
            var allMinX = Int32.max, allMinY = Int32.max, allMaxX = Int32.min, allMaxY = Int32.min
            var openMinX = Int32.max, openMinY = Int32.max, openMaxX = Int32.min, openMaxY = Int32.min
            for ci in cuts {
                let piece = filePieces[ci]
                var lx = Int32.max, ly = Int32.max, hx = Int32.min, hy = Int32.min
                for j in piece.points {
                    let pt = filePoints[j]
                    if pt.x < lx { lx = pt.x }; if pt.x > hx { hx = pt.x }
                    if pt.y < ly { ly = pt.y }; if pt.y > hy { hy = pt.y }
                }
                // Match BridgeIndex.init padding plus +2 units (~5 cm) margin so rounding never misses a touching line.
                let room = Double(piece.width) / 2 + BridgeIndex.beside.rails
                let padX = Int32(room / 0.019) &+ 2
                let padY = Int32(room / 0.0278) &+ 2
                lx &-= padX; ly &-= padY; hx &+= padX; hy &+= padY
                let box = CutBox(minX: lx, minY: ly, maxX: hx, maxY: hy)
                allBoxes.append(box)
                if lx < allMinX { allMinX = lx }; if ly < allMinY { allMinY = ly }
                if hx > allMaxX { allMaxX = hx }; if hy > allMaxY { allMaxY = hy }
                if piece.isOpenBelow {
                    openBoxes.append(box)
                    if lx < openMinX { openMinX = lx }; if ly < openMinY { openMinY = ly }
                    if hx > openMaxX { openMaxX = hx }; if hy > openMaxY { openMaxY = hy }
                }
            }

            let brunnelKey = layer.keys["brunnel"]
            let classKey = layer.keys["class"]
            var coordsBuf: [CLLocationCoordinate2D] = []
            coordsBuf.reserveCapacity(64)

            for (k, f) in layer.features.enumerated() where f.kind == .line {
                let kind = layer.value(f, brunnelKey)
                if kind == .text("bridge") { continue }
                let isTunnel = kind == .text("tunnel")
                if isTunnel && openBoxes.isEmpty { continue }

                // 2-corner feature bbox check in BridgeFile.Point units (Mercator x increases east, y increases south).
                let pNW = GroundDrawing.place(f.low, key, layer.extent)
                let pSE = GroundDrawing.place(f.high, key, layer.extent)
                let fMinX = GroundDrawing.clampInt32(pNW.longitude * 4e6) &- 2
                let fMaxX = GroundDrawing.clampInt32(pSE.longitude * 4e6) &+ 2
                let fMinY = GroundDrawing.clampInt32(pSE.latitude * 4e6) &- 2
                let fMaxY = GroundDrawing.clampInt32(pNW.latitude * 4e6) &+ 2
                if isTunnel {
                    guard openMinX <= fMaxX, openMinY <= fMaxY, openMaxX >= fMinX, openMaxY >= fMinY else { continue }
                    var hit = false
                    for b in openBoxes where b.minX <= fMaxX && b.minY <= fMaxY && b.maxX >= fMinX && b.maxY >= fMinY { hit = true; break }
                    if !hit { continue }
                } else {
                    guard allMinX <= fMaxX, allMinY <= fMaxY, allMaxX >= fMinX, allMaxY >= fMinY else { continue }
                    var hit = false
                    for b in allBoxes where b.minX <= fMaxX && b.minY <= fMaxY && b.maxX >= fMinX && b.maxY >= fMinY { hit = true; break }
                    if !hit { continue }
                }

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
                if isTunnel {
                    var free = Parts()
                    for r in layer.lines[f.lines] {
                        coordsBuf.removeAll(keepingCapacity: true)
                        coordsBuf.reserveCapacity(r.count)
                        for idx in r { coordsBuf.append(GroundDrawing.place(layer.points[idx], key, layer.extent)) }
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
                    coordsBuf.removeAll(keepingCapacity: true)
                    coordsBuf.reserveCapacity(r.count)
                    for idx in r { coordsBuf.append(GroundDrawing.place(layer.points[idx], key, layer.extent)) }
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
        if read.bareDeckFingerprint != fp {
            read.bareDeckFingerprint = fp
            read.bareCache.removeAll(keepingCapacity: true)
        }
        if let cached = read.bareCache[k] { return cached }
        let out: [Range<Int>]
        if f.kind == .area {
            var isThere = false
            decks.each(at: Self.place((f.low &+ f.high) / 2, tile, layer.extent), room: 5) { _ in isThere = true }
            out = isThere ? [] : f.lines.map { layer.lines[$0] }
        } else {
            let ways = ways(f, layer)
            var result: [Range<Int>] = []
            var coordsBuf: [CLLocationCoordinate2D] = []
            for r in f.lines {
                let points = layer.lines[r]
                guard points.count > 1 else { continue }
                coordsBuf.removeAll(keepingCapacity: true)
                coordsBuf.reserveCapacity(points.count)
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
        let zoomBits = zoom.bitPattern
        let parentKey = GroundPages.parent(page, up: up)
        let room = 40.0
        for (i, l) in style.layers.enumerated() where zoom >= l.least && zoom < l.most {
            if Task.isCancelled { return }
            guard let read = tile(l.source), let layer = read.tile.layers[l.from] else { continue }
            let isWay = decks != nil && l.from == "transportation", kind = Read.Kind(dark: dark, bare: decks != nil)
            let hasOpen = isWay && !read.open.isEmpty

            let takes: [Int32]
            if let cached = read.takes[kind]?[i] {
                takes = cached
            } else {
                let mainFilter = l.filter.map { BoundRule.bind($0, zoom: zoom, layer: layer, hideBrunnel: false) }
                let openFilter = hasOpen ? l.filter.map { BoundRule.bind($0, zoom: zoom, layer: layer, hideBrunnel: true) } : nil
                let list = Self.buildTakes(l, layer: layer, read: read, hasOpen: hasOpen, mainFilter: mainFilter, openFilter: openFilter)
                read.takes[kind, default: [:]][i] = list
                takes = list
            }
            guard !takes.isEmpty else { continue }
            let scale = side * times / Double(layer.extent)
            let minTileX = Self.clampInt32(floor((cornerX - room) / scale) - 1)
            let maxTileX = Self.clampInt32(ceil((cornerX + fullD + room) / scale) + 1)
            let minTileY = Self.clampInt32(floor((cornerY - room) / scale) - 1)
            let maxTileY = Self.clampInt32(ceil((cornerY + fullD + room) / scale) + 1)

            // Lazily bind paint rules only when at least one feature passes the page bbox check.
            let bKey = Read.BoundKey(dark: dark, zoomBits: zoomBits, hasOpen: hasOpen)
            var pair: BoundPaintPair? = read.boundPaint[bKey]?[i]
            var mainConstPaint: ConstPaint? = pair?.main.constantPaint(l, metres: metres)
            var openConstPaint: ConstPaint? = pair?.open?.constantPaint(l, metres: metres)
            if let p = pair, (mainConstPaint?.hidden == true) && (p.open == nil || openConstPaint?.hidden == true) {
                continue
            }

            var lineStateSet = false
            let bend = l.bend / metres
            let useBend = bend > 0.7
            let tight = 3.0 / metres

            var brunnelKey: UInt32? = nil
            var brunnelKeyReady = false

            layer.tags.withUnsafeBufferPointer { tagsBuf in
                layer.values.withUnsafeBufferPointer { valsBuf in
                    let tagsP = tagsBuf.baseAddress
                    let tagsCount = tagsBuf.count
                    let valsCount = valsBuf.count
                    for n in takes {
                        let isOpen = n < 0, k = isOpen ? ~n : n, f = layer.features[Int(k)]
                        // Conservative integer tile-space bbox pre-reject before Double conversion.
                        guard f.high.x >= minTileX, f.high.y >= minTileY, f.low.x <= maxTileX, f.low.y <= maxTileY else { continue }
                        let lowX = Double(f.low.x) * scale - cornerX, lowY = Double(f.low.y) * scale - cornerY
                        let highX = Double(f.high.x) * scale - cornerX, highY = Double(f.high.y) * scale - cornerY
                        guard highX > -room, highY > -room, lowX < fullD + room, lowY < fullD + room else { continue }

                        if pair == nil {
                            let main = BoundPaint(l, zoom: zoom, layer: layer, hideBrunnel: false)
                            let openBound = hasOpen ? BoundPaint(l, zoom: zoom, layer: layer, hideBrunnel: true) : nil
                            let made = BoundPaintPair(main: main, open: openBound)
                            read.boundPaint[bKey, default: [:]][i] = made
                            pair = made
                            mainConstPaint = main.constantPaint(l, metres: metres)
                            openConstPaint = openBound?.constantPaint(l, metres: metres)
                            if (mainConstPaint?.hidden == true) && (openBound == nil || openConstPaint?.hidden == true) {
                                break
                            }
                        }
                        if !brunnelKeyReady {
                            brunnelKeyReady = true
                            brunnelKey = (decks != nil && isWay && pair!.main.hasBridgeValue) ? layer.keys["brunnel"] : nil
                        }

                        let tLo = f.tags.lowerBound, tHi = f.tags.upperBound
                        let safeLo = (tLo >= 0 && tHi <= tagsCount && tLo <= tHi) ? tLo : 0
                        let safeHi = (tLo >= 0 && tHi <= tagsCount && tLo <= tHi) ? tHi : 0

                        // (what a deck carries is painted on that; a bridge that is not drawn for itself stays in the picture, or the road would stop at the river)
                        var lines = layer.lines[f.lines], from = layer.points
                        if let decks, let bk = brunnelKey {
                            let bvi = BoundRule.findVal(bk, tagsP, safeLo, safeHi, valsCount)
                            if bvi >= 0 && valsBuf[bvi] == .text("bridge") {
                                lines = bare(k, f, layer, read, decks, parentKey)[...]
                                if lines.isEmpty { continue }
                            } else if let left = isOpen ? read.open[k] : read.left[k] {
                                (from, lines) = (left.points, left.lines[...])
                                if lines.isEmpty { continue }
                            }
                        } else if isWay, let left = isOpen ? read.open[k] : read.left[k] {
                            (from, lines) = (left.points, left.lines[...])
                            if lines.isEmpty { continue }
                        }

                        var v: SIMD4<Float>
                        var width = 0.0
                        var hasDash = false
                        if let cp = isOpen ? openConstPaint : mainConstPaint {
                            if cp.hidden { continue }
                            v = cp.color
                            width = cp.width
                            if !l.isArea {
                                dashBuf.removeAll(keepingCapacity: true)
                                if !cp.dash.isEmpty {
                                    dashBuf.append(contentsOf: cp.dash)
                                    hasDash = true
                                }
                            }
                        } else {
                            let bl = (isOpen ? pair!.open : nil) ?? pair!.main
                            guard var col = bl.colour.evalColour(f.kind, tagsP, safeLo, safeHi, valsBuf) else { continue }
                            col.w *= Float(bl.opacity.evalNumber(f.kind, tagsP, safeLo, safeHi, valsBuf) ?? 1)
                            if !l.isArea {
                                width = (bl.width.evalNumber(f.kind, tagsP, safeLo, safeHi, valsBuf) ?? 0) * points
                                if let wide = bl.metres?.evalNumber(f.kind, tagsP, safeLo, safeHi, valsBuf) { width = max(l.thinnest, wide / metres + l.more) }
                                if let rw = bl.roundWidth, bl.roundFilter?.evalBool(f.kind, tagsP, safeLo, safeHi, valsBuf) ?? true, let inner = rw.evalNumber(f.kind, tagsP, safeLo, safeHi, valsBuf), inner > 0 {
                                    width = inner * points + l.more
                                }
                                // (never thinner for it than a line that is still seen: from afar it stays as the flat map has it)
                                if let widest = l.widest { width = min(width, max(widest / metres, 1.8)) }
                                // (a soft line is as much lighter as it is wider)
                                let blur = (bl.blur.evalNumber(f.kind, tagsP, safeLo, safeHi, valsBuf) ?? 0) * points
                                if blur > 1.5 { col.w *= Float(width / (width + blur)) }
                                guard width > 0.05 else { continue }
                            }
                            guard col.w > 0.01 else { continue }
                            v = col
                            if !l.isArea {
                                dashBuf.removeAll(keepingCapacity: true)
                                if let dRule = bl.dash, case let .list(d) = dRule.evalValue(f.kind, tagsP, safeLo, safeHi, valsBuf) {
                                    for item in d {
                                        if let num = item.number { dashBuf.append(CGFloat(max(0.1, num * width))) }
                                    }
                                    hasDash = !dashBuf.isEmpty
                                }
                            }
                        }

                        // Tight exact visibility cull: shapes stay inside [low, high] padded by stroke/AA reach.
                        let hitPad = l.isArea ? 2.0 : width * 1.5 + 3.0
                        guard highX + hitPad >= 0.0, lowX - hitPad < fullD, highY + hitPad >= 0.0, lowY - hitPad < fullD else { continue }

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
                            if !lineStateSet {
                                lineStateSet = true
                                c.setLineCap(l.cap == "round" ? .round : l.cap == "square" ? .square : .butt)
                                c.setLineJoin(l.join == "round" ? .round : l.join == "bevel" ? .bevel : .miter)
                                c.setMiterLimit(2)
                            }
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
        }
    }

    @inline(__always)
    nonisolated private static func clampInt32(_ v: Double) -> Int32 {
        if !v.isFinite { return v < 0 ? .min : .max }
        if v <= Double(Int32.min) { return .min }
        if v >= Double(Int32.max) { return .max }
        return Int32(v)
    }

    private static func buildTakes(
        _ l: GroundStyle.Layer, layer: VectorTile.Layer, read: Read, hasOpen: Bool,
        mainFilter: BoundRule?, openFilter: BoundRule?
    ) -> [Int32] {
        if case let .constant(v)? = mainFilter, !v.isTrue {
            if !hasOpen { return [] }
            if case let .constant(ov)? = openFilter, !ov.isTrue { return [] }
        }
        var list: [Int32] = []
        let features = layer.features
        if mainFilter == nil && !l.isArea && !hasOpen {
            list.reserveCapacity(features.count)
            for k in 0..<features.count { list.append(Int32(k)) }
            return list
        }
        list.reserveCapacity(features.count / 4)
        layer.tags.withUnsafeBufferPointer { tagsBuf in
            layer.values.withUnsafeBufferPointer { valsBuf in
                let tagsP = tagsBuf.baseAddress
                let tagsCount = tagsBuf.count
                for k in 0..<features.count {
                    let f = features[k]
                    if l.isArea && f.kind != .area { continue }
                    let tLo = f.tags.lowerBound, tHi = f.tags.upperBound
                    let safeLo = (tLo >= 0 && tHi <= tagsCount && tLo <= tHi) ? tLo : 0
                    let safeHi = (tLo >= 0 && tHi <= tagsCount && tLo <= tHi) ? tHi : 0
                    if mainFilter?.evalBool(f.kind, tagsP, safeLo, safeHi, valsBuf) ?? true {
                        list.append(Int32(k))
                    }
                    if hasOpen && read.open[Int32(k)] != nil {
                        if openFilter?.evalBool(f.kind, tagsP, safeLo, safeHi, valsBuf) ?? true {
                            list.append(~Int32(k))
                        }
                    }
                }
            }
        }
        return list
    }

    // MARK: Pre-bound style rules

    private struct BoundPaintPair {
        let main: BoundPaint
        let open: BoundPaint?
    }

    private struct ConstPaint {
        let hidden: Bool
        let color: SIMD4<Float>
        let width: Double
        let dash: [CGFloat]
    }

    private struct BoundPaint {
        let colour: BoundRule
        let opacity: BoundRule
        let width: BoundRule
        let blur: BoundRule
        let dash: BoundRule?
        let metres: BoundRule?
        let roundFilter: BoundRule?
        let roundWidth: BoundRule?
        let hasBridgeValue: Bool
        let allPaintConstant: Bool

        init(_ l: GroundStyle.Layer, zoom: Double, layer: VectorTile.Layer, hideBrunnel: Bool) {
            colour = BoundRule.bind(l.colour, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
            opacity = BoundRule.bind(l.opacity, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
            width = BoundRule.bind(l.width, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
            blur = BoundRule.bind(l.blur, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
            dash = l.dash.map { BoundRule.bind($0, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel) }
            metres = l.metres.map { BoundRule.bind($0, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel) }
            roundFilter = l.round?.filter.map { BoundRule.bind($0, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel) }
            roundWidth = l.round.map { BoundRule.bind($0.width, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel) }
            hasBridgeValue = !hideBrunnel && layer.values.contains(.text("bridge"))
            if l.isArea {
                allPaintConstant = colour.isConstant && opacity.isConstant
            } else {
                allPaintConstant = colour.isConstant && opacity.isConstant && width.isConstant && blur.isConstant
                    && (dash?.isConstant ?? true) && (metres?.isConstant ?? true)
                    && (roundFilter?.isConstant ?? true) && (roundWidth?.isConstant ?? true)
            }
        }

        func constantPaint(_ l: GroundStyle.Layer, metres mPerPx: Double) -> ConstPaint? {
            guard allPaintConstant else { return nil }
            guard case var .constant(.colour(col)) = colour else {
                return ConstPaint(hidden: true, color: .zero, width: 0, dash: [])
            }
            if case let .constant(op) = opacity { col.w *= Float(op.number ?? 1) }
            var w = 0.0
            var dOut: [CGFloat] = []
            if !l.isArea {
                if case let .constant(wv) = width { w = (wv.number ?? 0) * GroundDrawing.points }
                if case let .constant(mv)? = metres, let wide = mv.number { w = max(l.thinnest, wide / mPerPx + l.more) }
                if case let .constant(rwv)? = roundWidth {
                    let rOk: Bool
                    if case let .constant(rfv)? = roundFilter { rOk = rfv.isTrue } else { rOk = true }
                    if rOk, let inner = rwv.number, inner > 0 { w = inner * GroundDrawing.points + l.more }
                }
                if let widest = l.widest { w = min(w, max(widest / mPerPx, 1.8)) }
                if case let .constant(bv) = blur {
                    let b = (bv.number ?? 0) * GroundDrawing.points
                    if b > 1.5 { col.w *= Float(w / (w + b)) }
                }
                guard w > 0.05 else { return ConstPaint(hidden: true, color: .zero, width: 0, dash: []) }
                if case let .constant(.list(d))? = dash {
                    dOut.reserveCapacity(d.count)
                    for item in d {
                        if let num = item.number { dOut.append(CGFloat(max(0.1, num * w))) }
                    }
                }
            }
            guard col.w > 0.01 else { return ConstPaint(hidden: true, color: .zero, width: 0, dash: []) }
            return ConstPaint(hidden: false, color: col, width: w, dash: dOut)
        }
    }

    private indirect enum BoundRule {
        case constant(MapValue)
        case getKey(UInt32)
        case type
        case typeMask(UInt8)
        case flagLUT(UInt32, [Bool], Bool)
        case numberLUT(UInt32, [Double], Double)
        case colourLUT(UInt32, [SIMD4<Float>], SIMD4<Float>)
        case valueLUT(UInt32, [MapValue], MapValue)
        case matchKey(UInt32, [Int32], Int32, [BoundRule])
        case lerp(BoundRule, BoundRule, Double)
        case lerpNum(BoundRule, BoundRule, Double)
        case all([BoundRule])
        case any([BoundRule])
        case not(BoundRule)
        case equal(BoundRule, BoundRule)
        case greater(BoundRule, BoundRule)
        case rest(BoundRule, BoundRule)
        case choice([(BoundRule, BoundRule)], BoundRule)
        case steps(BoundRule, [(Double, BoundRule)])
        case curve(BoundRule, Double, [(Double, BoundRule)])
        case bent(BoundRule, SIMD4<Double>, [(Double, BoundRule)])
        case toNumber(BoundRule)
        case toText(BoundRule)
        case kind(BoundRule)
        case join([BoundRule])
        case length(BoundRule)
        case matchDynamic(BoundRule, [MapValue: BoundRule], BoundRule)

        private static let maxLUTValues = 256

        var isConstant: Bool {
            if case .constant = self { return true }
            return false
        }

        var isGuaranteedFlag: Bool {
            switch self {
            case .flagLUT, .typeMask, .all, .any, .not, .equal, .greater: return true
            case let .constant(v): if case .flag = v { return true }; return false
            default: return false
            }
        }

        private enum KeyDep: Equatable {
            case none, one(UInt32), many
            mutating func merge(_ other: KeyDep) {
                switch (self, other) {
                case (.none, _): self = other
                case (_, .none): break
                case let (.one(a), .one(b)) where a == b: break
                default: self = .many
                }
            }
        }

        private var keyDep: KeyDep {
            switch self {
            case .constant: return .none
            case let .getKey(k), let .flagLUT(k, _, _), let .numberLUT(k, _, _), let .colourLUT(k, _, _), let .valueLUT(k, _, _):
                return .one(k)
            case .type, .typeMask:
                return .many
            case let .matchKey(k, _, _, branches):
                var d: KeyDep = .one(k)
                for b in branches { d.merge(b.keyDep); if d == .many { return .many } }
                return d
            case let .lerp(a, b, _), let .lerpNum(a, b, _), let .equal(a, b), let .greater(a, b), let .rest(a, b):
                var d = a.keyDep; d.merge(b.keyDep); return d
            case let .not(r), let .toNumber(r), let .toText(r), let .kind(r), let .length(r):
                return r.keyDep
            case let .all(l), let .any(l), let .join(l):
                var d: KeyDep = .none
                for r in l { d.merge(r.keyDep); if d == .many { return .many } }
                return d
            case let .choice(pairs, otherwise):
                var d = otherwise.keyDep
                for (t, v) in pairs { d.merge(t.keyDep); d.merge(v.keyDep); if d == .many { return .many } }
                return d
            case let .steps(x, list), let .curve(x, _, list), let .bent(x, _, list):
                var d = x.keyDep
                for (_, r) in list { d.merge(r.keyDep); if d == .many { return .many } }
                return d
            case let .matchDynamic(x, table, otherwise):
                var d = x.keyDep; d.merge(otherwise.keyDep)
                for (_, r) in table { d.merge(r.keyDep); if d == .many { return .many } }
                return d
            }
        }

        @inline(__always)
        static func findVal(_ keyID: UInt32, _ tagsP: UnsafePointer<UInt32>?, _ tLo: Int, _ tHi: Int, _ valCount: Int) -> Int {
            guard let p = tagsP else { return -1 }
            var i = tLo
            while i &+ 1 < tHi {
                if p[i] == keyID {
                    let v = Int(p[i &+ 1])
                    return v < valCount ? v : -1
                }
                i &+= 2
            }
            return -1
        }

        static func bind(_ rule: GroundStyle.Rule, zoom: Double, layer: VectorTile.Layer, hideBrunnel: Bool) -> BoundRule {
            let raw = bindRaw(rule, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
            return simplify(raw, values: layer.values)
        }

        private static func simplify(_ r: BoundRule, values: [MapValue]) -> BoundRule {
            switch r {
            case .constant, .getKey, .flagLUT, .numberLUT, .colourLUT, .valueLUT, .type, .typeMask:
                return r
            default:
                if case let .one(k) = r.keyDep, values.count <= maxLUTValues {
                    return collapse(r, keyID: k, values: values)
                }
                return r
            }
        }

        private static func collapse(_ r: BoundRule, keyID: UInt32, values: [MapValue]) -> BoundRule {
            let missing = r.evalSingleKey(-1, values)
            let n = values.count
            if n == 0 { return .constant(missing) }
            var out: [MapValue] = []
            out.reserveCapacity(n)
            var allSame = true
            var allFlag: Bool
            if case .flag = missing { allFlag = true } else { allFlag = false }
            var allNum: Bool
            if case .number = missing { allNum = true } else { allNum = false }
            var allCol: Bool
            if case .colour = missing { allCol = true } else { allCol = false }
            for vi in 0..<n {
                let v = r.evalSingleKey(vi, values)
                out.append(v)
                if allSame && v != missing { allSame = false }
                if allFlag { if case .flag = v {} else { allFlag = false } }
                if allNum { if case .number = v {} else { allNum = false } }
                if allCol { if case .colour = v {} else { allCol = false } }
            }
            if allSame { return .constant(missing) }
            if allFlag, case let .flag(mf) = missing {
                var lut: [Bool] = []
                lut.reserveCapacity(n)
                for v in out { if case let .flag(b) = v { lut.append(b) } }
                return .flagLUT(keyID, lut, mf)
            }
            if allNum, case let .number(mn) = missing {
                var lut: [Double] = []
                lut.reserveCapacity(n)
                for v in out { if case let .number(d) = v { lut.append(d) } }
                return .numberLUT(keyID, lut, mn)
            }
            if allCol, case let .colour(mc) = missing {
                var lut: [SIMD4<Float>] = []
                lut.reserveCapacity(n)
                for v in out { if case let .colour(c) = v { lut.append(c) } }
                return .colourLUT(keyID, lut, mc)
            }
            return .valueLUT(keyID, out, missing)
        }

        private static func bindRaw(_ rule: GroundStyle.Rule, zoom: Double, layer: VectorTile.Layer, hideBrunnel: Bool) -> BoundRule {
            switch rule {
            case let .value(v):
                return .constant(v)
            case .zoom:
                return .constant(.number(zoom))
            case .type:
                return .type
            case let .get(k):
                if hideBrunnel && k == "brunnel" { return .constant(.none) }
                guard let keyID = layer.keys[k] else { return .constant(.none) }
                return .getKey(keyID)
            case let .has(k):
                if hideBrunnel && k == "brunnel" { return .constant(.flag(false)) }
                guard let keyID = layer.keys[k] else { return .constant(.flag(false)) }
                if layer.values.count <= maxLUTValues {
                    var lut: [Bool] = []
                    lut.reserveCapacity(layer.values.count)
                    var anyTrue = false
                    for v in layer.values {
                        let b = v != .none
                        lut.append(b)
                        if b { anyTrue = true }
                    }
                    return anyTrue ? .flagLUT(keyID, lut, false) : .constant(.flag(false))
                }
                return .not(.equal(.getKey(keyID), .constant(.none)))
            case let .not(sub):
                let b = bindRaw(sub, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                if case let .constant(v) = b { return .constant(.flag(!v.isTrue)) }
                if case let .typeMask(m) = b { return .typeMask(m ^ 0b1110) }
                if case let .flagLUT(k, lut, m) = b { return .flagLUT(k, lut.map { !$0 }, !m) }
                return .not(b)
            case let .all(list):
                var out: [BoundRule] = []
                out.reserveCapacity(list.count)
                for sub in list {
                    let b = bind(sub, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                    if case let .constant(v) = b {
                        if !v.isTrue { return .constant(.flag(false)) }
                        continue
                    }
                    out.append(b)
                }
                if out.isEmpty { return .constant(.flag(true)) }
                if out.count == 1 && out[0].isGuaranteedFlag { return out[0] }
                return .all(out)
            case let .any(list):
                var out: [BoundRule] = []
                out.reserveCapacity(list.count)
                for sub in list {
                    let b = bind(sub, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                    if case let .constant(v) = b {
                        if v.isTrue { return .constant(.flag(true)) }
                        continue
                    }
                    out.append(b)
                }
                if out.isEmpty { return .constant(.flag(false)) }
                if out.count == 1 && out[0].isGuaranteedFlag { return out[0] }
                return .any(out)
            case let .equal(a, b):
                let ba = bindRaw(a, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                let bb = bindRaw(b, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                if case let .constant(va) = ba, case let .constant(vb) = bb { return .constant(.flag(va == vb)) }
                if case .type = ba, case let .constant(vb) = bb { return .typeMask(typeMaskFor(vb)) }
                if case .type = bb, case let .constant(va) = ba { return .typeMask(typeMaskFor(va)) }
                return .equal(ba, bb)
            case let .greater(a, b):
                let ba = bindRaw(a, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                let bb = bindRaw(b, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                if case let .constant(va) = ba, case let .constant(vb) = bb {
                    if let p = va.number, let q = vb.number { return .constant(.flag(p > q)) }
                    return .constant(.flag(false))
                }
                return .greater(ba, bb)
            case let .rest(a, b):
                let ba = bindRaw(a, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                let bb = bindRaw(b, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                if case let .constant(va) = ba, case let .constant(vb) = bb {
                    guard let p = va.number, let q = vb.number, q != 0 else { return .constant(.none) }
                    return .constant(.number(p.truncatingRemainder(dividingBy: q)))
                }
                return .rest(ba, bb)
            case let .toNumber(sub):
                let b = bindRaw(sub, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                if case let .constant(v) = b { return .constant(evalToNumber(v)) }
                return .toNumber(b)
            case let .toText(sub):
                let b = bindRaw(sub, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                if case let .constant(v) = b { return .constant(evalToText(v)) }
                return .toText(b)
            case let .kind(sub):
                let b = bindRaw(sub, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                if case let .constant(v) = b { return .constant(evalKind(v)) }
                return .kind(b)
            case let .length(sub):
                let b = bindRaw(sub, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                if case let .constant(v) = b {
                    if case let .text(t) = v { return .constant(.number(Double(t.count))) }
                    return .constant(.number(0))
                }
                return .length(b)
            case let .join(list):
                let bs = list.map { bindRaw($0, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel) }
                if bs.allSatisfy(\.isConstant) {
                    var s = ""
                    for b in bs {
                        if case let .constant(v) = b, case let .text(t) = evalToText(v) { s += t }
                    }
                    return .constant(.text(s))
                }
                return .join(bs)
            case let .choice(list, otherwise):
                var pairs: [(BoundRule, BoundRule)] = []
                pairs.reserveCapacity(list.count)
                for (t, v) in list {
                    let bt = bind(t, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                    if case let .constant(tv) = bt {
                        if tv.isTrue {
                            let bv = bind(v, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                            if pairs.isEmpty { return bv }
                            return .choice(pairs, bv)
                        }
                        continue
                    }
                    pairs.append((bt, bind(v, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)))
                }
                let bo = bind(otherwise, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                if pairs.isEmpty { return bo }
                return .choice(pairs, bo)
            case let .steps(x, list):
                let bx = bindRaw(x, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                if case let .constant(xv) = bx {
                    let at = xv.number ?? 0
                    guard let chosen = (list.last { $0.0 <= at } ?? list.first)?.1 else { return .constant(.none) }
                    return bindRaw(chosen, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                }
                return .steps(bx, list.map { ($0.0, bind($0.1, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)) })
            case let .curve(x, base, list):
                guard let first = list.first, let last = list.last else { return .constant(.none) }
                let bx = bindRaw(x, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                if case let .constant(xv) = bx {
                    let at = xv.number ?? 0
                    if at <= first.0 { return bindRaw(first.1, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel) }
                    if at >= last.0 { return bindRaw(last.1, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel) }
                    let i = list.lastIndex { $0.0 <= at } ?? 0, (a, b) = (list[i], list[i + 1]), wide = b.0 - a.0
                    let t = base == 1 ? (at - a.0) / wide : (pow(base, at - a.0) - 1) / (pow(base, wide) - 1)
                    let ba = bindRaw(a.1, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                    let bb = bindRaw(b.1, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                    if case let .constant(va) = ba, case let .constant(vb) = bb {
                        return .constant(evalLerp(va, vb, t))
                    }
                    return .lerp(ba, bb, t)
                }
                return .curve(bx, base, list.map { ($0.0, bind($0.1, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)) })
            case let .bent(x, c, list):
                let bx = bindRaw(x, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                if case let .constant(xv) = bx {
                    guard let at = xv.number, let k = list.lastIndex(where: { $0.0 <= at }), k + 1 < list.count else {
                        return bindRaw(.curve(x, 1, list), zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                    }
                    let a = list[k], b = list[k + 1], t = bendCurve((at - a.0) / (b.0 - a.0), c)
                    let ba = bindRaw(a.1, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                    let bb = bindRaw(b.1, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                    if case let .constant(va) = ba, case let .constant(vb) = bb {
                        return .constant(evalLerpNum(va, vb, t))
                    }
                    return .lerpNum(ba, bb, t)
                }
                return .bent(bx, c, list.map { ($0.0, bind($0.1, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)) })
            case let .match(x, table, otherwise):
                let bx = bindRaw(x, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                if case let .constant(xv) = bx {
                    return bindRaw(table[xv] ?? otherwise, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel)
                }
                if case let .one(k) = bx.keyDep, layer.values.count <= maxLUTValues {
                    // Evaluate selector once per distinct tile value, binding only reachable branches!
                    var branches: [BoundRule] = []
                    var keyToIdx: [MapValue: Int32] = [:]
                    var otherIdx: Int32 = -1
                    func branchFor(_ selVal: MapValue) -> Int32 {
                        if let matchedRule = table[selVal] {
                            if let existing = keyToIdx[selVal] { return existing }
                            let idx = Int32(branches.count)
                            branches.append(bind(matchedRule, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel))
                            keyToIdx[selVal] = idx
                            return idx
                        }
                        if otherIdx < 0 {
                            otherIdx = Int32(branches.count)
                            branches.append(bind(otherwise, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel))
                        }
                        return otherIdx
                    }
                    let missIdx = branchFor(bx.evalSingleKey(-1, layer.values))
                    let n = layer.values.count
                    var idxLUT: [Int32] = []
                    idxLUT.reserveCapacity(n)
                    for vi in 0..<n {
                        idxLUT.append(branchFor(bx.evalSingleKey(vi, layer.values)))
                    }
                    if branches.count == 1 { return branches[0] }
                    return .matchKey(k, idxLUT, missIdx, branches)
                }
                var boundTable: [MapValue: BoundRule] = [:]
                boundTable.reserveCapacity(table.count)
                for (mk, mv) in table { boundTable[mk] = bind(mv, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel) }
                return .matchDynamic(bx, boundTable, bind(otherwise, zoom: zoom, layer: layer, hideBrunnel: hideBrunnel))
            }
        }

        private static func typeMaskFor(_ v: MapValue) -> UInt8 {
            guard case let .text(s) = v else { return 0 }
            switch s {
            case "Point": return 1 << VectorTile.Kind.point.rawValue
            case "LineString": return 1 << VectorTile.Kind.line.rawValue
            case "Polygon": return 1 << VectorTile.Kind.area.rawValue
            default: return 0
            }
        }

        @inline(__always) private static func evalLerp(_ a: MapValue, _ b: MapValue, _ t: Double) -> MapValue {
            switch (a, b) {
            case let (.number(p), .number(q)): return .number(p + (q - p) * t)
            case let (.colour(p), .colour(q)): return .colour(p + (q - p) * Float(t))
            default: return a
            }
        }

        @inline(__always) private static func evalLerpNum(_ a: MapValue, _ b: MapValue, _ t: Double) -> MapValue {
            guard let p = a.number, let q = b.number else { return a }
            return .number(p + (q - p) * t)
        }

        @inline(__always) private static func evalToNumber(_ v: MapValue) -> MapValue {
            switch v {
            case let .number(n): return .number(n)
            case let .text(t): return Double(t).map { .number($0) } ?? .none
            case let .flag(f): return .number(f ? 1 : 0)
            default: return .number(0)
            }
        }

        @inline(__always) private static func evalToText(_ v: MapValue) -> MapValue {
            switch v {
            case let .number(n): return .text(n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n))
            case let .text(t): return .text(t)
            case let .flag(f): return .text(f ? "true" : "false")
            default: return .text("")
            }
        }

        @inline(__always) private static func evalKind(_ v: MapValue) -> MapValue {
            switch v {
            case .number: return .text("number")
            case .text: return .text("string")
            case .flag: return .text("boolean")
            case .colour: return .text("color")
            case .list: return .text("array")
            case .none: return .text("null")
            }
        }

        private static func bendCurve(_ x: Double, _ c: SIMD4<Double>) -> Double {
            func on(_ t: Double, _ a: Double, _ b: Double) -> Double { 3 * a * t * (1 - t) * (1 - t) + 3 * b * t * t * (1 - t) + t * t * t }
            var low = 0.0, high = 1.0
            for _ in 0..<24 { let m = (low + high) / 2; if on(m, c.x, c.z) < x { low = m } else { high = m } }
            return on((low + high) / 2, c.y, c.w)
        }

        private func evalSingleKey(_ vi: Int, _ values: [MapValue]) -> MapValue {
            switch self {
            case let .constant(v): return v
            case .getKey: return vi >= 0 ? values[vi] : .none
            case let .flagLUT(_, lut, m): return .flag(vi >= 0 ? lut[vi] : m)
            case let .numberLUT(_, lut, m): return .number(vi >= 0 ? lut[vi] : m)
            case let .colourLUT(_, lut, m): return .colour(vi >= 0 ? lut[vi] : m)
            case let .valueLUT(_, lut, m): return vi >= 0 ? lut[vi] : m
            case let .matchKey(_, idxLUT, miss, branches):
                return branches[Int(vi >= 0 ? idxLUT[vi] : miss)].evalSingleKey(vi, values)
            case let .lerp(a, b, t):
                return Self.evalLerp(a.evalSingleKey(vi, values), b.evalSingleKey(vi, values), t)
            case let .lerpNum(a, b, t):
                return Self.evalLerpNum(a.evalSingleKey(vi, values), b.evalSingleKey(vi, values), t)
            case let .all(l):
                return .flag(l.allSatisfy { $0.evalSingleKey(vi, values).isTrue })
            case let .any(l):
                return .flag(l.contains { $0.evalSingleKey(vi, values).isTrue })
            case let .not(r):
                return .flag(!r.evalSingleKey(vi, values).isTrue)
            case let .equal(a, b):
                return .flag(a.evalSingleKey(vi, values) == b.evalSingleKey(vi, values))
            case let .greater(a, b):
                if let p = a.evalSingleKey(vi, values).number, let q = b.evalSingleKey(vi, values).number { return .flag(p > q) }
                return .flag(false)
            case let .rest(a, b):
                guard let p = a.evalSingleKey(vi, values).number, let q = b.evalSingleKey(vi, values).number, q != 0 else { return .none }
                return .number(p.truncatingRemainder(dividingBy: q))
            case let .choice(list, otherwise):
                for (t, v) in list where t.evalSingleKey(vi, values).isTrue { return v.evalSingleKey(vi, values) }
                return otherwise.evalSingleKey(vi, values)
            case let .steps(x, list):
                let at = x.evalSingleKey(vi, values).number ?? 0
                return (list.last { $0.0 <= at } ?? list.first)?.1.evalSingleKey(vi, values) ?? .none
            case let .curve(x, base, list):
                guard let first = list.first, let last = list.last else { return .none }
                let at = x.evalSingleKey(vi, values).number ?? 0
                if at <= first.0 { return first.1.evalSingleKey(vi, values) }
                if at >= last.0 { return last.1.evalSingleKey(vi, values) }
                let i = list.lastIndex { $0.0 <= at } ?? 0, (a, b) = (list[i], list[i + 1]), wide = b.0 - a.0
                let t = base == 1 ? (at - a.0) / wide : (pow(base, at - a.0) - 1) / (pow(base, wide) - 1)
                return Self.evalLerp(a.1.evalSingleKey(vi, values), b.1.evalSingleKey(vi, values), t)
            case let .bent(x, c, list):
                guard let at = x.evalSingleKey(vi, values).number, let k = list.lastIndex(where: { $0.0 <= at }), k + 1 < list.count else {
                    return BoundRule.curve(x, 1, list).evalSingleKey(vi, values)
                }
                let a = list[k], b = list[k + 1], t = Self.bendCurve((at - a.0) / (b.0 - a.0), c)
                return Self.evalLerpNum(a.1.evalSingleKey(vi, values), b.1.evalSingleKey(vi, values), t)
            case let .toNumber(r): return Self.evalToNumber(r.evalSingleKey(vi, values))
            case let .toText(r): return Self.evalToText(r.evalSingleKey(vi, values))
            case let .kind(r): return Self.evalKind(r.evalSingleKey(vi, values))
            case let .join(l):
                return .text(l.map { if case let .text(t) = Self.evalToText($0.evalSingleKey(vi, values)) { t } else { "" } }.joined())
            case let .length(r):
                if case let .text(t) = r.evalSingleKey(vi, values) { return .number(Double(t.count)) }
                return .number(0)
            case let .matchDynamic(x, table, otherwise):
                return (table[x.evalSingleKey(vi, values)] ?? otherwise).evalSingleKey(vi, values)
            case .type, .typeMask:
                return .none
            }
        }

        @inline(__always)
        func evalBool(_ kind: VectorTile.Kind, _ tagsP: UnsafePointer<UInt32>?, _ tLo: Int, _ tHi: Int, _ vals: UnsafeBufferPointer<MapValue>) -> Bool {
            switch self {
            case let .constant(v): return v.isTrue
            case let .typeMask(m): return (m & (1 << kind.rawValue)) != 0
            case let .flagLUT(k, lut, m):
                let vi = Self.findVal(k, tagsP, tLo, tHi, vals.count)
                return vi >= 0 ? lut[vi] : m
            case let .matchKey(k, idxLUT, miss, branches):
                let vi = Self.findVal(k, tagsP, tLo, tHi, vals.count)
                return branches[Int(vi >= 0 ? idxLUT[vi] : miss)].evalBool(kind, tagsP, tLo, tHi, vals)
            case let .all(l):
                for r in l { if !r.evalBool(kind, tagsP, tLo, tHi, vals) { return false } }
                return true
            case let .any(l):
                for r in l { if r.evalBool(kind, tagsP, tLo, tHi, vals) { return true } }
                return false
            case let .not(r):
                return !r.evalBool(kind, tagsP, tLo, tHi, vals)
            default:
                return evalValue(kind, tagsP, tLo, tHi, vals).isTrue
            }
        }

        @inline(__always)
        func evalNumber(_ kind: VectorTile.Kind, _ tagsP: UnsafePointer<UInt32>?, _ tLo: Int, _ tHi: Int, _ vals: UnsafeBufferPointer<MapValue>) -> Double? {
            switch self {
            case let .constant(v): return v.number
            case let .numberLUT(k, lut, m):
                let vi = Self.findVal(k, tagsP, tLo, tHi, vals.count)
                return vi >= 0 ? lut[vi] : m
            case let .matchKey(k, idxLUT, miss, branches):
                let vi = Self.findVal(k, tagsP, tLo, tHi, vals.count)
                return branches[Int(vi >= 0 ? idxLUT[vi] : miss)].evalNumber(kind, tagsP, tLo, tHi, vals)
            case let .lerp(a, b, t), let .lerpNum(a, b, t):
                if let p = a.evalNumber(kind, tagsP, tLo, tHi, vals), let q = b.evalNumber(kind, tagsP, tLo, tHi, vals) {
                    return p + (q - p) * t
                }
                return evalValue(kind, tagsP, tLo, tHi, vals).number
            default:
                return evalValue(kind, tagsP, tLo, tHi, vals).number
            }
        }

        @inline(__always)
        func evalColour(_ kind: VectorTile.Kind, _ tagsP: UnsafePointer<UInt32>?, _ tLo: Int, _ tHi: Int, _ vals: UnsafeBufferPointer<MapValue>) -> SIMD4<Float>? {
            switch self {
            case let .constant(.colour(c)): return c
            case .constant: return nil
            case let .colourLUT(k, lut, m):
                let vi = Self.findVal(k, tagsP, tLo, tHi, vals.count)
                return vi >= 0 ? lut[vi] : m
            case let .matchKey(k, idxLUT, miss, branches):
                let vi = Self.findVal(k, tagsP, tLo, tHi, vals.count)
                return branches[Int(vi >= 0 ? idxLUT[vi] : miss)].evalColour(kind, tagsP, tLo, tHi, vals)
            default:
                if case let .colour(c) = evalValue(kind, tagsP, tLo, tHi, vals) { return c }
                return nil
            }
        }

        func evalValue(_ kind: VectorTile.Kind, _ tagsP: UnsafePointer<UInt32>?, _ tLo: Int, _ tHi: Int, _ vals: UnsafeBufferPointer<MapValue>) -> MapValue {
            switch self {
            case let .constant(v): return v
            case let .getKey(k):
                let vi = Self.findVal(k, tagsP, tLo, tHi, vals.count)
                return vi >= 0 ? vals[vi] : .none
            case .type:
                return .text(kind == .line ? "LineString" : kind == .point ? "Point" : "Polygon")
            case let .typeMask(m):
                return .flag((m & (1 << kind.rawValue)) != 0)
            case let .flagLUT(k, lut, m):
                let vi = Self.findVal(k, tagsP, tLo, tHi, vals.count)
                return .flag(vi >= 0 ? lut[vi] : m)
            case let .numberLUT(k, lut, m):
                let vi = Self.findVal(k, tagsP, tLo, tHi, vals.count)
                return .number(vi >= 0 ? lut[vi] : m)
            case let .colourLUT(k, lut, m):
                let vi = Self.findVal(k, tagsP, tLo, tHi, vals.count)
                return .colour(vi >= 0 ? lut[vi] : m)
            case let .valueLUT(k, lut, m):
                let vi = Self.findVal(k, tagsP, tLo, tHi, vals.count)
                return vi >= 0 ? lut[vi] : m
            case let .matchKey(k, idxLUT, miss, branches):
                let vi = Self.findVal(k, tagsP, tLo, tHi, vals.count)
                return branches[Int(vi >= 0 ? idxLUT[vi] : miss)].evalValue(kind, tagsP, tLo, tHi, vals)
            case let .lerp(a, b, t):
                return Self.evalLerp(a.evalValue(kind, tagsP, tLo, tHi, vals), b.evalValue(kind, tagsP, tLo, tHi, vals), t)
            case let .lerpNum(a, b, t):
                return Self.evalLerpNum(a.evalValue(kind, tagsP, tLo, tHi, vals), b.evalValue(kind, tagsP, tLo, tHi, vals), t)
            case let .all(l):
                for r in l { if !r.evalBool(kind, tagsP, tLo, tHi, vals) { return .flag(false) } }
                return .flag(true)
            case let .any(l):
                for r in l { if r.evalBool(kind, tagsP, tLo, tHi, vals) { return .flag(true) } }
                return .flag(false)
            case let .not(r):
                return .flag(!r.evalBool(kind, tagsP, tLo, tHi, vals))
            case let .equal(a, b):
                return .flag(a.evalValue(kind, tagsP, tLo, tHi, vals) == b.evalValue(kind, tagsP, tLo, tHi, vals))
            case let .greater(a, b):
                if let p = a.evalNumber(kind, tagsP, tLo, tHi, vals), let q = b.evalNumber(kind, tagsP, tLo, tHi, vals) { return .flag(p > q) }
                return .flag(false)
            case let .rest(a, b):
                guard let p = a.evalNumber(kind, tagsP, tLo, tHi, vals), let q = b.evalNumber(kind, tagsP, tLo, tHi, vals), q != 0 else { return .none }
                return .number(p.truncatingRemainder(dividingBy: q))
            case let .choice(list, otherwise):
                for (t, v) in list where t.evalBool(kind, tagsP, tLo, tHi, vals) { return v.evalValue(kind, tagsP, tLo, tHi, vals) }
                return otherwise.evalValue(kind, tagsP, tLo, tHi, vals)
            case let .steps(x, list):
                let at = x.evalNumber(kind, tagsP, tLo, tHi, vals) ?? 0
                return (list.last { $0.0 <= at } ?? list.first)?.1.evalValue(kind, tagsP, tLo, tHi, vals) ?? .none
            case let .curve(x, base, list):
                guard let first = list.first, let last = list.last else { return .none }
                let at = x.evalNumber(kind, tagsP, tLo, tHi, vals) ?? 0
                if at <= first.0 { return first.1.evalValue(kind, tagsP, tLo, tHi, vals) }
                if at >= last.0 { return last.1.evalValue(kind, tagsP, tLo, tHi, vals) }
                let i = list.lastIndex { $0.0 <= at } ?? 0, (a, b) = (list[i], list[i + 1]), wide = b.0 - a.0
                let t = base == 1 ? (at - a.0) / wide : (pow(base, at - a.0) - 1) / (pow(base, wide) - 1)
                return Self.evalLerp(a.1.evalValue(kind, tagsP, tLo, tHi, vals), b.1.evalValue(kind, tagsP, tLo, tHi, vals), t)
            case let .bent(x, c, list):
                guard let at = x.evalNumber(kind, tagsP, tLo, tHi, vals), let k = list.lastIndex(where: { $0.0 <= at }), k + 1 < list.count else {
                    return BoundRule.curve(x, 1, list).evalValue(kind, tagsP, tLo, tHi, vals)
                }
                let a = list[k], b = list[k + 1], t = Self.bendCurve((at - a.0) / (b.0 - a.0), c)
                return Self.evalLerpNum(a.1.evalValue(kind, tagsP, tLo, tHi, vals), b.1.evalValue(kind, tagsP, tLo, tHi, vals), t)
            case let .toNumber(r): return Self.evalToNumber(r.evalValue(kind, tagsP, tLo, tHi, vals))
            case let .toText(r): return Self.evalToText(r.evalValue(kind, tagsP, tLo, tHi, vals))
            case let .kind(r): return Self.evalKind(r.evalValue(kind, tagsP, tLo, tHi, vals))
            case let .join(l):
                return .text(l.map { if case let .text(t) = Self.evalToText($0.evalValue(kind, tagsP, tLo, tHi, vals)) { t } else { "" } }.joined())
            case let .length(r):
                if case let .text(t) = r.evalValue(kind, tagsP, tLo, tHi, vals) { return .number(Double(t.count)) }
                return .number(0)
            case let .matchDynamic(x, table, otherwise):
                return (table[x.evalValue(kind, tagsP, tLo, tHi, vals)] ?? otherwise).evalValue(kind, tagsP, tLo, tHi, vals)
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
        var i = 0
        if (Int(bitPattern: to) & 15) == 0 {
            let n4 = n >> 2
            let px4 = to.bindMemory(to: SIMD4<UInt32>.self, capacity: n4)
            let mask = SIMD4<UInt32>(repeating: 0x00ff_ffff)
            let wantV = SIMD4<UInt32>(repeating: want)
            let alphaV = SIMD4<UInt32>(repeating: 0xff00_0000)
            var k = 0
            while k < n4 {
                let v = px4[k] & mask
                px4[k] = v.replacing(with: v | alphaV, where: v .== wantV)
                k &+= 1
            }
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
            let n4 = total >> 2
            let px4 = to.bindMemory(to: SIMD4<UInt32>.self, capacity: n4)
            let mask = SIMD4<UInt32>(repeating: 0x00ff_ffff)
            var k = 0
            while k < n4 { px4[k] &= mask; k &+= 1 }
            i = n4 << 2
        }
        while i < total { px[i] &= 0xffffff; i &+= 1 }
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9
    }
}
