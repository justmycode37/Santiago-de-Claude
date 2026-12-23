import CoreGraphics
import Foundation
import ImageIO
import simd

/// Draws a page of the ground, away from the main thread.
actor GroundDrawing {
    /// A tile read, and which of its areas and lines each layer of the style takes: light and dark have layers of their own.
    private final class Read {
        let tile: VectorTile
        var takes: [Bool: [Int: [Int32]]] = [:], used = 0
        init(_ t: VectorTile) { tile = t }
    }
    private struct Name: Hashable { var key: TileKey, relief: Bool }

    /// Style compiled once per look so zoom-only rules and source booleans are known without re-checking per feature.
    private struct CompiledStyle {
        struct Layer {
            let index: Int
            let isRelief: Bool
            let from: String
            let isArea: Bool
            let least: Double, most: Double
            let filter: GroundStyle.Rule?
            let colour: GroundStyle.Rule, colourStatic: Bool
            let opacity: GroundStyle.Rule, opacityStatic: Bool
            let width: GroundStyle.Rule, widthStatic: Bool
            let blur: GroundStyle.Rule, blurStatic: Bool
            let dash: GroundStyle.Rule?, dashStatic: Bool
            let cap: CGLineCap, join: CGLineJoin
            let widest: Double?
            let metres: GroundStyle.Rule?, more: Double, thinnest: Double
            let round: GroundStyle.Inside?
            let bend: Double
        }
        let ground: SIMD4<Float>
        let water: SIMD4<Float>
        let names: Set<String>
        let layers: [Layer]

        init(_ s: GroundStyle) {
            ground = s.ground
            water = s.water
            names = s.names
            layers = s.layers.enumerated().map { (i, l) in
                Layer(
                    index: i,
                    isRelief: l.source == "relief",
                    from: l.from,
                    isArea: l.isArea,
                    least: l.least,
                    most: l.most,
                    filter: l.filter,
                    colour: l.colour, colourStatic: !Self.needsFeature(l.colour),
                    opacity: l.opacity, opacityStatic: !Self.needsFeature(l.opacity),
                    width: l.width, widthStatic: !Self.needsFeature(l.width),
                    blur: l.blur, blurStatic: !Self.needsFeature(l.blur),
                    dash: l.dash, dashStatic: l.dash.map { !Self.needsFeature($0) } ?? true,
                    cap: l.cap == "round" ? .round : l.cap == "square" ? .square : .butt,
                    join: l.join == "round" ? .round : l.join == "bevel" ? .bevel : .miter,
                    widest: l.widest,
                    metres: l.metres, more: l.more, thinnest: l.thinnest,
                    round: l.round,
                    bend: l.bend
                )
            }
        }

        private static func needsFeature(_ r: GroundStyle.Rule) -> Bool {
            switch r {
            case .value, .zoom: return false
            case .get, .has, .type: return true
            case let .match(v, tbl, o): return needsFeature(v) || needsFeature(o) || tbl.values.contains(where: needsFeature)
            case let .choice(list, o): return needsFeature(o) || list.contains { needsFeature($0.0) || needsFeature($0.1) }
            case let .steps(x, list): return needsFeature(x) || list.contains { needsFeature($0.1) }
            case let .curve(x, _, list), let .bent(x, _, list): return needsFeature(x) || list.contains { needsFeature($0.1) }
            case let .all(l), let .any(l), let .join(l): return l.contains(where: needsFeature)
            case let .not(a), let .toNumber(a), let .toText(a), let .kind(a), let .length(a): return needsFeature(a)
            case let .equal(a, b), let .greater(a, b), let .rest(a, b): return needsFeature(a) || needsFeature(b)
            }
        }
    }

    /// Pre-bound rule where `.get(String)` / `.has(String)` have been resolved to integer `UInt32` key IDs,
    /// zoom-only subexpressions are constant-folded, and common `match`/`equal` patterns over `layer.values`
    /// compile into dense flat lookup tables (zero String hashing, zero MapValue ARC, zero AST recursion!).
    private indirect enum BoundRule {
        case value(MapValue)
        case getID(UInt32)
        case hasID(UInt32)
        case type
        /// Flat dense LUTs indexed directly by `valIdx` in `layer.values`!
        case flagLUT(UInt32, [Bool], Bool)
        case numberLUT(UInt32, [Double?], Double?)
        case colorLUT(UInt32, [SIMD4<Float>?], SIMD4<Float>?)
        case matchKey(UInt32, [BoundRule], BoundRule)
        case match(BoundRule, [MapValue: BoundRule], BoundRule)
        case choice([(BoundRule, BoundRule)], BoundRule)
        case steps(BoundRule, [(Double, BoundRule)])
        case curve(BoundRule, Double, [(Double, BoundRule)])
        case bent(BoundRule, SIMD4<Double>, [(Double, BoundRule)])
        case all([BoundRule]), any([BoundRule]), not(BoundRule)
        case equal(BoundRule, BoundRule), greater(BoundRule, BoundRule), rest(BoundRule, BoundRule)
        case toNumber(BoundRule), toText(BoundRule), kind(BoundRule)
        case join([BoundRule]), length(BoundRule)

        static func bind(_ r: GroundStyle.Rule, keys: [String: UInt32], values: [MapValue], zoom: Double) -> BoundRule {
            switch r {
            case let .value(v): return .value(v)
            case .zoom: return .value(.number(zoom))
            case .type: return .type
            case let .get(k): return keys[k].map(BoundRule.getID) ?? .value(.none)
            case let .has(k): return keys[k].map(BoundRule.hasID) ?? .value(.flag(false))
            case let .not(a):
                let ba = bind(a, keys: keys, values: values, zoom: zoom)
                if case let .value(v) = ba { return .value(.flag(!v.isTrue)) }
                if case let .flagLUT(kid, tbl, fb) = ba { return .flagLUT(kid, tbl.map { !$0 }, !fb) }
                return .not(ba)
            case let .equal(a, b):
                let ba = bind(a, keys: keys, values: values, zoom: zoom), bb = bind(b, keys: keys, values: values, zoom: zoom)
                if case let .value(va) = ba, case let .value(vb) = bb { return .value(.flag(va == vb)) }
                if case let .getID(kid) = ba, case let .value(vb) = bb {
                    return .flagLUT(kid, values.map { $0 == vb }, MapValue.none == vb)
                }
                if case let .value(va) = ba, case let .getID(kid) = bb {
                    return .flagLUT(kid, values.map { va == $0 }, va == MapValue.none)
                }
                return .equal(ba, bb)
            case let .greater(a, b):
                let ba = bind(a, keys: keys, values: values, zoom: zoom), bb = bind(b, keys: keys, values: values, zoom: zoom)
                if case let .value(va) = ba, case let .value(vb) = bb {
                    if let p = va.number, let q = vb.number { return .value(.flag(p > q)) }
                    return .value(.flag(false))
                }
                if case let .getID(kid) = ba, case let .value(vb) = bb, let q = vb.number {
                    return .flagLUT(kid, values.map { ($0.number ?? -.infinity) > q }, false)
                }
                return .greater(ba, bb)
            case let .rest(a, b):
                let ba = bind(a, keys: keys, values: values, zoom: zoom), bb = bind(b, keys: keys, values: values, zoom: zoom)
                if case let .value(va) = ba, case let .value(vb) = bb {
                    guard let p = va.number, let q = vb.number, q != 0 else { return .value(.none) }
                    return .value(.number(p.truncatingRemainder(dividingBy: q)))
                }
                return .rest(ba, bb)
            case let .all(list):
                var out: [BoundRule] = []
                for item in list {
                    let b = bind(item, keys: keys, values: values, zoom: zoom)
                    if case let .value(v) = b {
                        if !v.isTrue { return .value(.flag(false)) }
                        continue
                    }
                    out.append(b)
                }
                return out.isEmpty ? .value(.flag(true)) : (out.count == 1 ? out[0] : .all(out))
            case let .any(list):
                var out: [BoundRule] = []
                for item in list {
                    let b = bind(item, keys: keys, values: values, zoom: zoom)
                    if case let .value(v) = b {
                        if v.isTrue { return .value(.flag(true)) }
                        continue
                    }
                    out.append(b)
                }
                return out.isEmpty ? .value(.flag(false)) : (out.count == 1 ? out[0] : .any(out))
            case let .match(v, tbl, otherwise):
                let bv = bind(v, keys: keys, values: values, zoom: zoom)
                let bo = bind(otherwise, keys: keys, values: values, zoom: zoom)
                if case let .value(val) = bv { return tbl[val].map { bind($0, keys: keys, values: values, zoom: zoom) } ?? bo }
                let boundTbl = tbl.mapValues { bind($0, keys: keys, values: values, zoom: zoom) }
                if case let .getID(kid) = bv {
                    let rules = values.map { boundTbl[$0] ?? bo }
                    // Collapse into zero-ARC flat LUT when every branch is a constant value!
                    var allFlags = true, allNums = true, allCols = true
                    var fArr: [Bool] = [], nArr: [Double?] = [], cArr: [SIMD4<Float>?] = []
                    let fFb: Bool, nFb: Double?, cFb: SIMD4<Float>?
                    switch bo {
                    case let .value(.flag(f)): fFb = f; allNums = false; allCols = false; nFb = nil; cFb = nil
                    case let .value(.number(n)): nFb = n; allFlags = false; allCols = false; fFb = false; cFb = nil
                    case let .value(.colour(col)): cFb = col; allFlags = false; allNums = false; fFb = false; nFb = nil
                    case .value(.none): fFb = false; nFb = nil; cFb = nil
                    default: allFlags = false; allNums = false; allCols = false; fFb = false; nFb = nil; cFb = nil
                    }
                    if allFlags || allNums || allCols {
                        for br in rules {
                            switch br {
                            case let .value(.flag(f)) where allFlags: fArr.append(f); allNums = false; allCols = false
                            case let .value(.number(n)) where allNums: nArr.append(n); allFlags = false; allCols = false
                            case let .value(.colour(col)) where allCols: cArr.append(col); allFlags = false; allNums = false
                            case .value(.none):
                                if allFlags { fArr.append(false) }
                                if allNums { nArr.append(nil) }
                                if allCols { cArr.append(nil) }
                            default: allFlags = false; allNums = false; allCols = false
                            }
                            if !allFlags && !allNums && !allCols { break }
                        }
                        if allFlags { return .flagLUT(kid, fArr, fFb) }
                        if allNums { return .numberLUT(kid, nArr, nFb) }
                        if allCols { return .colorLUT(kid, cArr, cFb) }
                    }
                    return .matchKey(kid, rules, bo)
                }
                return .match(bv, boundTbl, bo)
            case let .choice(list, otherwise):
                var out: [(BoundRule, BoundRule)] = []
                for (t, v) in list {
                    let bt = bind(t, keys: keys, values: values, zoom: zoom)
                    if case let .value(tv) = bt {
                        if tv.isTrue { return bind(v, keys: keys, values: values, zoom: zoom) }
                        continue
                    }
                    out.append((bt, bind(v, keys: keys, values: values, zoom: zoom)))
                }
                let bo = bind(otherwise, keys: keys, values: values, zoom: zoom)
                return out.isEmpty ? bo : .choice(out, bo)
            case let .steps(x, list):
                let bx = bind(x, keys: keys, values: values, zoom: zoom)
                if case let .value(xv) = bx {
                    let at = xv.number ?? 0
                    let chosen = list.last { $0.0 <= at } ?? list.first
                    return chosen.map { bind($0.1, keys: keys, values: values, zoom: zoom) } ?? .value(.none)
                }
                return .steps(bx, list.map { ($0.0, bind($0.1, keys: keys, values: values, zoom: zoom)) })
            case let .curve(x, base, list):
                let bx = bind(x, keys: keys, values: values, zoom: zoom)
                if case let .value(xv) = bx {
                    guard let first = list.first, let last = list.last else { return .value(.none) }
                    let at = xv.number ?? 0
                    if at <= first.0 { return bind(first.1, keys: keys, values: values, zoom: zoom) }
                    if at >= last.0 { return bind(last.1, keys: keys, values: values, zoom: zoom) }
                    let idx = list.lastIndex { $0.0 <= at } ?? 0
                    let a = list[idx], b = list[idx + 1], wide = b.0 - a.0
                    let t = base == 1 ? (at - a.0) / wide : (pow(base, at - a.0) - 1) / (pow(base, wide) - 1)
                    let ba = bind(a.1, keys: keys, values: values, zoom: zoom), bb = bind(b.1, keys: keys, values: values, zoom: zoom)
                    if case let .value(va) = ba, case let .value(vb) = bb {
                        switch (va, vb) {
                        case let (.number(p), .number(q)): return .value(.number(p + (q - p) * t))
                        case let (.colour(p), .colour(q)): return .value(.colour(p + (q - p) * Float(t)))
                        default: return .value(va)
                        }
                    }
                    return .curve(bx, base, [(a.0, ba), (b.0, bb)])
                }
                return .curve(bx, base, list.map { ($0.0, bind($0.1, keys: keys, values: values, zoom: zoom)) })
            case let .toNumber(a):
                let ba = bind(a, keys: keys, values: values, zoom: zoom)
                if case let .value(v) = ba { return .value(Self.evalToNumber(v)) }
                return .toNumber(ba)
            case let .toText(a):
                let ba = bind(a, keys: keys, values: values, zoom: zoom)
                if case let .value(v) = ba { return .value(Self.evalToText(v)) }
                return .toText(ba)
            case let .kind(a):
                let ba = bind(a, keys: keys, values: values, zoom: zoom)
                if case let .value(v) = ba { return .value(Self.evalKind(v)) }
                return .kind(ba)
            case let .join(list):
                let bound = list.map { bind($0, keys: keys, values: values, zoom: zoom) }
                if bound.allSatisfy({ if case .value = $0 { true } else { false } }) {
                    return .value(.text(bound.map { if case let .value(v) = $0, case let .text(t) = Self.evalToText(v) { t } else { "" } }.joined()))
                }
                return .join(bound)
            case let .length(a):
                let ba = bind(a, keys: keys, values: values, zoom: zoom)
                if case let .value(.text(t)) = ba { return .value(.number(Double(t.count))) }
                if case .value = ba { return .value(.number(0)) }
                return .length(ba)
            case let .bent(x, c, list):
                let bx = bind(x, keys: keys, values: values, zoom: zoom)
                let boundList = list.map { ($0.0, bind($0.1, keys: keys, values: values, zoom: zoom)) }
                if case let .value(xv) = bx, let at = xv.number {
                    guard let k = boundList.lastIndex(where: { $0.0 <= at }), k + 1 < boundList.count else {
                        return bind(.curve(x, 1, list), keys: keys, values: values, zoom: zoom)
                    }
                    let a = boundList[k], b = boundList[k + 1], t = Self.evalBend((at - a.0) / (b.0 - a.0), c)
                    if case let .value(.number(p)) = a.1, case let .value(.number(q)) = b.1 { return .value(.number(p + (q - p) * t)) }
                    if case .value = a.1, case .value = b.1 { return a.1 }
                }
                return .bent(bx, c, boundList)
            }
        }

        private static func evalBend(_ x: Double, _ c: SIMD4<Double>) -> Double {
            func on(_ t: Double, _ a: Double, _ b: Double) -> Double { 3 * a * t * (1 - t) * (1 - t) + 3 * b * t * t * (1 - t) + t * t * t }
            var low = 0.0, high = 1.0
            for _ in 0..<24 { let m = (low + high) / 2; if on(m, c.x, c.z) < x { low = m } else { high = m } }
            return on((low + high) / 2, c.y, c.w)
        }

        @inline(__always) private static func findVal(_ tagsP: UnsafePointer<UInt32>, _ range: Range<Int>, _ keyID: UInt32) -> Int {
            var i = range.lowerBound
            let end = range.upperBound &- 1
            while i < end {
                if tagsP[i] == keyID { return Int(tagsP[i &+ 1]) }
                i &+= 2
            }
            return -1
        }

        @inline(__always) func evalBool(_ tagsP: UnsafePointer<UInt32>, _ layer: VectorTile.Layer, _ f: VectorTile.Feature) -> Bool {
            switch self {
            case let .value(v): return v.isTrue
            case let .flagLUT(kid, tbl, fb):
                let vi = Self.findVal(tagsP, f.tags, kid)
                return vi >= 0 && vi < tbl.count ? tbl[vi] : fb
            case let .hasID(kid):
                let vi = Self.findVal(tagsP, f.tags, kid)
                return vi >= 0 && vi < layer.values.count && layer.values[vi] != .none
            case let .all(l):
                for item in l where !item.evalBool(tagsP, layer, f) { return false }
                return true
            case let .any(l):
                for item in l where item.evalBool(tagsP, layer, f) { return true }
                return false
            case let .not(r): return !r.evalBool(tagsP, layer, f)
            case let .matchKey(kid, tbl, fb):
                let vi = Self.findVal(tagsP, f.tags, kid)
                return (vi >= 0 && vi < tbl.count ? tbl[vi] : fb).evalBool(tagsP, layer, f)
            default:
                return eval(tagsP, layer, f).isTrue
            }
        }

        @inline(__always) func evalNumber(_ tagsP: UnsafePointer<UInt32>, _ layer: VectorTile.Layer, _ f: VectorTile.Feature) -> Double? {
            switch self {
            case let .value(v): return v.number
            case let .numberLUT(kid, tbl, fb):
                let vi = Self.findVal(tagsP, f.tags, kid)
                return vi >= 0 && vi < tbl.count ? tbl[vi] : fb
            case let .matchKey(kid, tbl, fb):
                let vi = Self.findVal(tagsP, f.tags, kid)
                return (vi >= 0 && vi < tbl.count ? tbl[vi] : fb).evalNumber(tagsP, layer, f)
            case let .choice(list, otherwise):
                for (t, v) in list where t.evalBool(tagsP, layer, f) { return v.evalNumber(tagsP, layer, f) }
                return otherwise.evalNumber(tagsP, layer, f)
            default:
                return eval(tagsP, layer, f).number
            }
        }

        @inline(__always) func evalColor(_ tagsP: UnsafePointer<UInt32>, _ layer: VectorTile.Layer, _ f: VectorTile.Feature) -> SIMD4<Float>? {
            switch self {
            case let .value(.colour(c)): return c
            case .value: return nil
            case let .colorLUT(kid, tbl, fb):
                let vi = Self.findVal(tagsP, f.tags, kid)
                return vi >= 0 && vi < tbl.count ? tbl[vi] : fb
            case let .matchKey(kid, tbl, fb):
                let vi = Self.findVal(tagsP, f.tags, kid)
                return (vi >= 0 && vi < tbl.count ? tbl[vi] : fb).evalColor(tagsP, layer, f)
            case let .choice(list, otherwise):
                for (t, v) in list where t.evalBool(tagsP, layer, f) { return v.evalColor(tagsP, layer, f) }
                return otherwise.evalColor(tagsP, layer, f)
            default:
                if case let .colour(c) = eval(tagsP, layer, f) { return c }
                return nil
            }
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

        @inline(__always) func eval(_ tagsP: UnsafePointer<UInt32>, _ layer: VectorTile.Layer, _ f: VectorTile.Feature) -> MapValue {
            switch self {
            case let .value(v): return v
            case let .getID(id):
                let vi = Self.findVal(tagsP, f.tags, id)
                return vi >= 0 && vi < layer.values.count ? layer.values[vi] : .none
            case let .hasID(id):
                let vi = Self.findVal(tagsP, f.tags, id)
                return .flag(vi >= 0 && vi < layer.values.count && layer.values[vi] != .none)
            case .type: return .text(f.kind == .line ? "LineString" : f.kind == .point ? "Point" : "Polygon")
            case let .flagLUT(kid, tbl, fb):
                let vi = Self.findVal(tagsP, f.tags, kid)
                return .flag(vi >= 0 && vi < tbl.count ? tbl[vi] : fb)
            case let .numberLUT(kid, tbl, fb):
                let vi = Self.findVal(tagsP, f.tags, kid)
                let n = vi >= 0 && vi < tbl.count ? tbl[vi] : fb
                return n.map(MapValue.number) ?? .none
            case let .colorLUT(kid, tbl, fb):
                let vi = Self.findVal(tagsP, f.tags, kid)
                let col = vi >= 0 && vi < tbl.count ? tbl[vi] : fb
                return col.map(MapValue.colour) ?? .none
            case let .matchKey(kid, tbl, fb):
                let vi = Self.findVal(tagsP, f.tags, kid)
                return (vi >= 0 && vi < tbl.count ? tbl[vi] : fb).eval(tagsP, layer, f)
            case let .match(v, table, otherwise): return (table[v.eval(tagsP, layer, f)] ?? otherwise).eval(tagsP, layer, f)
            case let .choice(list, otherwise):
                for (test, v) in list where test.evalBool(tagsP, layer, f) { return v.eval(tagsP, layer, f) }
                return otherwise.eval(tagsP, layer, f)
            case let .steps(x, list):
                let at = x.evalNumber(tagsP, layer, f) ?? 0
                return (list.last { $0.0 <= at } ?? list.first)?.1.eval(tagsP, layer, f) ?? .none
            case let .curve(x, base, list):
                guard let first = list.first, let last = list.last else { return .none }
                let at = x.evalNumber(tagsP, layer, f) ?? 0
                if at <= first.0 { return first.1.eval(tagsP, layer, f) }
                if at >= last.0 { return last.1.eval(tagsP, layer, f) }
                let idx = list.lastIndex { $0.0 <= at } ?? 0
                let a = list[idx], b = list[idx + 1], wide = b.0 - a.0
                let t = base == 1 ? (at - a.0) / wide : (pow(base, at - a.0) - 1) / (pow(base, wide) - 1)
                switch (a.1.eval(tagsP, layer, f), b.1.eval(tagsP, layer, f)) {
                case let (.number(p), .number(q)): return .number(p + (q - p) * t)
                case let (.colour(p), .colour(q)): return .colour(p + (q - p) * Float(t))
                case let (p, _): return p
                }
            case let .all(l):
                for item in l where !item.evalBool(tagsP, layer, f) { return .flag(false) }
                return .flag(true)
            case let .any(l):
                for item in l where item.evalBool(tagsP, layer, f) { return .flag(true) }
                return .flag(false)
            case let .not(r): return .flag(!r.evalBool(tagsP, layer, f))
            case let .equal(a, b): return .flag(a.eval(tagsP, layer, f) == b.eval(tagsP, layer, f))
            case let .greater(a, b):
                if let p = a.evalNumber(tagsP, layer, f), let q = b.evalNumber(tagsP, layer, f) { return .flag(p > q) }
                return .flag(false)
            case let .rest(a, b):
                guard let p = a.evalNumber(tagsP, layer, f), let q = b.evalNumber(tagsP, layer, f), q != 0 else { return .none }
                return .number(p.truncatingRemainder(dividingBy: q))
            case let .toNumber(r): return Self.evalToNumber(r.eval(tagsP, layer, f))
            case let .toText(r): return Self.evalToText(r.eval(tagsP, layer, f))
            case let .kind(r): return Self.evalKind(r.eval(tagsP, layer, f))
            case let .join(l):
                return .text(l.map { if case let .text(t) = Self.evalToText($0.eval(tagsP, layer, f)) { t } else { "" } }.joined())
            case let .length(r):
                if case let .text(t) = r.eval(tagsP, layer, f) { return .number(Double(t.count)) }
                return .number(0)
            case let .bent(x, c, list):
                guard let at = x.evalNumber(tagsP, layer, f), let k = list.lastIndex(where: { $0.0 <= at }), k + 1 < list.count else {
                    return BoundRule.curve(x, 1, list).eval(tagsP, layer, f)
                }
                let a = list[k], b = list[k + 1], t = Self.evalBend((at - a.0) / (b.0 - a.0), c)
                guard let p = a.1.evalNumber(tagsP, layer, f), let q = b.1.evalNumber(tagsP, layer, f) else { return a.1.eval(tagsP, layer, f) }
                return .number(p + (q - p) * t)
            }
        }
    }

    /// By whether it is the dark one; compiled when first needed.
    private var styles: [Bool: CompiledStyle]
    private var read: [Name: Read] = [:]
    private var colorCache: [SIMD4<Float>: CGColor] = [:]
    private var count = 0
    private static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    init(_ styles: [Bool: GroundStyle] = [:]) {
        self.styles = styles.mapValues(CompiledStyle.init)
    }

    /// Pixels of a page for a point of the flat map, and how much the map's zoom is below the page's level: a page is seen where one of its pixels covers one or two of
    /// the screen's, this is between the two.
    static let points = 1.5 * 2.0.squareRoot(), below = log2(points)

    /// A style of the flat map, as the app has it.
    static func file(_ name: String) -> Data? {
        let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "Data/Map") ?? Bundle.main.url(forResource: name, withExtension: "json") ?? folder?.appending(path: "\(name).json")
        return url.flatMap { try? Data(contentsOf: $0) }
    }

    private static func style(dark: Bool) -> CompiledStyle? {
        guard let data = file(dark ? "ground-dark" : "ground-light"),
              let parsed = try? GroundStyle(data).world(dark: dark) else { return nil }
        return CompiledStyle(parsed)
    }
    /// Where the styles are when there is no app round this: tests and tools.
    nonisolated(unsafe) static var folder: URL?

    func map(_ page: TileKey, dark: Bool, decks: Bool = false, base: TileBlob?, relief: TileBlob?, _ memory: GroundMaker.Memory) -> Double {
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
        let baseRead = open(base, false)
        let reliefRead = open(relief, true)
        while read.count > 8, let old = read.min(by: { $0.value.used < $1.value.used })?.key { read[old] = nil }
        Self.draw(page, up: up, style, dark, noBridges: decks && page.level >= BridgePart.level, memory.to, base: baseRead, relief: reliefRead, colorCache: &colorCache)
        Self.water(memory.to, style.water)
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9
    }

    @inline(__always)
    private static func cachedColor(_ v: SIMD4<Float>, _ cache: inout [SIMD4<Float>: CGColor]) -> CGColor {
        if let hit = cache[v] { return hit }
        var comps: (CGFloat, CGFloat, CGFloat, CGFloat) = (CGFloat(v.x), CGFloat(v.y), CGFloat(v.z), CGFloat(v.w))
        let col = withUnsafePointer(to: &comps) { p in
            p.withMemoryRebound(to: CGFloat.self, capacity: 4) { CGColor(colorSpace: srgbSpace, components: $0)! }
        }
        cache[v] = col
        return col
    }

    /// Computes an 8×8 tile-grid occupancy bitmask for a page-space bounding box to allow zero-overlap batching of translucent features.
    @inline(__always)
    private static func cellMask(lowX: Double, lowY: Double, highX: Double, highY: Double, pad: Double) -> UInt64 {
        let invCell = 8.0 / Double(GroundPages.full)
        let x0 = max(0, min(7, Int(((lowX - pad) * invCell).rounded(.down))))
        let x1 = max(0, min(7, Int(((highX + pad) * invCell).rounded(.down))))
        let y0 = max(0, min(7, Int(((lowY - pad) * invCell).rounded(.down))))
        let y1 = max(0, min(7, Int(((highY + pad) * invCell).rounded(.down))))
        let rowBits: UInt64 = ((1 &<< UInt64(x1 - x0 + 1)) &- 1) &<< UInt64(x0)
        var mask: UInt64 = 0
        for y in y0...y1 { mask |= rowBits &<< UInt64(y &* 8) }
        return mask
    }

    private static func draw(_ page: TileKey, up: Int, _ style: CompiledStyle, _ dark: Bool, noBridges: Bool, _ to: UnsafeMutableRawPointer, base: Read?, relief: Read?, colorCache: inout [SIMD4<Float>: CGColor]) {
        let n = GroundPages.full, side = Double(GroundPages.side), zoom = Double(page.level) - below
        guard let c = CGContext(data: to, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: srgbSpace,
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }

        // Fast integer fill of background colour (replaces CGContext.fill over full 528×528 buffer!)
        let bg = style.ground
        let bgB = UInt32(max(0, min(255, (bg.z * 255).rounded())))
        let bgG = UInt32(max(0, min(255, (bg.y * 255).rounded())))
        let bgR = UInt32(max(0, min(255, (bg.x * 255).rounded())))
        let bgPx: UInt32 = (bgR << 16) | (bgG << 8) | bgB
        let bgVec = SIMD4<UInt32>(repeating: bgPx)
        let vecPtr = to.bindMemory(to: SIMD4<UInt32>.self, capacity: (n * n) / 4)
        for i in 0..<(n * n / 4) { vecPtr[i] = bgVec }

        // Keep CGContext CTM strictly identity (flip Y directly when mapping tile -> page coordinates!)
        let times = Double(1 << up)
        let cornerX = Double(Int(page.x) & ((1 << up) - 1)) * side - Double(GroundPages.margin)
        let cornerY = Double(Int(page.y) & ((1 << up) - 1)) * side - Double(GroundPages.margin)
        let cornerYFlip = Double(n) + cornerY
        let metres = GroundPages.rect(page).width / side * LocalFrame.equatorM / cosh(.pi * (1 - 2 * (Double(page.y) + 0.5) / Double(1 << Int(page.level))))

        var hasDashSet = false
        var lastFillColor = SIMD4<Float>(-1, -1, -1, -1)
        var lastStrokeColor = SIMD4<Float>(-1, -1, -1, -1)
        var lastStrokeWidth: Double = -1
        var linePts: [CGPoint] = []
        linePts.reserveCapacity(128)
        var clipA: [SIMD2<Double>] = []
        var clipB: [SIMD2<Double>] = []
        clipA.reserveCapacity(128)
        clipB.reserveCapacity(128)

        for l in style.layers where zoom >= l.least && zoom < l.most {
            if Task.isCancelled { return }
            guard let read = l.isRelief ? relief : base, let layer = read.tile.layers[l.from] else { continue }

            // Cached feature filter per (tile, dark, style layer index) with pre-bound key IDs & flat LUTs!
            let takes: [Int32]
            if let cached = read.takes[dark]?[l.index] {
                takes = cached
            } else {
                var list: [Int32] = []
                if let filter = l.filter {
                    let bound = BoundRule.bind(filter, keys: layer.keys, values: layer.values, zoom: zoom)
                    if case let .value(v) = bound {
                        if v.isTrue {
                            list.reserveCapacity(layer.features.count)
                            for k in 0..<layer.features.count {
                                if !l.isArea || layer.features[k].kind == .area { list.append(Int32(k)) }
                            }
                        }
                    } else {
                        list.reserveCapacity(layer.features.count / 4)
                        layer.tags.withUnsafeBufferPointer { tagsBuf in
                            let tagsP = tagsBuf.baseAddress ?? UnsafePointer(bitPattern: 4)!
                            layer.features.withUnsafeBufferPointer { fBuf in
                                for k in 0..<fBuf.count {
                                    let f = fBuf[k]
                                    if l.isArea && f.kind != .area { continue }
                                    if bound.evalBool(tagsP, layer, f) { list.append(Int32(k)) }
                                }
                            }
                        }
                    }
                } else {
                    list.reserveCapacity(layer.features.count)
                    for k in 0..<layer.features.count {
                        if !l.isArea || layer.features[k].kind == .area { list.append(Int32(k)) }
                    }
                }
                read.takes[dark, default: [:]][l.index] = list
                takes = list
            }
            guard !takes.isEmpty else { continue }

            let scale = side * times / Double(layer.extent)
            let invScale = 1.0 / scale
            let room = 40.0
            // Integer tile-space culling bounds (eliminates float conversion for off-screen features!)
            let minTileX = Int32(((cornerX - room) * invScale).rounded(.down))
            let minTileY = Int32(((cornerY - room) * invScale).rounded(.down))
            let maxTileX = Int32(((cornerX + Double(n) + room) * invScale).rounded(.up))
            let maxTileY = Int32(((cornerY + Double(n) + room) * invScale).rounded(.up))
            let minDeltaTile = Int32(0.35 * invScale) // exact threshold for `Double(max(abs(dx), abs(dy))) * scale < 0.35`

            // Pre-bind & constant-fold paint rules into flat LUTs once for this (layer, zoom)
            let bColour = BoundRule.bind(l.colour, keys: layer.keys, values: layer.values, zoom: zoom)
            let bOpacity = BoundRule.bind(l.opacity, keys: layer.keys, values: layer.values, zoom: zoom)
            let bWidth = l.isArea ? BoundRule.value(.number(0)) : BoundRule.bind(l.width, keys: layer.keys, values: layer.values, zoom: zoom)
            let bMetres = (!l.isArea ? l.metres.map { BoundRule.bind($0, keys: layer.keys, values: layer.values, zoom: zoom) } : nil)
            let bRoundFilter = (!l.isArea ? l.round?.filter.map { BoundRule.bind($0, keys: layer.keys, values: layer.values, zoom: zoom) } : nil)
            let bRoundWidth = (!l.isArea ? l.round.map { BoundRule.bind($0.width, keys: layer.keys, values: layer.values, zoom: zoom) } : nil)
            let bBlur = l.isArea ? BoundRule.value(.number(0)) : BoundRule.bind(l.blur, keys: layer.keys, values: layer.values, zoom: zoom)
            let bDash = l.dash.map { BoundRule.bind($0, keys: layer.keys, values: layer.values, zoom: zoom) }
            let bend = l.bend / metres
            let useBend = bend > 0.7
            let tight = 3.0 / metres

            // Check if entire layer is invisible at this zoom
            let staticColour: SIMD4<Float>?
            if case let .value(cv) = bColour {
                guard case let .colour(col) = cv else { continue }
                staticColour = col
            } else { staticColour = nil }

            let staticOpacity: Float?
            if case let .value(ov) = bOpacity {
                let op = Float(ov.number ?? 1)
                if op <= 0.01 { continue }
                staticOpacity = op
            } else { staticOpacity = nil }

            var staticWidth: Double? = nil
            var staticBlur: Double? = nil
            if !l.isArea {
                let widthStatic = { () -> Bool in
                    guard case .value = bWidth else { return false }
                    if let bm = bMetres { guard case .value = bm else { return false } }
                    if let brf = bRoundFilter { guard case .value = brf else { return false } }
                    if let brw = bRoundWidth { guard case .value = brw else { return false } }
                    return true
                }()
                if widthStatic, case let .value(wv) = bWidth {
                    var w = (wv.number ?? 0) * points
                    if case let .value(mv)? = bMetres, let wide = mv.number { w = max(l.thinnest, wide / metres + l.more) }
                    if case let .value(rw)? = bRoundWidth {
                        let pass: Bool
                        if case let .value(rf)? = bRoundFilter { pass = rf.isTrue } else { pass = true }
                        if pass, let inner = rw.number, inner > 0 { w = inner * points + l.more }
                    }
                    if let widest = l.widest { w = min(w, max(widest / metres, 1.8)) }
                    if w <= 0.05 { continue }
                    staticWidth = w
                }
                if case let .value(bv) = bBlur { staticBlur = (bv.number ?? 0) * points }
                c.setLineCap(l.cap)
                c.setLineJoin(l.join)
                c.setMiterLimit(2)
            }
            // Pre-evaluate static dash pattern once per layer
            var staticDashRaw: [Double]? = nil
            var staticDashLens: [CGFloat]? = nil
            var hasDynamicDash = false
            if !l.isArea, let bd = bDash {
                if case let .value(dv) = bd {
                    if case let .list(arr) = dv {
                        let raw = arr.compactMap(\.number)
                        staticDashRaw = raw
                        if let sw = staticWidth { staticDashLens = raw.map { max(0.1, $0 * sw) } }
                    }
                } else {
                    hasDynamicDash = true
                }
            }

            // Pre-bind bridge filter once per transportation layer when `noBridges` is active
            let brunnelKeyID: UInt32 = (noBridges && l.from == "transportation") ? (layer.keys["brunnel"] ?? UInt32.max) : UInt32.max
            var bridgeLUT: [Bool] = []
            if brunnelKeyID != UInt32.max, layer.values.contains(.text("bridge")) {
                bridgeLUT = layer.values.map { $0 == .text("bridge") }
            }
            let checkBridge = !bridgeLUT.isEmpty

            // Path batching state: groups consecutive features with identical paint state (and non-overlapping cells when translucent)
            var batchActive = false
            var batchColor = SIMD4<Float>(-1, -1, -1, -1)
            var batchWidth: Double = -1
            var batchDash: [CGFloat] = []
            var batchMask: UInt64 = 0

            @inline(__always) func flushBatch() {
                guard batchActive else { return }
                if l.isArea {
                    if batchColor != lastFillColor {
                        c.setFillColor(cachedColor(batchColor, &colorCache))
                        lastFillColor = batchColor
                    }
                    c.fillPath()
                } else {
                    if batchColor != lastStrokeColor {
                        c.setStrokeColor(cachedColor(batchColor, &colorCache))
                        lastStrokeColor = batchColor
                    }
                    if batchWidth != lastStrokeWidth {
                        c.setLineWidth(batchWidth)
                        lastStrokeWidth = batchWidth
                    }
                    if !batchDash.isEmpty {
                        c.setLineDash(phase: 0, lengths: batchDash)
                        hasDashSet = true
                    } else if hasDashSet {
                        c.setLineDash(phase: 0, lengths: [])
                        hasDashSet = false
                    }
                    c.strokePath()
                }
                batchActive = false
                batchMask = 0
            }

            layer.tags.withUnsafeBufferPointer { tagsBuf in
                let tagsP = tagsBuf.baseAddress ?? UnsafePointer(bitPattern: 4)!
                layer.features.withUnsafeBufferPointer { featP in
                    layer.lines.withUnsafeBufferPointer { linesP in
                        layer.points.withUnsafeBufferPointer { ptsP in
                            for k in takes {
                                let f = featP[Int(k)]
                                // Fast integer bbox reject
                                if f.high.x <= minTileX || f.high.y <= minTileY || f.low.x >= maxTileX || f.low.y >= maxTileY { continue }
                                if checkBridge {
                                    var ti = f.tags.lowerBound
                                    let tend = f.tags.upperBound &- 1
                                    var isBridge = false
                                    while ti < tend {
                                        if tagsP[ti] == brunnelKeyID {
                                            let vi = Int(tagsP[ti &+ 1])
                                            if vi < bridgeLUT.count && bridgeLUT[vi] { isBridge = true }
                                            break
                                        }
                                        ti &+= 2
                                    }
                                    if isBridge { continue }
                                }

                                var v: SIMD4<Float>
                                if let sc = staticColour {
                                    v = sc
                                } else {
                                    guard let col = bColour.evalColor(tagsP, layer, f) else { continue }
                                    v = col
                                }
                                let op: Float = staticOpacity ?? Float(bOpacity.evalNumber(tagsP, layer, f) ?? 1)
                                v.w *= op

                                var width = 0.0
                                if !l.isArea {
                                    if let sw = staticWidth {
                                        width = sw
                                    } else {
                                        width = (bWidth.evalNumber(tagsP, layer, f) ?? 0) * points
                                        if let bm = bMetres, let wide = bm.evalNumber(tagsP, layer, f) { width = max(l.thinnest, wide / metres + l.more) }
                                        if let brw = bRoundWidth {
                                            let pass = bRoundFilter?.evalBool(tagsP, layer, f) ?? true
                                            if pass, let inner = brw.evalNumber(tagsP, layer, f), inner > 0 { width = inner * points + l.more }
                                        }
                                        if let widest = l.widest { width = min(width, max(widest / metres, 1.8)) }
                                        guard width > 0.05 else { continue }
                                    }
                                    let blur = staticBlur ?? ((bBlur.evalNumber(tagsP, layer, f) ?? 0) * points)
                                    if blur > 1.5 { v.w *= Float(width / (width + blur)) }
                                }
                                guard v.w > 0.01 else { continue }

                                var dashLens: [CGFloat] = []
                                if !l.isArea {
                                    if let pre = staticDashLens {
                                        dashLens = pre
                                    } else if let raw = staticDashRaw {
                                        dashLens = raw.map { max(0.1, $0 * width) }
                                    } else if hasDynamicDash, let bd = bDash, case let .list(arr) = bd.eval(tagsP, layer, f) {
                                        dashLens = arr.compactMap(\.number).map { max(0.1, $0 * width) }
                                    }
                                }

                                let isOpaque = v.w >= 0.999
                                let fMask: UInt64
                                if isOpaque {
                                    fMask = 0
                                } else {
                                    let lx = Double(f.low.x) * scale - cornerX, ly = Double(f.low.y) * scale - cornerY
                                    let hx = Double(f.high.x) * scale - cornerX, hy = Double(f.high.y) * scale - cornerY
                                    fMask = cellMask(lowX: lx, lowY: ly, highX: hx, highY: hy, pad: l.isArea ? 1.0 : width + 2.0)
                                }

                                let canMerge = batchActive
                                    && v == batchColor
                                    && (l.isArea || (width == batchWidth && dashLens == batchDash))
                                    && (isOpaque || (batchMask & fMask) == 0)

                                if !canMerge {
                                    flushBatch()
                                    c.beginPath()
                                    batchActive = true
                                    batchColor = v
                                    batchWidth = width
                                    batchDash = dashLens
                                    batchMask = fMask
                                } else if !isOpaque {
                                    batchMask |= fMask
                                }

                                let ptsBase = ptsP.baseAddress!
                                let isAreaFeat = f.kind == .area
                                let clipPad = (isAreaFeat && l.isArea)
                                    ? (useBend ? max(40.0, bend * 2.0 + 4.0) : 4.0)
                                    : max(40.0, width * 2.0 + (useBend ? bend * 2.0 : 0.0) + 4.0)
                                let cMinX = Int32(((cornerX - clipPad) * invScale).rounded(.down))
                                let cMinY = Int32(((cornerY - clipPad) * invScale).rounded(.down))
                                let cMaxX = Int32(((cornerX + Double(n) + clipPad) * invScale).rounded(.up))
                                let cMaxY = Int32(((cornerY + Double(n) + clipPad) * invScale).rounded(.up))
                                let fullyInside = f.low.x >= cMinX && f.high.x <= cMaxX && f.low.y >= cMinY && f.high.y <= cMaxY
                                let canSliceLine = dashLens.isEmpty

                                if isAreaFeat {
                                    if fullyInside || (!l.isArea && !canSliceLine) {
                                        if useBend {
                                            for r in f.lines {
                                                Self.bentIntoContext(linesP[r], ptsBase, scale: scale, cornerX: cornerX, cornerYFlip: cornerYFlip, bend: bend, tight: tight, isRing: true, c)
                                                c.closePath()
                                            }
                                        } else {
                                            for r in f.lines {
                                                Self.emitStraightLine(linesP[r], ptsBase, scale: scale, cornerX: cornerX, cornerYFlip: cornerYFlip, minDeltaTile: minDeltaTile, isRing: true, scratch: &linePts, c)
                                            }
                                        }
                                    } else {
                                        let clipLo = -clipPad, clipHi = Double(n) + clipPad
                                        for r in f.lines {
                                            let rng = linesP[r]
                                            let lo = rng.lowerBound, hi = rng.upperBound
                                            guard hi - lo >= 3 else { continue }
                                            var rMinX = ptsBase[lo].x, rMaxX = rMinX, rMinY = ptsBase[lo].y, rMaxY = rMinY
                                            var idx = lo + 1
                                            while idx < hi {
                                                let p = ptsBase[idx]
                                                if p.x < rMinX { rMinX = p.x } else if p.x > rMaxX { rMaxX = p.x }
                                                if p.y < rMinY { rMinY = p.y } else if p.y > rMaxY { rMaxY = p.y }
                                                idx += 1
                                            }
                                            if rMaxX <= cMinX || rMinX >= cMaxX || rMaxY <= cMinY || rMinY >= cMaxY { continue }
                                            if rMinX >= cMinX && rMaxX <= cMaxX && rMinY >= cMinY && rMaxY <= cMaxY {
                                                if useBend {
                                                    Self.bentIntoContext(rng, ptsBase, scale: scale, cornerX: cornerX, cornerYFlip: cornerYFlip, bend: bend, tight: tight, isRing: true, c)
                                                    c.closePath()
                                                } else {
                                                    Self.emitStraightLine(rng, ptsBase, scale: scale, cornerX: cornerX, cornerYFlip: cornerYFlip, minDeltaTile: minDeltaTile, isRing: true, scratch: &linePts, c)
                                                }
                                                continue
                                            }
                                            // Sutherland-Hodgman polygon clip in identity-CTM CG coordinates against [-clipPad, n + clipPad]
                                            clipA.removeAll(keepingCapacity: true)
                                            let p0 = ptsBase[lo]
                                            clipA.append(SIMD2(Double(p0.x) * scale - cornerX, cornerYFlip - Double(p0.y) * scale))
                                            var last = p0
                                            idx = lo + 1
                                            let lastIdx = hi - 1
                                            while idx < hi {
                                                let p = ptsBase[idx]
                                                if !useBend && idx < lastIdx {
                                                    let dx = abs(p.x &- last.x), dy = abs(p.y &- last.y)
                                                    let m = dx > dy ? dx : dy
                                                    if m <= minDeltaTile && Double(m) * scale < 0.35 { idx += 1; continue }
                                                }
                                                clipA.append(SIMD2(Double(p.x) * scale - cornerX, cornerYFlip - Double(p.y) * scale))
                                                last = p
                                                idx += 1
                                            }
                                            if rMinX < cMinX { Self.clipHalfPlane(&clipA, &clipB, edge: 0, limit: clipLo); swap(&clipA, &clipB) }
                                            if rMaxX > cMaxX && clipA.count >= 3 { Self.clipHalfPlane(&clipA, &clipB, edge: 1, limit: clipHi); swap(&clipA, &clipB) }
                                            // Note Y is flipped: tile rMaxY > cMaxY crosses y_cg < clipLo (edge 2); tile rMinY < cMinY crosses y_cg > clipHi (edge 3)
                                            if rMaxY > cMaxY && clipA.count >= 3 { Self.clipHalfPlane(&clipA, &clipB, edge: 2, limit: clipLo); swap(&clipA, &clipB) }
                                            if rMinY < cMinY && clipA.count >= 3 { Self.clipHalfPlane(&clipA, &clipB, edge: 3, limit: clipHi); swap(&clipA, &clipB) }
                                            guard clipA.count >= 3 else { continue }
                                            if useBend {
                                                Self.bentPointsIntoContext(clipA, bend: bend, tight: tight, isRing: true, c)
                                                c.closePath()
                                            } else {
                                                linePts.removeAll(keepingCapacity: true)
                                                for pt in clipA { linePts.append(CGPoint(x: pt.x, y: pt.y)) }
                                                c.addLines(between: linePts)
                                                c.closePath()
                                            }
                                        }
                                    }
                                } else if fullyInside || !canSliceLine {
                                    if useBend {
                                        for r in f.lines {
                                            Self.bentIntoContext(linesP[r], ptsBase, scale: scale, cornerX: cornerX, cornerYFlip: cornerYFlip, bend: bend, tight: tight, isRing: false, c)
                                        }
                                    } else {
                                        for r in f.lines {
                                            Self.emitStraightLine(linesP[r], ptsBase, scale: scale, cornerX: cornerX, cornerYFlip: cornerYFlip, minDeltaTile: minDeltaTile, isRing: false, scratch: &linePts, c)
                                        }
                                    }
                                } else {
                                    // Fast integer Cohen-Sutherland polyline run slicing: skip off-screen segments before float math / CGContext!
                                    let marginVerts = useBend ? 1 : 0
                                    for r in f.lines {
                                        let rng = linesP[r]
                                        let lo = rng.lowerBound, hi = rng.upperBound
                                        guard hi - lo >= 2 else { continue }
                                        @inline(__always) func outcode(_ p: SIMD2<Int32>) -> UInt8 {
                                            var code: UInt8 = 0
                                            if p.x < cMinX { code |= 1 } else if p.x > cMaxX { code |= 2 }
                                            if p.y < cMinY { code |= 4 } else if p.y > cMaxY { code |= 8 }
                                            return code
                                        }
                                        var prevCode = outcode(ptsBase[lo])
                                        var runStart = -1
                                        var j = lo + 1
                                        while j < hi {
                                            let curCode = outcode(ptsBase[j])
                                            if (prevCode & curCode) == 0 {
                                                if runStart < 0 { runStart = j - 1 }
                                            } else if runStart >= 0 {
                                                let s = max(lo, runStart - marginVerts)
                                                let e = min(hi, j + marginVerts)
                                                if useBend {
                                                    Self.bentIntoContext(s..<e, ptsBase, scale: scale, cornerX: cornerX, cornerYFlip: cornerYFlip, bend: bend, tight: tight, isRing: false, c)
                                                } else {
                                                    Self.emitStraightLine(s..<e, ptsBase, scale: scale, cornerX: cornerX, cornerYFlip: cornerYFlip, minDeltaTile: minDeltaTile, isRing: false, scratch: &linePts, c)
                                                }
                                                runStart = -1
                                            }
                                            prevCode = curCode
                                            j += 1
                                        }
                                        if runStart >= 0 {
                                            let s = max(lo, runStart - marginVerts)
                                            if useBend {
                                                Self.bentIntoContext(s..<hi, ptsBase, scale: scale, cornerX: cornerX, cornerYFlip: cornerYFlip, bend: bend, tight: tight, isRing: false, c)
                                            } else {
                                                Self.emitStraightLine(s..<hi, ptsBase, scale: scale, cornerX: cornerX, cornerYFlip: cornerYFlip, minDeltaTile: minDeltaTile, isRing: false, scratch: &linePts, c)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            flushBatch()
        }
    }

    @inline(__always)
    private static func emitStraightLine(
        _ rng: Range<Int>, _ ptsBase: UnsafePointer<SIMD2<Int32>>,
        scale: Double, cornerX: Double, cornerYFlip: Double, minDeltaTile: Int32, isRing: Bool,
        scratch linePts: inout [CGPoint], _ c: CGContext
    ) {
        let lo = rng.lowerBound, hi = rng.upperBound
        let p0 = ptsBase[lo]
        linePts.removeAll(keepingCapacity: true)
        linePts.append(CGPoint(x: Double(p0.x) * scale - cornerX, y: cornerYFlip - Double(p0.y) * scale))
        var last = p0
        var j = lo + 1
        let lastIdx = hi - 1
        while j < hi {
            let p = ptsBase[j]
            if j < lastIdx {
                let dx = abs(p.x &- last.x), dy = abs(p.y &- last.y)
                let m = dx > dy ? dx : dy
                if m <= minDeltaTile && Double(m) * scale < 0.35 {
                    j += 1
                    continue
                }
            }
            linePts.append(CGPoint(x: Double(p.x) * scale - cornerX, y: cornerYFlip - Double(p.y) * scale))
            last = p
            j += 1
        }
        c.addLines(between: linePts)
        if isRing { c.closePath() }
    }

    /// Sutherland-Hodgman single half-plane polygon clip (edge: 0=left x>=lim, 1=right x<=lim, 2=top y>=lim, 3=bottom y<=lim).
    private static func clipHalfPlane(_ input: inout [SIMD2<Double>], _ output: inout [SIMD2<Double>], edge: Int, limit: Double) {
        output.removeAll(keepingCapacity: true)
        let n = input.count
        guard n >= 3 else { return }
        input.withUnsafeBufferPointer { src in
            let p = src.baseAddress!
            var a = p[n - 1]
            @inline(__always) func inside(_ v: SIMD2<Double>) -> Bool {
                switch edge {
                case 0: return v.x >= limit
                case 1: return v.x <= limit
                case 2: return v.y >= limit
                default: return v.y <= limit
                }
            }
            @inline(__always) func intersect(_ s: SIMD2<Double>, _ e: SIMD2<Double>) -> SIMD2<Double> {
                if edge < 2 {
                    let dx = e.x - s.x
                    let t = abs(dx) > 1e-12 ? (limit - s.x) / dx : 0
                    return SIMD2(limit, s.y + (e.y - s.y) * t)
                } else {
                    let dy = e.y - s.y
                    let t = abs(dy) > 1e-12 ? (limit - s.y) / dy : 0
                    return SIMD2(s.x + (e.x - s.x) * t, limit)
                }
            }
            var aIn = inside(a)
            for i in 0..<n {
                let b = p[i]
                let bIn = inside(b)
                if bIn {
                    if !aIn { output.append(intersect(a, b)) }
                    output.append(b)
                } else if aIn {
                    output.append(intersect(a, b))
                }
                a = b; aIn = bIn
            }
        }
    }

    /// Zero-allocation direct-to-CGContext rounded bend emitter with cached edge length (1 sqrt per corner instead of 2!).
    private static func bentIntoContext(
        _ range: Range<Int>, _ all: UnsafePointer<SIMD2<Int32>>,
        scale: Double, cornerX: Double, cornerYFlip: Double,
        bend: Double, tight: Double, isRing: Bool, _ c: CGContext
    ) {
        let n = range.count
        guard n > (isRing ? 2 : 1) else { return }
        let lo = range.lowerBound
        @inline(__always) func pt(_ idx: Int) -> SIMD2<Double> {
            let q = all[idx]
            return SIMD2(Double(q.x) * scale - cornerX, cornerYFlip - Double(q.y) * scale)
        }
        let first = pt(lo)
        var a = isRing ? pt(range.upperBound - 1) : first
        var p = isRing ? first : pt(lo + 1)
        let start = isRing ? (a + p) * 0.5 : first
        c.move(to: CGPoint(x: start.x, y: start.y))
        let tightBend = min(tight, bend)
        let startJ = isRing ? 0 : 1
        let endJ = isRing ? n : n - 1
        // Cache previous incoming edge (ux, uy, lu2, lu, invLu) across iterations
        var ux = a.x - p.x, uy = a.y - p.y
        var lu2 = ux * ux + uy * uy
        var lu = lu2 >= 0.09 ? lu2.squareRoot() : 0.0
        var invLu = lu > 0 ? 1.0 / lu : 0.0
        var j = startJ
        while j < endJ {
            let b = j + 1 < n ? pt(lo + j + 1) : first
            let vx = b.x - p.x, vy = b.y - p.y
            let lv2 = vx * vx + vy * vy
            if lu2 < 0.09 || lv2 < 0.09 {
                if lu2 >= 0.09 {
                    c.addLine(to: CGPoint(x: p.x, y: p.y))
                    a = p
                }
                p = b
                ux = a.x - p.x; uy = a.y - p.y
                lu2 = ux * ux + uy * uy
                lu = lu2 >= 0.09 ? lu2.squareRoot() : 0.0
                invLu = lu > 0 ? 1.0 / lu : 0.0
                j += 1
                continue
            }
            let lv = lv2.squareRoot()
            let invLv = 1.0 / lv
            let turn = -(ux * vx + uy * vy) * (invLu * invLv)
            let d = min(turn < 0.26 ? tightBend : bend, min(lu, lv) * 0.5)
            if turn > 0.9999 || d < 0.4 {
                c.addLine(to: CGPoint(x: p.x, y: p.y))
            } else {
                let fx = p.x + ux * (invLu * d), fy = p.y + uy * (invLu * d)
                let tx = p.x + vx * (invLv * d), ty = p.y + vy * (invLv * d)
                c.addLine(to: CGPoint(x: fx, y: fy))
                c.addQuadCurve(to: CGPoint(x: tx, y: ty), control: CGPoint(x: p.x, y: p.y))
            }
            a = p; p = b
            // Next incoming edge a - p is exact negation of current outgoing edge v!
            ux = -vx; uy = -vy; lu2 = lv2; lu = lv; invLu = invLv
            j += 1
        }
        if !isRing { c.addLine(to: CGPoint(x: p.x, y: p.y)) }
    }

    /// Same half-sqrt rounded bend emitter over pre-clipped page-space `SIMD2<Double>` points.
    private static func bentPointsIntoContext(
        _ pts: [SIMD2<Double>],
        bend: Double, tight: Double, isRing: Bool, _ c: CGContext
    ) {
        let n = pts.count
        guard n > (isRing ? 2 : 1) else { return }
        pts.withUnsafeBufferPointer { buf in
            let all = buf.baseAddress!
            let first = all[0]
            var a = isRing ? all[n - 1] : first
            var p = isRing ? first : all[1]
            let start = isRing ? (a + p) * 0.5 : first
            c.move(to: CGPoint(x: start.x, y: start.y))
            let tightBend = min(tight, bend)
            let startJ = isRing ? 0 : 1
            let endJ = isRing ? n : n - 1
            var ux = a.x - p.x, uy = a.y - p.y
            var lu2 = ux * ux + uy * uy
            var lu = lu2 >= 0.09 ? lu2.squareRoot() : 0.0
            var invLu = lu > 0 ? 1.0 / lu : 0.0
            var j = startJ
            while j < endJ {
                let b = j + 1 < n ? all[j + 1] : first
                let vx = b.x - p.x, vy = b.y - p.y
                let lv2 = vx * vx + vy * vy
                if lu2 < 0.09 || lv2 < 0.09 {
                    if lu2 >= 0.09 {
                        c.addLine(to: CGPoint(x: p.x, y: p.y))
                        a = p
                    }
                    p = b
                    ux = a.x - p.x; uy = a.y - p.y
                    lu2 = ux * ux + uy * uy
                    lu = lu2 >= 0.09 ? lu2.squareRoot() : 0.0
                    invLu = lu > 0 ? 1.0 / lu : 0.0
                    j += 1
                    continue
                }
                let lv = lv2.squareRoot()
                let invLv = 1.0 / lv
                let turn = -(ux * vx + uy * vy) * (invLu * invLv)
                let d = min(turn < 0.26 ? tightBend : bend, min(lu, lv) * 0.5)
                if turn > 0.9999 || d < 0.4 {
                    c.addLine(to: CGPoint(x: p.x, y: p.y))
                } else {
                    let fx = p.x + ux * (invLu * d), fy = p.y + uy * (invLu * d)
                    let tx = p.x + vx * (invLv * d), ty = p.y + vy * (invLv * d)
                    c.addLine(to: CGPoint(x: fx, y: fy))
                    c.addQuadCurve(to: CGPoint(x: tx, y: ty), control: CGPoint(x: p.x, y: p.y))
                }
                a = p; p = b
                ux = -vx; uy = -vy; lu2 = lv2; lu = lv; invLu = invLv
                j += 1
            }
            if !isRing { c.addLine(to: CGPoint(x: p.x, y: p.y)) }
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
        let tightBend = min(tight, bend)
        for j in (isRing ? 0 : 1)..<(isRing ? n : n - 1) {
            let b = j + 1 < n ? point(range.lowerBound + j + 1) : first
            let u = a - p, v = b - p, lu = simd_length(u), lv = simd_length(v)
            if lu < 0.3 || lv < 0.3 { if lu >= 0.3 { c.addLine(to: CGPoint(x: p.x, y: p.y)); a = p }; p = b; continue }
            let turn = -simd_dot(u, v) / (lu * lv), d = min(turn < 0.26 ? tightBend : bend, lu / 2, lv / 2)
            if turn > 0.9999 || d < 0.4 { c.addLine(to: CGPoint(x: p.x, y: p.y)) } else {
                let from = p + u / lu * d, to = p + v / lv * d
                c.addLine(to: CGPoint(x: from.x, y: from.y))
                c.addQuadCurve(to: CGPoint(x: to.x, y: to.y), control: CGPoint(x: p.x, y: p.y))
            }
            (a, p) = (p, b)
        }
        if !isRing { c.addLine(to: CGPoint(x: p.x, y: p.y)) }
    }

    /// The fourth byte of each pixel says "water": those that have its colour. Vectorized 4 pixels at a time.
    private static func water(_ to: UnsafeMutableRawPointer, _ colour: SIMD4<Float>) {
        let n = GroundPages.full * GroundPages.full
        let c = SIMD3<UInt32>(SIMD3<Float>(colour.x, colour.y, colour.z) * 255 + 0.5)
        let want: UInt32 = (c.x << 16) | (c.y << 8) | c.z
        let maskVec = SIMD4<UInt32>(repeating: 0x00ff_ffff)
        let wantVec = SIMD4<UInt32>(repeating: want)
        let alphaVec = SIMD4<UInt32>(repeating: 0xff00_0000)
        let vecCount = n >> 2
        let vp = to.bindMemory(to: SIMD4<UInt32>.self, capacity: vecCount)
        for i in 0..<vecCount {
            let v = vp[i] & maskVec
            vp[i] = v.replacing(with: v | alphaVec, where: v .== wantVec)
        }
    }

    @concurrent nonisolated static func photos(_ parts: [(blob: TileBlob, x: Int, y: Int)], _ memory: GroundMaker.Memory) async -> Double {
        let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let n = GroundPages.full, m = GroundPages.margin, side = GroundPages.side / 2, to = memory.to
        memset(to, 0xF4, n * n * 4)
        guard let c = CGContext(data: to, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: srgbSpace,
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
        let maskVec = SIMD4<UInt32>(repeating: 0x00ff_ffff)
        let vp = to.bindMemory(to: SIMD4<UInt32>.self, capacity: (n * n) >> 2)
        for i in 0..<((n * n) >> 2) { vp[i] &= maskVec }
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9
    }
}
