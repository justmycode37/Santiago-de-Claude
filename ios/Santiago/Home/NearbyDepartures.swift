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
    @ObservationIgnored private var hydrated = false
    @ObservationIgnored private var cachedSnapshot: NearbySnapshot?
    @ObservationIgnored private var rawResponses: [String: Kante_V1_DeparturesResponse] = [:]

    /// Moving the map by less than this keeps the stops.
    private static let moved = 65.0, every = Duration.seconds(30)
    /// Stored nearby snapshot is valid for immediate display within this radius and age.
    private static let cacheRadiusM = 150.0, cacheMaxAgeS = 3600.0

    init(kante: KanteClient = .shared) { self.kante = kante }

    /// Hydrates stored stops & departures immediately (marked with `asOf: savedAt`, never as live) so the first frame
    /// shows usable boards while live data is fetched in parallel.
    private func hydrateIfNeeded(near c: CLLocationCoordinate2D) {
        guard !hydrated, !PerfFlags.useOld else { return }
        hydrated = true
        guard !AppClock.shared.isSimulated, let snap = NearbySnapshot.load() else { return }
        cachedSnapshot = snap
        let dist = OutsideModel.distanceM(c, CLLocationCoordinate2D(latitude: snap.lat, longitude: snap.lon))
        guard dist <= Self.cacheRadiusM else { return }
        let now = AppClock.now
        let age = now.timeIntervalSince(snap.savedAt)
        guard age >= -60, age <= Self.cacheMaxAgeS else { return }
        var restored: [Stop] = []
        var totalServices = 0
        for item in snap.stops {
            let ns = NearbyStop(id: item.id, name: item.name, coordinate: .init(latitude: item.lat, longitude: item.lon), distance: item.distance)
            guard let response = try? Kante_V1_DeparturesResponse(serializedBytes: item.response) else { continue }
            let board = DepartureBoard.board(response)
            kept[ns.id] = (board, snap.savedAt)
            let services = DepartureBoard.services(board, now: now)
            totalServices += services.count
            // Only show cached stops that still have upcoming departures, explicitly marked as stored (`asOf`).
            restored.append(Stop(stop: ns, services: services.isEmpty ? nil : services, failed: false, asOf: services.isEmpty ? nil : snap.savedAt))
        }
        if totalServices > 0 {
            stops = restored
            phase = .shown
            #if DEBUG
            PerfMeter.departuresShown(stops: restored.count, services: totalServices, stale: true)
            #endif
        }
    }

    /// Renews what is shown for the stops near `c`: when it moved, when it is older than 30 s, or when asked to.
    func refresh(near c: CLLocationCoordinate2D, me: CLLocation?, directory: StopDirectory?, force: Bool = false) async {
        guard let directory else { return }
        hydrateIfNeeded(near: c)
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        isHere = me.map { $0.distance(from: here) < 100 } ?? false
        let hasMoved = anchor.map { here.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) > Self.moved } ?? true
        if !hasMoved, !force, let refreshed, refreshed.duration(to: .now) < Self.every { return }
        version += 1
        let request = version
        anchor = c
        if hasMoved && stops.isEmpty { phase = .loading }

        // Speculatively start fetching departures for cached nearby stops in parallel with StopStore.load()!
        var speculative: [String: Task<(board: [BoardDeparture], raw: Kante_V1_DeparturesResponse)?, Never>] = [:]
        if !PerfFlags.useOld, let snap = cachedSnapshot,
           OutsideModel.distanceM(c, CLLocationCoordinate2D(latitude: snap.lat, longitude: snap.lon)) <= Self.moved {
            for item in snap.stops {
                let ns = NearbyStop(id: item.id, name: item.name, coordinate: .init(latitude: item.lat, longitude: item.lon), distance: item.distance)
                speculative[ns.id] = Task { [kante] in try? await Self.fetchBoard(ns, kante) }
            }
        }

        let near = await directory.nearestStops(to: c, count: 3)
        guard request == version, !Task.isCancelled else {
            for t in speculative.values { t.cancel() }
            return
        }
        let nearIDs = Set(near.map(\.id))
        for (id, t) in speculative where !nearIDs.contains(id) { t.cancel() }

        guard !near.isEmpty else { stops = []; phase = .noStops; refreshed = .now; return }
        stops = near.map { s in
            if var old = stops.first(where: { $0.id == s.id }) { old.stop = s; return old }
            if let k = kept[s.id] {
                let svc = DepartureBoard.services(k.board, now: AppClock.now)
                return Stop(stop: s, services: svc.isEmpty ? nil : svc, asOf: svc.isEmpty ? nil : k.at)
            }
            return Stop(stop: s, services: nil, asOf: nil)
        }
        phase = .shown
        await withTaskGroup(of: (String, (board: [BoardDeparture], raw: Kante_V1_DeparturesResponse)?).self) { group in
            for s in near {
                if let existing = speculative[s.id] {
                    group.addTask { (s.id, await existing.value) }
                } else {
                    group.addTask { [kante] in (s.id, try? await Self.fetchBoard(s, kante)) }
                }
            }
            for await (id, fetched) in group {
                guard request == version, let i = stops.firstIndex(where: { $0.id == id }) else { continue }
                if let fetched {
                    kept[id] = (fetched.board, AppClock.now)
                    rawResponses[id] = fetched.raw
                    stops[i].services = DepartureBoard.services(fetched.board, now: AppClock.now)
                    stops[i].failed = false
                    stops[i].asOf = nil
                    #if DEBUG
                    let count = stops.compactMap(\.services).reduce(0) { $0 + $1.count }
                    if count > 0 { PerfMeter.departuresShown(stops: stops.count, services: count, stale: false) }
                    #endif
                } else if let old = kept[id], !DepartureBoard.services(old.board, now: AppClock.now).isEmpty {
                    stops[i].services = DepartureBoard.services(old.board, now: AppClock.now)
                    stops[i].asOf = old.at
                } else {
                    stops[i].services = []
                    stops[i].failed = true
                }
            }
        }
        if request == version {
            refreshed = .now
            if !PerfFlags.useOld, !AppClock.shared.isSimulated {
                saveSnapshot(near: c)
            }
        }
        if kept.count > 20 {
            let live = Set(stops.map(\.id))
            kept = kept.filter { live.contains($0.key) }
            rawResponses = rawResponses.filter { live.contains($0.key) }
        }
    }

    private func saveSnapshot(near c: CLLocationCoordinate2D) {
        let items: [NearbySnapshot.Item] = stops.compactMap { entry in
            guard var raw = rawResponses[entry.id] else { return nil }
            // Keep up to 48 departures (plenty for 1h of 4 distinct services) to keep the cache tiny (~4 KB).
            if raw.departures.count > 48 { raw.departures = Array(raw.departures.prefix(48)) }
            guard let bytes = try? raw.serializedData() else { return nil }
            return NearbySnapshot.Item(id: entry.stop.id, name: entry.stop.name, lat: entry.stop.coordinate.latitude, lon: entry.stop.coordinate.longitude, distance: entry.stop.distance, response: bytes)
        }
        guard !items.isEmpty else { return }
        let snap = NearbySnapshot(lat: c.latitude, lon: c.longitude, savedAt: AppClock.now, stops: items)
        cachedSnapshot = snap
        Task.detached(priority: .background) { snap.save() }
    }

    private static func fetchBoard(_ s: NearbyStop, _ kante: KanteClient) async throws -> (board: [BoardDeparture], raw: Kante_V1_DeparturesResponse) {
        var r = Kante_V1_DeparturesRequest()
        r.station = s.place.kanteID ?? s.id
        r.limit = 200
        let raw = try await kante.departures(r)
        return (DepartureBoard.board(raw), raw)
    }
}

