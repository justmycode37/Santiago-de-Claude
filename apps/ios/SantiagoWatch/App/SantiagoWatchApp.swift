import SwiftUI
import WidgetKit

/// Santiago on the wrist (docs/watch.md): the trip, the next departures, the ways to the saved places. It asks the engine itself and works without the
/// iPhone near.
@main
struct SantiagoWatchApp: App {
    @State private var model: WatchModel
    @Environment(\.scenePhase) private var phase

    init() {
        let model = WatchModel()
        _model = State(initialValue: model)
        OutsideActions.open = { model.open($0) }
    }

    var body: some Scene {
        WindowGroup {
            WatchRoot()
                .environment(model)
                .environment(\.layoutDirection, model.state.isRightToLeft ? .rightToLeft : .leftToRight)
                .tint(Palette.accent)
                .onOpenURL { model.open($0) }
                .onContinueUserActivity(NSUserActivityTypeLiveActivity) { _ in
                    model.open(.journey(OutsideJourney.followed))
                }
            #if DEBUG
                .task { WatchScene.run(model) }
                .overlay { FaceSceneHost() }
            #endif
        }
        .onChange(of: phase, initial: true) { _, now in
            model.isInFront = now == .active
            model.trip.sight = now == .active ? .front : now == .inactive ? .dimmed : .away
        }
        .backgroundTask(.appRefresh(TripStore.refreshID)) { await model.refresh() }
        .backgroundTask(.watchConnectivity) { await model.phone.settle() }
    }
}

/// Home, and what is opened from it.
struct WatchRoot: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.path) {
            HomeScreen()
                .navigationDestination(for: WatchPage.self) { page in
                    switch page {
                    case .trip: TripScreen()
                    case .board(let stop): BoardScreen(stop: stop)
                    case .ways(let place): WaysScreen(place: place)
                    case .way(let journey): WayScreen(journey: journey)
                    case .search: SearchScreen()
                    }
                }
        }
    }
}
