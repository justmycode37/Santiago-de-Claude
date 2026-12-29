import AVFoundation
import SwiftUI

/// The side menu (docs/layout.md): its words slide in over the page, which blurs, most where they are (`MenuBackdrop`). No panel and no
/// edge. Over the aerial photos it wears the dark look, as all that stands on them (`OnPhoto`).
struct SideMenu: View {
    let menu: MenuState
    @Environment(\.accessibilityReduceTransparency) private var isOpaque
    /// How high what floats at the foot is: the list ends above it.
    @State private var foot: CGFloat = 80

    /// (`progress` is not read here but in `MenuFade` alone: read here, every line of the menu would be made again at each frame)
    var body: some View {
        if menu.isActive {
            ZStack {
                Group {
                    Group {
                        if isOpaque { Palette.sheet.ignoresSafeArea().modifier(MenuFade(menu: menu)) }
                        else if !MenuPart.blur.isLeftOut { MenuBackdrop(menu: menu) } else { Color.clear }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { menu.close() }
                    .accessibilityHidden(true)
                    if !MenuPart.list.isLeftOut { SideMenuList(menu: menu, foot: foot).modifier(MenuFade(
                        menu: menu,
                        slides: true
                    )) }
                }
                .modifier(OnPhoto())
                if !MenuPart.foot
                    .isLeftOut
                {
                    VStack {
                        Spacer(minLength: 0); SideMenuFoot(menu: menu)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { foot = $0 }
                    }.modifier(MenuFade(
                        menu: menu,
                        from: 0.5
                    ))
                }
            }
            .allowsHitTesting(menu.isOpen)
            .accessibilityElement(children: .contain)
            .accessibilityHidden(!menu.isOpen)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { menu.close() }
        }
    }
}

/// The pages, and what is not needed every day.
private struct SideMenuList: View {
    let menu: MenuState
    let foot: CGFloat
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(Addons.self) private var addons
    @Environment(Outdoors.self) private var outdoors
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var scheme
    @AccessibilityFocusState private var isFocused: Bool

    /// White on an aerial photo: over snow the words need a little shade close to them, in place of a darker page.
    private var isOnPhoto: Bool { app.isOnPhoto && scheme == .dark }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // (for VoiceOver, over the first line: a tap beside the words does it for everyone else)
                Color.clear.frame(height: 44).padding(.top, -43).accessibilityElement().accessibilityLabel("Close")
                    .accessibilityAddTraits(.isButton).accessibilityAction { menu.close() }
                    .accessibilityFocused($isFocused)
                    .onChange(of: menu.isOpen, initial: true) { _, isOpen in
                        if isOpen { Task { isFocused = true } }
                    } // (once the menu is there for VoiceOver)
                ForEach(AppPage.allCases) { p in
                    MenuRow(p.title, symbol: p.symbol, isLarge: true, menu: menu) { menu.close(); app.show(p) }
                        .accessibilityAddTraits(app.page == p ? .isSelected : [])
                }
                Text("More").font(.subheadline.weight(.medium))
                    .foregroundStyle(isOnPhoto ? .primary : .secondary) // (grey is too weak over snow)
                    .modifier(MenuWords(name: "More", menu: menu)).padding(.top, 24).padding(.bottom, 4)
                    .accessibilityAddTraits(.isHeader)
                MenuRow("Stations in 3D", symbol: "cube.transparent", menu: menu) {
                    menu.close(); with(.station3D) { app.open(.stations3D) }
                }
                if Self
                    .hasCamera
                {
                    MenuRow("AR camera", symbol: "camera.viewfinder", menu: menu) {
                        menu.close(); with(.ar) { app.arContext = nil; app.showAR = true }
                    }
                }
                MenuRow("Follow a train", symbol: "tram", menu: menu) { menu.close(); followATrain() }
                MenuRow("Saved places", symbol: "star", menu: menu) { menu.close(); search.page = .saved }
                MenuRow("Events", symbol: "calendar", menu: menu) { menu.close(); with(.events) { app.open(.events) } }
                if let here = outdoors.mapHere { // (of the slopes you are on)
                    MenuRow("Piste map", symbol: "map", menu: menu) { menu.close(); outdoors.open(
                        here.map,
                        of: here.area,
                        openURL
                    ) }
                    .accessibilityHint(here.map.isPicture ? Text(verbatim: "") : Text("Opens in the browser"))
                }
                MenuRow("Add-ons", symbol: "puzzlepiece.extension", menu: menu) {
                    menu.close(); app.openSettings(at: .addons)
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 38)
            .padding(.bottom, Self.clear + 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .shadow(color: isOnPhoto ? .black.opacity(0.6) : .clear, radius: 7)
            .coordinateSpace(.named(MenuWords.space))
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { menu.wordsTop = $0 }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .softEdges()
        .safeAreaBar(edge: .bottom, spacing: 0) { BarRoom(height: max(
            1,
            foot - Self.clear
        )) } // (what floats at the foot)
    }

