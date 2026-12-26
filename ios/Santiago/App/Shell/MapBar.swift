import SwiftUI

/// The bar at the foot of the map, in place of the round menu where "Experimental alternative settings" is on (`body.map-bar .menu`,
/// src/app/map-bar.ts): satellite, the map, Settings. A finger drawn across it looks at each of them; the pin, held or pulled up, brings what
/// the map shows, and the finger that let go over a row of it has switched that.
struct MapBar: View {
    /// What it takes from the screen's lower end, without what the system keeps free there (`--bar-space`).
    static let space: CGFloat = 78
    fileprivate static let height: CGFloat = 60, area = "map-bar"

    enum Tab: Int, CaseIterable { case satellite, map, settings }
    /// A row of the layers.
    enum Topic: Hashable { case addons, all, live, route3D, buildings, group(MapGroup) }

    @Environment(AppModel.self) private var app
    @Environment(Addons.self) private var addons
    @Environment(SearchStore.self) private var search
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var drag: Drag?
    @GestureState private var hasFinger = false
    @State private var width: CGFloat = 304
    @State private var rows: [Topic: CGRect] = [:]
    @State private var aimed: Topic?
    @State private var hold: Task<Void, Never>?
    @State private var preview: Task<Void, Never>?

    fileprivate struct Drag {
        enum Axis { case pending, across, up, none }
        let tab: Tab
        let start: CGPoint
        var axis = Axis.pending
        /// The pin was held.
        var isHeld = false
        /// Where the finger is along the bar, in tabs.
        var at: CGFloat
        /// How far the layers are out.
        var pull: CGFloat = 0
    }

    private var current: Tab { app.showSettings ? .settings : app.map.style == .satellite ? .satellite : .map }
    private var selected: Tab { drag.map { $0.axis == .across ? Tab(rawValue: Int($0.at.rounded())) ?? .map : $0.axis == .up ? .map : $0.tab } ?? current }
    private var isAcross: Bool { drag?.axis == .across }
    private var awaitsPictures: Bool { app.map.awaitsPictures && selected == .satellite }
    private var isPulling: Bool { drag.map { $0.isHeld || $0.axis == .up } ?? false }

    var body: some View {
        let isOpen = app.menu == .open && !isAcross
        tabs
            .frame(maxWidth: 304)
            .frame(height: Self.height)
            .surface(in: RoundedRectangle(cornerRadius: 32, style: .circular))
            .overlay { RoundedRectangle(cornerRadius: 32, style: .circular).stroke(Palette.hair, lineWidth: 0.5) }
            .overlay(alignment: .bottom) {
                MapTopics(aimed: aimed, onRows: { rows = $0 }, choose: choose)
                    .scaleEffect(isOpen || isPulling || still ? 1 : 0.96, anchor: .bottom)
                    .offset(y: still || isOpen ? 0 : isPulling ? (1 - (drag?.pull ?? 0)) * 24 : 10)
                    .animation(still || isPulling ? nil : WebCurve.spring.animation(0.22), value: isOpen)
                    .opacity(isOpen ? 1 : isPulling ? drag?.pull ?? 0 : 0)
                    .animation(isPulling ? nil : .easeOut(duration: 0.15), value: isOpen)
                    .allowsHitTesting(isOpen)
                    .accessibilityHidden(!isOpen)
                    .padding(.bottom, Self.height + 10)
            }
            .overlay(alignment: .top) { if awaitsPictures { SatelliteStatus().alignmentGuide(.top) { $0.height + 32 } } }
            .coordinateSpace(.named(Self.area))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .padding(.horizontal, 12)
            .padding(.bottom, app.screen.foot + 10)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea()
            .onDisappear(perform: settle)
    }

    // MARK: The tabs