private nonisolated struct NearbySnapshot: Codable, Sendable {
    struct Item: Codable, Sendable {
        var id: String
        var name: String
        var lat: Double
        var lon: Double
        var distance: Double
        var response: Data
    }
    var lat: Double
    var lon: Double
    var savedAt: Date
    var stops: [Item]

    private static var url: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("nearby-departures.json")
    }

    static func load() -> NearbySnapshot? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(NearbySnapshot.self, from: data)
    }

    func save() {
        guard let url = Self.url, let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// A heading of the home sheet and the search: large, bold and tight, with something to do at its end.
struct LargeHeading<Trailing: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: LocalizedStringKey, @ViewBuilder trailing: @escaping () -> Trailing) { (self.title, self.trailing) = (title, trailing) }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title2.bold()).tracking(-0.4).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing().font(.body).foregroundStyle(Palette.accentInk)
        }
        .padding(.top, 16)
        .padding(.bottom, 4)
    }
}

extension LargeHeading where Trailing == EmptyView {
    init(_ title: LocalizedStringKey) { self.init(title) { EmptyView() } }
}

/// "Nearby departures" on the home sheet.
struct NearbyDeparturesView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scene
    let model: NearbyDepartures

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.phase != .idle {
                LargeHeading(model.isHere ? "Nearby departures" : "Departures near map centre")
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

    private struct RefreshKey: Equatable {
        var lat: Int, lon: Int, peek: Bool, active: Bool, hasStops: Bool
    }

    /// Asked again when the map has moved, the sheet opens or the app comes back.
    private var key: RefreshKey {
        RefreshKey(lat: Int((middle.latitude * 1e4).rounded()), lon: Int((middle.longitude * 1e4).rounded()),
                   peek: app.detent == .peek, active: scene == .active, hasStops: app.stops != nil)
    }
}

