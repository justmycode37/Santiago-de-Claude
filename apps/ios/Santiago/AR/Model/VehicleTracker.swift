import Foundation

/// One departure on the Kante board (`Due`).
nonisolated struct BoardEntry: Sendable {
    enum State: String, Sendable { case approaching, atStop = "at-stop", departed }

    var tripID: String?
    var serviceDate: String?
    var line: String
    var headsign: String
    var vias: [String] = []
    var quayID: String?
    var quayLabel: String?
    var state: State?
    /// Seconds from the board's `t` to its arrival here (departure where it starts here).
    var etaS: Double?
    /// Nil: it only sets down here (no departure).
    var dep: Double?
    /// False: riders may not board it here.
    var pickup = true
    var cancelled = false
    /// Does it call at the rider's stop after this one? Nil: not told.
    var servesTo: Bool?
    /// Its time is live, not only the timetable's.
    var live = false

    /// Something to compare a vehicle's display with.
    var hasDisplay: Bool { !line.isEmpty && !headsign.isEmpty && !cancelled }
}

nonisolated struct VehicleBoard: Sendable {
    /// When the phone got it (seconds).
    var at: Double
    var entries: [BoardEntry]
    /// The engine says nothing is missing. Without it there is no green.
    var complete: Bool
}

/// The ride the rider wants to board here.
nonisolated struct RideToBoard: Sendable, Equatable {
    var line: String
    var destination: String
    var vias: [String] = []
    /// "bus", "tram" …
    var mode: String?
    /// The planned trip: the board's entry with this trip and day is the rider's run.
    var tripID: String?
    var serviceDate: String?
    var quayID: String?
    var quayLabel: String?
    /// The ride's stops before where the rider gets off: the same line showing one of them is a short turn.
    var stopsBefore: [String] = []
    /// Planned departure here, unix seconds.
    var dep: Double?
}

/// What a vehicle on screen may carry.
nonisolated struct VehicleLabel: Sendable, Equatable {
    enum Kind: String, Decodable, Sendable { case none, neutral, green, red }
    var track: Int
    var box: TextBox
    var kind: Kind
    var text: String
    var reason: String
}

