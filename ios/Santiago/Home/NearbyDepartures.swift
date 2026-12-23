import CoreLocation
import Observation
import SwiftUI

/// A stop near a point: what the home sheet lists (its id is the engine's or its number).
struct NearbyStop: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var coordinate: CLLocationCoordinate2D
    /// Metres from the point to its nearest edge.
    var distance: Double

    static func == (a: NearbyStop, b: NearbyStop) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var place: AppPlace {
        AppPlace(id: "stop:\(id)", name: name, coordinate: coordinate, kind: .stop, kanteID: id.hasPrefix("st:") ? id : Station.id(uic: id), symbol: "tram.fill")
    }
}

/// Knows where the stops are (Map/ brings the timetable's stops with their edges).
protocol StopDirectory: AnyObject {
    func nearestStops(to c: CLLocationCoordinate2D, count: Int) async -> [NearbyStop]
}

/// The departures of the three stops nearest the map's middle, for the sheet when nothing else is on it
/// (src/app/home.ts): the next vehicle of each line and direction, four a stop, asked again every 30 s while on show.
@Observable
final class NearbyDepartures {
    struct Stop: Identifiable {
        var stop: NearbyStop
        /// nil while its board has not come.
        var services: [BoardDeparture]?
        var failed = false
        /// When a board that could not be renewed was read.
        var asOf: Date?
        var id: String { stop.id }
    }

    enum Phase: Equatable { case idle, loading, shown, noStops, unavailable }

    private(set) var stops: [Stop] = []
    private(set) var phase: Phase = .idle
    /// The point is where the traveller is (else the map's middle).
    private(set) var isHere = true

    @ObservationIgnored private let kante: KanteClient
    @ObservationIgnored private var anchor: CLLocationCoordinate2D?
    @ObservationIgnored private var refreshed: ContinuousClock.Instant? // (not the app's clock, which can jump)
    @ObservationIgnored private var kept: [String: (board: [BoardDeparture], at: Date)] = [:]
    @ObservationIgnored private var version = 0

    /// Moving the map by less than this keeps the stops.
    private static let moved = 65.0, every = Duration.seconds(30)

    init(kante: KanteClient = .shared) { self.kante = kante }

    /// Renews what is shown for the stops near `c`: when it moved, when it is older than 30 s, or when asked to.
    func refresh(near c: CLLocationCoordinate2D, me: CLLocation?, directory: StopDirectory?, force: Bool = false) async {
        guard let directory else { return }
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        isHere = me.map { $0.distance(from: here) < 100 } ?? false
        let hasMoved = anchor.map { here.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) > Self.moved } ?? true
        if !hasMoved, !force, let refreshed, refreshed.duration(to: .now) < Self.every { return }
        version += 1
        let request = version
        anchor = c
        if hasMoved && stops.isEmpty { phase = .loading }
        let near = await directory.nearestStops(to: c, count: 3)
        guard request == version, !Task.isCancelled else { return }
        guard !near.isEmpty else { stops = []; phase = .noStops; refreshed = .now; return }
        stops = near.map { s in
            if var old = stops.first(where: { $0.id == s.id }) { old.stop = s; return old }
            return Stop(stop: s, services: kept[s.id].map { Self.services($0.board) }, asOf: nil)
        }
        phase = .shown
        await withTaskGroup(of: (String, [BoardDeparture]?).self) { group in
            for s in near { group.addTask { [kante] in (s.id, try? await Self.board(s, kante)) } }
            for await (id, board) in group {
                guard request == version, let i = stops.firstIndex(where: { $0.id == id }) else { continue }
                if let board {
                    kept[id] = (board, AppClock.now)
                    stops[i].services = Self.services(board)
                    stops[i].failed = false
                    stops[i].asOf = nil
                } else if let old = kept[id], !Self.services(old.board).isEmpty {
                    stops[i].services = Self.services(old.board)
                    stops[i].asOf = old.at
                } else {
                    stops[i].services = []
                    stops[i].failed = true
                }
            }
        }
        if request == version { refreshed = .now }
        if kept.count > 20 { kept = kept.filter { k, _ in stops.contains { $0.id == k } } }
    }

    private static func board(_ s: NearbyStop, _ kante: KanteClient) async throws -> [BoardDeparture] {
        var r = Kante_V1_DeparturesRequest()
        r.station = s.place.kanteID ?? s.id
        r.limit = 200
        return DepartureBoard.board(try await kante.departures(r))
    }

    /// The next vehicle of each line and direction, the first four.
    static func services(_ board: [BoardDeparture], now: Date = AppClock.now, limit: Int = 4) -> [BoardDeparture] {
        var seen = Set<String>(), out: [BoardDeparture] = []
        for d in board where d.date >= now {
            guard seen.insert("\(d.line.label)|\(d.headsign)|\(d.cancelled)").inserted else { continue }
            out.append(d)
            if out.count == limit { break }
        }
        return out
    }
}

