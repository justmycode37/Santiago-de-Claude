import SwiftUI

/// The card under the station: what to do now with its buttons, and under that the trains, the steps or "Find your way".
struct Station3DCard: View {
    let store: Station3DStore
    @Binding var rest: Station3DRest
    @Binding var height: CGFloat
    /// Its height where only what to do now is seen.
    @Binding var lowest: CGFloat
    /// The height of the screen.
    let screen: CGFloat
    let done: () -> Void

    @State private var guide: CGFloat = 170
    @State private var safeBottom: CGFloat = 34
    /// (a detent's height is counted from above the home indicator)
    private var low: CGFloat { max(96, guide - safeBottom) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, 20)
                .padding(.bottom, 24 + safeBottom)
                .frame(maxWidth: .infinity, alignment: .leading)
                // (at its lowest the card ends with the buttons: nothing of what follows is seen under them)
                .opacity(min(1, max(0, (height - guide - 12) / 40)))
        }
        .scrollBounceBehavior(.basedOnSize)
        .softEdges()
        .safeAreaBar(edge: .top, spacing: 0) {
            Station3DGuide(store: store, done: done)
                .padding(.horizontal, 20)
                .padding(.top, 26)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: {
                    (guide, lowest) = ($0, $0)
                }
        }
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(edges: .bottom)
        .onGeometryChange(for: [CGFloat].self) { [$0.size.height, $0.safeAreaInsets.bottom] } action: {
            height = $0[0] + $0[1]; safeBottom = $0[1]
        }
        .presentationDetents([.height(low), .half, .large], selection: Binding(
            get: { rest.detent(low: low) },
            set: { d in
                let to: Station3DRest = d == .large ? .large : d == .half ? .half : .low
                if to != rest { Haptics.answer(.snap) }
                rest = to
            }
        ))
        .presentationBackgroundInteraction(.enabled(upThrough: low > screen * 0.45 ? .height(low) : .half))
        .presentationContentInteraction(.resizes)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled()
        .onChange(of: store.state.step) { _, i in
            if let i, let r = store.route,
               r.steps.indices.contains(i) { AccessibilityNotification.Announcement(r.steps[i].text).post() }
        }
    }

    @ViewBuilder private var content: some View {
        if let r = store.route {
            if store.state
                .firstPerson
            {
                Note("First person, at true heights. The walls are drawn from the edges of the floors: schematic.")
            }
            if let n = StationSay.notice(r) { Notice(text: n).padding(.bottom, 8) }
        }
        if !store.rides.isEmpty {
            Station3DTrains(store: store)
        }
        if let r = store.route {
            SheetHeading("Steps")
            ForEach(Array(r.steps.enumerated()), id: \.offset) { i, s in
                StepRow(step: s, isOn: store.state.step == i) {
                    Haptics.play(.select)
                    rest = rest == .large ? .half : rest
                    store.controller?.go(to: i)
                }
            }
        } else if store.picks {
            Station3DPicker(store: store) { rest = .low }
        }
        if let note = store.model?.layoutNote { Note(note) }
        ForEach(store.announcements, id: \.self) { Note($0) }
        if !store.sources.isEmpty { Text(line: store.sources).font(.caption2).foregroundStyle(Palette.small).padding(
            .top,
            14
        ) }
    }

    private struct Note: View {
        let text: Text
        init(_ s: LocalizedStringKey) {
            text = Text(s)
        }
        init(_ s: String) {
            text = Text(line: s)
        }
        var body: some View { text.font(.footnote).foregroundStyle(.secondary).padding(.vertical, 6) }
    }
}

// MARK: - What to do now

