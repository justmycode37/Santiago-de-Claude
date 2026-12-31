import Foundation

nonisolated extension StationRouter {
    /// Rust chooses each instruction, including which names to speak. Keep the
    /// localization arguments separate from the step exposed to the scene.
    struct Instruction: Decodable {
        let kind: StepKind
        let from: Int, to: Int
        let level: Double, toLevel: Double
        let dir: String?
        let len: Int, seconds: Int
        let text: String
        let turn: Turn?
        let place: String?
        let warn: Bool?
        let sector: String?
        let prep: Prep?
        let distance: String?
        let onward: Bool?
        let few: Bool?
        let sectors: [String]?
        let arrival: Arrival?

        var step: Step { rendered(localized) }

        func rendered(_ sentence: String) -> Step {
            Step(
                kind: kind, from: from, to: to, level: level, toLevel: toLevel,
                dir: dir, len: len, seconds: seconds, text: sentence,
                turn: turn, place: place, warn: warn ?? false, sector: sector
            )
        }

        private var localized: String {
            guard AppText.language != .english else { return text }
            if let arrival {
                let label = arrival.localized
                guard let sectors else { return label }
                return String(localized: "\(label), \(sectorText(sectors))")
            }
            if let distance {
                let at = prep.flatMap { prep in place.map { ($0, prep) } }
                return walkText(turn, onward: onward ?? false, distance, whereText(at, sectors: sectors))
            }
            return changeText(turn, kind.rawValue, few: few ?? false, dir: dir, to: place)
        }
    }

    struct Arrival: Decodable {
        let what: String, name: String, berth: String, ref: String

        var localized: String {
            let noun: Berth = berth == "Platform" ? .platform : berth == "Pier" ? .pier : .bay
            let label = ref.isEmpty ? (name.isEmpty ? String(localized: "Arrive") : name) : noun.named(ref)
            let exit = name.isEmpty ? String(localized: "Exit") : name
            return switch what {
            case "incomplete": String(localized: "As close as the route can get")
            case "across": String(localized: "\(label) is across the same platform")
            case "same": String(localized: "\(label) is at the same stop")
            case "stay": noun.stay(ref)
            case "stop": String(localized: "You are at the stop")
            case "at": String(localized: "You are at \(name)")
            case "atExit": String(localized: "You are at \(exit)")
            case "exit": exit
            case "destination": String(localized: "You are at the destination")
            default: label
            }
        }
    }

    struct Marker: Decodable {
        let next: Int?, changes: Bool, levelChange: Bool
        /// The floors as the signs number them.
        let number: Double, toNumber: Double
    }

    private struct CueStep: Encodable {
        let kind: String, level: Double, toLevel: Double
    }

    private struct CueRequest: Encodable {
        struct Floor: Encodable { let id: Double, number: Double }
        let floors: [Floor], steps: [CueStep]
    }

    static func markers(_ steps: [Step], in levels: [Station3D.Level]) -> [Marker]? {
        let request = CueRequest(
            floors: levels.map { .init(id: $0.id, number: $0.number) },
            steps: steps.map {
                CueStep(kind: $0.kind.rawValue, level: $0.level, toLevel: $0.toLevel)
            }
        )
        return Rules.ask(.stationSteps, ["cues": request])
    }

    static func beacon(_ ahead: Double) -> Int? {
        Rules.ask(.stationSteps, ["beacon": ahead])
    }
}
