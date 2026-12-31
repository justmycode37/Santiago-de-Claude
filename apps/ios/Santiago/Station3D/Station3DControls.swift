import SwiftUI

/// What floats over the scene: close, the station's name, its floors, and the buttons of the camera, each a round piece of glass.
struct Station3DControls: View {
    let store: Station3DStore
    /// What the card covers from below.
    let covered: CGFloat
    @Binding var headHeight: CGFloat
    let close: () -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var still
    @Namespace private var glass
    @State private var picksFloor = false

    private var hasFloors: Bool { store.phase == .ready && (store.floors.count > 1 || store.route != nil) }

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            VStack(spacing: 10) {
                head.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headHeight = $0 }
                if store.phase == .ready {
                    if let l = store.state.lift { LiftSign(lift: l) }
                    VStack(alignment: .trailing, spacing: 10) {
                        if picksFloor, hasFloors {
                            ViewThatFits(in: .vertical) {
                                fan
                                ScrollView { fan }.scrollIndicators(.hidden).scrollClipDisabled()
                            }
                        }
                        Spacer(minLength: 0)
                        if !picksFloor { tools }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                } else { Spacer() }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, covered + 12)
        .ignoresSafeArea(edges: .bottom)
        .onChange(of: store.isBusy) { _, busy in if busy { set(open: false) } }
        #if DEBUG
            .onAppear { picksFloor = StationScenes.showsFloors }
        #endif
    }

    private var motion: Animation { still ? .easeOut(duration: 0.15) : .bouncy(duration: 0.35, extraBounce: 0.05) }
    private func set(open: Bool) {
        withAnimation(motion) { picksFloor = open }
    }

    private var head: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundGlassButton("xmark", label: "Close the 3D view", action: close)
            VStack(spacing: 1) {
                Text(store.title).font(.headline).lineLimit(1)
                if let sub { Text(line: sub).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
                if let you = StationSay.you(store.user, in: store.model?.levels ?? []) {
                    Text(line: you.text).font(.caption.weight(.medium)).monospacedDigit()
                        .foregroundStyle(you.sure ? .primary : .secondary).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.vertical, 7)
            .frame(minHeight: RoundGlassButton.size)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            if hasFloors { floors } else { Color.clear.frame(width: RoundGlassButton.size, height: 1) }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var sub: String? {
        guard store.phase == .ready, let m = store.model else { return nil }
        if let r = store.route { return StationSay.summary(r, in: m.levels, layout: store.isLayout) }
        if let id = store.state.floor { return StationSay.level(id, in: m.levels) }
        return store
            .isLayout ? String(localized: "Station layout") : String(localized: "Drag to move, turn with two fingers")
    }

    private var tools: some View {
        VStack(spacing: 10) {
            if let r = store.route, !r.same, settings.settings.firstPerson || store.state.firstPerson {
                RoundGlassButton(
                    store.state.firstPerson ? "eye.fill" : "eye",
                    label: store.state.firstPerson ? "Leave first person" : "Walk it in first person",
                    isOn: store.state.firstPerson
                ) {
                    Haptics.play(.toggle(!store.state.firstPerson))
                    Task { await store.toggleFirstPerson() }
                }
                .glassEffectID("eye", in: glass)
            }
            if store.user.visible {
                RoundGlassButton(
                    store.following ? "location.fill" : "location",
                    label: "Follow my position",
                    isOn: store.following
                ) { Haptics.play(.toggle(!store.following)); store.follow() }
                    .glassEffectID("follow", in: glass)
            }
            RoundGlassButton("viewfinder", label: "Recentre") { Haptics.play(.select); store.controller?.recentre() }
                .glassEffectID("recentre", in: glass)
        }
    }

    // MARK: The floors

    /// The floor shown, or the one you are on; it fans out into all of them.
    private var floors: some View {
        Button { set(open: !picksFloor) } label: {
            Group {
                if !picksFloor, let id = store.state.floor ?? store.floors.first(where: { store.isHere($0.id) })?.id {
                    FloorTag(store: store, id: id)
                } else {
                    Image(systemName: picksFloor ? "chevron.up" : "square.3.layers.3d").font(.system(
                        size: 18,
                        weight: .medium
                    )).contentTransition(.symbolEffect(.replace))
                }
            }
            .foregroundStyle(Color.primary)
            .frame(width: RoundGlassButton.size, height: RoundGlassButton.size)
            .contentShape(Circle())
        }
        .buttonStyle(.feltPlain)
        .contrastEdge(Circle())
        .glassEffect(.regular.interactive(), in: .circle)
        .glassEffectID("floors", in: glass)
        .accessibilityLabel(picksFloor ? Text("Close") : Text("Floors"))
        .accessibilityValue(store.state.floor.map { SignedNumber.spoken(StationSay.level(
            $0,
            in: store.model?.levels ?? []
        )) } ?? "")
    }

    /// The floors the way uses (without one, all), the uppermost first, each with its name. A tap lifts away what is above; another shows
    /// the whole again.
    private var fan: some View {
        VStack(alignment: .trailing, spacing: 10) {
            ForEach(store.floors) { l in
                let on = store.state.floor == l.id, pick = { Haptics.play(.select); store.show(floor: l.id) }
                line("floor \(l.id)", Text(StationRouter.placeName(l.name)), action: pick) {
                    Button(action: pick) { FloorTag(store: store, id: l.id) }
                        .buttonStyle(.feltPlain)
                        .accessibilityLabel(SignedNumber.spoken(StationSay.level(l.id, in: store.model?.levels ?? [])))
                        .accessibilityValue(store.isHere(l.id) ? Text("You are here") : Text(verbatim: ""))
                        .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            if store.route != nil {
                let all: () -> Void = { Haptics.play(.select); Task { await store.toggleAll() } }
                line("all", Text("Whole station"), action: all) {
                    Button(action: all) {
                        Image(systemName: "square.3.layers.3d").font(.system(size: 18, weight: .medium))
                            .foregroundStyle(store.showsAll ? Palette.accentInk : Color.primary)
                            .frame(width: RoundGlassButton.size, height: RoundGlassButton.size)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.feltPlain)
                    .accessibilityLabel("Show the whole station")
                    .accessibilityAddTraits(store.showsAll ? .isSelected : [])
                }
            }
            if store.hasBuildings, !store.state.firstPerson {
                let houses: () -> Void = { Haptics.play(.select); Task { await store.toggleBuildings() } }
                line("buildings", Text("Buildings"), action: houses) {
                    Button(action: houses) {
                        Image(systemName: "building.2").font(.system(size: 18, weight: .medium))
                            .foregroundStyle(store.showsBuildings ? Palette.accentInk : Color.primary)
                            .frame(width: RoundGlassButton.size, height: RoundGlassButton.size)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.feltPlain)
                    .accessibilityLabel("Buildings")
                    .accessibilityAddTraits(store.showsBuildings ? .isSelected : [])
                }
            }
        }
    }

    /// One line of the fan: its word on a small piece of glass, and its round button.
    private func line(_ id: String, _ word: Text, action: @escaping () -> Void,
                      @ViewBuilder button: () -> some View) -> some View
    {
        HStack(spacing: 10) {
            Button(action: action) {
                word.font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 40)
                    .contrastEdge(Capsule())
                    .glassEffect(.regular.interactive(), in: .capsule)
            }
            .buttonStyle(PressFade())
            .accessibilityHidden(true)
            .glassEffectID(id + " word", in: glass)
            button()
                .contrastEdge(Circle())
                .glassEffect(.regular.interactive(), in: .circle)
                .glassEffectID(id, in: glass)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

/// A floor's number. Filled where it is chosen; ringed where you are, and how sure that is fills it from below.
private struct FloorTag: View {
    let store: Station3DStore
    let id: Double

    var body: some View {
        let on = store.state.floor == id, p = store.user.visible ? store.user.levelProbs[id] ?? 0 : 0
        Text((store.model?.levels ?? []).tag(id))
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(on ? Palette.onAccent : .primary)
            .frame(width: 40, height: 40)
            .background {
                Circle().fill(on ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.clear))
                if !on, p > 0.03 { Rectangle().fill(Palette.accent.opacity(0.2)).frame(height: 40 * p).frame(
                    maxHeight: .infinity,
                    alignment: .bottom
                ).clipShape(Circle()) }
                if store
                    .isHere(id)
                {
                    Circle().strokeBorder(on ? Palette.onAccent : Palette.accent, lineWidth: 1.5).padding(on ? 2 : 0)
                }
            }
            .frame(width: RoundGlassButton.size, height: RoundGlassButton.size)
            .contentShape(Circle())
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
        .accessibilityValue("now at \(lift.now), to \(lift.to)")
    }
}

extension Station3DStore {
    var floors: [Station3D.Level] { model?.floors(of: route) ?? [] }
    func isHere(_ id: Double) -> Bool {
        user.visible && user.level.flatMap { model?.levels.floor(of: $0) } == id
    }
}
