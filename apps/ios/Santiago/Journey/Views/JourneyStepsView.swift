import SwiftUI

/// A step of the journey the map looks at, and one of its directions.
struct StepFocus: Equatable {
    var step: Int
    var direction: Int?
    /// The boarding point rather than the whole ride.
    var platform = false
}

/// Where a list goes to show a step.
nonisolated struct StepAnchor: Hashable { var step: Int }

/// The journey from top to bottom (`buildBody` of apps/web/src/app/sheet-content.ts): places, walks, changes and rides on one rail, with their
/// live times and platforms. What is long is folded.
struct JourneyStepsView: View {
    @Environment(AppModel.self) private var app
    let timeline: JourneyTimeline
    let context: SheetContext
    /// What an add-on covers of the trip, before the journey and after it.
    let before: TripPart?
    let after: TripPart?
    @Binding var focus: StepFocus?
    /// The step the traveller is on, while the journey is followed: those before it are behind them.
    var current: Int?
    /// What is behind them is there without asking.
    var showsPassed = false
    /// Told where in the list a step begins, and again whenever what is over it has become higher or lower.
    var moved: ((_ step: Int, _ y: CGFloat) -> Void)?
    /// The list's own space, for that.
    nonisolated static let space = "journey-steps"

    /// What is unfolded: "stops-2-0", "board-2", "ways-2", "walk-1", "change-1".
    @State private var open: Set<String> = []

    init(
        timeline: JourneyTimeline,
        context: SheetContext,
        before: TripPart? = nil,
        after: TripPart? = nil,
        focus: Binding<StepFocus?>,
        current: Int? = nil,
        showsPassed: Bool = false,
        moved: ((_ step: Int, _ y: CGFloat) -> Void)? = nil
    ) {
        (self.timeline, self.context, self.before, self.after, self.current) = (
            timeline,
            context,
            before,
            after,
            current
        )
        (self.showsPassed, self.moved) = (showsPassed, moved)
        _focus = focus
        #if DEBUG
            _open = State(initialValue: JourneyScenes.unfolded)
        #endif
    }

    var body: some View {
        let allowsFormation = app.journeys.publicAccess(timeline.journey).allowsFormation
        let ladders = Set(timeline.steps.indices.filter { open.contains("change-\($0)") }), items = timeline.items(
            context,
            open: ladders
        )
        VStack(alignment: .leading, spacing: 0) {
            let passed = items.firstIndex { step($0).map { $0 >= current ?? 0 } ?? false } ?? items.count,
                shown = open.contains("passed") || showsPassed ? 0 : current == nil ? 0 : min(
                    passed,
                    items.count - 1
                )
            if let current, current > 0, passed > 0, !showsPassed {
                Expander(
                    key: "passed",
                    text: Text(open.contains("passed") ? "Hide what is behind you" : "Show what is behind you"),
                    open: $open
                ).padding(.bottom, 6)
            }
            let strengths = items.map { isAside($0) ? RailFade.aside : 1 }, isLooking = focus != nil
            let fade = { RailFade(
                $0,
                of: strengths,
                from: shown,
                before: before.map { _ in isLooking || current ?? 0 > 0 ? RailFade.aside : 1 },
                after: after.map { _ in isLooking ? RailFade.aside : 1 }
            ) }
            if let before, shown == 0 { TripPartRows(part: before, side: .start).environment(\.railFade, fade(-1)) }
            ForEach(Array(items.enumerated().dropFirst(shown)), id: \.offset) { n, item in
                // (what is behind them is not shown: the line begins at the first row's mark)
                let above = n > shown ? rail(items[n - 1], leaving: true) : n == 0 && before != nil ? TripPartRows
                    .rail : nil
                let below = n + 1 < items.count ? rail(items[n + 1], leaving: false) : after != nil ? TripPartRows
                    .rail : nil
                Group {
                    switch item {
                    case .place(let p): PlaceStep(
                            place: p,
                            isEnd: p.kind == .from ? before == nil : p.kind == .to ? after == nil : false,
                            above: above,
                            below: below
                        )
                    case .walk(let w): WalkStep(item: w, focus: $focus, open: $open)
                    case .ladder(let l): LadderStep(item: l, begins: n == shown, focus: $focus, open: $open)
                    case .ride(let r): RideStep(
                            item: r,
                            vehicle: timeline.vehicle(ofRide: r.ride, now: context.now),
                            coaches: CoachQuery(timeline, ride: r.ride, allowsFormation: allowsFormation),
                            above: above,
                            below: below,
                            focus: $focus,
                            open: $open
                        )
                    }
                }
                .environment(\.railFade, fade(n))
                .background(alignment: .top) {
                    if let a = anchor(n, in: items) { place(a)
                    }
                } // (behind it: an id of its own would make the row anew)
                .accessibilityAddTraits(step(item) != nil && step(item) == current ? .isSelected : [])
            }
            if let after { TripPartRows(part: after, side: .end).environment(\.railFade, fade(items.count)) }
        }
        .animation(.snappy(duration: 0.25), value: open)
    }

