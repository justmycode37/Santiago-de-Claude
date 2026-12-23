import AVFoundation
import SwiftUI

/// The side menu (docs/layout.md): its words slide in over the page, which blurs behind them. No panel and no edge.
struct SideMenu: View {
    let menu: MenuState
    @Environment(\.accessibilityReduceTransparency) private var isOpaque
    @Environment(\.layoutDirection) private var direction

    private var isMirrored: Bool { direction == .rightToLeft }

    /// (`progress` is not read here but in `MenuFade` alone: read here, every line of the menu would be made again at each frame)
    var body: some View {
        ZStack {
            if !MenuPart.ground.isLeftOut {
                ground.modifier(MenuFade(menu: menu)).contentShape(Rectangle()).onTapGesture { menu.close() }.accessibilityHidden(true)
            }
            if !MenuPart.list.isLeftOut { SideMenuList(menu: menu).modifier(MenuFade(menu: menu, slides: true)) }
            if !MenuPart.foot.isLeftOut { VStack { Spacer(minLength: 0); SideMenuFoot(menu: menu) }.modifier(MenuFade(menu: menu, from: 0.5)) }
        }
        .allowsHitTesting(menu.isOpen)
        .accessibilityHidden(!menu.isOpen)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { menu.close() }
    }

    /// The page's own colour over it, more where the words are.
    @ViewBuilder private var ground: some View {
        if isOpaque { Palette.sheet.ignoresSafeArea() } else {
            LinearGradient(stops: [.init(color: Palette.sheet.opacity(0.9), location: 0.25), .init(color: Palette.sheet.opacity(0.7), location: 0.6), .init(color: Palette.sheet.opacity(0.3), location: 1)],
                           startPoint: isMirrored ? .trailing : .leading, endPoint: isMirrored ? .leading : .trailing) // (a gradient does not turn round by itself)
                .ignoresSafeArea()
        }
    }
}

/// The pages, the trips and what is not needed every day.
private struct SideMenuList: View {
    let menu: MenuState
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(Addons.self) private var addons
    @Environment(Outdoors.self) private var outdoors
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // (for VoiceOver: a tap beside the words does it for everyone else)
                Color.clear.frame(height: 1).accessibilityElement().accessibilityLabel("Close").accessibilityAddTraits(.isButton).accessibilityAction { menu.close() }
                ForEach(AppPage.allCases) { p in
                    MenuRow(p.title, symbol: p.symbol, isLarge: true) { menu.close(); app.show(p) }
                        .accessibilityAddTraits(app.page == p ? .isSelected : [])
                }
                SideMenuTrips(menu: menu)
                heading("More")
                MenuRow("Stations in 3D", symbol: "cube.transparent") { menu.close(); with(.station3D) { app.open(.stations3D) } }
                if Self.hasCamera { MenuRow("AR camera", symbol: "camera.viewfinder") { menu.close(); with(.ar) { app.arContext = nil; app.showAR = true } } }
                MenuRow("Follow a train", symbol: "tram") { menu.close(); followATrain() }
                MenuRow("Saved places", symbol: "star") { menu.close(); search.page = .saved }
                MenuRow("Events", symbol: "calendar") { menu.close(); with(.events) { app.open(.events) } }
                if let here = outdoors.mapHere { // (of the slopes you are on)
                    MenuRow("Piste map", symbol: "map") { menu.close(); outdoors.open(here.map, of: here.area, openURL) }
                        .accessibilityHint(here.map.isPicture ? Text(verbatim: "") : Text("Opens in the browser"))
                }
                MenuRow("Add-ons", symbol: "puzzlepiece.extension") { menu.close(); app.openSettings(at: .addons) }
            }
            .padding(.horizontal, 26)
            .padding(.top, 38)
            .padding(.bottom, 110)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .softEdges()
    }

    private func heading(_ title: LocalizedStringKey) -> some View { MenuHeading(title) }

    /// (what the phone cannot do is not in the menu; the simulator shows it for the pictures)
    private static let hasCamera: Bool = {
        #if targetEnvironment(simulator)
        true
        #else
        AVCaptureDevice.default(for: .video) != nil
        #endif
    }()

    /// What an add-on shows; one that is off is offered instead.
    private func with(_ addon: Addon, _ show: () -> Void) {
        if addons.isEnabled(addon) { show() } else { app.openSettings(at: .addon(addon)) }
    }

    /// The map from near, with what runs on it: a tap on a vehicle follows it.
    private func followATrain() {
        app.settings.settings.liveVehicles = true
        app.show(.map)
        app.map.setCamera(center: app.here, zoom: max(app.map.zoom, 15))
        search.flash(String(localized: "Tap a vehicle on the map to follow it"))
    }
}

