import Foundation

/// Where a train, a tram or a bus stands in a station, as the shared rules place it (engine/rust/crates/rules/src/formation/berth.rs): its parts on the track as
/// stretches along the platform, in metres.
nonisolated struct TrainLayout: Sendable, Decodable {
    typealias XY = Station3D.XY
    enum Kind: String, Sendable, Decodable { case train, tram, bus }

    struct Sector: Sendable,
        Decodable { var name: String; var s0: Double; var s1: Double; var a: XY; var b: XY; var mid: XY }
    struct Car: Sendable, Decodable {
        var coach: TrainCoach?
        /// Index into the coaches given; from 1000 on for a train laid out without its formation; -1: a part of a tram or
        /// bus.
        var idx: Int
        var s0: Double
        var s1: Double
        var a: XY
        var b: XY
        var noseA: Bool
        var noseB: Bool
        var doors: [Door]
    }

    /// A coach door: where along the platform, the spot on the platform in front of it and inside the coach.
    struct Door: Hashable, Sendable, Decodable { var s: Double; var xy: XY; var inside: XY; var sector: String? }

    var kind: Kind
    var ref: String
    var level: Double
    var sectors: [Sector]
    var cars: [Car]
    /// Unit vector from the track towards the platform.
    var side: XY
    /// Where the train stands is a guess (no track found, or no sectors): no door is planned from it.
    var guessed: Bool
    var approx: Bool
    /// Narrow gauge: a single-deck regional train.
    var narrow: Bool
    /// The end of the way a usual train stands at.
    var role: StationTrain.Role?

    /// The doors of coach `idx` (none for a locomotive or a van).
    func doors(of idx: Int) -> [Door] {
        cars.first { $0.idx == idx }?.doors ?? []
    }

    /// Lays a train along platform `ref`. `coaches`: the formation at this stop (nil: not known, the train fills
    /// `sectors`); `approx`: without sectors in the model, along the platform's own line (a guess, for drawing only);
    /// `around` / `maxLen`: without coaches, only that much of the stretch, nearest `around`.
    static func layout(
        _ model: Station3D.Model,
        ref: String,
        coaches: [TrainCoach]?,
        sectors: [String] = [],
        approx: Bool = false,
        around: XY? = nil,
        maxLen: Double? = nil
    ) -> TrainLayout? {
        struct Question: Encodable {
            var ref: String, coaches: [TrainCoach]?, sectors: [String], approx: Bool, around: XY?, maxLen: Double?
        }
        let question = Question(ref: ref, coaches: coaches, sectors: sectors, approx: approx, around: around,
                                maxLen: maxLen)
        guard var out = model.opened?.vehicles("train", question)?.layout else { return nil }
        for i in out.cars.indices {
            let idx = out.cars[i].idx
            if let coaches, coaches.indices.contains(idx) { out.cars[i].coach = coaches[idx] }
        }
        return out
    }

    /// A tram or a bus at its stop. Nil when the way it goes or where the stop is is not known. `at`: where the stop is by
    /// the timetable.
    static func atStop(
        _ model: Station3D.Model, kind: Kind, uic: String, ref: String, at: XY?, heading: Double?
    ) -> TrainLayout? {
        struct Question: Encodable { var kind: String, uic: String, ref: String, at: XY?, heading: Double? }
        let question = Question(kind: kind.rawValue, uic: uic, ref: ref, at: at, heading: heading)
        return model.opened?.vehicles("vehicle", question)?.layout
    }

    struct End: Encodable { var role: StationTrain.Role, mode: String, ref: String, at: XY }
    /// The usual trains at the rail ends of a way, but at the platforms of the trains `shown`.
    static func usual(_ model: Station3D.Model, ends: [End], shown: [String]) -> [TrainLayout] {
        struct Question: Encodable { var ends: [End], shown: [String] }
        return model.opened?.vehicles("usual", Question(ends: ends, shown: shown))?.layouts ?? []
    }
}