private struct Station3DGuide: View {
    let store: Station3DStore
    let done: () -> Void
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .subheadline) private var glyph: CGFloat = 14

    var body: some View {
        if let r = store.route, let i = store.state.step, r.steps.indices.contains(i) {
            step(r, i)
        } else if let id = store.state.floor, let levels = store.model?.levels {
            VStack(alignment: .leading, spacing: 4) {
                title(Text(StationSay.level(id, in: levels)))
                sub(Text("The floors above are lifted away."))
                HStack(spacing: 10) {
                    if store.route != nil {
                        start
                        BarButton("Whole way") { Haptics.play(.select); store.controller?.showWhole() }
                    } else {
                        BarButton("Whole station") { Haptics.play(.select); store.controller?.showWhole() }
                    }
                }
                .padding(.top, 10)
            }
        } else if let r = store.route { whole(r) } else if store.picks { find } else { nothing }
    }

    private func title(_ t: Text) -> some View {
        t.font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
    private func sub(_ t: Text) -> some View {
        t.font(.subheadline).foregroundStyle(.secondary).fixedSize(
            horizontal: false,
            vertical: true
        )
    }

    private var start: some View {
        BarButton("Start", prominent: true) { Haptics.play(.select); store.controller?.go(to: 0) }
    }
    private var play: some View {
        BarIcon(
            store.state.playing ? "pause.fill" : "play.fill",
            label: store.state.playing ? "Pause the play-through" : "Play the way through"
        ) { Haptics.play(.select); store.play() }
    }

    private func whole(_ r: StationRouter.Route) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            title(Text(StationSay.title(
                r,
                station: store.title,
                layout: store.isLayout,
                picked: store.picked?.said,
                label: store.request.to?.label
            )))
            lead
            let changes = StationSay.changesOfFloor(r, in: store.model?.levels ?? [])
            if !changes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        ForEach(Array(changes.enumerated()), id: \.offset) { _, s in
                            Label { Text(StationSay.change(s, in: store.model?.levels ?? [])) } icon: { StepGlyph(
                                name: StationSay.symbol(s),
                                size: glyph
                            ) }
                            .font(.subheadline).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
                        }
                    }
                }
                .scrollClipDisabled()
            }
            HStack(spacing: 10) {
                start
                if store.canPickOther { BarButton("Other way") { store.otherWay() } }
                if !r.same { play }
            }
        }
    }

    /// The coach to use, where the way leads to it.
    @ViewBuilder private var lead: some View {
        if let ride = store.rides.first(where: { $0.isBoarding && !$0.hidden }), let l = store.say(ride).lead {
            Text(line: l).font(.subheadline.weight(.medium))
        }
    }

    private func step(_ r: StationRouter.Route, _ i: Int) -> some View {
        let s = r.steps[i], last = i == r.steps.count - 1
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                StepSign(step: s, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.text).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                    Text(line: StationSay.step(i, of: r, in: store.model?.levels ?? [])).font(.subheadline)
                        .foregroundStyle(.secondary).monospacedDigit()
                    if last { lead.padding(.top, 2) }
                    else {
                        Text("Then: \(r.steps[i + 1].text)").font(.footnote).foregroundStyle(.secondary)
                            .lineLimit(type.isAccessibilitySize ? 2 : 1).padding(
                                .top,
                                2
                            )
                    }
                }
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 10) {
                BarIcon("chevron.backward", label: "Previous step") {
                    Haptics.play(.select); store.controller?.previous()
                }
                if last { BarButton("Done", prominent: true, action: done) }
                else { BarButton("Next", prominent: true) { Haptics.play(.select); store.controller?.next() } }
                if !last || store.state.playing { play }
            }
        }
    }

    private var find: some View {
        VStack(alignment: .leading, spacing: 8) {
            title(Text("Find your way"))
            HStack {
                if !type.isAccessibilitySize {
                    Text("From").foregroundStyle(.secondary)
                    Spacer()
                }
                Menu {
                    Picker(
                        "From",
                        selection: Binding(
                            get: { store.start?.id ?? "" },
                            set: { Haptics.play(.select); store.choose(start: $0) }
                        )
                    ) {
                        ForEach(store.starts) { Text($0.name).tag($0.id) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(store.start?.name ?? "").lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                    }
                    .foregroundStyle(Palette.accentInk).fontWeight(.medium)
                }
                .accessibilityLabel("From")
                .accessibilityValue(store.start?.name ?? "")
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(.fill.tertiary, in: Capsule())
            if let n = store.pickNote { Text(n).font(.subheadline).foregroundStyle(.secondary).fixedSize(
                horizontal: false,
                vertical: true
            ) }
        }
    }

    private var nothing: some View {
        VStack(alignment: .leading, spacing: 4) {
            if store.isLayout {
                title(Text(store.title))
                sub(store
                    .hasJourneyWalk ? Text("No mapped walking path is available for this part of the journey.") :
                    Text("Station layout"))
            } else if store.request.from != nil, store.request.to != nil {
                title(Text("No way found inside the station for this walk."))
                sub(Text("Its steps are in the journey."))
            } else { title(Text(store.title)) }
        }
    }
}

/// A wide button of the card's bar.
private struct BarButton: View {
    let title: LocalizedStringKey
    var prominent = false
    let action: () -> Void
    init(_ title: LocalizedStringKey, prominent: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.prominent = prominent; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(prominent ? Palette.onAccent : Palette.accentInk)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(prominent ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.fill.tertiary), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressFade())
    }
}