private struct NearbyStopSection: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    let entry: NearbyDepartures.Stop
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: openBoard) {
                HStack(spacing: 6) {
                    Text(verbatim: entry.stop.name).font(.body.weight(.semibold)).multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Text(Measurement(value: (entry.stop.distance / 10).rounded() * 10, unit: UnitLength.meters),
                         format: .measurement(width: .abbreviated, usage: .road))
                        .font(.subheadline)
                    Image(systemName: "chevron.right").font(.footnote.weight(.medium))
                }
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
            }
            .buttonStyle(.row)
            if let services = entry.services {
                ForEach(services) { d in
                    ThinLine()
                    NearbyDepartureRow(departure: d, now: now, stale: entry.asOf != nil) {
                        if d.cancelled || d.api.tripID.isEmpty { openBoard() } else { search.openVehicle("\(d.api.tripID)|\(d.api.serviceDate)") }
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
        .padding(.bottom, 14)
    }

    private func openBoard() { app.open(.departures(entry.stop.place)) }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 8)
    }
}

/// Between departures: hair-thin.
struct ThinLine: View {
    var body: some View { Rectangle().fill(.separator).frame(height: 0.5).accessibilityHidden(true) }
}

/// A line's badge large, as the home sheet leads its rows with: the vehicle's outline and the number, in the line's colour.
struct LargeLineBadge: View, Equatable {
    let line: ShownLine

    var body: some View {
        let color = LineColors.color(for: line), shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 5) {
            Image(systemName: line.mode.symbol.replacingOccurrences(of: ".fill", with: "")).font(.footnote.weight(.semibold))
            Text(verbatim: line.label.isEmpty ? "?" : line.label).font(.title3.bold()).fixedSize()
        }
        .lineLimit(1)
        .foregroundStyle(color.badgeForeground)
        .padding(.horizontal, 9)
        .frame(minWidth: 76, minHeight: 38)
        .background(color.badgeBackground, in: shape)
        .overlay { if let edge = color.outline { shape.strokeBorder(edge, lineWidth: 1) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(line.mode.word) \(line.label)"))
    }
}

/// Line, where it goes and from which bay, and how soon.
struct NearbyDepartureRow: View {
    let departure: BoardDeparture
    let now: Date
    var stale = false
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // (very large text: the minutes stand beside the badge, where it goes below them)
        let isLarge = typeSize.isAccessibilitySize
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 14) {
                    LargeLineBadge(line: departure.line)
                    if !isLarge { direction }
                    Spacer(minLength: 4)
                    HStack(spacing: 7) {
                        if departure.api.live, !departure.cancelled, !stale {
                            Circle().fill(Palette.live).frame(width: 7, height: 7).accessibilityLabel("Live")
                        }
                        time
                    }
                }
                if isLarge { direction }
            }
            .padding(.vertical, 10)
            .frame(minHeight: 64)
        }
        .buttonStyle(.row)
        .accessibilityElement(children: .combine)
    }

    private var direction: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: departure.towards).font(.body.weight(.semibold)).lineLimit(typeSize.isAccessibilitySize ? 4 : 2).multilineTextAlignment(.leading)
            if let p = departure.platform {
                if let planned = departure.plannedPlatform {
                    Text(verbatim: "\(departure.noun) \(planned) → \(p)").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.alert)
                        .accessibilityLabel(Text(verbatim: "\(departure.noun) \(p), \(String(localized: "not \(planned)"))"))
                } else {
                    Text(verbatim: "\(departure.noun) \(p)").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var time: some View {
        let minutes = Int((departure.date.timeIntervalSince(now) / 60).rounded())
        Group {
            if departure.cancelled {
                Text("Cancelled").font(.body.weight(.semibold)).foregroundStyle(Palette.alert)
            } else if minutes >= 60 {
                Text(verbatim: SwissTime.clock(departure.date))
            } else if minutes < 1 {
                Text("Now")
            } else {
                Text("\(minutes) min").contentTransition(.numericText(countsDown: true))
            }
        }
        .font(.title3.bold().monospacedDigit())
        .lineLimit(1)
        .fixedSize()
        .animation(.snappy, value: minutes)
    }
}

/// Rows of grey while the boards come.
private struct NearbySkeleton: View {
    var rows = 3

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<rows, id: \.self) { _ in
                HStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 10).frame(width: 76, height: 38)
                    VStack(alignment: .leading, spacing: 6) {
                        Capsule().frame(width: 150, height: 12)
                        Capsule().frame(width: 60, height: 10)
                    }
                    Spacer()
                    Capsule().frame(width: 50, height: 14)
                }
                .foregroundStyle(.fill.tertiary)
                .frame(minHeight: 64)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading departures…")
    }
}
