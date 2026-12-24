import CoreLocation
import Observation

/// A stop's departures, asked of the engine every 30 seconds while its board is open (`openPlatform` of src/app/platforms.ts).
@Observable
final class DeparturesModel {
    enum Phase: Equatable { case loading, loaded, failed(String) }

    private(set) var board: [BoardDeparture] = []
    private(set) var phase: Phase = .loading
    private(set) var stop: PlatformStop?
    /// Set where the last answer did not come, or nobody has asked for a while: the board is from then.
    private(set) var staleSince: Date?
    /// It in words, under the board.
    var staleNote: String? { staleSince.map { Self.staleNote(since: $0, isOnline: isOnline) } }
    static func staleNote(since t: Date, isOnline: Bool) -> String {
        let at = SwissTime.clock(t.kanteSeconds)
        return isOnline ? String(localized: "Departures as of \(at)") : String(localized: "No connection · departures as of \(at)")
    }
    /// The platform the board is of: its boarding points by their place in `stop.edges` (none where the map does not know it), and its key.
    private(set) var edge: DepartureList.Edge?
    /// The place's own platform counts once, as the board opens: from then on it is what the traveller picks.
    private var isPlaced = false
    private var askedAt = AppClock.now
    private var stationID: String?
    private let kante: KanteClient, watch = ConnectionWatch()
    private let boards: DepartureBoardLoader
    /// The boards of the last minute, for a stop opened again.
    private static let shared = DepartureBoardLoader { try await KanteClient.shared.departures($0) }

    init(kante: KanteClient = .shared) {
        self.kante = kante
        boards = kante === KanteClient.shared ? Self.shared : DepartureBoardLoader { try await kante.departures($0) }
    }

    var isOnline: Bool { watch.isOnline }

    /// Shows the platform `ref`, nil: the whole stop. Where several points have that name: the one nearest `near`, else all of them.
    func choose(_ ref: String?, near: CLLocationCoordinate2D? = nil) { edge = ref.map { DepartureList.Edge($0, of: stop?.edges ?? [], near: near) } }

    private var boardStop: BoardStop? { stop.map { s in BoardStop(edges: s.edges.map { .init(key: $0.key, coordinate: $0.coordinate) }) } }

    /// The engine's id of the stop: the place's own, else the nearest station of that name.
    private func resolve(_ place: AppPlace) async throws -> String? {
        if let id = place.kanteID, id.hasPrefix("st:") { return id }
        if let id = Station.id(uic: place.id) { return id }
        var r = Kante_V1_SearchRequest()
        r.q = place.name
        r.near = Kante_V1_Coord(place.coordinate)
        r.limit = 5
        return try await kante.search(r).results.first { $0.kind == .station }?.id
    }

    /// A turn begins (`BoardTurn`). After a while in which nobody looked, the board says from when it is until there is an answer.
    func open(_ place: AppPlace, stops: StopStore?) async {
        if phase == .loaded, staleSince == nil, AppClock.now.timeIntervalSince(askedAt) > DepartureBoard.recentS { staleSince = askedAt }
        let known = stop != nil
        if stop == nil, let pack = await stops?.load()?.pack { stop = pack.stop(of: place) }
        if !isPlaced { choose(place.info?["platform"], near: place.coordinate) } else if !known, stop != nil, let edge { choose(edge.key) }
        isPlaced = true
    }

    func load(_ place: AppPlace) async {
        let edges = edge?.points ?? []
        do {
            if stationID == nil { stationID = try await resolve(place) }
            guard let stationID else { board = []; phase = .loaded; return }
            if board.isEmpty, let recent = await boards.recent(stationID, at: boardStop, edges: edges) { board = recent; phase = .loaded }
            let fresh = try await boards.load(stationID, at: boardStop, edges: edges, topUp: kante.has("departures-top-up"))
            if Task.isCancelled { return }
            (board, askedAt, staleSince, phase) = (fresh, AppClock.now, nil, .loaded)
        } catch {
            if Task.isCancelled || error is CancellationError { return }
            // (an old board stays where there is one)
            if phase == .loaded { staleSince = askedAt }
            else if !isOnline { phase = .failed(String(localized: "No connection. Departures load once you’re back online.")) }
            else { phase = .failed((error as? KanteError)?.reason == .refused ? String(localized: "Departures could not be loaded.") : String(localized: "Departures unavailable right now.")) }
        }
    }

    func again() { if case .failed = phase { phase = .loading } }

    #if DEBUG
    /// A board that is not asked for (previews and scenes).
    init(stop: PlatformStop?, board: [BoardDeparture], phase: Phase = .loaded, askedAt: Date = AppClock.now, staleSince: Date? = nil, kante: KanteClient = .shared) {
        self.kante = kante
        boards = kante === KanteClient.shared ? Self.shared : DepartureBoardLoader { try await kante.departures($0) }
        (self.stop, self.board, self.phase, self.askedAt, self.staleSince) = (stop, board, phase, askedAt, staleSince)
    }
    #endif
}

extension PlatformPack {
    /// The stop a place is, by the engine's id or its own ("stop:8507000").
    func stop(of place: AppPlace) -> PlatformStop? { place.kanteID.flatMap(stop(id:)) ?? stop(id: place.id) }
}
