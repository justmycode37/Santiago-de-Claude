import SwiftUI

/// Santiago on the wrist (docs/watch.md): the trip, the next departures, the ways to the saved places. It asks the engine itself and works without the
/// iPhone near.
@main
struct SantiagoWatchApp: App {
    #if DEBUG
        @State private var model = WatchScene.model()
    #else
        @State private var model = WatchModel()
    #endif
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            WatchRoot()
                .environment(model)
                .environment(\.layoutDirection, model.state.isRightToLeft ? .rightToLeft : .leftToRight)
                .tint(Palette.accent)
                .onOpenURL { model.open($0) }
            #if DEBUG
                .task { WatchScene.run(model) }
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
    @State private var left = Date.now

    var body: some View {
        @Bindable var model = model
        // (whoever is on the way sees that first)
        NavigationStack(path: $model.path) {
            HomeScreen().sceneLooks()
                .navigationDestination(for: WatchPage.self) { page in
                    Group {
                        switch page {
                        case .trip: TripScreen()
                        case .board(let stop): BoardScreen(stop: stop)
                        case .ways(let place): WaysScreen(place: place)
                        case .way(let journey): WayScreen(journey: journey)
                        case .search: SearchScreen()
                        }
                    }
                    .sceneLooks()
                }
        }
        .onChange(of: model.needsPosition, initial: true) { _, needs in model.position.want(needs) }
        .onChange(of: model.isUnderWay, initial: true) { _, isUnderWay in if isUnderWay, model.path.isEmpty { model.path = [.trip] } }
        // (back after a while, the page opened then is no longer what they look for)
        .onChange(of: model.isInFront) { _, isInFront in
            if !isInFront { left = .now } else if model.isUnderWay, left.timeIntervalSinceNow < -120 { model.path = [.trip] }
        }
    }
}
