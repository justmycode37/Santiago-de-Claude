import SwiftUI

/// What floats over the scene: close, the station's name, its floors, and the buttons of the camera.
struct Station3DControls: View {
    let store: Station3DStore
    /// What the card covers from below.
    let covered: CGFloat
    @Binding var headHeight: CGFloat
    let close: () -> Void

    @Environment(SettingsStore.self) private var settings

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            VStack(spacing: 10) {
                head.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headHeight = $0 }
                if store.phase == .ready {
                    if let l = store.state.lift { LiftSign(lift: l) }
                    HStack(alignment: .top) {
                        Spacer()
                        VStack(alignment: .trailing, spacing: 12) {
                            ViewThatFits(in: .vertical) {
                                FloorStack(store: store)
                                FloorMenu(store: store)
                            }
                            Spacer(minLength: 0)
                            tools
                        }
                    }
                    .frame(maxHeight: .infinity)
                } else { Spacer() }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, covered + 12)
        .ignoresSafeArea(edges: .bottom)
    }

    private var head: some View {
        HStack(alignment: .top, spacing: 10) {
            MapButton("xmark", label: "Close the 3D view", action: close).glassEffect(.regular.interactive(), in: Circle())
            VStack(spacing: 1) {
                Text(store.title).font(.headline).lineLimit(1)
                if let sub { Text(sub).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
                if let you = StationSay.you(store.user) {
                    Text(you.text).font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(you.sure ? AnyShapeStyle(Palette.live) : store.user.away != nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Palette.warn)).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.vertical, 7)
            .frame(minHeight: 48)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Color.clear.frame(width: 48, height: 1)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var sub: String? {
        guard store.phase == .ready, let m = store.model else { return nil }
        if let r = store.route { return StationSay.summary(r, layout: store.isLayout) }
        if let id = store.state.floor { return StationSay.level(id, in: m.levels) }
        return store.isLayout ? String(localized: "Station layout") : String(localized: "Drag to move, turn with two fingers")
    }

    private var tools: some View {
        MapButtonStack {
            if let r = store.route, !r.same, settings.settings.firstPerson || store.state.firstPerson {
                MapButton(store.state.firstPerson ? "eye.fill" : "eye", label: store.state.firstPerson ? "Leave first person" : "Walk it in first person", isOn: store.state.firstPerson) {
                    Task { await store.toggleFirstPerson() }
                }
            }
            if store.user.visible {
                MapButton(store.following ? "location.fill" : "location", label: "Follow my position", isOn: store.following) { store.follow() }
            }
            MapButton("viewfinder", label: "Recentre") { store.controller?.recentre() }
        }
    }
}

/// The floors the way uses (without one, all), the uppermost first. A tap lifts away what is above; another shows the whole again. How sure it is that
/// you are on a floor fills its button from below.
private struct FloorStack: View {
    let store: Station3DStore

    var body: some View {
        if store.floors.count > 1 || store.route != nil {
            MapButtonStack {
                ForEach(store.floors) { l in
                    Button { store.show(floor: l.id) } label: { FloorTag(store: store, id: l.id) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(StationSay.level(l.id, in: store.model?.levels ?? []))
                        .accessibilityValue(store.isHere(l.id) ? Text("You are here") : Text(verbatim: ""))
                        .accessibilityAddTraits(store.state.floor == l.id ? .isSelected : [])
                }
                if store.route != nil {
                    MapButton(store.showsAll ? "square.3.layers.3d" : "square.3.layers.3d.middle.filled", label: "Show the whole station", isOn: store.showsAll) {
                        Task { await store.toggleAll() }
                    }
                }
            }
        }
    }
}

private struct FloorTag: View {
    let store: Station3DStore
    let id: Double

    var body: some View {
        let on = store.state.floor == id, p = store.user.visible ? store.user.levelProbs[id] ?? 0 : 0
        Text(StationSay.tag(id))
            .font(.system(size: 17, weight: .semibold, design: .rounded))
            .foregroundStyle(on ? Color.white : .primary)
            .frame(width: 38, height: 38)
            .background {
                Circle().fill(on ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.clear))
                if !on, p > 0.03 { Rectangle().fill(Palette.live.opacity(0.3)).frame(height: 38 * p).frame(maxHeight: .infinity, alignment: .bottom).clipShape(Circle()) }
                if store.isHere(id) { Circle().strokeBorder(Palette.live, lineWidth: 2) }
            }
            .frame(width: 48, height: 46)
            .contentShape(Rectangle())
    }
}

/// The floors where there is no room for all of them.
private struct FloorMenu: View {
    let store: Station3DStore

    var body: some View {
        if store.floors.count > 1 || store.route != nil {
            Menu {
                Picker("Floors", selection: Binding(get: { store.state.floor }, set: { id in store.controller?.showFloor(id) })) {
                    Text(store.route == nil ? "The whole station" : "The whole way").tag(Double?.none)
                    ForEach(store.floors) { l in Text(StationSay.level(l.id, in: store.model?.levels ?? [])).tag(Double?.some(l.id)) }
                }
                if store.route != nil { Toggle("Show the whole station", isOn: Binding(get: { store.showsAll }, set: { _ in Task { await store.toggleAll() } })) }
            } label: {
                Group {
                    if let id = store.state.floor { Text(StationSay.tag(id)).font(.system(size: 17, weight: .semibold, design: .rounded)) } else { Image(systemName: "square.3.layers.3d").font(.system(size: 18, weight: .medium)) }
                }
                .foregroundStyle(.primary)
                .frame(width: 48, height: 48)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: Circle())
            .accessibilityLabel("Floors")
        }
    }
}

/// In a lift at eye height: where it is and where it goes.
private struct LiftSign: View {
    let lift: StationSceneController.Lift

    var body: some View {
        HStack(spacing: 10) {
            Text(lift.arrow)
            Text(lift.now).font(.title2.bold().monospacedDigit()).contentTransition(.numericText())
            Text("to \(lift.to)").font(.subheadline).foregroundStyle(.secondary)
        }
        .font(.title2.bold())
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Lift")
        .accessibilityValue("\(lift.now), to \(lift.to)")
    }
}

extension Station3DStore {
    var floors: [Station3D.Level] {
        guard let m = model else { return [] }
        let used = Set((route?.points ?? []).map { $0.level.rounded() })
        return m.levels.sorted { $0.id > $1.id }.filter { route == nil || used.contains($0.id) }
    }
    func isHere(_ id: Double) -> Bool { user.visible && user.level?.rounded() == id }
}
