import Foundation

// The engine's lines as the badges have them. Apart from LineColors.swift, which the widgets compile too, without the engine's messages.

nonisolated extension ShownLine {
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
}

nonisolated extension LineMode {
    init(_ mode: Kante_V1_Mode) {
        switch mode {
        case .rail, .rack: self = .train
        case .tram, .metro: self = .tram
        case .boat: self = .boat
        case .funicular, .cableway, .lift: self = .cable
        default: self = .bus
        }
    }

    /// nil for a mode the engine does not name.
    static func known(_ mode: Kante_V1_Mode) -> LineMode? {
        switch mode {
        case .unspecified, .other, .UNRECOGNIZED: nil
        default: LineMode(mode)
        }
    }
}

nonisolated extension LineColors {
    static func color(for line: Kante_V1_Line, headsign: String = "") -> LineColor {
        color(for: ShownLine(line, to: headsign))
    }

    static func shownCategory(_ mode: Kante_V1_Mode, _ category: String) -> String {
        shownCategory(as: mode == .unspecified ? nil : LineMode(mode), category)
    }
}
