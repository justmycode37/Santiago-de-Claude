import CoreLocation
import Foundation

/// The journey on the map from one look to the next. A followed journey is another one every few seconds, with its live times, and the
/// traveller is somewhere else every second: its ways are read, its stops looked for along them, only when they are others, and what lies
/// behind the traveller goes on in steps that can be seen.
nonisolated struct JourneyMapDrawing: Sendable {
    typealias Progress = JourneyMapParts.Progress

    private(set) var parts: JourneyMapParts?
    private var ways = JourneyMapParts.Ways()
    private var journey: Journey?, rerouted: [Int: [CLLocationCoordinate2D]] = [:]
    /// What is written on its boards and floors is in the app's language, which may change; its words may come later than the language itself.
    private var language: AppLanguage?, nouns: [String] = []
    /// Where the traveller is as it is drawn.
    private var at: Progress?

    /// How many ways have been read so far, and how often the whole was put together.
    var reads: Int { ways.reads }
    private(set) var builds = 0

    /// - Parameter rerouted: walks asked again from where the traveller was, by step
    mutating func show(_ new: Journey?, rerouted: [Int: [CLLocationCoordinate2D]] = [:], progress: Progress? = nil, language: AppLanguage = AppText.language) {
        guard let new else { (parts, journey, at, ways) = (nil, nil, nil, .init()); return }
        let nouns = new.rides.map { QuayText.noun(for: $0.line) }
        if let journey, parts != nil, language == self.language, nouns == self.nouns, Self.isSame(journey, new), Self.isSame(self.rerouted, rerouted) { return }
        if journey?.id != new.id { ways = .init() }
        (journey, self.rerouted, self.language, self.nouns, at) = (new, rerouted, language, nouns, progress)
        builds += 1
        parts = JourneyMapParts(new, progress: progress, rerouted: rerouted, ways: &ways)
    }

    /// The traveller has gone on. Within a step nothing is drawn anew for less than two points on the screen.
    /// - Returns: what looks different now: the lines, and what stands along them
    mutating func go(to p: Progress?, metresPerPoint: Double) -> (lines: Bool, marks: Bool) {
        guard let was = parts, p != at else { return (false, false) }
        if let p, let at, p.step == at.step, abs(p.km - at.km) * 1000 < 2 * metresPerPoint { return (false, false) }
        at = p
        var new = was
        new.go(to: p)
        parts = new
        return (new.lines.map(\.passed) != was.lines.map(\.passed), !new.hasSameMarks(as: was))
    }

    /// The same on the map, whatever its times are.
    private static func isSame(_ a: Journey, _ b: Journey) -> Bool {
        a.id == b.id && a.parts.count == b.parts.count && zip(a.parts, b.parts).allSatisfy { pair in
            switch pair {
            case (.ride(let r), .ride(let s)):
                r.line == s.line && JourneyMapParts.Ways.isSame(r.legs, s.legs) && r.stops.count == s.stops.count && QuayText.label(r.from) == QuayText.label(s.from)
                    && zip(r.stops, s.stops).allSatisfy { $0.quay == $1.quay && $0.stopName == $1.stopName }
            case (.walk(let v), .walk(let w)): timeless(v) == timeless(w)
            default: false
            }
        }
    }
    private static func timeless(_ w: Kante_V1_Walk) -> Kante_V1_Walk {
        var w = w
        (w.dep, w.arr) = (0, 0)
        return w
    }

    private static func isSame(_ a: [Int: [CLLocationCoordinate2D]], _ b: [Int: [CLLocationCoordinate2D]]) -> Bool {
        a.count == b.count && a.allSatisfy { step, way in b[step].map { $0.count == way.count && zip($0, way).allSatisfy { $0.isSame(as: $1) } } ?? false }
    }
}