private struct BarIcon: View {
    let symbol: String
    let label: LocalizedStringKey
    let action: () -> Void
    init(_ symbol: String, label: LocalizedStringKey, action: @escaping () -> Void) {
        self.symbol = symbol; self.label = label; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(Palette.accentInk)
                .frame(width: 48, height: 48)
                .background(.fill.tertiary, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressFade())
        .accessibilityLabel(label)
    }
}

// MARK: - The steps

/// What to do at a step, as a plain symbol.
private struct StepSign: View {
    let step: StationRouter.Step
    let isOn: Bool
    @ScaledMetric private var size: CGFloat

    init(step: StationRouter.Step, size: CGFloat, isOn: Bool = false) {
        self.step = step; self.isOn = isOn; _size = ScaledMetric(
            wrappedValue: size,
            relativeTo: .headline
        )
    }

    var body: some View {
        let size = min(size, 44)
        StepGlyph(name: StationSay.symbol(step), size: size)
            .foregroundStyle(isOn ? AnyShapeStyle(Palette.accentInk) : AnyShapeStyle(.primary))
            .frame(width: size * 1.4, height: size * 1.4)
            .accessibilityHidden(true)
    }
}

private struct StepGlyph: View {
    let name: String
    let size: CGFloat

    var body: some View {
        if StationGlyph.isDrawn(name) {
            Path(StationGlyph.escalator(down: name == StationGlyph.escalatorDown, side: size * 1.2))
                .stroke(style: StrokeStyle(lineWidth: size * 0.1, lineCap: .round, lineJoin: .round))
                .frame(width: size * 1.2, height: size * 1.2)
        } else { Image(systemName: name).font(.system(size: size, weight: size > 24 ? .light : .regular)) }
    }
}

private struct StepRow: View {
    let step: StationRouter.Step
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                StepSign(step: step, size: 20, isOn: isOn)
                VStack(alignment: .leading, spacing: 1) {
                    Text(step.text).font(.body.weight(isOn ? .semibold : .regular)).foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                    if step.len > 0 { Text("\(step.len) m").font(.subheadline).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 11)
        }
        .buttonStyle(.row)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Side by side, and on the next line what has no room.
struct FlowRow: Layout {
    var spacing: CGFloat = 8

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.init(width: width, height: nil))
            if x > 0, x + s.width > width { (x, y, line) = (0, y + line + spacing * 0.6, 0) }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: s))
            widest = max(widest, x + s.width)
            x += s.width + spacing
            line = max(line, s.height)
        }
        return (frames, CGSize(width: widest, height: y + line))
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        rows(
            proposal.width ?? .infinity,
            subviews
        ).size
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, f) in zip(subviews, rows(b.width, subviews).frames) { v.place(
            at: CGPoint(x: b.minX + f.minX, y: b.minY + f.minY),
            proposal: .init(f.size)
        ) }
    }
}

// MARK: - Find your way

private struct Station3DPicker: View {
    let store: Station3DStore
    let chosen: () -> Void

    var body: some View {
        let groups = store.choices?.goals(from: store.start?.id) ?? []
        VStack(alignment: .leading, spacing: 4) {
            ForEach(groups) { g in
                Text(g.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 12)
                    .accessibilityAddTraits(.isHeader)
                FlowRow(spacing: 8) {
                    ForEach(g.goals) { goal in
                        Button {
                            Haptics
                                .play(.select); Task {
                                    await store.go(to: goal); if store.route != nil { chosen() }
                                    else { Haptics.play(.warning) }
                                }
                        } label: {
                            Text(line: goal.title).frame(minWidth: 20)
                        }
                        .buttonStyle(.chip())
                        .accessibilityLabel(goal.spoken)
                    }
                }
            }
        }
    }
}