    @ViewBuilder private func place(_ a: StepAnchor) -> some View {
        let line = Color.clear.frame(height: 1).id(a)
        if let moved {
            line.onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.space)).minY } action: { moved(
                a.step,
                $0
            ) }
        } else { line }
    }
    /// The first row of a step is where the list goes for it.
    private func anchor(_ n: Int, in items: [SheetItem]) -> StepAnchor? {
        guard let s = step(items[n]), items.firstIndex(where: { step($0) == s }) == n else { return nil }
        return StepAnchor(step: s)
    }

    private func isAside(_ item: SheetItem) -> Bool {
        let i = step(item)
        if let focus { return i != focus.step }
        guard let current else { return false }
        return i.map { $0 < current } ?? (item.isStart && current > 0)
    }
    private func step(_ item: SheetItem) -> Int? {
        switch item {
        case .place: return nil
        case .walk(let w): return w.step
        case .ladder(let l): return l.step
        case .ride(let r): return r.step
        }
    }

    /// What runs into the row after an item, or out of the one before.
    private func rail(_ item: SheetItem, leaving: Bool) -> Rail? {
        switch item {
        case .place: return nil
        case .walk: return .walk
        case .ladder: return nil
        case .ride(let r):
            let line = leaving ? r.parts.last?.line ?? r.line : r.line
            return .line(Rail.ink(line, isCancelled: r.isCancelled))
        }
    }
}

private extension SheetItem {
    var isStart: Bool { if case .place(let p) = self { return p.kind == .from }; return false }
}

// MARK: - Pieces

/// An add-on's part of the trip ("Ski down to Furi") as a step, with the trip's own end.
struct TripPartRows: View {
    let part: TripPart
    let side: TripSide

    /// The way of it, which runs into the journey's first place or out of its last.
    static let rail: Rail = .line(Palette.accent)
    private var rail: Rail { Self.rail }

    var body: some View {
        if side == .start { place(.from, above: nil, below: rail) }
        RailRow(
            above: part.place != nil || side == .end ? rail : nil,
            below: part.place != nil || side == .start ? rail : nil,
            ring: RailRing(size: CGSize(width: 24, height: 24), ground: Palette.accent, symbol: part.symbol),
            isFirst: side == .end || part.place == nil,
            isLast: side == .start || part.place == nil
        ) {
            if let duration = part.duration { RailTime(clock: duration) }
        } mark: {} content: {
            Button { part.open() } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: part.title).font(.headline).multilineTextAlignment(.leading)
                    if !part.detail
                        .isEmpty
                    {
                        Text(verbatim: part.detail).font(.subheadline).foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressFade())
            .accessibilityHint(Text("Shows the way on the map"))
            if let note = part.note { Text(verbatim: note).font(.subheadline).foregroundStyle(.secondary) }
            ForEach(part.steps) { s in
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: s.title).font(.subheadline)
                    PartsText([s.what == s.title ? "" : s.what, s.detail].filter { !$0.isEmpty }
                        .joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.top, 3)
                .accessibilityElement(children: .combine)
            }
        }
        if side == .end { place(.to, above: rail, below: nil) }
    }

    @ViewBuilder private func place(_ kind: SheetPlace.Kind, above: Rail?, below: Rail?) -> some View {
        if let p = part.place { PlaceStep(
            place: SheetPlace(kind: kind, clock: SwissTime.clock(UInt32(max(0, p.time.timeIntervalSince1970))),
                              name: p.name),
            isEnd: true,
            above: above,
            below: below,
            isFirst: kind == .from,
            isLast: kind == .to
        ) }
    }
}