/// "Nearby departures" on the home sheet.
struct NearbyDeparturesView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scene
    let model: NearbyDepartures

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.phase != .idle {
                SheetHeading(model.isHere ? "Nearby departures" : "Departures near map centre")
            }
            switch model.phase {
            case .idle: EmptyView()
            case .loading: NearbySkeleton()
            case .noStops:
                Text("No stops nearby. Move the map or search for a stop.").foregroundStyle(.secondary).padding(.vertical, 12)
            case .unavailable:
                Text("Departures unavailable").foregroundStyle(.secondary).padding(.vertical, 12)
            case .shown:
                TimelineView(.periodic(from: .now, by: 10)) { _ in
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(model.stops) { NearbyStopSection(entry: $0, now: AppClock.now) }
                    }
                }
            }
        }
        .task(id: key) {
            guard scene == .active, app.detent != .peek else { return }
            while !Task.isCancelled {
                await model.refresh(near: middle, me: app.location.location, directory: app.stops)
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    private var middle: CLLocationCoordinate2D { app.map.region?.center ?? app.here }

    /// Asked again when the map has moved, the sheet opens or the app comes back.
    private var key: String {
        String(format: "%.4f %.4f", middle.latitude, middle.longitude) + "\(app.detent == .peek)\(scene == .active)\(app.stops == nil)"
    }
}

private struct NearbyStopSection: View {
    @Environment(AppModel.self) private var app
    let entry: NearbyDepartures.Stop
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { app.open(.departures(entry.stop.place)) } label: {
                HStack(spacing: 6) {
                    Text(verbatim: entry.stop.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(Measurement(value: (entry.stop.distance / 10).rounded() * 10, unit: UnitLength.meters),
                         format: .measurement(width: .abbreviated, usage: .road))
                        .font(.subheadline)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
            }
            .buttonStyle(.row)
            if let services = entry.services {
                ForEach(services) { d in
                    Divider()
                    NearbyDepartureRow(departure: d, now: now, stale: entry.asOf != nil) {
                        app.open(.departures(entry.stop.place))
                    }
                }
                if services.isEmpty {
                    note(entry.failed ? "Departures unavailable" : "No departures in the next hours.")
                } else if let asOf = entry.asOf {
                    note("Departures as of \(SwissTime.clock(asOf))")
                }
            } else {
                NearbySkeleton(rows: 2)
            }
        }
        .padding(.bottom, 10)
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).padding(.vertical, 8)
    }
}

/// Line, where it goes and from which bay, and how soon.
struct NearbyDepartureRow: View {
    let departure: BoardDeparture
    let now: Date
    var stale = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                LineBadge(departure.line, icon: true).frame(minWidth: 62, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: departure.headsign).font(.body.weight(.medium)).lineLimit(1)
                    if let p = departure.platform {
                        Text("\(departure.noun) \(p)")
                            .font(.subheadline)
                            .foregroundStyle(departure.changedPlatform ? AnyShapeStyle(Palette.alert) : AnyShapeStyle(.secondary))
                    }
                }
                Spacer(minLength: 8)
                HStack(spacing: 5) {
                    if departure.api.live, !departure.cancelled, !stale { LiveDot() }
                    time
                }
            }
            .frame(minHeight: 58)
        }
        .buttonStyle(.row)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var time: some View {
        let minutes = Int((departure.date.timeIntervalSince(now) / 60).rounded())
        Group {
            if departure.cancelled {
                Text("Cancelled").foregroundStyle(Palette.alert)
            } else if minutes >= 60 {
                Text(verbatim: SwissTime.clock(departure.date))
            } else if minutes < 1 {
                Text("Now")
            } else {
                Text("\(minutes) min").contentTransition(.numericText(countsDown: true))
            }
        }
        .font(.body.weight(.semibold).monospacedDigit())
        .animation(.default, value: minutes)
    }
}

/// Rows of grey while the boards come.
private struct NearbySkeleton: View {
    var rows = 3

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<rows, id: \.self) { _ in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 8).frame(width: 62, height: 30)
                    VStack(alignment: .leading, spacing: 6) {
                        Capsule().frame(width: 150, height: 12)
                        Capsule().frame(width: 60, height: 10)
                    }
                    Spacer()
                    Capsule().frame(width: 50, height: 12)
                }
                .foregroundStyle(.fill.tertiary)
                .frame(minHeight: 58)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading departures…")
    }
}
