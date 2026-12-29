import Foundation

/// What a line is called and shown as, without any UI: its category, number and operator (apps/web/src/line-colors.ts,
/// the line helpers of apps/web/src/app/journey-steps.ts and `lineOf` of apps/web/src/engine-journey.ts).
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
nonisolated struct LineColor: Decodable, Hashable, Sendable {
    var bg: UInt32
    var fg: UInt32
    var line: UInt32
    var darkLine: UInt32
    /// An outline for a badge whose background is the page's; nil where it needs none.
    var edge: UInt32?
    var darkEdge: UInt32?
}

/// The shared build resolves badge and map colours once per distinct colour pair (docs/line-colours.md).
nonisolated enum LineColors {
    struct Choice: Decodable, Sendable {
        let color: String
        let ends: [String]?
    }

    struct Table: Decodable, Sendable {
        var operators: [String: [String: [Choice]]] = [:]
        var trams: [String: [String: String]] = [:]
        var palette: [String: LineColor] = [:]
    }

    /// The table bundled with the app; empty when it cannot be read.
    static let bundled: Table = {
        guard let url = Bundle.main.url(forResource: "journey-line-colors", withExtension: "json")
            ?? Bundle.main.url(forResource: "journey-line-colors", withExtension: "json", subdirectory: "Data/Journey"),
            let data = try? Data(contentsOf: url),
            let table = try? JSONDecoder().decode(Table.self, from: data) else { return Table() }
        return table
    }()

    /// The colour a line is known by, or petrol if the operator has none for it.
    static func color(for line: ShownLine, table: Table = bundled) -> LineColor {
        let cat = line.category.uppercased(), num = line.number
        let numbered = num.contains { $0.isLetter || $0.isNumber }
        let refs = longDistance.contains(cat) || !numbered ? [] : [cat + num, num]
        return colorOf(operator: line.operator, refs: refs, to: line.to, table: table)
    }

    private static let longDistance: Set<String> = [
        "IC",
        "ICE",
        "ICN",
        "EC",
        "IR",
        "RJ",
        "RJX",
        "TGV",
        "NJ",
        "EN",
        "PE",
        "GEX",
        "BEX",
        "VAE",
        "EXT"
    ]

    /// The colour of a line of `operator` (as the timetable names it) that goes by one of `refs` (the first the table
    /// has counts: "S7" before "7").
    static func colorOf(operator op: String?, refs: [String], to: String? = nil, table: Table = bundled) -> LineColor {
        let name = (op ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if let trams = table.trams[name], let first = refs.first,
           let m = refOf(first).wholeMatch(of: #/(?:T(?:RAM)?|M)(\d+)/#),
           let key = trams[refOf(String(m.1))], let color = table.palette[key] { return color }
        guard let lines = table.operators[name] else { return plain }
        let choices = refs.lazy.compactMap { lines[refOf($0)] }.first
        let matched = choices?.first { choice in
            guard let ends = choice.ends else { return true }
            return (to ?? "").components(separatedBy: " | ").contains { ends.contains($0) }
        }
        guard let key = (matched ?? lines["*"]?.first)?.color else { return plain }
        return table.palette[key] ?? plain
    }

    /// A line's number as the colour table writes it: "S 7" → "S7", "007" → "7".
    static func refOf(_ s: String) -> String {
        var t = s.filter { !$0.isWhitespace }.uppercased()
        while t.count > 1, t.hasPrefix("0"), t.dropFirst().first?.isNumber == true { t.removeFirst() }
        return t
    }

    // Widgets can receive colours from older app versions. Compute Increase Contrast for those values too.
    static let white: UInt32 = 0xFFFFFF, ink: UInt32 = 0x14161A, night: UInt32 = 0x16191E
    /// For lines without a colour of their own: the accent's blue, dark enough for white words.
    static let plain = LineColor(bg: 0x176B87, fg: white, line: 0x176B87, darkLine: 0x65B5CE)

    private static func channels(_ c: UInt32) -> [Double] {
        [
            Double((c >> 16) & 255),
            Double((c >> 8) & 255),
            Double(c & 255)
        ]
    }

    private static func luminance(_ c: UInt32) -> Double {
        let l = channels(c).map { v -> Double in
            let x = v / 255
            return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
    }

    /// How far apart two colours are in lightness as WCAG counts it: 1 (the same) to 21.
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// `a` with a share `t` of `b` mixed in.
    private static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        let ca = channels(a), cb = channels(b)
        let m = (0 ..< 3).map { UInt32(max(0, min(255, (ca[$0] + (cb[$0] - ca[$0]) * t).rounded()))) }
        return m[0] << 16 | m[1] << 8 | m[2]
    }

    private static func isGrey(_ c: UInt32) -> Bool {
        let ch = channels(c)
        return (ch.max() ?? 0) - (ch.min() ?? 0) < 30
    }

    /// The line around an unfilled badge must stand out from the card at 3:1 with Increase Contrast.
    static func outline(_ c: LineColor, dark: Bool, strong: Bool) -> UInt32 {
        let colour = dark ? c.darkLine : c.line
        let ground = dark ? card : white, to: UInt32 = dark ? 0xF2F3F5 : ink
        if !strong || contrast(colour, ground) >= 3 { return colour }
        if isGrey(colour) { return contrast(c.fg, ground) >= 3 ? c.fg : to }
        var t = 0.1
        while t < 1 {
            let mixed = mix(colour, to, t)
            if contrast(mixed, ground) >= 3 { return mixed }
            t += 0.1
        }
        return to
    }

    /// The line round a filled badge: where its colour is the page's, and with Increase Contrast wherever it stands out from the cards less than 3 : 1.
    static func edge(_ c: LineColor, dark: Bool, strong: Bool) -> UInt32? {
        guard strong else { return dark ? c.darkEdge : c.edge }
        return contrast(c.bg, dark ? card : white) >= 3 ? nil : outline(c, dark: dark, strong: true)
    }
    /// The cards on the dark page with Increase Contrast.
    private static let card: UInt32 = 0x333333

    // MARK: - Names

    /// The category to show a line by: its own, or its mode's plain one where its own says another mode (the Rigi's
    /// "CC", a rack railway: "R").
    static func shownCategory(as mode: LineMode?, _ category: String) -> String {
        guard let mode else { return category }
        return categoryMode(category) == mode ? category : mode.plainCategory
    }

    /// The mode a timetable category stands for; any other category is a bus.
    static func categoryMode(_ category: String?) -> LineMode {
        let c = (category ?? "").uppercased()
        if [
            "IC",
            "ICE",
            "ICN",
            "IR",
            "IRE",
            "EC",
            "EN",
            "EXT",
            "NJ",
            "RE",
            "R",
            "RB",
            "S",
            "SN",
            "PE",
            "TGV",
            "RJ",
            "RJX",
            "GEX",
            "BEX",
            "VAE",
            "TER"
        ].contains(c) { return .train }
        if ["T", "TRAM", "M"].contains(c) { return .tram }
        if ["BAT", "FAE", "BAV"].contains(c) { return .boat }
        if ["FUN", "PB", "GB", "SL", "LB", "ASC"].contains(c) { return .cable }
        return .bus
    }

    /// "S7", "IC 8", "63": a badge's text (`lineLabel`).
    static func label(category: String, number: String) -> String {
        let c = category.uppercased()
        var n = number.contains { $0.isLetter || $0.isNumber } ? number : ""
        while n.count > 1, n.hasPrefix("0"), n.dropFirst().first?.isNumber == true { n.removeFirst() }
        if n.isEmpty { return c }
        if ["S", "SN"].contains(c) { return c + n }
        if ["R", "RE", "IR", "IC", "EC", "ICE"].contains(c) { return "\(c) \(n)" }
        if ["B", "T", "BUS", "TRAM"].contains(c) { return n }
        return "\(c) \(n)".trimmingCharacters(in: .whitespaces)
    }
}