    private var tabs: some View {
        HStack(spacing: 0) { ForEach(Tab.allCases, id: \.self) { sign($0).frame(maxWidth: .infinity, maxHeight: .infinity) } }
            .background(alignment: .leading) { cursor }
            .contentShape(RoundedRectangle(cornerRadius: 32, style: .circular))
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.area)).updating($hasFinger) { _, on, _ in on = true }.onChanged(moved).onEnded(ended))
            .onChange(of: hasFinger) { _, on in if !on { cancelled() } }
            // (in the same order everywhere, as on the web)
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityRepresentation {
                HStack { ForEach(Tab.allCases, id: \.self) { tab in Button(tab.name) { tapped(tab) }.accessibilityAddTraits(tab == current ? .isSelected : []) } }
            }
    }

    /// The grey ground under the one that is chosen, and over it its name while a finger is on it.
    private var cursor: some View {
        let isTouched = drag.map { $0.axis == .pending && !$0.isHeld } ?? false
        return RoundedRectangle(cornerRadius: 26, style: .circular).fill(Palette.rowBg)
            .padding(.vertical, 7)
            .padding(.horizontal, 10)
            .scaleEffect(x: isAcross && !still ? 1.09 : 1, y: isAcross && !still ? 1.04 : 1)
            .animation(WebCurve.spring.animation(0.2), value: isAcross)
            .overlay(alignment: .top) {
                Text(selected.name).type(13, 600).foregroundStyle(Palette.barBg).lineLimit(1).fixedSize().padding(.horizontal, 12).padding(.vertical, 8)
                    .surface(Palette.barText, in: RoundedRectangle(cornerRadius: 20, style: .circular))
                    .alignmentGuide(.top) { $0.height + 6 }
                    .offset(y: isAcross || isTouched ? 0 : 4)
                    .opacity(!awaitsPictures && (isAcross || isTouched) ? 1 : 0)
                    .animation(.easeOut(duration: 0.12).delay(isTouched ? 0.32 : 0), value: isAcross || isTouched)
            }
            .frame(width: width / 3)
            .offset(x: (isAcross ? drag!.at : CGFloat(selected.rawValue)) * width / 3)
            .animation(isAcross || still ? nil : WebCurve(0.22, 1.14, 0.34, 1).animation(0.32), value: isAcross ? -1 : selected.rawValue)
            .allowsHitTesting(false)
    }

    private func sign(_ tab: Tab) -> some View {
        let isOn = tab == selected
        return Group {
            switch tab {
            case .satellite: Icon(isOn ? .satelliteOn : WebIcon.Bar.satellite, size: 24, line: 1.8)
            case .map:
                ZStack {
                    Icon(.pinArrow, width: 25, height: 34)
                        .rotationEffect(.degrees(app.menu == .open || isPulling ? 180 : 0), anchor: UnitPoint(x: 0.5, y: 4 / 34))
                        .animation(still ? nil : WebCurve.spring.animation(0.2), value: app.menu == .open || isPulling)
                    Icon(isOn ? .mapPinOn : .mapPin, width: 25, height: 34, line: 1.8)
                }
            case .settings: Icon(WebIcon.Bar.settings, size: 24, line: 1.8)
            }
        }
        .foregroundStyle(isOn ? Palette.barText : Palette.barSecondary)
        .animation(.easeInOut(duration: 0.14), value: isOn)
        .scaleEffect(drag?.tab == tab && !still ? 0.92 : 1)
        .animation(WebCurve.spring.animation(0.2), value: drag?.tab)
    }

    // MARK: The finger

    private func moved(_ g: DragGesture.Value) {
        if drag == nil { touched(g.startLocation) }
        guard var d = drag else { return }
        defer { drag = d }
        let dx = g.location.x - d.start.x, dy = g.location.y - d.start.y
        if d.isHeld, d.axis != .up {
            if dy < -14 { d.axis = .up; look(at: nil) } else if d.axis == .pending, abs(dx) < 38, dy < 20 { return }
        }
        if d.axis == .pending {
            if hypot(dx, dy) < 8 { return }
            d.axis = abs(dx) > abs(dy) ? .across : d.tab == .map && dy < 0 ? .up : .none
            if d.axis != .up { hold?.cancel() }
            if d.axis == .across { (aimed, d.isHeld) = (nil, false) } else if d.axis == .none { look(at: nil) }
        }
        switch d.axis {
        case .up:
            d.pull = d.isHeld ? 1 : max(0, min(1, -dy / 64))
            if app.showSettings { app.settingsPeek = 1 - d.pull }
            let at = d.isHeld ? rows.first { $0.value.contains(g.location) }?.key : nil
            if at != aimed { aimed = at; if at != nil { Haptics.play(.select) } }
        case .across:
            let was = Int(d.at.rounded())
            d.at = max(0, min(2, g.location.x / (width / 3) - 0.5))
            let now = Int(d.at.rounded())
            if now != was { Haptics.play(.select) }
            if d.at > 1 || app.showSettings || app.settingsPeek != nil { app.settingsPeek = max(0, d.at - 1) }
            look(at: now == 0 ? .satellite : now == 1 ? .standard : nil)
        case .pending, .none: break
        }
    }

    private func touched(_ p: CGPoint) {
        let tab = Tab(rawValue: max(0, min(2, Int(p.x / (width / 3))))) ?? .map
        drag = Drag(tab: tab, start: p, at: CGFloat(tab.rawValue))
        if tab == .satellite, current != .satellite { look(at: .satellite) }
        guard tab == .map else { return }
        hold = Task {
            try? await Task.sleep(for: .milliseconds(300)) // (`HOLD_MS` in map-bar.ts: from then on it is a long press)
            guard !Task.isCancelled, drag != nil else { return }
            Haptics.play(.open)
            drag?.isHeld = true
            drag?.pull = 1
        }
    }

    private func ended(_ g: DragGesture.Value) {
        moved(g)
        guard let d = drag else { return }
        let aimed = aimed
        switch d.axis {
        case .up where !d.isHeld: if d.pull >= 0.5 { choose(topics: true) }
        case .across: choose(Tab(rawValue: Int(d.at.rounded())) ?? .map)
        case .pending where !d.isHeld: tapped(d.tab)
        default: if d.isHeld { app.menu = .closed; if let aimed { choose(aimed) } }
        }
        settle()
    }

    /// The system took the finger away (a call, the app switcher): there is no `ended` then.
    private func cancelled() {
        guard let drag else { return }
        if drag.isHeld { app.menu = .closed }
        settle()
    }

    private func settle() {
        hold?.cancel()
        look(at: nil)
        (drag, aimed) = (nil, nil)
        guard app.settingsPeek != nil else { return }
        withAnimation(WebCurve.spring.animation(0.25)) { app.settingsPeek = app.showSettings ? nil : 0 } completion: { if drag == nil { app.settingsPeek = nil } }
    }

    /// The other look of the map is there while the finger stays, without having been chosen.
    private func look(at style: MapStyleChoice?) {
        let next = style == app.map.style ? nil : style
        preview?.cancel()
        guard let next else { return app.map.previewed = nil }
        if app.map.previewed == next { return }
        preview = Task {
            try? await Task.sleep(for: .milliseconds(next == .satellite ? 1500 : 65)) // (`previewTimer` in overlays.ts: not for a finger that only passes)
            if !Task.isCancelled { app.map.previewed = next }
        }
    }

    // MARK: What a tap does

    private func tapped(_ tab: Tab) {
        switch tab {
        case .satellite: choose(current == .satellite ? .map : .satellite)
        case .map: if app.menu != .closed { app.menu = .closed } else if current != .map { choose(.map) } else { choose(topics: true) }
        case .settings: choose(.settings)
        }
    }

    private func choose(_ tab: Tab) {
        Haptics.play(.select)
        if tab == .settings { return app.openSettings() }
        app.map.style = tab == .satellite ? .satellite : .standard
        app.showSettings = false
        app.menu = .closed
    }

    private func choose(topics: Bool) {
        app.showSettings = false
        app.menu = .open
    }

    private func choose(_ topic: Topic) {
        switch topic {
        case .addons: return app.openSettings(at: .addons)
        case .all: addons.toggleOverlays(app, search)
        case .live: app.settings.settings.liveVehicles.toggle()
        case .route3D: app.settings.settings.stations3dMap.toggle()
        case .buildings: app.settings.settings.buildings3d.toggle()
        case .group(let g): app.settings.settings.show(g, !app.settings.settings.shows(g))
        }
    }
}