private struct PlaceStep: View {
    let place: SheetPlace
    /// The trip's own start or destination; else a place on the way.
    let isEnd: Bool
    let above: Rail?
    let below: Rail?
    /// (in an add-on's part it is one of the part's rows)
    var isFirst = true, isLast = true

    private var ring: RailRing {
        switch isEnd ? place.kind : .via {
        case .from: RailRing(size: CGSize(width: 16, height: 16), edge: .primary, width: 4)
        case .via: RailRing(size: CGSize(width: 14, height: 14), edge: .secondary)
        case .to: RailRing(size: CGSize(width: 17, height: 23)) // (the room of the pin)
        }
    }

    var body: some View {
        RailRow(above: above, below: below, ring: ring, isFirst: isFirst, isLast: isLast) {
            RailTime(clock: place.clock, strong: true)
        } mark: {
            if isEnd, place.kind == .to { SantiagoPin().frame(width: 17, height: 23) }
        } content: {
            Text(verbatim: place.name).font(.headline).fixedSize(horizontal: false, vertical: true)
            if let note = place.note { Text(verbatim: note).font(.subheadline).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Unfolds what follows it.
private struct Expander: View {
    let key: String
    let text: Text
    @Binding var open: Set<String>

    var body: some View {
        let isOpen = open.contains(key)
        Button { if isOpen { open.remove(key) } else { open.insert(key) } } label: {
            HStack(spacing: 5) {
                text.multilineTextAlignment(.leading)
                Image(systemName: "chevron.down").imageScale(.small).fontWeight(.semibold)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
            }
            .font(.subheadline)
            .foregroundStyle(Palette.accentInk)
            .frame(minHeight: 36)
            .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.words)
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
    }
}

/// "Step-free", "Level −1", "Sectors A–D": plain words, beside others.
private struct Tag: View {
    let text: String
    var symbol: String?
    var color: Color?

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(line: text)
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(color.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
    }
}

/// Puts a step on the map, or the whole journey again.
private func toggle(_ step: Int, _ focus: Binding<StepFocus?>) {
    Haptics.play(.select)
    focus.wrappedValue = focus.wrappedValue?.step == step && focus.wrappedValue?.direction == nil && focus.wrappedValue?
        .platform != true ? nil : StepFocus(step: step)
}

// MARK: - Walks

private struct WalkStep: View {
    let item: WalkItem
    @Binding var focus: StepFocus?
    @Binding var open: Set<String>

    var body: some View {
        RailRow(above: .walk, below: .walk, isFirst: true, isLast: true) {
            Text(verbatim: item.duration).font(.footnote).foregroundStyle(.secondary).monospacedDigit().fixedSize()
        } mark: {
            Image(systemName: item.samePlatform ? "arrow.triangle.swap" : "figure.walk")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.primary)
        } content: {
            Button { toggle(item.step, $focus) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.target.isEmpty ? item.lead : "\(item.lead) \(item.target)")
                        .font(.body.weight(.semibold)).fixedSize(
                            horizontal: false,
                            vertical: true
                        )
                    if !item.meta.isEmpty || item.stepFree {
                        WrapLayout(spacing: 12, lineSpacing: 3) {
                            if !item.meta
                                .isEmpty
                            {
                                PartsText(item.meta.joined(separator: " · ")).font(.subheadline)
                                    .foregroundStyle(.secondary).fixedSize(
                                        horizontal: false,
                                        vertical: true
                                    )
                            }
                            if item.stepFree { Tag(
                                text: String(localized: "Step-free"),
                                symbol: "figure.roll",
                                color: Palette.live
                            ) }
                        }
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressFade())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: item.spoken))
            .accessibilityHint("Shows it on the map")
            .accessibilityAddTraits(.isButton)
            if let s = item.spare { SpareLineView(spare: s) }
            if let s = item.onward { SpareLineView(spare: s) }
            ForEach(Array(item.notes.enumerated()), id: \.offset) { StepNoteView(note: $1) }
            if let s = item.overMaximum { SpareLineView(spare: s) }
            WalkExtras(step: item.step, directions: item.directions, focus: $focus, open: $open)
        }
    }
}

/// Under a walk or a change: the station in 3D, and the way turn by turn.
private struct WalkExtras: View {
    let step: Int
    let directions: [WalkDirection]
    @Binding var focus: StepFocus?
    @Binding var open: Set<String>

