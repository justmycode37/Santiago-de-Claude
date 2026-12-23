import Foundation

/// What a line is called and shown as, without any UI: its category, number and operator (src/line-colors.ts,
/// the line helpers of src/app/journey-steps.ts and `lineOf` of src/engine-journey.ts).
nonisolated struct ShownLine: Hashable, Sendable {
    var name: String
    var category: String
    var number: String
    var `operator`: String
    /// Where the ride goes (its headsign): which of an operator's lines of one number it is.
    var to: String

    /// "IC 8", "S7", "10": a badge's text.
    var label: String { LineColors.label(category: category, number: number) }
    var mode: LineMode { LineColors.categoryMode(category) }

    /// The line as the engine sends it; a category the page would take for another mode becomes a plain one of the
    /// right mode with the full name as its number (`lineOf`).
    init(_ line: Kante_V1_Line, to: String) {
        let name = line.name, own = line.category.uppercased()
        let category = LineColors.shownCategory(line.mode, own)
        let number = category == own && name.uppercased().hasPrefix(own)
            ? String(name.dropFirst(own.count)).trimmingCharacters(in: .whitespaces) : name
        self.name = "\(category) \(number)".trimmingCharacters(in: .whitespaces)
        self.category = category
        self.number = number
        self.operator = line.operator
        self.to = to
    }

    init(category: String, number: String, operator op: String = "", to: String = "") {
        self.name = "\(category) \(number)".trimmingCharacters(in: .whitespaces)
        self.category = category.uppercased()
        self.number = number
        self.operator = op
        self.to = to
    }
}

/// How a line runs, as far as its timetable category tells (`categoryMode`).
nonisolated enum LineMode: String, Sendable {
    case train, tram, bus, boat, cable

    init(_ mode: Kante_V1_Mode) {
        switch mode {
        case .rail, .rack: self = .train
        case .tram, .metro: self = .tram
        case .boat: self = .boat
        case .funicular, .cableway, .lift: self = .cable
        default: self = .bus
        }
    }

    /// The category of a line of this mode that has none of its own.
    var plainCategory: String {
        switch self {
        case .train: return "R"
        case .tram: return "T"
        case .bus: return "B"
        case .boat: return "BAT"
        case .cable: return "FUN"
        }
    }

    /// "Train", said before a line's name.
    var word: String {
        switch self {
        case .train: return String(localized: "Train")
        case .tram: return String(localized: "Tram")
        case .bus: return String(localized: "Bus")
        case .boat: return String(localized: "Boat")
        case .cable: return String(localized: "Cableway")
        }
    }

    var symbol: String {
        switch self {
        case .train: return "tram.fill"
        case .tram: return "tram"
        case .bus: return "bus.fill"
        case .boat: return "ferry.fill"
        case .cable: return "cablecar.fill"
        }
    }
}

/// A line's colours as hex values (0xRRGGBB): the badge's, and the line drawn in the colour on the light and on the
/// dark theme, moved off the background where the two would run together (`colorsOf`).
nonisolated struct LineColor: Hashable, Sendable {
    var bg: UInt32
    var fg: UInt32
    var line: UInt32
    var darkLine: UInt32
    /// An outline for a badge whose background is the page's; nil where it needs none.
    var edge: UInt32?
    var darkEdge: UInt32?
}

