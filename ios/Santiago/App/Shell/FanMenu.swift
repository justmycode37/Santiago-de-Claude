import SwiftUI

/// How far the round menu is out: shut, its buttons, or beside Views the ways the map can look.
enum FanMenu { case closed, open, views }

/// The round button in the top corner, which fans out into more below it (index.html `.menu`, src/app/overlays.ts).
struct FanMenuButton: View {
    @Environment(AppModel.self) private var app
    @Environment(Addons.self) private var addons
    @Environment(SearchStore.self) private var search
    @Environment(\.accessibilityReduceMotion) private var still
    @AccessibilityFocusState private var isFocused: Bool

    private enum Item: Hashable { case events, addons, settings, views }
    private var items: [Item] { (addons.overlays == nil ? [] : [.events]) + [.addons, .settings, .views] }
    private var isOpen: Bool { app.menu != .closed }
    private static let step: CGFloat = 54

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ZStack(alignment: .topTrailing) {
                ForEach(Array(items.enumerated()), id: \.element) { i, item in
                    button(item)
                        .overlay(alignment: .trailing) { label(item).offset(x: -Fab.size - 8) }
                        .scaleEffect(isOpen || still ? 1 : 0.4)
                        .offset(y: isOpen || still ? CGFloat(i + 1) * Self.step : 0)
                        .animation(isOpen ? WebCurve.bounce.animation(0.3).delay(Double(i) * 0.02) : WebCurve.spring.animation(0.22), value: isOpen)
                        .opacity(isOpen ? 1 : 0)
                        .animation(.easeOut(duration: 0.15), value: isOpen)
                }
            }
            .allowsHitTesting(isOpen)
            .accessibilityElement(children: .contain)
            .accessibilityHidden(!isOpen)
            looks.offset(x: -Self.step, y: CGFloat(items.count) * Self.step)
            main
        }
    }

    private var main: some View {
        Button { app.menu = isOpen ? .closed : .open } label: {
            ZStack {
                Icon(WebIcon.Bar.dots, size: 22).opacity(isOpen ? 0 : 1).rotationEffect(.degrees(isOpen ? 90 : 0)).scaleEffect(isOpen ? 0.5 : 1)
                Icon(WebIcon.Bar.close, size: 22).opacity(isOpen ? 1 : 0).rotationEffect(.degrees(isOpen ? 0 : -90)).scaleEffect(isOpen ? 1 : 0.5)
            }
            .animation(WebCurve.spring.animation(0.25), value: isOpen)
        }
        .buttonStyle(FabStyle(haptic: isOpen ? .select : nil)) // (that it opens is felt by `AppModel.menu`)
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
        let isGone = item == .views && app.menu == .views
        return Button { act(item) } label: {
            Text(title(item)).type(14, 600, line: 20).foregroundStyle(Palette.icon).lineLimit(1).fixedSize()
                .padding(.horizontal, 12).padding(.vertical, 6).surface(in: RoundedRectangle(cornerRadius: 16, style: .circular))
        }
        .buttonStyle(.feltPlain)
        .opacity(isGone ? 0 : 1)
        .allowsHitTesting(!isGone)
        .accessibilityHidden(true)
    }

    private func act(_ item: Item) {
        switch item {
        case .events: addons.toggleOverlays(app, search); app.menu = .closed
        case .addons: app.openSettings(at: .addons)
        case .settings: app.openSettings()
        case .views: app.menu = app.menu == .views ? .open : .views
        }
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
        case .events: "\(addons.overlays?.name ?? "")"
        case .addons: "Add-ons"
        case .settings: "Settings"
        case .views: "Views"
        }
    }

    /// Normal or Satellite, in place of the label of Views.
    private var looks: some View {
        let isShown = app.menu == .views
        return HStack(spacing: 4) {
            look("Normal", .standard)
            look("Satellite", .satellite)
        }
        .padding(4)
        .surface(in: Capsule(style: .circular))
        .fixedSize()
        .scaleEffect(isShown || still ? 1 : 0.9, anchor: .trailing)
        .animation(WebCurve.spring.animation(0.22), value: isShown)
        .opacity(isShown ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: isShown)
        .allowsHitTesting(isShown)
        .accessibilityHidden(!isShown)
    }

    private func look(_ title: LocalizedStringKey, _ style: MapStyleChoice) -> some View {
        let isOn = app.map.style == style
        return Button { app.map.style = style; app.menu = .closed } label: {
            Text(title).type(14, 600, line: 20).foregroundStyle(isOn ? .white : Palette.icon).lineLimit(1)
                .padding(.horizontal, 14).frame(height: 36).background(isOn ? Palette.userBlue : .clear, in: Capsule(style: .circular))
                .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(PressFade())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
