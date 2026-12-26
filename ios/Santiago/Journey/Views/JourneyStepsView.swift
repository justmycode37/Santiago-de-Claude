import SwiftUI

/// A step of the journey the map looks at, and one of its directions.
struct StepFocus: Equatable {
    var step: Int
    var direction: Int?
    /// The boarding point rather than the whole ride.
    var platform = false

    /// The map goes to it (`goToStep` of src/app/pill.ts). It stays as it lies for the ride whose vehicle it goes along with.
    @MainActor func show(in t: JourneyTimeline, app: AppModel, vehicles: LiveVehiclesStore) {
        if app.detent == .full { app.detent = .mid }
        if let n = direction, case let all = t.directions(step), all.indices.contains(n), !all[n].coordinates.isEmpty {
            app.map.fit(all[n].coordinates, maxZoom: 18.5)
        } else if platform, let at = t.steps[step].depAt?.coordinate {
            app.map.show(at, zoom: 18.5, takes: 0.7)
        } else if vehicles.ride.map({ t.isRide(step, of: $0.key) }) != true {
            app.map.fit(t.coordinates(ofStep: step), maxZoom: t.nearest(ofStep: step))
        }
    }
}

/// The journey from top to bottom (`buildBody` of src/app/sheet-content.ts): places, walks, changes and rides on one rail, with their
/// live times and platforms. What is long is folded.
struct JourneyStepsView: View {
    let timeline: JourneyTimeline
    let context: SheetContext
    /// What an add-on covers of the trip, before the journey and after it.
    var before: TripPart?
    var after: TripPart?
    @Binding var focus: StepFocus?
    /// The step the traveller is on, while the journey is followed.
    var current: Int?

    /// What is unfolded: "stops-2-0", "board-2", "ways-2", "walk-1", "change-1".
    @State private var open: Set<String> = []

    init(timeline: JourneyTimeline, context: SheetContext, before: TripPart? = nil, after: TripPart? = nil, focus: Binding<StepFocus?>, current: Int? = nil) {
        (self.timeline, self.context, self.before, self.after, self.current) = (timeline, context, before, after, current)
        _focus = focus
        #if DEBUG
        _open = State(initialValue: JourneyScenes.unfolded)
        #endif
    }

    var body: some View {
        let ladders = Set(timeline.steps.indices.filter { open.contains("change-\($0)") }), items = timeline.items(context, open: ladders)
        VStack(alignment: .leading, spacing: 0) {
            if let before { TripPartRows(part: before, side: .start) }
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let step = step(item), isActive = step != nil && step == (focus?.step ?? current)
                VStack(alignment: .leading, spacing: 0) {
                    switch item {
                    case .place(let p): PlaceStep(place: p, goesOn: p.kind == .to && after != nil)
                    case .walk(let w): WalkStep(item: w, isActive: isActive, focus: $focus, open: $open)
                    case .ladder(let l): LadderStep(item: l, isActive: isActive, focus: $focus, open: $open)
                    case .ride(let r): RideStep(item: r, vehicle: timeline.vehicle(ofRide: r.ride, now: context.now), from: timeline.rides[r.ride].from.seq, coaches: CoachQuery(timeline.rides[r.ride]), focus: $focus, open: $open)
                    }
                }
                .accessibilityAddTraits(isActive ? .isSelected : [])
            }
            if let after { TripPartRows(part: after, side: .end) }
        }
        .animation(.snappy(duration: 0.25), value: open)
    }

    private func step(_ item: SheetItem) -> Int? {
        switch item {
        case .place: nil
        case .walk(let w): w.step
        case .ladder(let l): l.step
        case .ride(let r): r.step
        }
    }
}

// MARK: - Pieces

/// An add-on's part of the trip ("Ski down to Furi") as a step, with the trip's own end.
private struct TripPartRows: View {
    let part: TripPart
    let side: TripSide

    var body: some View {
        if side == .start { place(.from) }
        RailRow(above: .sport, below: .sport) {
            if let duration = part.duration { WalkDuration(text: duration) }
        } mark: {
            // (its ground sits as the web's does, a little up and left of it)
            Icon(part.sport.icon, size: 18).foregroundStyle(Palette.ink)
                .background { Circle().fill(Palette.surface).frame(width: 18, height: 18).offset(x: -2, y: -2) }
                .accessibilityHidden(true)
        } content: {
            if let open = part.open {
                Button(action: open) { StepTitle(Text(verbatim: part.title), detail: part.detail) }
                    .buttonStyle(PressFade())
                    .accessibilityHint("Shows the way on the map")
            } else {
                Text(verbatim: part.title).sheetType(16, 700).foregroundStyle(Palette.ink)
                words(part.detail)
            }
            if let note = part.note { words(note) }
            if !part.steps.isEmpty { VStack(spacing: 0) { ForEach(part.steps) { SportStepRow(step: $0, sport: part.sport) } }.padding(.bottom, 6) }
        }
        if side == .end { place(.to) }
    }

