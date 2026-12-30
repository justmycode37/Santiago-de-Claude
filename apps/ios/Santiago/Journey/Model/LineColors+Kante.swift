import Foundation

nonisolated extension LineRequest {
    init(_ line: Kante_V1_Line, board: String? = nil, operator op: String? = nil) {
        self.init(mode: line.mode.rawValue, category: line.category, name: line.name,
                  operator: op ?? line.operator, board: board)
    }
}

nonisolated extension ShownLine {
    init(_ line: Kante_V1_Line, to: String, board: String? = nil, operator op: String? = nil) {
        self.init(LineRequest(line, board: board, operator: op), to: to)
    }
}

nonisolated extension LineMode {
    init(_ mode: Kante_V1_Mode) {
        self = Self.known(mode) ?? .bus
    }

    static func known(_ mode: Kante_V1_Mode) -> LineMode? {
        Rules.ask(.line, ["mode": mode.rawValue])
    }
}

nonisolated extension LineColors {
    static func color(for line: Kante_V1_Line, headsign: String = "") -> LineColor {
        color(for: ShownLine(line, to: headsign))
    }

    static func shownCategory(_ mode: Kante_V1_Mode, _ category: String) -> String {
        show(LineRequest(mode: mode.rawValue, category: category)).category
    }
}