extension MapBar.Tab {
    var name: LocalizedStringKey {
        switch self {
        case .satellite: "Satellite"
        case .map: "Maps"
        case .settings: "Settings"
        }
    }
}

/// "Map layers" (`#mapTopics`): what the map shows, each with its switch.
private struct MapTopics: View {
    let aimed: MapBar.Topic?
    let onRows: ([MapBar.Topic: CGRect]) -> Void
    let choose: (MapBar.Topic) -> Void
    @Environment(AppModel.self) private var app
    @Environment(Addons.self) private var addons
    @State private var frames: [MapBar.Topic: CGRect] = [:]
    @State private var height: CGFloat = 0

    private var groups: [MapGroup] {
        guard app.overlaysOn else { return [] }
        return MapGroup.allCases.filter { addons.isEnabled($0 == .events ? .events : .places) }
    }

    var body: some View {
        let most = min(app.screen.size.height * 0.55, 430, app.screen.size.height - app.screen.foot - app.screen.top - 104)
        VStack(spacing: 0) {
            HStack {
                Text("Map layers").type(16, 650).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { choose(.addons) } label: {
                    Icon(WebIcon.Bar.addons, size: 21).foregroundStyle(aimed == .addons ? Palette.accentInk : Palette.barSecondary).frame(width: 44, height: 44)
                        .background(aimed == .addons ? Palette.rowBg : .clear, in: Circle()).contentShape(Circle())
                }
                .buttonStyle(PressFade())
                .accessibilityLabel("Add-ons")
                .modifier(Framed(topic: .addons, frames: $frames))
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            ScrollView {
                VStack(spacing: 0) {
                    if let all = addons.overlays { row(.all, icon: WebIcon.Bar.events, tile: Palette.rose, "\(all.name)", isOn: app.overlaysOn) }
                    row(.live, icon: WebIcon.Settings.liveVehicles, tile: Palette.navy, "Live vehicles", isOn: app.settings.settings.liveVehicles)
                    row(.route3D, icon: WebIcon.Settings.yourRouteIn3DWhenTilted, tile: Palette.navy, "Your route in 3D when tilted", isOn: app.settings.settings.stations3dMap)
                    row(.buildings, icon: WebIcon.Settings.buildingsIn3D, tile: Palette.navy, "Buildings in 3D", isOn: app.settings.settings.buildings3d)
                    ForEach(groups) { g in
                        row(.group(g), icon: WebIcon.Glyph.named[g.glyph] ?? WebIcon.Kind.other, tile: g.color, LocalizedStringKey(g.label), isOn: app.settings.settings.shows(g))
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(height, max(0, most - 56)))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .circular))
        }
        .foregroundStyle(Palette.barText)
        .padding(EdgeInsets(top: 4, leading: 6, bottom: 8, trailing: 6))
        .surface(in: RoundedRectangle(cornerRadius: 25, style: .circular))
        .overlay { RoundedRectangle(cornerRadius: 25, style: .circular).stroke(Palette.hair, lineWidth: 0.5) }
        .onChange(of: frames, initial: true) { _, now in onRows(now) }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { app.menu = .closed }
    }

    private func row(_ topic: MapBar.Topic, icon: WebIcon, tile: Color, _ title: LocalizedStringKey, isOn: Bool) -> some View {
        let isAimed = aimed == topic
        return Toggle(isOn: Binding { isOn } set: { _ in choose(topic) }) {
            HStack(spacing: 10) {
                IconTile(icon: icon.on(tile), size: 29, glyph: 18)
                Text(title).type(15, line: 18.75).foregroundStyle(isAimed ? Palette.accentInk : Palette.barText).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(WebSwitch(zoom: 0.8))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minHeight: 50)
        .background(isAimed ? Palette.rowBg : .clear, in: RoundedRectangle(cornerRadius: 17, style: .circular))
        .overlay { if isAimed { RoundedRectangle(cornerRadius: 17, style: .circular).strokeBorder(Palette.accentInk, lineWidth: 1.5) } }
        .modifier(Framed(topic: topic, frames: $frames))
    }

    /// Where a row is, for a finger that comes to it from the pin.
    private struct Framed: ViewModifier {
        let topic: MapBar.Topic
        @Binding var frames: [MapBar.Topic: CGRect]
        func body(content: Content) -> some View {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MapBar.area)) } action: { frames[topic] = $0 }.onDisappear { frames[topic] = nil }
        }
    }
}

private extension WebIcon {
    /// The parts of the pin in the bar: the arrow over it turns by itself.
    static let pinArrow = part(0...0), mapPin = part(1...2)
    private static func part(_ range: ClosedRange<Int>) -> WebIcon {
        var icon = Bar.maps
        icon.parts = Array(icon.parts[range])
        return icon
    }
    /// Filled, its eye open.
    static let mapPinOn: WebIcon = {
        var icon = mapPin
        icon.parts[0].kind = .both
        (icon.parts[1].kind, icon.parts[1].color) = (.fill, Palette.rowBg)
        return icon
    }()
    static let satelliteOn: WebIcon = {
        var icon = Bar.satellite
        icon.parts[0].kind = .both
        return icon
    }()
}