    @Environment(JourneyStore.self) private var store

    private var isOpen: Bool { open.contains("walk-\(step)") || (focus?.step == step && focus?.direction != nil) }

    var body: some View {
        StationStepButton(step: step)
        if directions.count > 1 {
            Expander(
                key: "walk-\(step)",
                text: Text(isOpen ? "Hide directions" : "Walking directions (\(directions.count))"),
                open: Binding(
                    get: { isOpen ? open.union(["walk-\(step)"]) : open },
                    set: { open = $0; if !$0.contains("walk-\(step)"), focus?.step == step { focus = nil } }
                )
            )
            if isOpen {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(directions.enumerated()), id: \.offset) { n, d in
                        let isOn = focus?.step == step && focus?.direction == n
                        Button { Haptics.play(.select); focus = StepFocus(step: step, direction: n) } label: {
                            DirectionLabel(
                                direction: d,
                                isOn: isOn
                            )
                        }
                        .buttonStyle(PressFade())
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
                if let n = focus?.direction, focus?.step == step { stepper(n) }
            }
        }
    }

    private func stepper(_ n: Int) -> some View {
        HStack(spacing: 4) {
            Button { Haptics.play(.select); focus?.direction = n - 1 } label: {
                Image(systemName: "chevron.backward").frame(
                    width: 44,
                    height: 44
                ).contentShape(Rectangle())
            }
            .disabled(n <= 0)
            .accessibilityLabel("Previous direction")
            Text("\(n + 1) of \(directions.count)").monospacedDigit().contentTransition(.numericText())
            Button { Haptics.play(.select); focus?.direction = n + 1 } label: {
                Image(systemName: "chevron.forward").frame(
                    width: 44,
                    height: 44
                ).contentShape(Rectangle())
            }
            .disabled(n + 1 >= directions.count)
            .accessibilityLabel("Next direction")
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Palette.accentInk)
        .background(.fill.tertiary, in: Capsule())
        .padding(.vertical, 4)
    }
}

private struct DirectionLabel: View {
    let direction: WalkDirection
    let isOn: Bool
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        // (the levels under the words with very large text)
        let layout = size
            .isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(
                alignment: .firstTextBaseline,
                spacing: 10
            ))
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).font(.subheadline).foregroundStyle(isOn ? Palette.accentInk : .secondary)
                .frame(minWidth: 22).accessibilityHidden(true)
            layout {
                Text(verbatim: WalkWords.local(direction.text)).font(.subheadline.weight(isOn ? .semibold : .regular))
                    .multilineTextAlignment(.leading).fixedSize(
                        horizontal: false,
                        vertical: true
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let a = direction.from,
                   let b = direction
                       .to
                {
                    Tag(text: "\(QuayText.level(Float(a))) → \(QuayText.level(Float(b)))").fixedSize()
                        .accessibilityLabel(
                            Text(
                                "Level \(QuayText.level(Float(a), isRightToLeft: false)) to \(QuayText.level(Float(b), isRightToLeft: false))"
                            )
                        )
                }
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
        .background {
            if isOn { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.accent.opacity(0.12)) }
        }
        .padding(.horizontal, -8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch direction.connector {
        case "lift": return "arrow.up.arrow.down.square"
        case "escalator", "ramp": return direction.kind == .stairsUp ? "arrow.up.right" : "arrow.down.right"
        default: break
        }
        switch direction.kind {
        case .depart: return "figure.walk.departure"
        case .walk: return "figure.walk"
        case .stairsUp, .stairsDown: return "figure.stairs"
        case .arrive: return "mappin.circle.fill"
        }
    }
}

// MARK: - A change that works at several stops

private struct LadderStep: View {
    let item: LadderItem
    /// The ride before it is not shown.
    let begins: Bool
    @Binding var focus: StepFocus?
    @Binding var open: Set<String>

