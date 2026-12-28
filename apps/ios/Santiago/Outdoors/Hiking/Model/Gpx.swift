import CoreFoundation
import Foundation

/// A GPX file's track, or its route without one (apps/web/src/extensions/hiking/hikes.ts `parseGpx`). Read by hand, in one pass over its
/// bytes, not with XMLParser: files from watches and planners are cut off, use prefixes they never declare or name an encoding
/// they are not in, and each of those would lose the hike.
nonisolated struct Gpx: Sendable {
    var name: String
    var points: [HikePoint]
    /// Where a track or segment after the first one begins, in `points`.
    var starts: [Int]
    /// The way between one track or segment and the next, which nobody recorded (km).
    var gapKm: Double

    init?(_ data: Data) {
        self.init(text: Self.decode(data))
    }

    init?(text: String) {
        let xml = Self.cleaned(Array(text.utf8))
        var tracks = Reader(), routes = Reader(), first: [Tag: Int] = [:]
        Self.tags(xml) { t in
            if !t.closing, first[t.tag] == nil { first[t.tag] = t.start }
            tracks.take(t, point: .trkpt, in: xml)
            routes.take(t, point: .rtept, in: xml)
        }
        let isTrack = tracks.points.count >= 2, read = isTrack ? tracks : routes
        guard read.points.count >= 2 else { return nil }
        points = read.points
        starts = read.starts
        gapKm = read.gapKm
        func name(_ tag: Tag, until stops: [String]) -> String {
            first[tag].map { Self.name(
                in: xml,
                from: $0,
                until: stops
            ) } ?? ""
        }
        let own = isTrack ? name(.trk, until: ["<trkseg", "<trkpt", "</trk"]) : name(.rte, until: ["<rtept", "</rte"])
        self.name = [
            { own },
            { name(.metadata, until: ["</metadata", "<wpt", "<rte", "<trk"]) },
            { name(.gpx, until: ["<metadata", "<wpt", "<rte", "<trk"]) }
        ]
        .lazy.map { $0() }.first { !$0.isEmpty } ?? ""
    }

    // MARK: Bytes to text

    static func decode(_ data: Data) -> String {
        let bom = [UInt8](data.prefix(3))
        if bom.starts(with: [0xff, 0xfe]) { return String(
            decoding: utf16(data.dropFirst(2), littleEndian: true),
            as: UTF16.self
        ) }
        if bom.starts(with: [0xfe, 0xff]) { return String(
            decoding: utf16(data.dropFirst(2), littleEndian: false),
            as: UTF16.self
        ) }
        if let s = String(data: bom == [0xef, 0xbb, 0xbf] ? data.dropFirst(3) : data, encoding: .utf8) { return s }
        let head = String(decoding: data.prefix(200).map { $0 < 128 ? $0 : 63 }, as: UTF8.self)
        if let named = head.firstMatch(of: #/^<\?xml[^>]*\bencoding\s*=\s*["']([\w.:-]+)["']/#)?.output.1,
           !named.lowercased().hasPrefix("utf")
        {
            let cf = CFStringConvertIANACharSetNameToEncoding(String(named) as CFString)
            // The web's rule: Latin-1 is Windows-1252.
            if cf != kCFStringEncodingInvalidId, cf != CFStringEncoding(CFStringBuiltInEncodings.isoLatin1.rawValue),
               let s = String(
                   data: data,
                   encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
               ) { return s }
        }
        return String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func utf16(_ data: Data, littleEndian: Bool) -> [UInt16] {
        let b = [UInt8](data)
        return stride(from: 0, to: b.count - 1, by: 2)
            .map { littleEndian ? UInt16(b[$0 + 1]) << 8 | UInt16(b[$0]) : UInt16(b[$0]) << 8 | UInt16(b[$0 + 1]) }
    }

    // MARK: One pass of cleaning

    private enum Tag: String,
        CaseIterable
    { case gpx, metadata, wpt, trk, trkseg, trkpt, rte, rtept, name, ele, author, link, extensions,
           copyright
    }
    private static let known: [[UInt8]: Tag] = Dictionary(uniqueKeysWithValues: Tag.allCases.map { (
        Array($0.rawValue.utf8),
        $0
    ) })
    private static let lt = UInt8(ascii: "<"), gt = UInt8(ascii: ">"), slash = UInt8(ascii: "/")

    private static func isSpace(_ b: UInt8) -> Bool {
        b == 32 || (9 ... 13).contains(b)
    }
    /// A letter, digit, underscore, dot or hyphen.
    private static func isWord(_ b: UInt8) -> Bool {
        (97 ... 122).contains(b) || (65 ... 90).contains(b) || (48 ... 57)
            .contains(b) || b == 95 || b == 45 || b == 46
    }

    private static func has(_ x: [UInt8], _ word: StaticString, at i: Int) -> Bool {
        let n = word.utf8CodeUnitCount
        guard i + n <= x.count else { return false }
        return word.withUTF8Buffer { w in (0 ..< n).allSatisfy { x[i + $0] == w[$0] } }
    }

    private static func find(_ x: [UInt8], _ word: StaticString, from i: Int) -> Int? {
        let first = word.withUTF8Buffer { $0[0] }
        var j = i
        while j < x.count {
            if x[j] == first, has(x, word, at: j) { return j }
            j += 1
        }
        return nil
    }

    /// How much longer escaping may make a file; after that, what is to be escaped becomes a space (no name is that long).
    private static let maxEscaped = 1_000_000

    /// Without comments, with CDATA as escaped text, and without the prefixes of the elements read here ("gpx:trk").
    static func cleaned(_ x: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [], i = 0, escaped = 0
        out.reserveCapacity(x.count)
        while i < x.count {
            let b = x[i]
            guard b == lt else { out.append(b); i += 1; continue }
            if has(x, "<!--", at: i) {
                i = find(x, "-->", from: i + 4).map { $0 + 3 } ?? x.count
                continue
            }
            if has(x, "<![CDATA[", at: i) {
                let end = find(x, "]]>", from: i + 9)
                for b in x[(i + 9) ..< (end ?? x.count)] {
                    guard b == lt || b == gt || b == UInt8(ascii: "&") else { out.append(b); continue }
                    guard escaped < maxEscaped else { out.append(32); continue }
                    let text = Array((b == lt ? "&lt;" : b == gt ? "&gt;" : "&amp;").utf8)
                    out += text
                    escaped += text.count
                }
                i = end.map { $0 + 3 } ?? x.count
                continue
            }
            out.append(b)
            i += 1
            if i < x.count, x[i] == slash { out.append(slash); i += 1 }
            var colon = i
            while colon < x.count, isWord(x[colon]) { colon += 1 }
            guard colon > i, colon < x.count, x[colon] == UInt8(ascii: ":") else { continue }
            var end = colon + 1
            while end < x.count, isWord(x[end]) { end += 1 }
            if end < x.count, isSpace(x[end]) || x[end] == slash || x[end] == gt,
               known[Array(x[(colon + 1) ..< end])] != nil { i = colon + 1 }
        }
        return out
    }

    // MARK: Its elements

    private struct Found { var tag: Tag, closing: Bool, empty: Bool, start: Int, attributes: Range<Int>, end: Int }

    /// Calls `body` with every tag of the elements read here, in order.
    private static func tags(_ x: [UInt8], _ body: (Found) -> Void) {
        var i = 0
        while i < x.count {
            guard x[i] == lt else { i += 1; continue }
            let start = i
            i += 1
            let closing = i < x.count && x[i] == slash
            if closing { i += 1 }
            let name = i
            while i < x.count, isWord(x[i]) { i += 1 }
            guard i < x.count, isSpace(x[i]) || x[i] == slash || x[i] == gt, i - name <= 10,
                  let tag = known[Array(x[name ..< i])] else { continue }
            let attributes = i
            while i < x.count, x[i] != lt, x[i] != gt { i += 1 }
            guard i < x.count, x[i] == gt else { continue }
            let empty = x[i - 1] == slash
            i += 1
            body(Found(
                tag: tag,
                closing: closing,
                empty: empty,
                start: start,
                attributes: attributes ..< (i - (empty ? 2 : 1)),
                end: i
            ))
        }
    }

    /// Collects the points of the tracks, or of the routes.
    private struct Reader {
        var points: [HikePoint] = []
        var starts: [Int] = []
        var gapKm = 0.0
        private var open: Range<Int>?, height: Double?, heightFrom: Int?
        /// A new track, segment or route began since the last point.
        private var parted = false, partedInside = false

        mutating func take(_ t: Found, point: Tag, in x: [UInt8]) {
            switch t.tag {
            case point where t.closing:
                if let attributes = open { add(attributes, x) }
                (open, partedInside) = (nil, false)
            case point:
                // One that never ended is no point.
                parted = parted || partedInside
                (open, height, heightFrom, partedInside) = (nil, nil, nil, false)
                if t.empty { add(t.attributes, x) } else { open = t.attributes }
            case .trk where !t.closing, .trkseg where !t.closing, .rte where !t.closing:
                if open == nil { parted = true } else { partedInside = true }
            case .ele where open != nil && height == nil:
                if t.closing, let from = heightFrom { height = HikePoint.height(Gpx.number(
                    x[from ..< t.start],
                    comma: true
                )) }
                heightFrom = t.closing || t.empty ? nil : t.end
            default: break
            }
        }

        private mutating func add(_ attributes: Range<Int>, _ x: [UInt8]) {
            guard let lat = Gpx.attribute("lat", in: x[attributes]), let lon = Gpx.attribute("lon", in: x[attributes]),
                  abs(lat) <= 90, abs(lon) <= 180, lat != 0 || lon != 0 else { return }
            let p = HikePoint(lon, lat, height)
            if parted, let last = points.last {
                gapKm += LiveGeo.distKm(last.at.coordinate, p.at.coordinate)
                starts.append(points.count)
            }
            parted = false
            points.append(p)
        }
    }

    private static func number(_ s: ArraySlice<UInt8>, comma: Bool = false) -> Double? {
        var t = s.drop(while: isSpace)
        while let last = t.last, isSpace(last) { t.removeLast() }
        if comma, let i = t.firstIndex(of: UInt8(ascii: ",")) { t[i] = UInt8(ascii: ".") }
        guard !t.isEmpty, t.count <= 60,
              t.allSatisfy({ (48 ... 57).contains($0) || [43, 45, 46, 69, 101].contains($0) }) else { return nil }
        return Double(String(decoding: t, as: UTF8.self)).flatMap { $0.isFinite ? $0 : nil }
    }

    /// The number in ` lat = "46.9"`.
    private static func attribute(_ name: String, in x: ArraySlice<UInt8>) -> Double? {
        let name = Array(name.utf8)
        var i = x.startIndex
        while i + name.count < x.endIndex {
            defer { i += 1 }
            guard isSpace(x[i]), x[(i + 1)...].starts(with: name) else { continue }
            var rest = x[(i + 1 + name.count)...].drop(while: isSpace)
            guard rest.first == UInt8(ascii: "=") else { continue }
            rest = rest.dropFirst().drop(while: isSpace)
            guard let quote = rest.first, quote == 34 || quote == 39 else { continue }
            rest = rest.dropFirst()
            guard let end = rest.firstIndex(where: { $0 == 34 || $0 == 39 }),
                  let n = number(rest[..<end]) else { continue }
            return n
        }
        return nil
    }

    // MARK: Its name

    /// The name in the element that begins at `start`, before any of `stops`; not that of its author or a link.
    private static func name(in x: [UInt8], from start: Int, until stops: [String]) -> String {
        let part = x[start ..< min(x.count, start + 20_000)]
        var end = part.endIndex
        for stop in stops {
            let s = Array(stop.utf8)
            var i = start + 1
            while i + s.count <= end {
                if x[i] == lt, part[i...].starts(with: s) { end = i; break }
                i += 1
            }
        }
        let own = without(["author", "link", "extensions", "copyright"], Array(part[..<end]))
        var i = 0
        while let tag = opening("name", own, from: i) {
            if let gt = bracket(own, from: tag.upperBound), own[gt] == Self.gt {
                // (an end missing here is missing further on too)
                guard let close = closing("name", own, from: gt + 1) else { return "" }
                return unescaped(String(decoding: own[(gt + 1) ..< close.lowerBound], as: UTF8.self))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            i = tag.upperBound
        }
        return ""
    }

    /// Without these elements, whole or empty; one that never ends stays. Each byte is looked at a few times at most, whatever the file.
    private static func without(_ names: [StaticString], _ x: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [], i = 0, endless = Set<Int>()
        out.reserveCapacity(x.count)
        while i < x.count {
            if x[i] == lt, let n = names.indices.first(where: { opens(names[$0], x, at: i) }) {
                let after = i + 1 + names[n].utf8CodeUnitCount
                if let end = bracket(x, from: after), x[end] == gt, x[end - 1] == slash { i = end + 1; continue }
                if !endless.contains(n) {
                    if let close = closing(names[n], x, from: after) { i = close.upperBound; continue }
                    endless.insert(n)
                }
            }
            out.append(x[i])
            i += 1
        }
        return out
    }

    /// "<name", with the element's name ending there.
    private static func opens(_ name: StaticString, _ x: [UInt8], at i: Int) -> Bool {
        let after = i + 1 + name.utf8CodeUnitCount
        return has(x, name, at: i + 1) && after < x.count && (isSpace(x[after]) || x[after] == slash || x[after] == gt)
    }
    private static func opening(_ name: StaticString, _ x: [UInt8], from start: Int) -> Range<Int>? {
        var i = start
        while i < x.count {
            if x[i] == lt, opens(name, x, at: i) { return i ..< (i + 1 + name.utf8CodeUnitCount) }
            i += 1
        }
        return nil
    }
    /// The next "<" or ">".
    private static func bracket(_ x: [UInt8], from i: Int) -> Int? {
        x[i...].firstIndex { $0 == lt || $0 == gt }
    }
    /// "</name >"
    private static func closing(_ name: StaticString, _ x: [UInt8], from start: Int) -> Range<Int>? {
        var i = start
        while i + 1 < x.count {
            if x[i] == lt, x[i + 1] == slash, has(x, name, at: i + 2) {
                var end = i + 2 + name.utf8CodeUnitCount
                while end < x.count, isSpace(x[end]) { end += 1 }
                if end < x.count, x[end] == gt { return i ..< (end + 1) }
            }
            i += 1
        }
        return nil
    }

    private static func unescaped(_ s: String) -> String {
        s.replacing(#/&(#[xX][0-9a-fA-F]+|#[0-9]+|\w+);/#) { m in
            let e = m.output.1
            switch e {
            case "amp": return "&"
            case "lt": return "<"
            case "gt": return ">"
            case "quot": return "\""
            case "apos": return "'"
            default:
                guard e.hasPrefix("#") else { return String(m.output.0) }
                let hex = e.dropFirst().first.map { $0 == "x" || $0 == "X" } ?? false
                return UInt32(e.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10).flatMap(Unicode.Scalar.init)
                    .map { String(Character($0)) } ?? String(m.output.0)
            }
        }
    }
}
