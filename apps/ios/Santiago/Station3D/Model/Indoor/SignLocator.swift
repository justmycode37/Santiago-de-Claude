import Foundation

/// Converts a station's local coordinates to the sign-match input. OCR text never leaves this device.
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
    private struct Point: Encodable { var x: Double, y: Double, li: Int }
    private struct Landmark: Encodable {
        var kind: String, text: String, group: String?, at: Point
    }
    private struct Input: Encodable {
        let op = "match"
        var text: String, landmarks: [Landmark], access: [[Point]]
    }
    private let landmarks: [Landmark], access: [[Point]]

    init(_ model: IndoorModel) {
        func point(_ i: Int) -> Point {
            .init(x: model.x[i], y: model.y[i], li: model.li[i])
        }
        landmarks = model.landmarks.map {
            Landmark(kind: $0.kind.rawValue, text: $0.text, group: $0.group, at: .init(x: $0.x, y: $0.y, li: $0.li))
        }
        access = model.ek.indices.compactMap { i in
            switch model.ek[i] {
            case .stairs, .escalator, .elevator: [point(model.ea[i]), point(model.eb[i])]
            default: nil
            }
        }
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
        let input = Input(text: text, landmarks: landmarks, access: access)
        return Rules.ask(.signMatch, input)
    }

    static func apply(_ m: Match, to filter: IndoorFilter, t: Double) {
        for o in m.observations { filter.landmark(t: t, o.candidates, strength: o.strength) }
    }
}