    private func words(_ text: String) -> some View { Text(verbatim: text).sheetType(14).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true) }

    @ViewBuilder private func place(_ kind: SheetPlace.Kind) -> some View {
        if let p = part.place { PlaceStep(place: SheetPlace(kind: kind, clock: SwissTime.clock(UInt32(max(0, p.time.timeIntervalSince1970))), name: p.name)) }
    }
}

/// `placeRow`: the start, the destination or a via.
private struct PlaceStep: View {
    let place: SheetPlace
    /// The journey's end, with an add-on's part after it: a stop on the way.
    var goesOn = false

    var body: some View {
        RailRow(above: nil, below: nil) {
            RailTime(clock: place.clock, strong: true)
        } mark: {
            if place.kind == .to, !goesOn { DestinationPin() }
            else { Circle().fill(place.kind == .via ? Palette.sun : Palette.surface).overlay { Circle().strokeBorder(Palette.ink, lineWidth: 4) }.frame(width: 14, height: 14).offset(y: -1) }
        } content: {
            Text(verbatim: place.name).sheetType(16, 700).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
            if let note = place.note { Text(verbatim: note).type(14, line: 20).foregroundStyle(Palette.ink2) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// `.od-pin`: a drop with a yellow eye, its point below.
private struct DestinationPin: View {
    var body: some View {
        UnevenRoundedRectangle(topLeadingRadius: 7, bottomLeadingRadius: 0, bottomTrailingRadius: 7, topTrailingRadius: 7, style: .circular).fill(Palette.ink)
            .overlay { Circle().fill(Palette.brand).frame(width: 6, height: 6) }
            .frame(width: 14, height: 14)
            .rotationEffect(.degrees(-45))
            .offset(y: -3.4)
            .environment(\.layoutDirection, .leftToRight)
    }
}

/// A walk's time in the time column.
private struct WalkDuration: View {
    let text: String
    var body: some View { Text(verbatim: text).type(12, line: 16).monospacedDigit().foregroundStyle(Palette.ink2).fixedSize() }
}

/// What a step is, and what is worth knowing about it (`.walk-sum`): the button that puts it on the map.
private struct StepTitle: View {
    let title: Text
    var detail: String?
    var isStepFree = false
    var isActive = false

    init(_ title: Text, detail: String? = nil, isStepFree: Bool = false, isActive: Bool = false) { (self.title, self.detail, self.isStepFree, self.isActive) = (title, detail, isStepFree, isActive) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            title.sheetType(16, 700).foregroundStyle(Palette.ink).activeStep(isActive).fixedSize(horizontal: false, vertical: true)
            if detail != nil || isStepFree { StepDetails(text: detail, isStepFree: isStepFree) }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct StepDetails: View {
    let text: String?
    let isStepFree: Bool

    var body: some View {
        WrapLayout(spacing: 6, lineSpacing: 2) {
            if let text { Text(line: text).sheetType(14).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true) }
            if isStepFree { Tag(Text("Step-free"), look: .ok) }
        }
    }
}

private extension View {
    /// The step that is walked, or that the map looks at: a yellow line under its name.
    func activeStep(_ isActive: Bool) -> some View { textRenderer(StepUnderline(isOn: isActive)) }
}

private struct StepUnderline: TextRenderer {
    let isOn: Bool
    var displayPadding: EdgeInsets { EdgeInsets(top: 0, leading: 0, bottom: 4, trailing: 0) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            let b = line.typographicBounds
            if isOn { context.fill(Path(CGRect(x: b.origin.x, y: b.origin.y + 3, width: b.width, height: 3)), with: .color(Palette.brand)) }
            context.draw(line)
        }
    }
}

/// Unfolds what follows it (`.expander`).
private struct Expander<Words: View>: View {
    let key: String
    var color = Palette.ink
    /// How much leeway there is (`.leeway`): not strong.
    var isQuiet = false
    @Binding var open: Set<String>
    @ViewBuilder let words: Words

    var body: some View {
        let isOpen = open.contains(key)
        Button { if isOpen { open.remove(key) } else { open.insert(key) } } label: {
            HStack(spacing: 6) {
                Icon(isOpen ? WebIcon.K.up : WebIcon.K.down, size: 16)
                words
            }
            .sheetType(14, isQuiet ? 400 : 700)
            .foregroundStyle(isQuiet ? Palette.ink2 : color)
            .multilineTextAlignment(.leading)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.words)
        .padding(.top, isQuiet ? 0 : 2)
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
    }
}

private extension Expander where Words == Text {
    init(key: String, _ text: Text, color: Color = Palette.ink, isQuiet: Bool = false, open: Binding<Set<String>>) {
        self.init(key: key, color: color, isQuiet: isQuiet, open: open) { text }
    }
}

/// "Step-free", "Level −1", "Sectors A–D" on a small ground (`.tag`).
private struct Tag: View {
    enum Look { case plain, strong, ok, warn }
    let text: Text
    var look = Look.plain

    init(_ text: Text, look: Look = .plain) { (self.text, self.look) = (text, look) }

    var body: some View {
        let (ink, ground): (Color, Color) = switch look {
        case .plain: (Palette.ink2, Palette.tonal)
        case .strong: (Palette.surface, Palette.ink)
        case .ok: (Palette.ok, Palette.okBg)
        case .warn: (Palette.warn, Palette.warnBg)
        }
        text.type(12, look == .strong ? 700 : 500, line: 16.2).foregroundStyle(ink).lineLimit(1)
            .padding(.vertical, 1).padding(.horizontal, 6).frame(minHeight: 20)
            .background(ground, in: RoundedRectangle(cornerRadius: 4, style: .circular))
    }
}

/// Puts a step on the map, or the whole journey again.
private func toggle(_ step: Int, _ focus: Binding<StepFocus?>) {
    focus.wrappedValue = focus.wrappedValue == StepFocus(step: step) ? nil : StepFocus(step: step)
}

// MARK: - Walks

private struct WalkStep: View {
    let item: WalkItem
    let isActive: Bool
    @Binding var focus: StepFocus?
    @Binding var open: Set<String>

    var body: some View {
        if item.samePlatform {
            RailRow(above: .walk, below: .walk, minHeight: 0) {} mark: {} content: {
                Text(verbatim: title).sheetType(14).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
                if let s = item.spare { SpareLineView(spare: s) }
            }
            .accessibilityElement(children: .combine)
        } else {
            RailRow(above: .walk, below: .walk) { WalkDuration(text: item.duration) } mark: {
                Icon(WebIcon.K.walk, size: 18).foregroundStyle(Palette.ink).frame(width: 22, height: 22).background(Palette.surface, in: Circle())
            } content: {
                Button { toggle(item.step, $focus) } label: {
                    StepTitle(Text(verbatim: title), detail: item.meta.isEmpty ? nil : item.meta.joined(separator: " · "), isStepFree: item.stepFree, isActive: isActive)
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

    private var title: String { item.target.isEmpty ? item.lead : "\(item.lead) \(item.target)" }
}

/// Under a walk or a change: the station in 3D, and the way turn by turn.
private struct WalkExtras: View {
    let step: Int
    let directions: [WalkDirection]
    @Binding var focus: StepFocus?
    @Binding var open: Set<String>

    private var isOpen: Bool { open.contains("walk-\(step)") || (focus?.step == step && focus?.direction != nil) }

    var body: some View {
        StationStepButton(step: step)
        if directions.count > 1 {
            Expander(key: "walk-\(step)", Text(isOpen ? "Hide directions" : "Walking directions (\(directions.count))"),
                     open: Binding(get: { isOpen ? open.union(["walk-\(step)"]) : open }, set: { open = $0; if !$0.contains("walk-\(step)"), focus?.step == step { focus = nil } }))
            if isOpen {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(directions.enumerated()), id: \.offset) { n, d in
                        let isOn = focus?.step == step && focus?.direction == n
                        Button { focus = StepFocus(step: step, direction: n) } label: { DirectionRow(direction: d, isOn: isOn) }
                            .buttonStyle(PressFade())
                            .accessibilityAddTraits(isOn ? .isSelected : [])
                            .inSight(isOn)
                    }
                }
                .padding(.leading, -8).padding(.top, 2).padding(.bottom, 6)
            }
        }
    }
}

/// `.step`
private struct DirectionRow: View {
    let direction: WalkDirection
    let isOn: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Icon(direction.icon, size: 18).foregroundStyle(isOn ? Palette.ink : Palette.ink2)
            Text(verbatim: WalkWords.local(direction.text)).sheetType(14, isOn || direction.kind == .arrive ? 700 : 400).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let a = direction.from, let b = direction.to {
                HStack(spacing: 2) { Text(verbatim: QuayText.level(Float(a))); Icon(WebIcon.K.go, size: 11); Text(verbatim: QuayText.level(Float(b))) }
                    .type(12, 700, line: 16.2).monospacedDigit().padding(.horizontal, 6).padding(.vertical, 1).background(Palette.tonal, in: RoundedRectangle(cornerRadius: 4, style: .circular)).fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Level \(QuayText.level(Float(a), isRightToLeft: false)) to \(QuayText.level(Float(b), isRightToLeft: false))"))
            }
        }
        .foregroundStyle(Palette.ink)
        .padding(.vertical, 12).padding(.horizontal, 8)
        .frame(minHeight: 44)
        .background(isOn ? Palette.brandTint : .clear, in: RoundedRectangle(cornerRadius: 8, style: .circular))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private extension WalkDirection {
    var icon: WebIcon {
        switch kind {
        case .depart: WebIcon.K.nav
        case .walk: WebIcon.K.walk
        case .stairsUp: WebIcon.K.stairsUp
        case .stairsDown: WebIcon.K.stairsDown
        case .arrive: WebIcon.K.flag
        }
    }
}

/// In the place of the head while the map looks at one direction of a walk (`.stepnav`): what it says, and those before and after it.
struct StepNav: View {
    let directions: [WalkDirection]
    @Binding var focus: StepFocus?

    var body: some View {
        let n = focus?.direction ?? 0
        HStack(spacing: 12) {
            button(WebIcon.K.back, "Previous direction", to: n - 1).disabled(n <= 0)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(n + 1) of \(directions.count)").type(12, line: 16).foregroundStyle(Palette.ink2)
                if directions.indices.contains(n) { Text(verbatim: WalkWords.local(directions[n].text)).sheetType(16, 700).foregroundStyle(Palette.ink).lineLimit(3) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            button(WebIcon.K.go, "Next direction", to: n + 1).disabled(n + 1 >= directions.count)
            RoundButton(WebIcon.K.close, size: 32, line: 2, label: "Show full journey") { focus = nil }.padding(.leading, 8)
        }
        .frame(minHeight: 56)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }

    private func button(_ icon: WebIcon, _ label: LocalizedStringKey, to n: Int) -> some View {
        RoundButton(icon, size: 32, line: 2, label: label) { focus?.direction = n }
    }
}

// MARK: - A change that works at several stops

/// The two lines side by side over the stops they share, and what lies across both where the change works (`.tl-ladder`).
private struct LadderStep: View {
    let item: LadderItem
    let isActive: Bool
    @Binding var focus: StepFocus?
    @Binding var open: Set<String>
    @Environment(AppModel.self) private var app
    @ScaledMetric(relativeTo: .body) private var unit = 1.0
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let a = Rail.ink(item.from), b = Rail.ink(item.to), isGone = item.endsHere
        LadderRow(left: .init(a), right: .init(b, .enters)) {
            Button { toggle(item.step, $focus) } label: {
                WrapLayout(spacing: 6, lineSpacing: 4) {
                    Text("Change to").sheetType(16, 700).activeStep(isActive)
                    LineBadge(item.to, size: .small)
                    Text(line: "→ \(item.headsign)").sheetType(16).fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(Palette.ink)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressFade())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Change to \("\(item.to.mode.word) \(item.to.label)") to \(item.headsign)"))
            .accessibilityHint("Shows it on the map")
            .accessibilityAddTraits(.isButton)
        }
        ForEach(Array(item.rows.enumerated()), id: \.offset) { n, row in
            switch row {
            case .stop(let s): stop(s, a, b)
            case .passed(let name, let note): LadderRow(left: .init(a), right: .init(b, hasDot: true)) { passed(name, note) }
            case .fold(_, let text):
                LadderRow(left: n > 0 && isGone ? nil : .init(a), right: .init(b), top: 0, bottom: 0) { Expander(key: "change-\(item.step)", Text(verbatim: text), isQuiet: true, open: $open) }
            }
        }
        if hasExtras {
            LadderRow(left: isGone ? nil : .init(a), right: .init(b)) {
                if let w = item.warning, !item.warnsAtStop { SpareLineView(spare: w) }
                if !item.features.isEmpty || item.stepFree { StepDetails(text: item.features.isEmpty ? nil : item.features.joined(separator: ", "), isStepFree: item.stepFree).padding(.top, 6) }
                ForEach(Array(item.notes.enumerated()), id: \.offset) { StepNoteView(note: $1) }
                WalkExtras(step: item.step, directions: item.directions, focus: $focus, open: $open)
            }
        }
        LadderRow(left: isGone ? nil : .init(a, .leaves), right: .init(b), top: 2, minHeight: 30) {
            Text(line: "\(item.tail) \(item.tailName)").type(12, line: 16).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
        }
        // (the line boarded swings back to the rail)
        Path { p in
            p.move(to: CGPoint(x: 34, y: -0.5))
            p.addCurve(to: CGPoint(x: 8, y: 24.5), control1: CGPoint(x: 34, y: 12), control2: CGPoint(x: 8, y: 12))
        }
        .stroke(b, lineWidth: Rail.width)
        .frame(width: LadderRail.width, height: 24)
        .flipsForRightToLeftLayoutDirection(true)
        .padding(.leading, size.isAccessibilitySize ? 0 : TimeColumn.width * unit)
        .accessibilityHidden(true)
    }

    private var hasExtras: Bool {
        (item.warning != nil && !item.warnsAtStop) || !item.features.isEmpty || item.stepFree || !item.notes.isEmpty || item.directions.count > 1 || app.plannedStationViews.offers(step: item.step)
    }

    @ViewBuilder private func stop(_ s: LadderItem.Stop, _ a: Color, _ b: Color) -> some View {
        let left = LadderRail.Lane(a, s.isEnd && item.endsHere ? .ends : .full, hasDot: true)
        if s.works {
            LadderRow(clock: s.clock, left: left, right: .init(b, hasDot: true), swap: .init(isPlanned: s.planned, isWalk: s.walk != nil)) {
                Text(verbatim: s.name).sheetType(15, s.planned ? 700 : 400).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                WrapLayout(spacing: 4, lineSpacing: 2) {
                    if let walk = s.walk { WalkMinutes(text: walk).padding(.trailing, 2) }
                    Text(line: [s.next, s.board.map { String(localized: "from \($0)") }].compactMap(\.self).joined(separator: " ") + (s.planned || s.spare != nil ? " ·" : "")).fixedSize(horizontal: false, vertical: true)
                    if s.planned { Tag(Text("Planned"), look: .strong) }
                    if let spare = s.spare { Text(verbatim: spare) }
                }
                .sheetType(13).foregroundStyle(Palette.ink2)
                if s.planned, let w = item.warning { SpareLineView(spare: w) }
            }
            .accessibilityElement(children: .combine)
        } else {
            LadderRow(clock: s.clock, isQuiet: true, left: left, right: .init(b, hasDot: true)) { passed(s.name, [s.next, s.spare].compactMap(\.self).joined(separator: " · ")).opacity(0.9) }
                .accessibilityElement(children: .combine)
        }
    }

    private func passed(_ name: String, _ note: String) -> some View {
        WrapLayout(spacing: 6, lineSpacing: 0) {
            Text(verbatim: name).sheetType(14).fixedSize(horizontal: false, vertical: true)
            Text(line: note).sheetType(13)
        }
        .foregroundStyle(Palette.ink2)
    }
}

/// `.lad-rails`: the ride left and the ride boarded beside each other; one of them may not be there yet, or any more.
private struct LadderRail: View {
    struct Lane {
        enum Shape { case full, enters, leaves, ends }
        let color: Color
        var shape = Shape.full
        var hasDot = false
        init(_ color: Color, _ shape: Shape = .full, hasDot: Bool = false) { (self.color, self.shape, self.hasDot) = (color, shape, hasDot) }
    }
    struct Swap { var isPlanned: Bool, isWalk: Bool }
    let left: Lane?, right: Lane?, swap: Swap?
    static let width = 42.0

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let left { bar(left) }
            if let right { bar(right).padding(.leading, 26) }
            if let swap {
                let shape = Capsule(style: .circular), width = swap.isPlanned ? 3.0 : 2.0
                shape.fill(Palette.surface)
                    .overlay { shape.strokeBorder(swap.isPlanned ? Palette.brand : Palette.dot, style: StrokeStyle(lineWidth: width, lineCap: .round, dash: swap.isWalk ? [0, width * 2] : [])) }
                    .frame(width: 48, height: 20).padding(.top, 6).padding(.leading, -3)
            }
        }
        .frame(width: Self.width)
        .accessibilityHidden(true)
    }

    private func bar(_ lane: Lane) -> some View {
        Group {
            switch lane.shape {
            case .full: Rectangle().fill(lane.color).padding(.vertical, -0.5)
            case .enters: UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8, style: .circular)
                .fill(LinearGradient(stops: [.init(color: lane.color.opacity(0), location: 0), .init(color: lane.color, location: 0.6)], startPoint: .top, endPoint: .bottom)).padding(.top, 12)
            case .leaves: Rectangle().fill(LinearGradient(colors: [lane.color, lane.color.opacity(0)], startPoint: .top, endPoint: .bottom)).frame(height: 30)
            case .ends: UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8, style: .circular).fill(lane.color).frame(height: 22)
            }
        }
        .frame(width: Rail.width)
        .overlay(alignment: .top) { if lane.hasDot { RailDot(color: Palette.surface).padding(.top, 13) } }
    }
}

private struct LadderRow<Main: View>: View {
    var clock = ""
    var isQuiet = false
    let left: LadderRail.Lane?, right: LadderRail.Lane?
    var swap: LadderRail.Swap?
    var top = 6.0, bottom = 6.0, minHeight = 32.0
    @ViewBuilder let main: Main
    @ScaledMetric(relativeTo: .body) private var unit = 1.0
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let big = size.isAccessibilitySize
        HStack(alignment: .top, spacing: 0) {
            if !big { time.padding(.top, 6).frame(width: TimeColumn.width * unit, alignment: .leading) }
            VStack(alignment: .leading, spacing: 0) {
                if big { time }
                main
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, top).padding(.bottom, bottom)
            .padding(.leading, LadderRail.width + 10)
            .frame(minHeight: minHeight, alignment: .top)
            .background(alignment: .leading) { LadderRail(left: left, right: right, swap: swap) }
        }
    }

    @ViewBuilder private var time: some View {
        if !clock.isEmpty { Text(verbatim: clock).sheetType(isQuiet ? 14 : 16, 700).monospacedDigit().foregroundStyle(isQuiet ? Palette.ink2 : Palette.ink).fixedSize() }
    }
}

// MARK: - Rides

private struct RideStep: View {
    let item: RideItem
    let vehicle: String?
    /// The stop it is boarded at, in its trip.
    let from: UInt32
    let coaches: CoachQuery?
    @Binding var focus: StepFocus?
    @Binding var open: Set<String>

    @Environment(AppModel.self) private var app
    @Environment(LiveVehiclesStore.self) private var vehicles

    private func rail(_ line: ShownLine) -> Rail { .line(Rail.ink(line)) }
    private func followed(_ key: String) -> LiveVehiclesStore.FollowedRide { .init(key: key, line: item.line, headsign: item.headsign, board: from) }

    var body: some View {
        let own = rail(item.line)
        board(own)
        RailRow(above: own, below: own) {} mark: {} content: { main }
        if let first = item.parts.first { stops(first, 0, own) }
        ForEach(Array(item.parts.enumerated().dropFirst()), id: \.offset) { n, part in turn(part, n) }
        if let a = item.alight { alight(a, rail(item.parts.last?.line ?? item.line)) }
    }

    // MARK: Getting on

    @ViewBuilder private func board(_ own: Rail) -> some View {
        switch item.board {
        case .ladder: EmptyView()
        case .aboard(let since):
            RailRow(above: nil, below: own) { Text("Now").sheetType(16, 700).foregroundStyle(Palette.ink) } mark: { node } content: {
                WrapLayout(spacing: 6) { Text("Already on").sheetType(16, 700); LineBadge(item.line, size: .small) }.foregroundStyle(Palette.ink)
                RideCue(Text("since \(since)"))
            }
            .accessibilityElement(children: .combine)
        case .stop(let time, let name, let platform):
            RailRow(above: nil, below: own) { RailTime(time) } mark: { node } content: { StopLine(name: name, platform: platform, isStrong: true).foregroundStyle(Palette.ink) }
                .accessibilityElement(children: .combine)
        }
    }

    private var node: some View { RailNode(color: Rail.ink(item.line), icon: item.line.mode.icon) }

    // MARK: The ride

    @ViewBuilder private var main: some View {
        if let trouble = item.trouble { SpareBox(level: .missed) { Text(verbatim: trouble).fontWeight(.bold) }.padding(.bottom, 4) }
        if let vehicle, item.trouble == nil {
            let isOn = vehicles.ride?.key == vehicle
            Button {
                vehicles.toggle(followed(vehicle))
                if !isOn { focus = StepFocus(step: item.step) } // (only now: the map is the vehicle's already)
            } label: { RideLine(line: item.line, headsign: item.headsign, isTracked: true, isOn: isOn) }
                .buttonStyle(PressFade())
                .onChange(of: vehicle) { was, now in if vehicles.ride?.key == was { vehicles.go(with: followed(now)) } }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Follow \(item.line.label) to \(item.headsign) on the map"))
                .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        } else { RideLine(line: item.line, headsign: item.headsign) }
        if let split = item.split { StepNoteView(note: split) }
        if let stand = item.stand, stand.urgent { standCard(stand) }
        ForEach(Array(item.notes.enumerated()), id: \.offset) { StepNoteView(note: $1) }
        if let first = item.parts.first { summary(first, 0, isTimetable: item.timetableOnly) }
        if let title = item.boardingTitle {
            Expander(key: "board-\(item.step)", Text(verbatim: title), color: Palette.accentInk, open: $open)
            if open.contains("board-\(item.step)") {
                if let stand = item.stand, !stand.urgent { standCard(stand) }
                if item.hasCoaches, let coaches { CoachOrderView(query: coaches).padding(.top, 4).padding(.bottom, 9) }
            }
        }
        if let ways = item.otherWays { OtherWays(ways: ways, key: "ways-\(item.step)", open: $open) }
    }

    /// `.stand`
    private func standCard(_ s: RideItem.Stand) -> some View {
        Button { focus = focus == StepFocus(step: item.step, platform: true) ? nil : StepFocus(step: item.step, platform: true) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    if let side = s.side { Text(verbatim: side).type(15, 700, line: 20) }
                    if s.sectors != nil || s.level != nil || s.access != nil {
                        WrapLayout(spacing: 6, lineSpacing: 6) {
                            if let t = s.sectors { Tag(Text(verbatim: t), look: .strong) }
                            if let t = s.level { Tag(Text(verbatim: t)) }
                            if let t = s.access { Tag(Text(verbatim: t), look: s.accessOK ? .ok : .warn) }
                        }
                    }
                    if let next = s.next {
                        HStack(spacing: 6) {
                            if let c = s.compass {
                                Icon(WebIcon.K.arrow, size: 14).foregroundStyle(Palette.surface).rotationEffect(.degrees(c)).frame(width: 20, height: 20).background(Palette.ink, in: Circle())
                                    .accessibilityElement().accessibilityLabel(Text(verbatim: s.compassWord ?? ""))
                            }
                            Text("Then stops at \(Text(verbatim: next).bold().foregroundStyle(Palette.ink))").fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let t = s.changed {
                        note(WebIcon.K.alert, t).fontWeight(.bold).foregroundStyle(Palette.warn).padding(.vertical, 6).padding(.horizontal, 10).background(Palette.warnBg, in: RoundedRectangle(cornerRadius: 8, style: .circular))
                    }
                    if let t = s.unknown { note(WebIcon.K.info, t) }
                }
                .sheetType(14)
                .foregroundStyle(Palette.ink2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Icon(WebIcon.K.map, size: 18).foregroundStyle(Palette.ink2)
            }
            .foregroundStyle(Palette.ink)
            .padding(.vertical, 10).padding(.horizontal, 12)
            .frame(minHeight: 44)
        }
        .buttonStyle(CardPress(corner: 14))
        .accessibilityHint("Shows it on the map")
        .padding(.top, 2).padding(.bottom, 8)
    }

    private func note(_ icon: WebIcon, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) { Icon(icon, size: 16).padding(.top, 2); Text(verbatim: text).fixedSize(horizontal: false, vertical: true) }
    }

    // MARK: The stops

    /// `.ride-sum`
    private func summary(_ part: RideItem.Part, _ n: Int, isTimetable: Bool = false) -> some View {
        HStack(spacing: 8) {
            if part.stops.isEmpty { Text(verbatim: part.summary).sheetType(14).foregroundStyle(Palette.ink2) }
            else { Expander(key: "stops-\(item.step)-\(n)", Text(verbatim: part.summary), open: $open) }
            if isTimetable {
                Spacer(minLength: 0)
                HStack(spacing: 4) { Icon(WebIcon.K.clock, size: 12); Text("Timetable").type(12, 500, line: 16) }.foregroundStyle(Palette.ink2).accessibilityElement(children: .combine)
            }
        }
        .frame(minHeight: 36)
    }

    @ViewBuilder private func stops(_ part: RideItem.Part, _ n: Int, _ rail: Rail) -> some View {
        if open.contains("stops-\(item.step)-\(n)") {
            ForEach(Array(part.stops.enumerated()), id: \.offset) { _, s in
                RailRow(above: rail, below: rail, padding: 5, minHeight: 30) {
                    Text(verbatim: s.clock).sheetType(14, s.isVia ? 600 : 400).monospacedDigit()
                } mark: { RailDot() } content: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(verbatim: s.name).sheetType(14, s.isVia ? 600 : 400).strikethrough(s.skipped).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        if s.onRequest { Text("On request").sheetType(12).foregroundStyle(Palette.ink2) }
                    }
                }
                .foregroundStyle(s.isVia ? Palette.ink : Palette.ink2)
                .accessibilityElement(children: .combine)
                .accessibilityValue(s.skipped ? Text("Not served") : Text(verbatim: ""))
            }
        }
    }