/// Line colours: a line is shown in the colour it is known by (Bern's tram 9 yellow, Zürich's tram 10 pink), by
/// operator and line number from `journey-line-colors.json` (made from the web app's table by
/// ios/scripts/build-journey-data.mjs; docs/line-colours.md). A line without one is petrol, whatever its kind (on the web
/// long-distance trains are rose and the rest navy).
nonisolated enum LineColors {
    // MARK: - Lookup

    /// operator (lower case) → line number → "RRGGBB" or "RRGGBB TTTTTT".
    typealias Table = [String: [String: String]]

    /// The table bundled with the app; empty when it cannot be read.
    static let bundled: Table = {
        if let url = Bundle.main.url(forResource: "journey-line-colors", withExtension: "bin")
                ?? Bundle.main.url(forResource: "journey-line-colors", withExtension: "bin", subdirectory: "Data/Journey"),
           let data = try? Data(contentsOf: url, options: .mappedIfSafe),
           let table = decodeBinary(data) {
            return table
        }
        guard let url = Bundle.main.url(forResource: "journey-line-colors", withExtension: "json")
                ?? Bundle.main.url(forResource: "journey-line-colors", withExtension: "json", subdirectory: "Data/Journey"),
              let data = try? Data(contentsOf: url),
              let table = try? JSONDecoder().decode(Table.self, from: data) else { return [:] }
        return table
    }()

    static func decodeBinary(_ data: Data) -> Table? {
        guard data.count > 8,
              data[data.startIndex] == 0x4C, data[data.startIndex + 1] == 0x4E,
              data[data.startIndex + 2] == 0x43, data[data.startIndex + 3] == 0x31,
              let raw = try? (data.dropFirst(8) as NSData).decompressed(using: .zlib) as Data else { return nil }
        return try? JSONDecoder().decode(Table.self, from: raw)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [ShownLine: LineColor] = [:]
    nonisolated(unsafe) private static var legacyCache: [String: LineColor] = [:]

    /// The colour a line is known by: its own by operator and number, else the one of its kind.
    static func color(for line: ShownLine) -> LineColor {
        if PerfFlags.useOld {
            let key = "\(line.operator)|\(line.category)|\(line.number)|\(line.to)"
            if let c = lock.withLock({ legacyCache[key] }) { return c }
            let c = color(for: line, table: bundled)
            lock.withLock { legacyCache[key] = c }
            return c
        }
        if let c = lock.withLock({ cache[line] }) { return c }
        let c = color(for: line, table: bundled)
        lock.withLock { cache[line] = c }
        return c
    }

    /// …in the given table (not kept).
    static func color(for line: ShownLine, table: Table) -> LineColor {
        let cat = line.category.uppercased(), num = line.number
        let train = categoryMode(cat) == .train
        let numbered = num.contains { $0.isLetter || $0.isNumber }
        let long = train && longDistance.contains(cat)
        let refs = long || !numbered ? [] : [cat + num, num]
        return colorOf(operator: line.operator, refs: refs, to: line.to, table: table)
    }

    static func color(for line: Kante_V1_Line, headsign: String = "") -> LineColor {
        color(for: ShownLine(line, to: headsign))
    }

    private static let longDistance: Set<String> = ["IC", "ICE", "ICN", "EC", "IR", "RJ", "RJX", "TGV", "NJ", "EN", "PE", "GEX", "BEX", "VAE", "EXT"]

    /// The colour of a line of `operator` (as the timetable names it) that goes by one of `refs` (the first the table
    /// has counts: "S7" before "7").
    static func colorOf(operator op: String?, refs: [String], to: String? = nil, table: Table = bundled) -> LineColor {
        let operatorName = (op ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        let of = table[operatorName]
        var entry = refs.first.flatMap { zurichTram(operator: operatorName, ref: $0, table: table) }
        if entry == nil, let of {
            for r in refs {
                if let hit = of[refOf(r)] { entry = hit; break }
            }
        }
        if let e = entry, e.contains("@") { entry = lineTo(e, to) }
        if entry == nil || entry!.isEmpty { entry = of?["*"] }
        guard let entry, !entry.isEmpty else { return plain }
        if let sp = entry.firstIndex(of: " ") {
            guard let bg = hex(entry[..<sp]) else { return plain }
            let rest = entry[entry.index(after: sp)...]
            return colorsOf(bg: bg, text: hex(rest))
        }
        guard let bg = hex(entry[...]) else { return plain }
        return colorsOf(bg: bg, text: nil)
    }

    private static let vbz = "verkehrsbetriebe zürich", vbzInfo = "verkehrsbetriebe zürich info+", vbg = "verkehrsbetriebe glattal"

    /// Zürich's trams run under three operators' names, with today's colours in the "INFO+" table: a tram of the
    /// operator that runs the line now (12: Glattal, the others: Zürich) has that one, and the other way round.
    private static func zurichTram(operator op: String, ref: String, table: Table) -> String? {
        guard op == vbz || op == vbzInfo || op == vbg else { return nil }
        let r = refOf(ref)
        let digitsStart: String.Index
        if r.hasPrefix("TRAM") { digitsStart = r.index(r.startIndex, offsetBy: 4) }
        else if r.hasPrefix("T") || r.hasPrefix("M") { digitsStart = r.index(after: r.startIndex) }
        else { return nil }
        let tail = r[digitsStart...]
        guard !tail.isEmpty, tail.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
        let n = refOf(String(tail)), current = n == "12" ? vbg : vbz
        if n == "6", op != vbg { return "D89D3E" }
        return op == current ? table[vbzInfo]?[n] : op == vbzInfo ? table[current]?[n] : nil
    }

    /// A line's number as the colour table writes it: "S 7" → "S7", "007" → "7".
    static func refOf(_ s: String) -> String {
        if PerfFlags.useOld {
            var t = s.filter { !$0.isWhitespace }.uppercased()
            while t.count > 1, t.hasPrefix("0"), t.dropFirst().first?.isNumber == true { t.removeFirst() }
            return t
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(s.utf8.count)
        var nonASCII = false
        for b in s.utf8 {
            if b >= 128 { nonASCII = true; break }
            if b == 32 || b == 9 || b == 10 || b == 13 { continue }
            bytes.append(b >= 97 && b <= 122 ? b - 32 : b)
        }
        if nonASCII {
            var t = s.filter { !$0.isWhitespace }.uppercased()
            while t.count > 1, t.hasPrefix("0"), t.dropFirst().first?.isNumber == true { t.removeFirst() }
            return t
        }
        var start = 0
        while bytes.count - start > 1 && bytes[start] == 48 && bytes[start + 1] >= 48 && bytes[start + 1] <= 57 {
            start += 1
        }
        return String(decoding: bytes[start...], as: UTF8.self)
    }

    /// Which of an operator's lines of one number a ride is of ("COLOUR@place;place|COLOUR@…"): the one that goes
    /// where the ride goes; "" when none does or the ride does not say.
    static func lineTo(_ entry: String, _ to: String?) -> String {
        let ends = (to ?? "").components(separatedBy: " | ")
        for line in entry.split(separator: "|") {
            guard let at = line.firstIndex(of: "@") else { continue }
            let places = line[line.index(after: at)...]
            if places.split(separator: ";").contains(where: { p in ends.contains { $0 == p } }) { return String(line[..<at]) }
        }
        return ""
    }

    // MARK: - Colour maths (src/line-colors.ts)

    static let white: UInt32 = 0xFFFFFF, ink: UInt32 = 0x14161A, night: UInt32 = 0x16191E
    /// For lines without a colour of their own: the accent's blue, dark enough for white words.
    static let plain = LineColor(bg: 0x176B87, fg: white, line: 0x176B87, darkLine: 0x65B5CE)

    private static func hex(_ s: Substring) -> UInt32? { s.utf8.count == 6 ? UInt32(s, radix: 16) : nil }
    @inline(__always)
    private static func channels(_ c: UInt32) -> (Double, Double, Double) {
        (Double((c >> 16) & 255), Double((c >> 8) & 255), Double(c & 255))
    }

    @inline(__always)
    private static func linearize(_ v: Double) -> Double {
        let x = v / 255.0
        return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }

    static func luminance(_ c: UInt32) -> Double {
        let (r, g, b) = channels(c)
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    /// How far apart two colours are in lightness as WCAG counts it: 1 (the same) to 21.
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// `a` with a share `t` of `b` mixed in.
    static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        let (ar, ag, ab) = channels(a), (br, bg, bb) = channels(b)
        let r = UInt32(max(0, min(255, (ar + (br - ar) * t).rounded())))
        let g = UInt32(max(0, min(255, (ag + (bg - ag) * t).rounded())))
        let bl = UInt32(max(0, min(255, (ab + (bb - ab) * t).rounded())))
        return r << 16 | g << 8 | bl
    }

    private static func isGrey(_ c: UInt32) -> Bool {
        let (r, g, b) = channels(c)
        return max(r, max(g, b)) - min(r, min(g, b)) < 30
    }

    /// `colour` as it can be drawn on `ground`: itself where it stands out, else moved towards `to`.
    private static func onGround(_ colour: UInt32, fg: UInt32, ground: UInt32, to: UInt32, enough: Double, target: Double) -> UInt32 {
        if contrast(colour, ground) >= enough { return colour }
        if isGrey(colour) { return contrast(fg, ground) >= 3 ? fg : to }
        var t = 0.1
        while t < 1 {
            let c = mix(colour, to, t)
            if contrast(c, ground) >= target { return c }
            t += 0.1
        }
        return to
    }

    /// The colours of a badge with this background (and, where the line's own is known, this text).
    static func colorsOf(bg: UInt32, text: UInt32? = nil) -> LineColor {
        let fg: UInt32
        if let text, contrast(bg, text) >= 4.5 { fg = text } else {
            fg = contrast(bg, white) >= 4.5 ? white : contrast(bg, ink) >= 4.5 ? ink : 0x000000
        }
        return LineColor(
            bg: bg, fg: fg,
            line: onGround(bg, fg: fg, ground: white, to: ink, enough: 1.25, target: 1.45),
            darkLine: onGround(bg, fg: fg, ground: night, to: 0xF2F3F5, enough: 2, target: 2.6),
            edge: contrast(bg, white) < 1.25 ? mix(bg, fg, 0.45) : nil,
            darkEdge: contrast(bg, night) < 1.6 ? mix(bg, fg, 0.45) : nil)
    }

    // MARK: - Names

    /// The category to show a line by: its own, or its mode's plain one where its own says another mode (the Rigi's
    /// "CC", a rack railway: "R").
    static func shownCategory(_ mode: Kante_V1_Mode, _ category: String) -> String {
        guard mode != .unspecified else { return category }
        let m = LineMode(mode)
        return categoryMode(category) == m ? category : m.plainCategory
    }

    /// The mode a timetable category stands for; any other category is a bus.
    static func categoryMode(_ category: String?) -> LineMode {
        guard let raw = category, !raw.isEmpty else { return .bus }
        let c = raw.utf8.allSatisfy({ $0 < 97 || $0 > 122 }) ? raw : raw.uppercased()
        switch c {
        case "IC", "ICE", "ICN", "IR", "IRE", "EC", "EN", "EXT", "NJ", "RE", "R", "RB", "S", "SN", "PE", "TGV", "RJ", "RJX", "GEX", "BEX", "VAE", "TER":
            return .train
        case "T", "TRAM", "M":
            return .tram
        case "BAT", "FAE", "BAV":
            return .boat
        case "FUN", "PB", "GB", "SL", "LB", "ASC":
            return .cable
        default:
            return .bus
        }
    }

    /// "S7", "IC 8", "63": a badge's text (`lineLabel`).
    static func label(category: String, number: String) -> String {
        let c = category.utf8.allSatisfy({ $0 < 97 || $0 > 122 }) ? category : category.uppercased()
        var n = number.contains { $0.isLetter || $0.isNumber } ? number : ""
        while n.count > 1, n.hasPrefix("0"), n.dropFirst().first?.isNumber == true { n.removeFirst() }
        if n.isEmpty { return c }
        switch c {
        case "S", "SN": return c + n
        case "R", "RE", "IR", "IC", "EC", "ICE": return "\(c) \(n)"
        case "B", "T", "BUS", "TRAM": return n
        default: return "\(c) \(n)".trimmingCharacters(in: .whitespaces)
        }
    }
}
