import Foundation

/// What a sign can mean in a station. OCR text never leaves this device.
nonisolated struct SignLocator {
    struct Reading: Hashable, Decodable {
        var text: String
        var words: [String]
        var platforms: [String]
        var ranges: [ClosedRange<Int>]
        var sectors: [String]
        var exit: Bool
        var arrows: Bool
        var platformWord: Bool
        var bare: Bool
    }
    struct Observation: Decodable {
        var kind: String
        var label: String
        var candidates: [IndoorFilter.Candidate]
        var strength: Double
    }
    struct Match: Decodable {
        var reading: Reading
        var observations: [Observation]
        var explain: String
        private enum CodingKeys: String, CodingKey { case reading = "parsed", observations, explain }
    }
    private struct Input: Encodable {
        let op = "match"
        var text: String, station: UInt64, day: String
    }
    private let model: IndoorModel

    init(_ model: IndoorModel) {
        self.model = model
    }

    static func normal(_ s: String) -> String {
        Rules.ask(.signMatch, ["op": "normal", "text": s])!
    }

    static func read(_ text: String) -> Reading {
        Rules.ask(.signMatch, ["op": "parse", "text": text])!
    }

    static func score(_ text: String, _: [String], _ name: String) -> Double {
        Rules.ask(.signMatch, ["op": "score", "text": text, "name": name])!
    }

    func match(_ text: String) -> Match? {
        model.station.flatMap { Rules.ask(.signMatch, Input(text: text, station: $0, day: model.day)) }
    }

    static func apply(_ m: Match, to filter: IndoorFilter, t: Double) {
        for o in m.observations { filter.landmark(t: t, o.candidates, strength: o.strength) }
    }
}
