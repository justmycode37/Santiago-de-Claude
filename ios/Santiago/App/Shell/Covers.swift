import SwiftUI

/// What opens over the whole app: the AR camera, a station in 3D, a piste map, the tour, the search's own pages and the trip's time. The
/// system shows one at a time and drops what is asked for while the last one is still going: so the next comes up once that one has gone.
struct Covers: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(JourneyStore.self) private var journeys
    @Environment(Outdoors.self) private var outdoors
    /// The one that is up, or still going.
    @State private var up: Cover?

    fileprivate enum Cover: CaseIterable { case camera, station, piste, tour, search, time }

    func body(content: Content) -> some View {
        @Bindable var app = app
        @Bindable var outdoors = outdoors
        content
            .sheet(isPresented: Binding { up == .time && app.tripSheet == .time } set: { if !$0 { app.tripSheet = nil } }, onDismiss: gone) {
                JourneyTimeSheet(query: journeys.query, meta: app.kante.knownMeta, journey: journeys.timeline) { Haptics.play(.select); journeys.query = $0; app.planTripAgain() }
            }
            .sheet(item: Bindable(search).page.only(up == .search), onDismiss: gone) { SearchPageScreen(page: $0) }
            .fullScreenCover(isPresented: $app.showAR.only(up == .camera), onDismiss: gone) { ARScreen() }
            .fullScreenCover(item: $app.station3D.only(up == .station), onDismiss: gone) { r in
                Station3DScreen(request: r, settings: app.settings, onDone: { app.station3DDone(r) }, close: { app.station3D = nil })
            }
            .fullScreenCover(item: $outdoors.openMap.only(up == .piste), onDismiss: gone) { PisteMapScreen(area: $0.area, map: $0.map, position: outdoors.ski.position) }
            .fullScreenCover(isPresented: $app.showOnboarding.only(up == .tour), onDismiss: gone) { OnboardingScreen() }
            .onChange(of: wanted, initial: true) { _, _ in next() }
            .task(id: up) { await freeIfNothingCame() }
    }

    private var wanted: Cover? { Cover.allCases.first { app.wants($0, search) } }

    private func next() {
        guard up == nil, let wanted else { return }
        var how = Transaction()
        how.disablesAnimations = wanted == .tour // (its page comes in by itself)
        withTransaction(how) { up = wanted }
    }

    /// (a moment later, once SwiftUI has seen that nothing is up)
    private func gone() {
        up = nil
        Task { next() }
    }

    /// The system may drop one without a word, and none would come up any more.
    private func freeIfNothingCame() async {
        while up != nil {
            guard (try? await Task.sleep(for: .seconds(1.2))) != nil else { return }
            let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
            if up != nil, window?.rootViewController?.presentedViewController == nil { return gone() }
        }
    }
}

private extension Binding {
    /// Only while it is its turn.
    func only(_ isOn: Bool) -> Binding<Bool> where Value == Bool {
        Binding<Bool> { isOn && wrappedValue } set: { if isOn { wrappedValue = $0 } }
    }
    func only<Item>(_ isOn: Bool) -> Binding<Item?> where Value == Item? {
        Binding<Item?> { isOn ? wrappedValue : nil } set: { if isOn { wrappedValue = $0 } }
    }
}

extension AppModel {
    fileprivate func wants(_ cover: Covers.Cover, _ search: SearchStore) -> Bool {
        switch cover {
        case .camera: showAR
        case .station: station3D != nil
        case .piste: pisteMap != nil
        case .tour: showOnboarding
        case .search: search.page != nil
        case .time: tripSheet != nil
        }
    }

    /// One of them lies over the whole app, or is asked for.
    func hasCover(_ search: SearchStore) -> Bool { Covers.Cover.allCases.contains { wants($0, search) } }
    /// So does it, or a page or Settings do.
    func isCovered(_ search: SearchStore) -> Bool { showSettings || hasPage || hasCover(search) || fareDialog != nil }
}