    var body: some View {
        let a = Rail.ink(item.from, isCancelled: item.fromCancelled), b = Rail.ink(
            item.to,
            isCancelled: item.toCancelled
        )
        RailRow(above: .line(a), below: .line(a), begins: begins, isFirst: true) {} mark: {} content: {
            Button { toggle(item.step, $focus) } label: {
                WrapLayout(spacing: 6, lineSpacing: 4) {
                    Text("Change to").fontWeight(.semibold)
                    LineBadge(item.to)
                    Text(line: "→ \(item.headsign)").fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressFade())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Change to \("\(item.to.mode.word) \(item.to.label)") to \(item.headsign)"))
            .accessibilityHint("Shows it on the map")
            .accessibilityAddTraits(.isButton)
            if !item.features.isEmpty || item.stepFree {
                WrapLayout(spacing: 12, lineSpacing: 3) {
                    if !item.features
                        .isEmpty
                    {
                        Text(verbatim: item.features.joined(separator: ", ")).font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if item.stepFree { Tag(
                        text: String(localized: "Step-free"),
                        symbol: "figure.roll",
                        color: Palette.live
                    ) }
                }
            }
            if let w = item.warning, !item.warnsAtStop { SpareLineView(spare: w) }
            ForEach(Array(item.notes.enumerated()), id: \.offset) { StepNoteView(note: $1) }
            WalkExtras(step: item.step, directions: item.directions, focus: $focus, open: $open)
        }
        ForEach(Array(item.rows.enumerated()), id: \.offset) { n, row in
            let isLast = n == item.rows.count - 1
            let lanes = Rail.lanes(from: isLast && item.endsHere ? nil : a, to: b)
            switch row {
            case .stop(let s): stop(s, above: .lanes(from: a, to: n == 0 ? nil : b), below: lanes, a, b)
            case .passed(let name, let note):
                RailRow(above: .lanes(from: a, to: b), below: .lanes(from: a, to: b), padding: 4) {} mark: {} content: {
                    WrapLayout(spacing: 6, lineSpacing: 2) {
                        Text(verbatim: name); Text(verbatim: note).foregroundStyle(.secondary)
                    }.font(.footnote)
                        .foregroundStyle(.secondary)
                }
            case .fold(_, let text):
                RailRow(above: .lanes(from: a, to: b), below: lanes, padding: 0) {} mark: {} content: {
                    Expander(key: "change-\(item.step)", text: Text(verbatim: text), open: $open)
                }
            }
        }
        RailRow(
            above: .swing(from: item.endsHere ? nil : a, to: b),
            below: .swing(from: item.endsHere ? nil : a, to: b),
            padding: 4,
            isLast: true
        ) {} mark: {} content: {
            Text("\(item.tail) \(Text(verbatim: item.tailName).fontWeight(.medium))").font(.footnote)
                .foregroundStyle(.secondary).fixedSize(
                    horizontal: false,
                    vertical: true
                )
        }
    }

    private func stop(_ s: LadderItem.Stop, above: Rail, below: Rail, _ a: Color, _ b: Color) -> some View {
        // the way across, from the one line to the other
        let ring = RailRing(
            size: CGSize(width: s.works ? 32 : 14, height: 16),
            x: s.works ? 7 : 0,
            edge: s.works && s.planned ? Palette.accentInk : .secondary,
            width: s.planned ? 3 : 2,
            dash: s.walk == nil ? [] : [3, 2],
            ground: Color(light: 0xFFFFFF, dark: 0x212121),
            opens: true
        )
        return RailRow(above: above, below: below, padding: 6, ring: ring, faint: s.works ? 1 : 0.65) {
            RailTime(clock: s.clock, strong: s.planned)
        } mark: {} content: {
            WrapLayout(spacing: 6, lineSpacing: 2) {
                Text(verbatim: s.name).fontWeight(s.planned ? .semibold : .regular).fixedSize(
                    horizontal: false,
                    vertical: true
                )
                if s.planned { Tag(text: String(localized: "Planned"), color: Palette.accentInk) }
            }
            .font(s.planned ? .body : .subheadline)
            if let via = s.via { ViaLine(text: via) }
            PartsText([
                s.walk.map { String(localized: "\($0) on foot") },
                s.next,
                s.board.map { String(localized: "from \($0)") },
                s.spare
            ].compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if s.planned, let w = item.warning { SpareLineView(spare: w) }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Rides

private struct RideStep: View {
    let item: RideItem
    let vehicle: String?
    let coaches: CoachQuery?
    let above: Rail?
    let below: Rail?
    @Binding var focus: StepFocus?
    @Binding var open: Set<String>

    @Environment(AppModel.self) private var app

    private func ink(_ line: ShownLine) -> Color {
        Rail.ink(line, isCancelled: item.isCancelled)
    }
    private func rail(_ line: ShownLine) -> Rail {
        .line(ink(line))
    }

    var body: some View {
        let own = rail(item.line)
        board(own)
        RailRow(
            above: own,
            below: own,
            padding: 4,
            isFirst: startsInLadder,
            isLast: item.alight == nil && item.parts.count < 2 && !showsStops(item.parts.first, 0)
        ) {} mark: {} content: { main }
        if let first = item.parts.first { stops(first, 0, own) }
        ForEach(Array(item.parts.enumerated().dropFirst()), id: \.offset) { n, part in turn(part, n) }
        if let a = item.alight { alight(a, rail(item.parts.last?.line ?? item.line)) }
    }

    private var startsInLadder: Bool { if case .ladder = item.board { true } else { false } }
    private func showsStops(_ part: RideItem.Part?,
                            _ n: Int) -> Bool
    {
        part?.stops.isEmpty == false && open.contains("stops-\(item.step)-\(n)")
    }
    /// The ride's last row is one of this part's: it goes on into a ladder.
    private func isLast(_ n: Int) -> Bool {
        item.alight == nil && n == item.parts.count - 1
    }

    // MARK: Getting on

    @ViewBuilder private func board(_ own: Rail) -> some View {
        switch item.board {
        case .ladder: EmptyView()
        case .aboard(let since):
            RailRow(above: nil, below: own, ring: ring, isFirst: true) {
                Text("Now").font(.subheadline.weight(.semibold))
            } mark: {} content: {
                WrapLayout(spacing: 6) { Text("Already on").fontWeight(.semibold); LineBadge(item.line) }
                Text("since \(since)").font(.subheadline).foregroundStyle(.secondary)
                if let via = item.boardVia { ViaLine(text: via) }
            }
            .accessibilityElement(children: .combine)
        case .stop(let time, let name, let platform):
            RailRow(above: above, below: own, ring: ring, isFirst: true) { RailTime(time) } mark: {} content: {
                Button { toggle(item.step, $focus) } label: { StopLine(
                    name: name,
                    platform: platform,
                    via: item.boardVia
                ).wordsReach() }
                    .buttonStyle(PressFade())
                    .accessibilityHint("Shows it on the map")
            }
        }
    }

    private var ring: RailRing { .ride(ink(item.line), item.line.mode.symbol) }

    // MARK: The ride

    @ViewBuilder private var main: some View {
        if let trouble = item.trouble {
            Label { Text(verbatim: trouble) } icon: { Image(systemName: "xmark.octagon.fill") }.labelStyle(TightLabel())
                .font(.body.weight(.semibold)).foregroundStyle(Palette.alert)
        }
        if let vehicle, item.trouble == nil {
            Button { app.open(.vehicle(vehicle)) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    lineTo(item.line, item.headsign)
                    Text("Track live").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.accentInk)
                }
                .rideCard()
            }
            .buttonStyle(PressFade())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Follow \(item.line.label) to \(item.headsign) on the map"))
            .accessibilityAddTraits(.isButton)
        } else { lineTo(item.line, item.headsign).rideCard() }
        if let split = item.split { StepNoteView(note: split) }
        if let stand = item.stand, stand.urgent { standCard(stand) }
        ForEach(
            Array(item.notes.enumerated().filter { n in
                n.element.openedIn.map { !showsStops(item.parts[$0], $0) } ?? true
            }),
            id: \.offset
        ) { StepNoteView(note: $1) }
        if let first = item.parts.first {
            WrapLayout(spacing: 10, lineSpacing: 2) {
                summary(first, 0)
                if item.timetableOnly { Tag(text: String(localized: "Timetable"), symbol: "clock") }
            }
        }
        if let title = item.boardingTitle {
            Expander(key: "board-\(item.step)", text: Text(verbatim: title), open: $open)
            if open.contains("board-\(item.step)") {
                if let stand = item.stand, !stand.urgent { standCard(stand) }
                if item.hasCoaches, let coaches { CoachOrderView(query: coaches) }
            }
        }
        if let ways = item.otherWays { OtherWays(ways: ways, key: "ways-\(item.step)", open: $open) }
    }

    private func lineTo(_ line: ShownLine, _ headsign: String) -> some View {
        LineTo(line: line, headsign: headsign)
    }

    private func standCard(_ s: RideItem.Stand) -> some View {
        Button { Haptics.play(.select); focus = focus == StepFocus(step: item.step, platform: true) ? nil : StepFocus(
            step: item.step,
            platform: true
        ) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    if let side = s.side { Text(verbatim: side).font(.subheadline.weight(.semibold)) }
                    if s.sectors != nil || s.level != nil || s.access != nil {
                        WrapLayout(spacing: 12, lineSpacing: 4) {
                            if let t = s.sectors { Tag(text: t) }
                            if let t = s.level { Tag(text: t) }
                            if let t = s.access { Tag(
                                text: t,
                                symbol: s.accessOK ? "figure.roll" : "exclamationmark.triangle.fill",
                                color: s.accessOK ? Palette.live : Palette.warn
                            ) }
                        }
                    }
                    if let next = s.next {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if let c = s.compass {
                                Image(systemName: "arrow.up").fontWeight(.semibold).rotationEffect(.degrees(c))
                                    .foregroundStyle(Palette.accentInk)
                                    .accessibilityLabel(Text(verbatim: s.compassWord ?? ""))
                            }
                            Text("Then stops at \(Text(verbatim: next).fontWeight(.semibold))")
                        }
                    }
                    if let t = s
                        .changed
                    {
                        Label { Text(verbatim: t) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                            .labelStyle(TightLabel()).foregroundStyle(Palette.alert)
                    }
                    if let t = s
                        .unknown
                    {
                        Label { Text(verbatim: t) } icon: { Image(systemName: "info.circle") }.labelStyle(TightLabel())
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "map").foregroundStyle(Palette.accentInk).accessibilityHidden(true)
            }
            .padding(12)
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressFade())
        .accessibilityHint("Shows it on the map")
    }

    // MARK: The stops

    @ViewBuilder private func summary(_ part: RideItem.Part, _ n: Int) -> some View {
        if part.stops.isEmpty { PartsText(part.summary).font(.subheadline).foregroundStyle(.secondary) }
        else { Expander(key: "stops-\(item.step)-\(n)", text: Text(line: part.summary), open: $open) }
    }

    @ViewBuilder private func stops(_ part: RideItem.Part, _ n: Int, _ rail: Rail) -> some View {
        if open.contains("stops-\(item.step)-\(n)") {
            ForEach(Array(part.stops.enumerated()), id: \.offset) { k, s in
                RailRow(
                    above: rail,
                    below: rail,
                    padding: 3,
                    ring: .dot(s.isVia ? 9 : 6),
                    isLast: isLast(n) && k == part.stops.count - 1
                ) {
                    RailTime(clock: s.clock)
                } mark: {} content: {
                    WrapLayout(spacing: 6, lineSpacing: 2) {
                        Text(verbatim: s.name).strikethrough(s.skipped).fontWeight(s.isVia ? .semibold : .regular)
                            .fixedSize(
                                horizontal: false,
                                vertical: true
                            )
                        if s.isVia { Text("Via").foregroundStyle(.secondary) }
                        if s.onRequest { Text("On request").foregroundStyle(.secondary) }
                    }
                    .font(.subheadline)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(s.skipped ? Text("Not served") : Text(verbatim: ""))
            }
        }
    }

    /// The vehicle goes on as another line, or the train divides.
    @ViewBuilder private func turn(_ part: RideItem.Part, _ n: Int) -> some View {
        let before = rail(item.parts[n - 1].line), own = rail(part.line)
        if let t = part.turn {
            RailRow(above: before, below: own, ring: .ride(ink(part.line), "arrow.down")) { RailTime(t.time)
            } mark: {} content: {
                Text("Stay on board").font(.body.weight(.semibold))
                Text("\(t.text) \(Text(verbatim: t.stop).fontWeight(.semibold))").font(.subheadline)
                    .foregroundStyle(.secondary)
                if let via = t.via { ViaLine(text: via) }
            }
            .accessibilityElement(children: .combine)
        }
        RailRow(above: own, below: own, padding: 4, isLast: isLast(n) && !showsStops(part, n)) {} mark: {} content: {
            lineTo(part.line, part.headsign).rideCard()
            summary(part, n)
        }
        stops(part, n, own)
    }

    // MARK: Getting off

    @ViewBuilder private func alight(_ a: (time: SheetTime?, name: String, platform: QuayInfo),
                                     _ own: Rail) -> some View
    {
        RailRow(above: own, below: own, padding: 0) {} mark: {} content: {
            Text("Get off at").font(.subheadline).foregroundStyle(.secondary).padding(.top, 8)
        }
        .accessibilityHidden(true)
        RailRow(
            above: own,
            below: below,
            padding: 0,
            ring: .stop(ink(item.parts.last?.line ?? item.line)),
            isLast: true
        ) { RailTime(a.time) } mark: {} content: {
            StopLine(name: a.name, platform: a.platform, via: item.alightVia).padding(.bottom, 7)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [
            String(localized: "Get off at \(a.name)"),
            a.time?.clock,
            a.time?.spokenDelay,
            a.platform.spoken,
            item.alightVia
        ].compactMap { $0 }.joined(separator: ", ")))
    }
}

/// "IC 8 → Romanshorn"; with very large text where it goes stands under the badge, with the card's whole width.
struct LineTo: View {
    let line: ShownLine
    let headsign: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize
            .isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(
                alignment: .firstTextBaseline,
                spacing: 8
            ))
        layout {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LineBadge(line, icon: true)
                Image(systemName: "arrow.forward").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityLabel("to")
            }
            Text(verbatim: headsign).font(.body.weight(.medium)).multilineTextAlignment(.leading).fixedSize(
                horizontal: false,
                vertical: true
            )
        }
    }
}