    /// The vehicle goes on as another line, or the train divides: said as loudly as boarding.
    @ViewBuilder private func turn(_ part: RideItem.Part, _ n: Int) -> some View {
        let before = Rail.ink(item.parts[n - 1].line), after = Rail.ink(part.line), own = rail(part.line)
        if let t = part.turn {
            RailRow(cue: 8) { RailTime(t.time) } mark: { RailNode(color: after, icon: WebIcon.K.stay, ring: 3) } content: {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Stay on board").type(19, 800, line: 24).foregroundStyle(Palette.ink)
                    Text("\(t.text) \(Text(verbatim: t.stop).fontWeight(.semibold).foregroundStyle(Palette.ink))").type(15, line: 20).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 6)
            }
            .background(alignment: .leading) {
                // (the one colour runs into the other over the rows before and after too; not over the dots of stops that are shown)
                Fade(from: before, to: after).padding(.top, open.contains("stops-\(item.step)-\(n - 1)") ? -11 : -40).padding(.bottom, -80)
            }
            .zIndex(1)
            .accessibilityElement(children: .combine)
        }
        RailRow(above: own, below: own) {} mark: {} content: {
            RideLine(line: part.line, headsign: part.headsign)
            summary(part, n)
        }
        stops(part, n, own)
    }

    private struct Fade: View {
        let from: Color, to: Color
        @ScaledMetric(relativeTo: .body) private var unit = 1.0
        @Environment(\.dynamicTypeSize) private var size
        var body: some View {
            Rectangle().fill(.linearGradient(Gradient(colors: [from, to]).colorSpace(.perceptual), startPoint: .top, endPoint: .bottom))
                .frame(width: Rail.width).padding(.leading, size.isAccessibilitySize ? 0 : TimeColumn.width * unit)
        }
    }

    // MARK: Getting off

    private func alight(_ a: (time: SheetTime?, name: String, platform: QuayInfo), _ own: Rail) -> some View {
        RailRow(above: own, below: nil, cue: 16) { RailTime(a.time, isQuiet: true) } mark: { RailDot(size: 10) } content: {
            RideCue(Text("Get off at"))
            StopLine(name: a.name, platform: a.platform)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [String(localized: "Get off at \(a.name)"), a.time?.clock, a.time?.spokenDelay, a.platform.spoken].compactMap { $0 }.joined(separator: ", ")))
    }
}