    /// The effect goes a little beyond its bar.
    private static let clear: CGFloat = 14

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
        search.flash(String(localized: "Tap a vehicle on the map to follow it"), .hint)
    }
}

/// A line of the menu: a thin symbol and its word.
struct MenuRow: View {
    let title: LocalizedStringKey
    let symbol: String
    var isLarge = false
    let menu: MenuState
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    init(
        _ title: LocalizedStringKey,
        symbol: String,
        isLarge: Bool = false,
        menu: MenuState,
        action: @escaping () -> Void
    ) {
        (self.title, self.symbol, self.isLarge, self.menu, self.action) = (title, symbol, isLarge, menu, action)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                // (from a certain size on only the word grows: it needs the width)
                Image(symbol: symbol).font(isLarge ? .title3.weight(.medium) : .body)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .frame(width: min(28 * scale, 42)).accessibilityHidden(true)
                Text(title).font(isLarge ? .title3.weight(.semibold) : .body)
            }
            .modifier(MenuWords(
                name: isLarge ? "page " + symbol : symbol,
                menu: menu
            )) // (the piste map has the symbol of the page Map)
            .frame(maxWidth: .infinity, minHeight: (isLarge ? 50 : 44) * max(1, scale * 0.8), alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
    }
}

/// Tells where a line of the menu stands and how far it reaches.
private struct MenuWords: ViewModifier {
    static let space = "menu"
    let name: String
    let menu: MenuState

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { menu.words[name] = $0 }
            .onDisappear { menu.words[name] = nil }
    }
}

/// What floats at the foot: a new trip, and on one piece of glass the search, light or dark, and Settings.
private struct SideMenuFoot: View {
    let menu: MenuState
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    /// (three of them stay beside each other on the narrowest iPhone)
    private var symbol: CGFloat { 19 * min(max(scale, 1), 1.7) }
    private var room: CGSize { CGSize(width: 27 + symbol, height: 31 + symbol) }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { newTrip.lineLimit(1).fixedSize(); Spacer(minLength: 12); tools }
            VStack(alignment: .leading, spacing: 10) {
                newTrip.labelStyle(.titleOnly).lineLimit(1)
                    .minimumScaleFactor(
                        0.5
                    ); tools
            } // (large text, a narrow iPhone: as large as there is room on one line)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, app.footInset > 0 ? 4 : 16) // (an iPhone with a home button keeps nothing free there)
    }

    private var newTrip: some View {
        Button { menu.close(); app.newTrip() } label: {
            Label("New trip", systemImage: "plus").fontWeight(.semibold).padding(
                .horizontal,
                6
            )
        }.mainButton()
    }

    private var tools: some View {
        HStack(spacing: 0) {
            button("magnifyingglass", "Search") { menu.close(); app.searching = true }
            look
            button("gearshape", "Settings") { menu.close(); app.openSettings() }
        }
        .padding(.horizontal, 6)
        .contrastEdge(Capsule())
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    /// Shows what a tap switches to: a sun while the app is dark, a moon while it is light. Held: all three. The menu stays open.
    private var look: some View {
        let isDark = scheme == .dark
        return Menu {
            Button("Light", systemImage: "sun.max") { Haptics.play(.select); set("light") }
            Button("Dark", systemImage: "moon") { Haptics.play(.select); set("dark") }
            Button("Same as the iPhone", systemImage: "iphone") { Haptics.play(.select); set("system") }
        } label: {
            Image(systemName: isDark ? "sun.max" : "moon").font(.system(size: symbol, weight: .medium)).frame(
                width: room.width,
                height: room.height
            ).contentShape(Rectangle())
                .contentTransition(still ? .opacity : .symbolEffect(.replace))
        } primaryAction: { Haptics.play(.toggle(isDark)); set(isDark ? "light" : "dark") }
            .foregroundStyle(.primary)
            .accessibilityLabel(isDark ? "Switch to light" : "Switch to dark")
    }

    /// (the whole app fades to it: `WindowLook`)
    private func set(_ look: String) {
        app.settings.settings.appearance = look
    }

    private func button(_ name: String, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).font(.system(size: symbol, weight: .medium)).frame(
            width: room.width,
            height: room.height
        ).contentShape(Rectangle()) }
            .buttonStyle(PressFade())
            .accessibilityLabel(label)
    }
}
