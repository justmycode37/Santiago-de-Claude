import CoreLocation
import Observation
import SwiftUI

/// A stop near a point: what the home sheet lists (its id is the engine's or its number).
nonisolated struct NearbyStop: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var coordinate: CLLocationCoordinate2D
    /// Metres from the point to its nearest edge.
    var distance: Double

    static func == (a: NearbyStop, b: NearbyStop) -> Bool { a.id == b.id }
    /// The distance as it is shown, to ten metres.
    var shownDistance: Double { (distance / 10).rounded() * 10 }
    func looksLike(_ s: NearbyStop) -> Bool { id == s.id && name == s.name && shownDistance == s.shownDistance }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var place: AppPlace {
        AppPlace(id: "stop:\(id)", name: name, coordinate: coordinate, kind: .stop, kanteID: id.hasPrefix("st:") ? id : Station.id(uic: id))
    }
}

/// Knows where the stops are (Map/ brings the timetable's stops with their edges).
protocol StopDirectory: AnyObject {
    func nearestStops(to c: CLLocationCoordinate2D, count: Int) async -> [NearbyStop]
}

/// The departures of the three stops nearest to the middle of the map (src/app/home.ts): the next vehicle of each line and direction, four a stop, asked
/// again every 30 s while on show, in Low Power Mode every minute. The page is drawn again only for an answer that says something else.
@Observable
final class NearbyDepartures {
    struct Stop: Identifiable {
        var stop: NearbyStop
        /// The last try had no answer.
        var failed = false
        var id: String { stop.id }
    }

    /// `loading` also while the map is not there.
    enum Phase: Equatable { case loading, shown, noStops }

    private(set) var stops: [Stop] = []
    private(set) var phase: Phase = .loading
    /// Near where they are.
    private(set) var anchor: CLLocationCoordinate2D?

    @ObservationIgnored private let ask: @Sendable (NearbyStop) async throws -> [BoardDeparture]
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var refreshed: ContinuousClock.Instant? // (not the app's clock, which can jump)
    /// The last board of each stop. (Not observed: a new one that says the same only makes it younger.)
    @ObservationIgnored private var kept: [String: NearbyBoard] = [:]
    /// Counts the boards that say something else.
    private var changes = 0
    @ObservationIgnored private var version = 0

    /// Moving by less than this keeps the stops.
    private static let moved = 65.0
    /// Seconds between two questions.
    static var every: Double { ProcessInfo.processInfo.isLowPowerModeEnabled ? NearbyBoard.savingS : NearbyBoard.everyS }
    /// Back on the page it asks at once, but for an answer that has only just come.
    static let justS = 5.0

    init(now: @escaping () -> Date = { AppClock.now }, ask: (@Sendable (NearbyStop) async throws -> [BoardDeparture])? = nil) {
        self.now = now
        self.ask = ask ?? { try await Self.board($0, .shared) }
    }

    /// Something is shown, or was looked for.
    var isStarted: Bool { anchor != nil }

    /// How old the answers may be as the page comes back or the connection changes, in seconds. A stop without one is asked at once.
    var backAfter: Double { stops.contains(where: \.failed) ? 0 : Self.justS }

    /// "Try again": what has no departures is shown as looked for until the answer is there.
    func again(near c: CLLocationCoordinate2D?, directory: StopDirectory?) async {
        for i in stops.indices where stops[i].failed { stops[i].failed = false }
        await refresh(near: c, directory: directory, force: true)
    }

    /// The last board read of a stop; nil while none has come.
    func board(_ s: Stop) -> NearbyBoard? {
        _ = changes
        return kept[s.id]
    }

    /// Renews what is shown for the stops near `c`: when it moved, when it is older than `after` seconds, or when asked to. nil, not known
    /// where that is just now: those of before.
    func refresh(near c: CLLocationCoordinate2D?, directory: StopDirectory?, after: Double = NearbyBoard.everyS, force: Bool = false) async {
        guard let directory, let c = c ?? anchor else { return }
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        let hasMoved = anchor.map { here.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) > Self.moved } ?? true
        if !hasMoved, !force, let refreshed, refreshed.duration(to: .now) < .seconds(after) { return }
        version += 1
        let request = version, was = anchor
        if anchor?.latitude != c.latitude || anchor?.longitude != c.longitude { anchor = c }
        if stops.isEmpty, phase != .loading, hasMoved { phase = .loading }
        let near = await directory.nearestStops(to: c, count: 3)
        guard request == version else { return }
        guard !Task.isCancelled else { return (anchor, refreshed) = (was, nil) } // (left while it was looked up: anew when the page is back)
        guard !near.isEmpty else { stops = []; phase = .noStops; refreshed = .now; return }
        if !near.elementsEqual(stops, by: { $0.looksLike($1.stop) }) {
            stops = near.map { s in Stop(stop: s, failed: stops.first { $0.id == s.id }?.failed ?? false) }
        }
        if phase != .shown { phase = .shown }
        await withTaskGroup(of: (String, [BoardDeparture]?).self) { group in
            for s in near { group.addTask { [ask] in (s.id, try? await ask(s)) } }
            for await (id, board) in group {
                // (cancelled is not failed: the page was left)
                guard request == version, !Task.isCancelled, let i = stops.firstIndex(where: { $0.id == id }) else { continue }
                if let board {
                    let new = NearbyBoard(departures: board, at: now()), old = kept[id]
                    kept[id] = new
                    // (one that was shown with its age is live again)
                    if old.map({ !$0.looksLike(new, now: new.at) || $0.isOld(new.at, every: Self.every) }) ?? true { changes += 1 }
                }
                if stops[i].failed != (board == nil) { stops[i].failed = board == nil }
            }
        }
        if request == version { refreshed = Task.isCancelled ? nil : .now }
        if kept.count > 20 { kept = kept.filter { k, _ in stops.contains { $0.id == k } } }
    }

    private nonisolated static func board(_ s: NearbyStop, _ kante: KanteClient) async throws -> [BoardDeparture] {
        var r = Kante_V1_DeparturesRequest()
        r.station = s.place.kanteID ?? s.id
        r.limit = 200
        return DepartureBoard.board(try await kante.departures(r))
    }
}