/// All timestamps are seconds on the camera's clock. One call per detector result and OCR result.
/// The renderer reads only the last snapshot.
nonisolated final class VehicleSession {
    let ride: RideToBoard
    private let matcher = DisplayMatcher()
    private var view: Sight.View?
    private var boxes: [VehicleDetection] = []
    private(set) var board: VehicleBoard?
    private var due: [BoardEntry] = []
    private var listed = false
    private var lastDetections = -Double.infinity

    init(ride: RideToBoard) {
        self.ride = ride
    }

    var gyroShiftInUse: Bool { view?.gyro.on ?? false }

    func detections(_ dets: [VehicleDetection], at: Double, shift: (dx: Double, dy: Double)? = nil,
                    pan: Double? = nil)
    {
        guard at > lastDetections else { return }
        let move = shift.map { Sight.Shift(dx: $0.dx, dy: $0.dy) }
        view = matcher.sight.ask("frame", Sight.Frame(at: at, dets: dets, shift: move, pan: pan))
        boxes = dets
        lastDetections = at
    }

    func turned() {
        matcher.sight.tell("reset", [String: Int]())
        boxes = []
        view = nil
        lastDetections = -Double.infinity
    }

    func readTarget(_ now: Double) -> TextBox? {
        let crop: Sight.Crop? = matcher.sight.ask("target", Sight.Target(at: now))
        guard let index = crop?.index, boxes.indices.contains(index) else { return nil }
        return boxes[index].box
    }

    // MARK: The board

    func boardFresh(_ now: Double) -> Bool {
        board.map { now - $0.at <= 40 } ?? false
    }

    private func isRider(_ e: BoardEntry) -> Bool {
        ride.tripID != nil && e.tripID == ride.tripID && (ride.serviceDate == nil || e.serviceDate == ride.serviceDate)
    }

    /// The departures due here, which the matcher then compares with. A stale board still tells displays apart for the
    /// neutral text for a while; it never makes a label green or red.
    private func expect(_ now: Double) {
        due = board.map { now - $0.at <= 300 ? $0.entries.filter(\.hasDisplay) : [] } ?? []
        let runs = due.map { e in
            Sight.Boarding.Run(planned: isRider(e), pickup: e.pickup, departs: e.dep != nil, servesTo: e.servesTo,
                               live: e.live, etaS: e.etaS, state: e.state?.rawValue)
        }
        view = matcher.expect(
            .init(line: ride.line, destination: ride.destination, vias: ride.vias),
            board: due.map { .init(line: $0.line, destination: $0.headsign, vias: $0.vias) },
            before: ride.stopsBefore, at: now,
            boarding: .init(at: board?.at, complete: board?.complete == true, runs: runs)
        )
        listed = view != nil
    }

    func setBoard(_ b: VehicleBoard) {
        board = b
        expect(b.at)
    }

    func words(_ texts: [SeenText], capturedAt: Double, now: Double) {
        if !listed || (!due.isEmpty && now - (board?.at ?? now) > 300) { expect(now) }
        guard listed else { return }
        let read = Sight.Words(
            at: now,
            capturedAt: capturedAt,
            texts: texts,
            remember: boardFresh(now) && board?.complete == true
        )
        view = matcher.sight.ask("words", read)
    }

    // MARK: Labels

    private func display(_ line: String, _ dest: String) -> String {
        "\(line) → \(dest)"
    }

    /// "Your bus 10 → Rüti", whole for each kind of vehicle: other languages have another "your" for each.
    static func yours(_ mode: String?, _ text: String) -> String {
        switch mode {
        case "bus": String(localized: "Your bus \(text)")
        case "tram": String(localized: "Your tram \(text)")
        case "train": String(localized: "Your train \(text)")
        case "boat": String(localized: "Your boat \(text)")
        case "cable car": String(localized: "Your cable car \(text)")
        case "metro": String(localized: "Your metro \(text)")
        default: String(localized: "Your ride \(text)")
        }
    }

    /// The shared tracker decides which labels are safe. Only their wording and boxes are local.
    func labels(_ now: Double) -> [VehicleLabel] {
        guard let view, !view.tracks.isEmpty,
              let result: Sight.Labels = matcher.sight.ask("labels", ["at": now]) else { return [] }
        return result.tracks.compactMap { t in
            guard boxes.indices.contains(t.index), let kind = t.kind, let reason = t.reason else { return nil }
            let text: String
            switch kind {
            case .none:
                text = ""
            case .green:
                text = Self.yours(ride.mode, display(ride.line, ride.destination))
            case .red, .neutral:
                if t.answer?.shows == .outOfService {
                    text = kind == .red ? String(localized: "Not in service") :
                        String(localized: "Display: not in service")
                } else if t.answer?.shows == .wanted {
                    text = String(localized: "Display: \(display(ride.line, ride.destination))")
                } else if let answer = t.answer, let name = matcher.other(answer)?.name {
                    text = kind == .red ? String(localized: "Not yours: \(name)") :
                        String(localized: "Display: \(name)")
                } else {
                    return nil
                }
            }
            return VehicleLabel(track: t.id, box: boxes[t.index].box, kind: kind, text: text, reason: reason)
        }
    }

    // MARK: The banner

    /// The rider's run on the board, bound by trip and day (never guessed by line).
    func riderRun(_ now: Double) -> BoardEntry? {
        guard boardFresh(now) else { return nil }
        return board?.entries.first(where: isRider)
    }

    enum BannerState: Sendable { case live, notOnBoard, noLive, cancelled, departed }

    /// The rider's run: when it comes and from where. Timing lives here, never on a vehicle.
    func banner(_ now: Double) -> (text: String, state: BannerState) {
        let head = display(ride.line, ride.destination)
        let planned = ride.dep.map { " · " + String(localized: "planned \(SwissClock.hm($0))") } ?? ""
        if !boardFresh(now) { return ("\(head)\(planned) · " + String(localized: "live times unavailable"), .noLive) }
        guard let e = riderRun(now) else { return (
            "\(head)\(planned) · " + String(localized: "not on the live board"),
            .notOnBoard
        ) }
        if e.cancelled { return ("\(head) · " + String(localized: "cancelled"), .cancelled) }
        let eta = e.etaS.map { $0 - (now - board!.at) }
        var quay = ""
        if let q = ride.quayID, let eq = e.quayID, eq != q, let label = e.quayLabel,
           !label.isEmpty { quay = " · " + String(localized: "leaves from \(label) today") }
        if e.state == .departed || (eta ?? 0) < -90 { return (
            "\(head) · " + String(localized: "has left") + quay,
            .departed
        ) }
        let when = e.state == .atStop || (eta.map { $0 <= 30 } ?? false) ? String(localized: "at the stop now") : eta
            .map { String(localized: "in \(Int(($0 / 60).rounded())) min") } ?? ""
        return ("\(head)\(when.isEmpty ? "" : " · " + when)\(quay)", .live)
    }

}

/// Swiss clock time for unix seconds, usable off the main actor.
nonisolated enum SwissClock {
    static func hm(_ unix: Double) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Zurich")!
        let c = cal.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: unix))
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}
