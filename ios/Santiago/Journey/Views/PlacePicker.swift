import CoreLocation
import Observation
import SwiftUI

/// A simple place search for the journey planner's two ends: the engine's search near the traveller. (The Search
/// feature has the full search UI; this is only what editing "from" and "to" needs.)
@Observable
final class JourneyPlaceSearch {
    var query = "" { didSet { if query != oldValue { schedule() } } }
    private(set) var results: [AppPlace] = []
    private(set) var searching = false
    private(set) var failed = false
    var near: CLLocationCoordinate2D
    private var task: Task<Void, Never>?
    private let kante: KanteClient

    init(near: CLLocationCoordinate2D, kante: KanteClient = .shared) {
        self.near = near
        self.kante = kante
    }

    private func schedule() {
        task?.cancel()
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else {
            results = []
            searching = false
            failed = false
            return
        }
        searching = true
        task = Task { [near, kante] in
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { return }
            var r = Kante_V1_SearchRequest()
            r.q = q
            r.near = Kante_V1_Coord(near)
            r.limit = 12
            do {
                let res = try await kante.search(r)
                if Task.isCancelled { return }
                results = res.results.map(Self.place)
                failed = false
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                results = []
                failed = true
            }
            searching = false
        }
    }

    /// The engine's place as the app's.
    static func place(_ p: Kante_V1_Place) -> AppPlace {
        let kind: AppPlace.Kind
        switch p.kind {
        case .station: kind = .stop
        case .address: kind = .address
        case .poi: kind = .poi
        default: kind = .pin
        }
        let symbol: String
        switch kind {
        case .stop: symbol = "tram.fill"
        case .address: symbol = "house.fill"
        case .poi: symbol = "mappin.circle.fill"
        default: symbol = "mappin"
        }
        return AppPlace(id: p.id.isEmpty ? UUID().uuidString : p.id, name: p.name, subtitle: p.hasDetail ? p.detail : nil,
                        coordinate: p.pos.coordinate, kind: kind, kanteID: p.id.isEmpty ? nil : p.id, symbol: symbol,
                        category: p.hasCategory ? p.category : nil)
    }
}

/// Which end of the trip a picker edits.
enum TripEnd: String, Identifiable {
    case from, to
    var id: String { rawValue }
}

/// Edits one end of the trip: a search field and the engine's answers; "My location" for the start.
struct PlacePicker: View {
    let end: TripEnd
    let onPick: (AppPlace?) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var search: JourneyPlaceSearch?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            List {
                if end == .from {
                    Button {
                        onPick(nil)
                        dismiss()
                    } label: {
                        Label("My location", systemImage: "location.fill")
                    }
                }
                if let search {
                    ForEach(search.results) { place in
                        Button {
                            onPick(place)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: place.symbol ?? "mappin")
                                    .foregroundStyle(Palette.accentInk)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(place.name).foregroundStyle(.primary)
                                    if let sub = place.subtitle, !sub.isEmpty {
                                        Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                    if search.failed {
                        Text("The search can't be reached right now.").foregroundStyle(.secondary)
                    } else if !search.searching, search.results.isEmpty, search.query.trimmingCharacters(in: .whitespaces).count >= 2 {
                        Text("Nothing found").foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle(end == .from ? "From" : "To")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .searchable(text: Binding(get: { search?.query ?? "" }, set: { search?.query = $0 }),
                        placement: .navigationBarDrawer(displayMode: .always), prompt: end == .from ? "Start" : "Destination")
        }
        .onAppear {
            if search == nil { search = JourneyPlaceSearch(near: app.here) }
        }
        .presentationDetents([.large])
    }
}