/// `.tl-cue`: a small word over or under a stop's name.
private struct RideCue: View {
    let text: Text
    init(_ text: Text) { self.text = text }
    var body: some View { text.type(12, line: 16).foregroundStyle(Palette.ink2) }
}

/// The ride's line and where it goes, on a card (`.ride-line.follow`); a button where its vehicle can be followed.
private struct RideLine: View {
    let line: ShownLine
    let headsign: String
    var isTracked = false
    /// The map goes along with it.
    var isOn = false

    var body: some View {
        HStack(spacing: 5) {
            LineBadge(line, size: .large)
            Icon(WebIcon.K.go, size: 14).foregroundStyle(Palette.ink2).padding(.trailing, -2)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { name.lineLimit(1); Spacer(minLength: 0); cue }
                VStack(alignment: .leading, spacing: 3) { name.fixedSize(horizontal: false, vertical: true); cue }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 6).padding(.leading, 6).padding(.trailing, 8)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 12, style: .circular))
        .overlay { if isOn { RoundedRectangle(cornerRadius: 12, style: .circular).strokeBorder(Palette.ink, lineWidth: 2) } }
        .padding(.top, 2).padding(.bottom, 4)
        .accessibilityElement(children: .combine)
    }

    private var name: some View { Text(verbatim: headsign).sheetType(16).foregroundStyle(Palette.ink).multilineTextAlignment(.leading) }
    @ViewBuilder private var cue: some View { if isTracked { Text(isOn ? "Following" : "Track live").sheetType(12, 700).foregroundStyle(isOn ? Palette.ink : Palette.accentInk).fixedSize() } }
}