struct MenuHeading: View {
    let title: LocalizedStringKey
    init(_ title: LocalizedStringKey) { self.title = title }
    var body: some View {
        Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).padding(.top, 24).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
    }
}

/// A line of the menu: a thin symbol and its word.
struct MenuRow: View {
    let title: LocalizedStringKey
    let symbol: String
    var isLarge = false
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    init(_ title: LocalizedStringKey, symbol: String, isLarge: Bool = false, action: @escaping () -> Void) {
        (self.title, self.symbol, self.isLarge, self.action) = (title, symbol, isLarge, action)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(symbol: symbol).font(isLarge ? .title3.weight(.medium) : .body).frame(width: 28 * scale).accessibilityHidden(true)
                Text(title).font(isLarge ? .title3.weight(.semibold) : .body)
            }
            .frame(maxWidth: .infinity, minHeight: (isLarge ? 50 : 44) * max(1, scale * 0.8), alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
    }
}

/// What floats at the foot: a new trip, and on one piece of glass the search, light or dark, and Settings.
private struct SideMenuFoot: View {
    let menu: MenuState
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack {
            Button { menu.close(); app.newTrip() } label: { Label("New trip", systemImage: "plus").fontWeight(.semibold).padding(.horizontal, 6).lineLimit(1) }.mainButton()
            Spacer(minLength: 12)
            HStack(spacing: 0) {
                button("magnifyingglass", "Search") { menu.close(); app.searching = true }
                look
                button("gearshape", "Settings") { menu.close(); app.openSettings() }
            }
            .padding(.horizontal, 6)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 4)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    /// Shows what a tap switches to: a sun while the app is dark, a moon while it is light. Held: all three. The menu stays open.
    private var look: some View {
        let isDark = scheme == .dark
        return Menu {
            Button("Light", systemImage: "sun.max") { set("light") }
            Button("Dark", systemImage: "moon") { set("dark") }
            Button("Same as the iPhone", systemImage: "iphone") { set("system") }
        } label: {
            Image(systemName: isDark ? "sun.max" : "moon").font(.system(size: 19, weight: .medium)).frame(width: 46, height: 50).contentShape(Rectangle())
                .contentTransition(.symbolEffect(.replace))
        } primaryAction: { set(isDark ? "light" : "dark") }
            .foregroundStyle(.primary)
            .accessibilityLabel(isDark ? "Switch to light" : "Switch to dark")
    }

    /// The whole app fades to it.
    private func set(_ look: String) {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        let style: UIUserInterfaceStyle = look == "dark" ? .dark : look == "light" ? .light : .unspecified
        if let window {
            UIView.transition(with: window, duration: 0.35, options: [.transitionCrossDissolve, .allowUserInteraction]) { window.overrideUserInterfaceStyle = style }
        }
        app.settings.settings.appearance = look
    }

    private func button(_ symbol: String, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 19, weight: .medium)).frame(width: 46, height: 50).contentShape(Rectangle()) }
            .buttonStyle(PressFade())
            .accessibilityLabel(label)
    }
}
