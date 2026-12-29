import SwiftUI
import WidgetKit

/// Santiago on the wrist (docs/watch.md): the trip, the next departures, the ways to the saved places. It asks the engine itself and works without the
/// iPhone near.
@main
struct SantiagoWatchApp: App {
    @State private var model: WatchModel
    @Environment(\.scenePhase) private var phase

    init() {
        #if DEBUG
            let model = WatchScene.model()
        #else
            let model = WatchModel()
        #endif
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
                        case .way(let journey, let place): WayScreen(journey: journey, place: place)
                        case .search: SearchScreen()
                        }
                    }
                    .sceneLooks()
                }
        }
        .task(id: model.needsPosition) {
            let needs = model.needsPosition
            model.position.want(needs)
            // (a page looked at for long: it looks again once what is known is old, and is content at once where it is not)
            while needs, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if !Task.isCancelled { model.position.want(true) }
            }
        }
        .onChange(of: model.isUnderWay, initial: true) { _, isUnderWay in
            if isUnderWay, model.path.isEmpty, !model.isLinked { model.path = [.trip] }
        }
        // (back after a while, the page opened then is no longer what they look for)
        .onChange(of: model.isInFront) { _, isInFront in
            // (watchOS may say what was tapped before the app is in front, or after it)
            if !isInFront { (left, model.isLinked) = (.now, false) }
            else if model.isUnderWay, !model.isLinked, left.timeIntervalSinceNow < -120 { model.path = [.trip] }
        }
    }
}
