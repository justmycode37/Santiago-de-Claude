import Foundation

/// What a vehicle's display names: a departure that is not yours, or several it fits equally.
nonisolated struct OtherDisplay: Hashable, Sendable {
    /// "9 → Wabern", or for several "9/19 → Wabern" (one destination) or "7 → A / 9 → B".
    var name: String
    /// The names of these displays (`Sight.Displays`).
    var displays: Set<String>
}

nonisolated struct VehicleDecision: Sendable {
    enum State: String, Sendable { case unknown, wrong, match }

    var state: State
    var reason: String
    /// What the display names: "mine", "out_of_service", "other:…"; nil: nothing.
    var key: String?
    /// The other service the display shows (state `.wrong`).
    var other: OtherDisplay?
    /// How many distinct pictures back this answer.
    var frames: Int?

    init(_ state: State, _ reason: String, key: String? = nil, other: OtherDisplay? = nil, frames: Int? = nil) {
        self.state = state; self.reason = reason; self.key = key; self.other = other; self.frames = frames
    }
}

nonisolated extension Sight {
    struct Shift: Encodable { var dx: Double, dy: Double }
    struct Frame: Encodable { var at: Double, dets: [VehicleDetection], shift: Shift?, pan: Double? }
    struct Words: Encodable { var at: Double, capturedAt: Double, texts: [SeenText], remember: Bool }
    struct Target: Encodable { var at: Double, road = true }
    struct Crop: Decodable { var index: Int? }
    struct Labels: Decodable { var tracks: [Track] }
    struct Track: Decodable {
        var kind: VehicleLabel.Kind?
        var index: Int, id: Int
        var answer: Shown?
        var frames: Int?
        var until: Double?
        var reason: String?
    }
    struct View: Decodable {
        struct Gyro: Decodable { var on: Bool }
        var visibleUntil: Double?
        var gyro: Gyro
        var tracks: [Track]
        var displays: [String?]?
    }
}

/// Translate the shared answer's departure indices into the names to show on screen.
nonisolated final class DisplayMatcher {
    let sight = Sight()
    private var departures: [Sight.Departure] = []
    private var before: [String] = []
    private(set) var displays: [String?] = []
    private var ranks: [Double] = []
    static let endsBefore = "ends|"

    @discardableResult
    func expect(
        _ ride: Sight.Departure,
        board: [Sight.Departure],
        ranks: [Double] = [],
        before: [String],
        at: Double = 0,
        boarding: Sight.Boarding? = nil
    ) -> Sight.View? {
        departures = [ride] + board
        self.ranks = [0] + ranks
        self.before = before
        let view: Sight.View? = sight.ask(
            "departures",
            Sight.Departures(departures: departures, wanted: 0, before: before, at: at, boarding: boarding)
        )
        displays = view?.displays ?? departures.map { _ in nil }
        return view
    }

    func decision(_ s: Sight.Shown, frames: Int) -> VehicleDecision? {
        switch s.shows {
        case .outOfService: return VehicleDecision(.wrong, "out_of_service", key: "out_of_service", frames: frames)
        case .wanted: return VehicleDecision(.match, "display_matches", key: "mine", frames: frames)
        case .other:
            guard let other = other(s) else { return nil }
            let reason = s.endsBefore != nil ? "display_short_turn_before_alighting" : "display_matches_other_departure"
            let key = "other:" + other.displays.sorted().joined(separator: "+")
            return VehicleDecision(.wrong, reason, key: key, other: other, frames: frames)
        case .nothing, .unlisted, .unclear: return nil
        }
    }

    /// One name for the displays it can be, the likeliest in view first; one destination when they all go there.
    func other(_ s: Sight.Shown) -> OtherDisplay? {
        if s.departures.isEmpty {
            // (a stop of the ride itself, where no departure ends by the timetable)
            guard let i = s.endsBefore, before.indices.contains(i), let ride = departures.first else { return nil }
            return OtherDisplay(name: "\(ride.line) → \(before[i])", displays: [Self.endsBefore + before[i]])
        }
        var kinds: [(departure: Sight.Departure, display: String, rank: Double)] = []
        for all in s.departures {
            let all = all.filter(departures.indices.contains)
            guard let first = all.first, let display = displays[first] else { return nil }
            kinds.append((departures[first], display, all.map { ranks.indices.contains($0) ? ranks[$0] : 0 }.max()!))
        }
        kinds = stableSorted(kinds) { $0.rank > $1.rank } // (equal ones stay by their line's number)
        var lines: [String] = []
        for k in kinds where !lines.contains(k.departure.line) { lines.append(k.departure.line) }
        let to = kinds[0].departure.destination
        let name = kinds.allSatisfy { $0.departure.destination == to } ? "\(lines.joined(separator: "/")) → \(to)"
            : kinds.map { "\($0.departure.line) → \($0.departure.destination)" }.joined(separator: " / ")
        return OtherDisplay(name: name, displays: Set(kinds.map(\.display)))
    }
}
