import SwiftUI

/// The sheet over the map, and what opens over everything (Settings, the AR camera, a station in 3D, the tour, the trip's own small
/// sheets). A screen can present one thing at a time and drops what is asked for while the last one is still going: so whatever is on top
/// presents the next, and nothing comes up before the one before it has gone.
struct MapSheetHost: ViewModifier {
    /// Something is in the sheet.
    let isWanted: Bool
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @State private var turn = CoverTurn()

    private var isShown: Bool { isWanted && turn.host != .page }
    private var wantsCover: Bool { app.hasCover(search) }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom
            } action: { app.screenHeight = $0 }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width + $0.safeAreaInsets.leading + $0.safeAreaInsets.trailing
            } action: { app.screenWidth = $0 }
            .sheet(
                isPresented: Binding { isShown } set: { if !$0, isShown { app.sheetPulledDown(search) } },
                onDismiss: {
                    app.detent = .half
                    turn.sheetGone()
                    settleSoon()
                }
            ) {
                MapSheet(screen: app.screenHeight)
                    .notices()
                    .modifier(MovedPinQuestion(isInSheet: true))
                    .modifier(Covers(isOn: turn.host == .sheet, isOnPage: false, gone: gone))
            }
            .modifier(Covers(isOn: turn.host == .page, gone: gone))
            .onChange(of: isShown, initial: true) { _, shown in if shown { turn.isSheetThere = true } }
            .onChange(of: wantsCover, initial: true) { _, _ in settle() }
            .task(id: Watch(host: turn.host, wanted: wantsCover)) { await freeIfNothingCame() }
    }

    private func settle() {
        turn.next(wanted: wantsCover, isSheetUp: isShown)
    }

    /// A cover has gone: another may be asked for already.
    private func gone() {
        turn.gone()
        settleSoon()
    }

    /// (a moment later, once SwiftUI has seen that nobody has the place: `CoverTurn.gone`)
    private func settleSoon() {
        Task { settle() }
    }

    private struct Watch: Equatable { var host: CoverTurn.Host?, wanted: Bool }

    /// Whoever has the place and shows nothing gives it back: the system may drop a cover without a word, and none would come up any more.
    private func freeIfNothingCame() async {
        while turn.host != nil {
            guard (try? await Task.sleep(for: .seconds(1.2))) != nil else { return }
            guard turn.host != nil, !isCoverUp else { continue }
            turn.gone()
            settleSoon()
            return
        }
    }

    private var isCoverUp: Bool {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        let first = window?.rootViewController?.presentedViewController
        return (turn.host == .sheet ? first?.presentedViewController : first) != nil
    }
}

private struct Covers: ViewModifier {
    let isOn: Bool
    /// The page presents it, not the sheet over the map.
    var isOnPage = true
    let gone: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(Addons.self) private var addons
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(SearchStore.self) private var search
    @Environment(Outdoors.self) private var outdoors

    func body(content: Content) -> some View {
        @Bindable var app = app
        @Bindable var outdoors = outdoors
        content
            .modifier(TripSheets(isOn: isOn, gone: gone))
            .sheet(isPresented: $app.showSettings.only(isOn), onDismiss: {
                if app.wantsOnboarding { startTour() }
                gone()
            }) { SettingsScreen() }
            .sheet(isPresented: $app.showMapLayers.only(isOn), onDismiss: {
                outdoors.openNextMap()
                gone()
            }) { MapLayersSheet { MapLayersSheet.height(app: app, addons: addons, outdoors: outdoors, size: typeSize) }
            }
            .sheet(item: Bindable(search).page.only(isOn), onDismiss: gone) { SearchPageScreen(page: $0) }
            .fullScreenCover(isPresented: $app.showAR.only(isOn), onDismiss: gone) { ARScreen() }
            .fullScreenCover(item: $app.station3D.only(isOn), onDismiss: gone) { r in
                Station3DScreen(
                    request: r,
                    settings: app.settings,
                    onDone: { app.station3DDone(r) },
                    close: { app.station3D = nil }
                )
            }
            .fullScreenCover(item: $outdoors.openMap.only(isOn), onDismiss: gone) { PisteMapScreen(
                area: $0.area,
                map: $0.map,
                position: outdoors.ski.position
            ) }
            .fullScreenCover(isPresented: $app.showOnboarding.only(isOn), onDismiss: {
                app.tourHasGone()
                gone()
            }) { TourScreen() }
            .onChange(of: isOn && app.wantsOnboarding, initial: true) { _, wants in
                guard wants else { return }
                if app.showSettings { app.showSettings = false } else { startTour() }
            }
    }

    /// (is a sheet still over the map, that goes first, and with it this place: the page's has the next turn)
    private func startTour() {
        app.makeRoomForTour()
        guard isOnPage else { return }
        app.wantsOnboarding = false
        app.showOnboarding = true
    }
}

extension Binding {
    /// Only for one of two places that show the same: nothing for the other.
    func only(_ isOn: Bool) -> Binding<Bool> where Value == Bool {
        Binding<Bool> { isOn && wrappedValue } set: { if isOn { wrappedValue = $0 } }
    }
    func only<Item>(_ isOn: Bool) -> Binding<Item?> where Value == Item? {
        Binding<Item?> { isOn ? wrappedValue : nil } set: { if isOn { wrappedValue = $0 } }
    }
}

extension AppModel {
    /// Something lies over the whole app, or is asked for: each thing that `Covers` presents.
    func hasCover(_ search: SearchStore) -> Bool {
        showSettings || showAR || station3D != nil || showOnboarding || wantsOnboarding || tripSheet != nil ||
            showMapLayers || pisteMap != nil || search.page != nil
    }

    /// The page itself is on show: nothing opened from it, no search and no cover over it. Only then it asks for anything, and only then your
    /// position is sent for it (Settings › Privacy). (Under the side menu one still sees it.)
    func isOnShow(_ page: AppPage, _ search: SearchStore) -> Bool {
        isLookedAt(page, nil, search)
    }

    /// The sheet was pulled away: what was in it is closed, and the strip and the tabs are there again. (A trip under way goes on, in the strip.)
    func sheetPulledDown(_ search: SearchStore) {
        guard page == .map else { return }
        if search.pickingOnMap != nil { search.leavePicking() }
        // (under way it goes on in the strip, and the map is what was wanted: also from a vehicle's card over the guide)
        let isGuiding = mapPath.contains { if case .tracking = $0 { true } else { false } }
        if !isGuiding, mapPath.contains(where: \.isTrip) { closeTrip() } else { paths[.map] = [] }
        search.closeList()
    }
}