/// A card that is a button: darker while pressed.
private struct CardPress: PrimitiveButtonStyle {
    let corner: CGFloat
    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look(corner: corner)) }

    private struct Look: ButtonStyle {
        let corner: CGFloat
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.background(configuration.isPressed ? Palette.tonal2 : Palette.card, in: RoundedRectangle(cornerRadius: corner, style: .circular)).contentShape(RoundedRectangle(cornerRadius: corner, style: .circular))
        }
    }
}

/// A stop's name with its platform at the end; under it with very large text.
private struct StopLine: View {
    let name: String
    let platform: QuayInfo
    var isStrong = false
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            Text(verbatim: name).sheetType(16, 700).foregroundStyle(Palette.ink).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            PlatformSign(platform: platform).sheetType(16, isStrong ? 700 : 400).foregroundStyle(isStrong ? Palette.ink : Palette.ink2)
        }
    }
}

/// "Or 7 · 12 · walk": other rides that do as well (`rideWays`).
private struct OtherWays: View {
    let ways: RideItem.Ways
    let key: String
    @Binding var open: Set<String>

    var body: some View {
        Expander(key: key, isQuiet: true, open: $open) {
            WrapLayout(spacing: 6) {
                Text("Or")
                ForEach(Array(ways.badges.enumerated()), id: \.offset) { LineBadge($1, size: .small) }
                if ways.onFoot { Text(ways.badges.isEmpty ? "walk" : "· walk") }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Other ways to do this ride")
        if open.contains(key) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: ways.note).sheetType(13).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
                ForEach(Array(ways.ways.enumerated()), id: \.offset) { _, w in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            if let line = w.line { LineBadge(line, size: .small) } else { Icon(WebIcon.K.walk, size: 16) }
                            Text(verbatim: w.title).sheetType(14, 700).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(Palette.ink)
                        Text(line: w.details.joined(separator: " · ")).sheetType(13).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 8).padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 10, style: .circular))
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.bottom, 6)
        }
    }
}
