import SwiftUI

/// The sheet over the map, and what opens over everything (Settings, the AR camera, a station in 3D, the tour, the trip's own small
/// sheets). A screen can present one thing at a time and drops what is asked for while the last one is still going: so whatever is on top
/// presents the next, and nothing comes up before the one before it has gone.
struct MapSheetHost: ViewModifier {
    /// Something is in the sheet.
    let isWanted: Bool
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(Outdoors.self) private var outdoors
    /// It is on the screen, also while it goes.
    @State private var isThere = false
    /// Who has a cover up.
    @State private var host: CoverHost?
    /// The height of the screen.
    @State private var screen: CGFloat = 0

    private var isShown: Bool { isWanted && host != .page }
    private var wantsCover: Bool {
        app.showSettings || app.showAR || app.station3D != nil || app.showOnboarding || app.wantsOnboarding || app.tripSheet != nil || app.showMapLayers
            || search.page != nil || outdoors.openMap != nil
    }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom } action: { screen = $0 }
            .sheet(isPresented: Binding { isShown } set: { if !$0, isShown { app.sheetPulledDown(search) } }, onDismiss: {
                isThere = false
                app.detent = .half
                if host == .sheet { host = nil }
                settle()
            }) {
                MapSheet(screen: screen)
                    .journeyNotices()
                    .searchNotices()
                    .modifier(Covers(isOn: host == .sheet, gone: gone))
            }
            .modifier(Covers(isOn: host == .page, gone: gone))
            .onChange(of: isShown, initial: true) { _, shown in if shown { isThere = true } }
            .onChange(of: wantsCover, initial: true) { _, _ in settle() }
    }

    private func settle() {
        guard wantsCover, host == nil else { return }
        if isShown { host = .sheet } else if !isThere { host = .page }
    }

    /// A cover has gone: another may be asked for already.
    private func gone() {
        host = nil
        settle()
    }
}

enum CoverHost { case page, sheet }

private struct Covers: ViewModifier {
    let isOn: Bool
    let gone: () -> Void
    @Environment(AppModel.self) private var app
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
            .sheet(isPresented: $app.showMapLayers.only(isOn), onDismiss: gone) { MapLayersSheet() }
            .sheet(item: Bindable(search).page.only(isOn), onDismiss: gone) { SearchPageScreen(page: $0) }
            .fullScreenCover(isPresented: $app.showAR.only(isOn), onDismiss: gone) { ARScreen() }
            .fullScreenCover(item: $app.station3D.only(isOn), onDismiss: gone) { r in
                Station3DScreen(request: r, settings: app.settings, onDone: { app.station3DDone(r) }, close: { app.station3D = nil })
            }
            .fullScreenCover(item: $outdoors.openMap.only(isOn), onDismiss: gone) { PisteMapScreen(area: $0.area, map: $0.map, position: outdoors.ski.position) }
            .fullScreenCover(isPresented: $app.showOnboarding.only(isOn), onDismiss: gone) { OnboardingScreen() }
            .onChange(of: isOn && app.wantsOnboarding, initial: true) { _, wants in
                guard wants else { return }
                if app.showSettings { app.showSettings = false } else { startTour() }
            }
    }

    private func startTour() {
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
    /// The sheet was pulled away: what was in it is closed, and the strip and the tabs are there again. (A trip under way goes on, in the strip.)
    func sheetPulledDown(_ search: SearchStore) {
        guard page == .map else { return }
        if search.pickingOnMap != nil { search.leavePicking() }
        // (under way it goes on in the strip, and the map is what was wanted)
        if case .tracking = mapPath.last { paths[.map] = [] } else if mapPath.contains(where: \.isTrip) { closeTrip() } else { paths[.map] = [] }
        search.closeList()
    }
}
