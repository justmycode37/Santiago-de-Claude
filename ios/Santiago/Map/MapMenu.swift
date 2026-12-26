import SwiftUI

/// How far the round menu over the map is out: shut, its buttons, or beside Views the ways the map can look.
enum MapMenu { case closed, open, views }

/// The round button at the top of the map's column, which fans out into more below it (index.html `.menu`, src/app/overlays.ts).
struct MapMenuButton: View {
    /// Asked for as it opens: the sheet may have to make room for so much height.
    let needs: (CGFloat) -> Void
    @Environment(AppModel.self) private var app
    @Environment(Addons.self) private var addons
    @Environment(SearchStore.self) private var search
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.layoutDirection) private var direction
    @AccessibilityFocusState private var isFocused: Bool
    @ScaledMetric(relativeTo: .subheadline) private var type = 14.0

    private enum Item: Hashable { case events, addons, settings, views }
    private var hasOverlays: Bool { addons.isEnabled(.events) || addons.isEnabled(.places) }
    private var items: [Item] { (hasOverlays ? [.events] : []) + [.addons, .settings, .views] }
    private var isOpen: Bool { app.mapMenu != .closed }
    private static let step = MapButtons.size + MapButtons.gap
    /// Into the map from the edge the column stands at.
    private var inward: CGFloat { direction == .rightToLeft ? 1 : -1 }

    /// The web's `--spring` and `--bounce`.
    private static func spring(_ seconds: Double) -> Animation { .timingCurve(0.32, 0.72, 0, 1, duration: seconds) }
    private static func bounce(_ seconds: Double) -> Animation { .timingCurve(0.34, 1.45, 0.64, 1, duration: seconds) }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ZStack(alignment: .topTrailing) {
                ForEach(Array(items.enumerated()), id: \.element) { i, item in
                    button(item)
                        .overlay(alignment: .trailing) { label(item).offset(x: inward * (Fab.size + 8)) }
                        .scaleEffect(isOpen || still ? 1 : 0.4)
                        .offset(y: isOpen || still ? CGFloat(i + 1) * Self.step : 0)
                        .animation(isOpen ? Self.bounce(0.3).delay(Double(i) * 0.02) : Self.spring(0.22), value: isOpen)
                        .opacity(isOpen ? 1 : 0)
                        .animation(.easeOut(duration: 0.15), value: isOpen)
                }
            }
            .allowsHitTesting(isOpen)
            .accessibilityElement(children: .contain)
            .accessibilityHidden(!isOpen)
            looks.offset(x: inward * Self.step, y: CGFloat(items.count) * Self.step)
            main
        }
        .frame(width: Fab.size, height: Fab.size, alignment: .topTrailing)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1) // (the words stand beside buttons that do not grow)
        .accessibilityAction(.escape) { app.mapMenu = .closed }
        .onDisappear { app.mapMenu = .closed }
    }

    private var main: some View {
        Button {
            if !isOpen { needs(MapButtons.fan(items.count)) }
            app.mapMenu = isOpen ? .closed : .open
        } label: {
            ZStack {
                Icon(WebIcon.Bar.dots).opacity(isOpen ? 0 : 1).rotationEffect(.degrees(isOpen && !still ? 90 : 0)).scaleEffect(isOpen && !still ? 0.5 : 1)
                Icon(WebIcon.Bar.close).opacity(isOpen ? 1 : 0).rotationEffect(.degrees(isOpen || still ? 0 : -90)).scaleEffect(isOpen || still ? 1 : 0.5)
            }
            .animation(Self.spring(0.25), value: isOpen)
        }
        .buttonStyle(FabStyle(haptic: isOpen ? .select : nil)) // (that it opens is felt by `AppModel.mapMenu`)
        .accessibilityLabel(isOpen ? "Close" : "More")
        .accessibilityFocused($isFocused)
        .onChange(of: isOpen) { _, isOpen in if !isOpen { isFocused = true } }
    }

    private func button(_ item: Item) -> some View {
        // (Views: another one than the normal one is chosen)
        Fab(icon(item), label: title(item), isOn: item == .events && app.overlaysOn || item == .views && app.map.style == .satellite) { act(item) }
    }

    /// What each button is, beside it, and as much the button as the round part. (VoiceOver has it from that.)
    private func label(_ item: Item) -> some View {
        let isGone = item == .views && app.mapMenu == .views
        return Button { act(item) } label: {
            Text(title(item)).font(.system(size: type, weight: .semibold)).foregroundStyle(Palette.fabInk).lineLimit(1).fixedSize()
                .padding(.horizontal, 12).frame(minHeight: 32).fabSurface(in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.feltPlain)
        .opacity(isGone ? 0 : 1)
        .allowsHitTesting(!isGone)
        .accessibilityHidden(true)
    }

    private func act(_ item: Item) {
        switch item {
        case .events: app.mapMenu = .closed; toggleOverlays()
        case .addons: app.mapMenu = .closed; app.openSettings(at: .addons)
        case .settings: app.mapMenu = .closed; app.openSettings()
        case .views: app.mapMenu = app.mapMenu == .views ? .open : .views
        }
    }

    /// Switched on where none can be seen, it says why.
    private func toggleOverlays() {
        app.overlaysOn.toggle()
        guard app.overlaysOn, let hint = OverlayHint(showsTrip: app.showsJourney, hidden: app.settings.settings.mapHidden, events: addons.isEnabled(.events),
                                                     places: addons.isEnabled(.places), zoom: app.map.zoom) else { return }
        search.flash(hint.text, .hint)
    }

    private func icon(_ item: Item) -> WebIcon {
        switch item {
        case .events: WebIcon.Bar.events
        case .addons: WebIcon.Bar.addons
        case .settings: WebIcon.Bar.settings
        case .views: WebIcon.Bar.views
        }
    }

    private func title(_ item: Item) -> LocalizedStringKey {
        switch item {
        case .events: !addons.isEnabled(.places) ? "Events" : !addons.isEnabled(.events) ? "Places" : "Events and places"
        case .addons: "Add-ons"
        case .settings: "Settings"
        case .views: "Views"
        }
    }

    /// Normal or Satellite, in place of the label of Views.
    private var looks: some View {
        let isShown = app.mapMenu == .views
        return HStack(spacing: 4) {
            look("Normal", .standard)
            look("Satellite", .satellite)
        }
        .padding(4)
        .fabSurface(in: Capsule())
        .fixedSize()
        .scaleEffect(isShown || still ? 1 : 0.9, anchor: UnitPoint(x: direction == .rightToLeft ? 0 : 1, y: 0.5))
        .animation(Self.spring(0.22), value: isShown)
        .opacity(isShown ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: isShown)
        .allowsHitTesting(isShown)
        .accessibilityHidden(!isShown)
    }

    private func look(_ title: LocalizedStringKey, _ style: MapStyleChoice) -> some View {
        let isOn = app.map.style == style
        return Button { app.map.style = style; app.mapMenu = .closed } label: {
            Text(title).font(.system(size: type, weight: .semibold)).foregroundStyle(isOn ? Color.white : Palette.fabInk).lineLimit(1)
                .padding(.horizontal, 14).frame(height: 36).background(isOn ? Palette.accentGround : .clear, in: Capsule())
                .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(PressFade())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
