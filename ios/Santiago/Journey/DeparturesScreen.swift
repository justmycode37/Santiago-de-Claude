import Observation
import SwiftUI

/// A stop's departures, asked of the engine every 30 seconds while the screen is open.
@Observable
final class DeparturesModel {
    enum Phase: Equatable { case loading, loaded, failed(String), noStation }

    private(set) var board: [BoardDeparture] = []
    private(set) var stationName: String?
    private(set) var realtime = false
    private(set) var updated: Date?
    private(set) var phase: Phase = .loading
    private var stationID: String?
    private let kante: KanteClient
    private let boards: DepartureBoardLoader
    /// The boards of the last minute, for a stop opened again.
    private static let shared = DepartureBoardLoader { try await KanteClient.shared.departures($0) }

    init(kante: KanteClient = .shared) {
        self.kante = kante
        boards = kante === KanteClient.shared ? Self.shared : DepartureBoardLoader { try await kante.departures($0) }
    }

    /// The engine's id of the stop: the place's own, else the nearest station of that name.
    private func resolve(_ stop: AppPlace) async throws -> String? {
        if let id = stop.kanteID, id.hasPrefix("st:") { return id }
        if let id = Station.id(uic: stop.id) { return id }
        var r = Kante_V1_SearchRequest()
        r.q = stop.name
        r.near = Kante_V1_Coord(stop.coordinate)
        r.limit = 5
        let res = try await kante.search(r)
        return res.results.first { $0.kind == .station }?.id
    }

    func load(_ stop: AppPlace) async {
        do {
            if stationID == nil { stationID = try await resolve(stop) }
            guard let stationID else { phase = .noStation; return }
            if board.isEmpty, let recent = await boards.recent(stationID) { board = recent; phase = .loaded }
            let fresh = try await boards.load(stationID)
            let info = await boards.info(stationID)
            if Task.isCancelled { return }
            guard let info else { phase = .noStation; return }
            board = fresh
            stationName = info.name
            realtime = info.realtime
            updated = Date()
            phase = .loaded
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            // an old board stays where there is one
            if board.isEmpty { phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) }
        }
    }

    /// Loads now and every 30 seconds until the task is cancelled.
    func run(_ stop: AppPlace) async {
        while !Task.isCancelled {
            await load(stop)
            try? await Task.sleep(for: .seconds(30))
        }
    }
}

/// The departure board of a stop: line, destination, platform, time and delay (src/engine-departures.ts).
struct DeparturesScreen: View {
    let stop: AppPlace

    @Environment(AppModel.self) private var app
    @State private var model = DeparturesModel()
    /// Only this platform's departures (its edge was tapped on the map, or its chip here).
    @State private var platform: String?

    init(stop: AppPlace) {
        self.stop = stop
        _platform = State(initialValue: stop.info?["platform"])
    }

    private var shown: [BoardDeparture] {
        guard let platform else { return model.board }
        return model.board.filter { $0.platform == platform }
    }

    var body: some View {
        List {
            let platforms = DepartureBoard.platforms(model.board)
            if platforms.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button("All") { platform = nil }.buttonStyle(ChipStyle(on: platform == nil))
                        ForEach(platforms, id: \.self) { p in
                            Button(p) { platform = platform == p ? nil : p }.buttonStyle(ChipStyle(on: platform == p))
                        }
                    }
                }
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }
            switch model.phase {
            case .loading:
                HStack(spacing: 10) { ProgressView(); Text("Loading departures…").foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity).padding(.vertical, 24).listRowSeparator(.hidden)
            case .failed(let reason):
                emptyNote(reason)
            case .noStation:
                emptyNote("The engine doesn't know a stop of that name.")
            case .loaded:
                if shown.isEmpty {
                    emptyNote(platform == nil ? "No departures in the next hours." : "No departures from this platform soon.")
                } else {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        ForEach(shown) { d in DepartureRow(departure: d, now: context.date) }
                    }
                }
                if let updated = model.updated {
                    let live = model.realtime ? "" : " · timetable only, no live data"
                    Text("Updated " + SwissTime.clock(updated.kanteSeconds) + live)
                        .font(.caption).foregroundStyle(.secondary).listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(model.stationName ?? stop.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                StationPlaceButton(stationID: stop.kanteID ?? stop.id, name: stop.name, platform: platform ?? "", coordinate: stop.coordinate, style: .automatic)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    app.to = stop
                    app.open(.journeys)
                } label: {
                    Label("Directions", systemImage: "arrow.triangle.turn.up.right.circle.fill")
                }
            }
        }
        .refreshable { await model.load(stop) }
        .task(id: stop.id) { await model.run(stop) }
    }

    private func emptyNote(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 24).listRowSeparator(.hidden)
    }
}

private struct DepartureRow: View {
    let departure: BoardDeparture
    let now: Date

    var body: some View {
        HStack(spacing: 12) {
            LineBadge(departure.line)
                .frame(minWidth: 54, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(departure.headsign).font(.body.weight(.medium)).lineLimit(1)
                HStack(spacing: 6) {
                    if departure.cancelled {
                        Text("Cancelled").foregroundStyle(Palette.alert).fontWeight(.semibold)
                    } else if let p = departure.platform {
                        Text("\(departure.noun) \(p)").foregroundStyle(departure.changedPlatform ? Palette.alert : .secondary)
                        if let was = departure.plannedPlatform {
                            Text("was \(was)").foregroundStyle(Palette.alert)
                        }
                    }
                    if let h = departure.headwayMin { Text("every \(h) min").foregroundStyle(.secondary) }
                }
                .font(.caption)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                StopTimeView(expected: departure.api.dep, aimed: departure.api.hasAimedDep ? departure.api.aimedDep : nil, late: departure.lateMinutes)
                Text(DepartureBoard.countdown(departure.date, now: now)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .opacity(departure.cancelled ? 0.55 : 1)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
