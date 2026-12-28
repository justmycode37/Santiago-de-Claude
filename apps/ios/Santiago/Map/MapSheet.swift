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
    private var low: CGFloat {
        isFollowing ? PresentationDetent.now(app.nowHeight, below: isAtHalf ? screen : nil) : SmallCardPlace
            .height(typeSize)
    }
    /// Under way they read the journey at half height: that stays, however much there is to do now, and even on a small iPhone.
    private var isAtHalf: Bool { isFollowing && app.detent == .half && screen > 0 }
    private var lowest: PresentationDetent { isFollowing && typeSize.isAccessibilitySize ? .half : .height(low) }
    /// As far up as it goes.
    private var top: PresentationDetent { isBelowCard ? belowCard.map { .height($0) } ?? .fraction(0.71) : .large }
    private var belowCard: CGFloat? { PresentationDetent.below(
        card: app.topCard,
        screen: screen,
        free: isFollowing ? 0 : 0.35
    ) }
    private var hasHalf: Bool {
        guard isBelowCard, !isAtHalf else { return true }
        return PresentationDetent.hasHalf(low: low, top: belowCard ?? .infinity, screen: screen)
    }
    private var heights: Set<PresentationDetent> { hasHalf ? [lowest, .half, top] : [lowest, top] }
    private var resting: PresentationDetent { .resting(
        at: app.detent,
        lowest: lowest,
        top: top,
        hasHalf: hasHalf,
        isFollowing: isFollowing
    ) }

    private var missing: CGFloat { max(0, app.footInset - given) }

    /// The list of places, or the wait for a tap on the map, lies under what is opened from it; else what was opened first is the ground
    /// itself, with nothing to go back to.
    private var hasGround: Bool { search.pickingOnMap != nil || search.list != nil }
    private var isPicking: Bool { shown == nil && search.pickingOnMap != nil }
    private var isPickingForTrip: Bool { switch search.pickingOnMap { case .trip, .underWay: true; default: false } }
    private var pushed: Binding<[SheetRoute]> {
        hasGround ? Binding { app.mapPath } set : { app.paths[.map] = $0 }
            : Binding { Array(app.mapPath.dropFirst()) } set: {
                if let f = app.mapPath.first { app.paths[.map] = [f] + $0 }
            }
    }

    /// What the small layout is of; nil under way, where the lowest height has a layout of its own (`TrackingScreen`).
    private var small: SheetRoute? { if case .tracking? = shown { nil } else { shown } }
    private var shown: SheetRoute? { app.mapPath.last ?? (hasGround ? nil : first) }
    private var hasSmall: Bool { small != nil || (shown == nil && hasGround) }
    /// (VoiceOver finds only the layout that is seen; the hint for a tap on the map is there at every height)
    private var isSmall: Bool { isPicking || hasSmall && app.detent == .peek }

    var body: some View {
        ZStack(alignment: .top) {
            NavigationStack(path: pushed) {
                ground
                    .safeAreaPadding(.bottom, missing)
                    .containerBackground(background, for: .navigation)
                    .accessibilityHidden(isSmall)
                    .navigationDestination(for: SheetRoute.self) {
                        SheetDestination(route: $0).safeAreaPadding(.bottom, missing).containerBackground(
                            background,
                            for: .navigation
                        ).accessibilityHidden(isSmall)
                    }
            }
            .modifier(CardFading(low: hasSmall ? low : nil, isTall: true))
            smallCard
                .ignoresSafeArea()
                .accessibilityHidden(!isSmall)
                .modifier(CardFading(low: isPicking ? .infinity : hasSmall ? low : nil, isTall: false))
        }
        .environment(\.halfSheet, screen * PresentationDetent.halfShare)
        .onGeometryChange(for: CGFloat.self) { $0.size.height + $0.safeAreaInsets.bottom } action: {
            app.sheetHeight = $0
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { (given, app.sheetFoot) = ($0, $0) }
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
        Haptics.answer(.snap)
        app.detent = detent
    }

    @ViewBuilder private var smallCard: some View {
        if let small {
            SmallSheetCard(route: small)
        } else if shown == nil, let pick = search.pickingOnMap {
            MapPickHint(pick: pick)
        } else if shown == nil, let list = search.list {
            SmallCard(Text(verbatim: SearchWords.string(list.title)), onClose: search.closeList)
        }
    }

    @ViewBuilder private var ground: some View {
        if search.pickingOnMap != nil {
            Color.clear.toolbar(.hidden, for: .navigationBar) // (the hint has one layout for every height)
        } else if let list = search.list {
            PlaceListView(list: list).toolbar(.hidden, for: .navigationBar)
        } else if let route = app.mapPath.first ?? first {
            SheetDestination(route: route).id(route)
        }
    }
}

/// One of a card's two layouts, there by how high the sheet is just now. (The height is read here: the cards are not made again for it.)
private struct CardFading: ViewModifier {
    /// The lowest height; nil: there is only the tall layout.
    let low: CGFloat?
    let isTall: Bool
    @Environment(AppModel.self) private var app

    private var share: CGFloat {
        guard let low else { return isTall ? 1 : 0 }
        let above = app
            .sheetHeight - low - 18 // (a sheet is that much taller than it is asked to be: `PresentationDetent.below`)
        return isTall ? CardFade.tall(above) : CardFade.small(above)
    }

    func body(content: Content) -> some View {
        // (the small one is there only while something of it is seen: its buttons have the names of the tall one's. That keeps its place in the
        // lists and on the way back, so it stays.)
        if isTall || share > 0 { content.opacity(share).allowsHitTesting(share > 0.5).transition(.identity) }
    }
}