private extension View {
    /// The neutral card a ride stands on.
    func rideCard() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// "Via · Stay 30 min", under the name of a stop that is on the way anyway.
private struct ViaLine: View {
    let text: String
    var body: some View { Text(line: text).font(.subheadline).foregroundStyle(.secondary).fixedSize(
        horizontal: false,
        vertical: true
    ) }
}

/// A stop's name with its platform at the end; under it where the two do not fit.
private struct StopLine: View {
    let name: String
    let platform: QuayInfo
    var via: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            line
            if let via { ViaLine(text: via) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var line: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                title.lineLimit(1)
                Spacer(minLength: 4)
                PlatformSign(platform: platform)
                    .layoutPriority(1) // (in one piece: without it "Pl." and "5" stood under each other)
            }
            VStack(alignment: .leading, spacing: 4) {
                title.fixedSize(horizontal: false, vertical: true)
                PlatformSign(platform: platform)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var title: some View { Text(verbatim: name).font(.headline).multilineTextAlignment(.leading) }
}

/// "Or 7 · 12 · walk": other rides that do as well.
private struct OtherWays: View {
    let ways: RideItem.Ways
    let key: String
    @Binding var open: Set<String>

    var body: some View {
        let isOpen = open.contains(key)
        Button { if isOpen { open.remove(key) } else { open.insert(key) } } label: {
            HStack(spacing: 5) {
                Text("Or")
                ForEach(Array(ways.badges.enumerated()), id: \.offset) { LineBadge($1, compact: true).underline(false) }
                if ways.onFoot { Text(ways.badges.isEmpty ? "walk" : "· walk") }
                Image(systemName: "chevron.down").imageScale(.small).fontWeight(.semibold)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
            }
            .font(.subheadline)
            .foregroundStyle(Palette.accentInk)
            .frame(minHeight: 36)
            .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.words)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Other ways to do this ride")
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        if isOpen {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: ways.note).foregroundStyle(.secondary)
                ForEach(Array(ways.ways.enumerated()), id: \.offset) { _, w in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let line = w.line { LineBadge(line, compact: true) }
                        else { Image(systemName: "figure.walk").foregroundStyle(.secondary) }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: w.title).fontWeight(.semibold).monospacedDigit()
                            PartsText(w.details.joined(separator: " · ")).foregroundStyle(.secondary).fixedSize(
                                horizontal: false,
                                vertical: true
                            )
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.subheadline)
        }
    }
}
