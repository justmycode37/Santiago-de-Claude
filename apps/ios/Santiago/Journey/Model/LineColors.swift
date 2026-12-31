import Foundation

/// A timetable line or the already separated category and number from a saved badge.
/// A board supplies its train number, even when that number is empty.
nonisolated struct LineRequest: Hashable, Encodable, Sendable {
    var mode = 0, category = "", name = "", `operator` = ""
    var number: String?, board: String?
}

nonisolated struct ShownLine: Hashable, Sendable {
    typealias Display = LineWire.Shown
    private let display: Display
    let `operator`, to: String
    var name: String { display.name }
    var category: String { display.category }
    var number: String { display.number }
    var label: String { display.label }
    var mode: LineMode { display.mode }

    init(_ request: LineRequest, to: String) {
        display = LineColors.show(request)
        self.operator = request.operator
        self.to = to
    }

    init(category: String, number: String, operator op: String = "", to: String = "") {
        self.init(LineRequest(category: category, operator: op, number: number), to: to)
    }

    /// Two that read the same are the same, whatever was asked for them: a widget knows a line by less than the app does.
    private var said: [String] { [category, number, label, "\(mode)", `operator`, to] }
    static func == (a: Self, b: Self) -> Bool {
        a.said == b.said
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(said)
    }
}

typealias LineMode = LineWire.LineMode
nonisolated extension LineMode {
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

typealias LineColor = LineWire.Palette

/// The Rust line rule owns labels, operator liveries and accessible colours.
/// Keep repeated vehicle draws off the JSON bridge.
nonisolated enum LineColors {
    typealias Table = [String: [String: String]]

    private static let lock = NSLock()
    nonisolated(unsafe) private static var labels: [LineRequest: ShownLine.Display] = [:]
    nonisolated(unsafe) private static var colours: [ShownLine: LineColor] = [:]

    static func show(_ request: LineRequest) -> ShownLine.Display {
        if let hit = lock.withLock({ labels[request] }) { return hit }
        let result: ShownLine.Display = Rules.ask(.line, ["show": request])!
        lock.withLock {
            if labels.count >= 2000 { labels.removeAll(keepingCapacity: true) }
            labels[request] = result
        }
        return result
    }

    static func categoryMode(_ category: String?) -> LineMode {
        show(LineRequest(category: category ?? "")).mode
    }

    static func label(category: String, number: String) -> String {
        show(LineRequest(category: category, number: number)).label
    }

    static func refOf(_ text: String) -> String {
        Rules.ask(.line, ["ref": text])!
    }

    private struct Paint: Encodable {
        var kind = "calm"
        var category: String?, number: String?, `operator`: String?, to: String?
        var refs: [String]?, table: Table?
        var bg: UInt32?, text: UInt32?
    }

    private static func paint(_ request: Paint) -> LineColor {
        Rules.ask(.line, ["paint": request])!
    }

    static let plain = paint(Paint())
    static let white: UInt32 = 0xFFFFFF, ink: UInt32 = 0x14161A, night: UInt32 = 0x16191E

    static func color(for line: ShownLine, table: Table? = nil) -> LineColor {
        if table == nil, let hit = lock.withLock({ colours[line] }) { return hit }
        let c = paint(Paint(
            category: line.category,
            number: line.number,
            operator: line.operator,
            to: line.to,
            table: table
        ))
        if table == nil {
            lock.withLock {
                if colours.count >= 2000 { colours.removeAll(keepingCapacity: true) }
                colours[line] = c
            }
        }
        return c
    }

    static func colorOf(operator op: String?, refs: [String], to: String? = nil, table: Table? = nil) -> LineColor {
        paint(Paint(operator: op, to: to, refs: refs, table: table))
    }

    static func colorsOf(bg: UInt32, text: UInt32? = nil) -> LineColor {
        paint(Paint(bg: bg, text: text))
    }

    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        Rules.ask(.line, ["contrast": [a, b]])!
    }

    static func outline(_ c: LineColor, dark: Bool, strong: Bool) -> UInt32 {
        let color = dark ? c.darkLine : c.line
        guard strong else { return color }
        struct Outline: Encodable { let color, fg: UInt32, dark: Bool }
        return Rules.ask(.line, ["outline": Outline(color: color, fg: c.fg, dark: dark)])!
    }

    static func edge(_ c: LineColor, dark: Bool, strong: Bool) -> UInt32? {
        guard strong else { return dark ? c.darkEdge : c.edge }
        struct Edge: Encodable { let bg, color, fg: UInt32, dark: Bool }
        return Rules.ask(.line, ["strongEdge": Edge(bg: c.bg, color: dark ? c.darkLine : c.line, fg: c.fg, dark: dark)])
    }
}
