import SwiftUI

/// The sheet over the map and its navigation: there while a place, a list, journeys or a guide is open. Pulled down it is the system's
/// glass over the map; the more there is to read, the calmer its ground: at half height the map only just shines through, at full height
/// not at all.
struct MapSheet: View {
    /// The height of the screen.
    let screen: CGFloat

    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.dynamicTypeSize) private var typeSize
    /// What the system keeps free at the foot of the sheet. For the iPhone's home indicator it should be `app.footInset`, but with the two
    /// ordinary heights it gives nothing, and what floats at the foot would lie under it.
    @State private var given: CGFloat = 0
    /// What was opened first: it stays to be seen while the sheet goes.
    @State private var first: SheetRoute?

    private var background: Color {
        switch app.detent {
        case .peek where !isFollowing: .clear
        case .large where !isBelowCard: Palette.sheet
        default: Palette.sheet.opacity(0.8)
        }
    }

    /// With the trip's card at the top the sheet stops below it; with very large text the card needs the room itself, and the
    /// sheet goes over it. While a journey is followed the lowest height has room for what to do now, and the bar over the map stays in sight.
    private var isFollowing: Bool { if case .tracking? = app.mapPath.last { return true }; return false }
    private var isBelowCard: Bool { (app.showsTrip || isFollowing) && !typeSize.isAccessibilitySize }
    private var lowest: PresentationDetent { isFollowing ? typeSize.isAccessibilitySize ? .half : .height(PresentationDetent.now(app.nowHeight)) : .peek }
    /// As far up as it goes.
    private var top: PresentationDetent { isBelowCard ? belowCard.map { .height($0) } ?? .fraction(0.71) : .large }
    private var belowCard: CGFloat? { PresentationDetent.below(card: app.topCard, screen: screen, free: isFollowing ? 0 : 0.35) }
    private var hasHalf: Bool {
        guard isBelowCard else { return true }
        return PresentationDetent.hasHalf(low: isFollowing ? PresentationDetent.now(app.nowHeight) : 76, top: belowCard ?? .infinity, screen: screen)
    }
    private var heights: Set<PresentationDetent> { hasHalf ? [lowest, .half, top] : [lowest, top] }
    private var resting: PresentationDetent { .resting(at: app.detent, lowest: lowest, top: top, hasHalf: hasHalf, isFollowing: isFollowing) }

    private var missing: CGFloat { max(0, app.footInset - given) }

    /// The list of places, or the wait for a tap on the map, lies under what is opened from it; else what was opened first is the ground
    /// itself, with nothing to go back to.
    private var hasGround: Bool { search.pickingOnMap != nil || search.list != nil }
    private var isPickingForTrip: Bool { if case .trip = search.pickingOnMap { true } else { false } }
    private var pushed: Binding<[SheetRoute]> {
        hasGround ? Binding { app.mapPath } set: { app.paths[.map] = $0 }
            : Binding { Array(app.mapPath.dropFirst()) } set: { if let f = app.mapPath.first { app.paths[.map] = [f] + $0 } }
    }

    var body: some View {
        NavigationStack(path: pushed) {
            ground
                .safeAreaPadding(.bottom, missing)
                .containerBackground(background, for: .navigation)
                .navigationDestination(for: SheetRoute.self) {
                    SheetDestination(route: $0).safeAreaPadding(.bottom, missing).containerBackground(background, for: .navigation)
                }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height + $0.safeAreaInsets.bottom } action: { app.sheetHeight = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { given = $0 }
        .onChange(of: app.mapPath.first, initial: true) { _, now in if let now { first = now } }
        // (the rest of the app knows three heights: peek, half and large. The card and what to do now grow and shrink: any height but the
        // other two is the top one)
        .presentationDetents(heights, selection: Binding { resting } set: {
            // (one that is no longer there is not where a finger has left it: the sheet is on its way from it by itself)
            if $0 != resting, heights.contains($0) { rest($0 == lowest ? .peek : $0 == .half ? .half : .large) }
        })
        .presentationBackgroundInteraction(.enabled(upThrough: isBelowCard ? top : .half))
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
        // (pulled away it would end the trip that waits for the tap; the hint has its Cancel)
        .interactiveDismissDisabled(isPickingForTrip)
    }

    /// The finger has let it go there.
    private func rest(_ detent: PresentationDetent) {
        guard detent != app.detent else { return }
        Haptics.play(.snap)
        app.detent = detent
    }

    @ViewBuilder private var ground: some View {
        if let pick = search.pickingOnMap {
            Color.clear.cardHead { MapPickHint(pick: pick) }.toolbar(.hidden, for: .navigationBar)
        } else if let list = search.list {
            PlaceListView(list: list).opacity(app.detent == .peek ? 0 : 1).toolbar(.hidden, for: .navigationBar)
        } else if let route = app.mapPath.first ?? first {
            SheetDestination(route: route).id(route)
        }
    }
}
