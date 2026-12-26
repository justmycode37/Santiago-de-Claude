import SwiftUI

/// The way on skis or by bike, at the foot of the map: the quickest at each difficulty to choose from, your pace and its steps
/// (src/extensions/sport-area.ts `render`).
struct SportWayScreen: View {
    let sport: Sport
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var showsSteps = false
    /// What is on it, also while it slides away: the store has none any more then.
    @State private var last: SportStore.Way?
    /// How many options stand side by side.
    @State private var columns = 3
    @ScaledMetric(relativeTo: .body) private var narrow = 84.0

    var body: some View {
        let store = outdoors.store(sport), way = store.way ?? last
        MapPanel {
            head(way)
            if let way {
                if let route = way.route {
                    options(store, way)
                    if let closed = store.closedNote(way) { note(closed) }
                    if sport == .mtb { Text(verbatim: SportText.summary(route)).type(14).foregroundStyle(Palette.barText).padding(.top, 8) }
                    pace(store)
                    steps(store, route)
                } else {
                    if way.isLoading { note(String(localized: "Looking for a way…")) } else if let message = way.message { note(message) }
                    if way.from != nil, !way.isLoading { busyNote(store) }
                    pace(store)
                }
            }
        }
        .accessibilityLabel(Text(verbatim: sport.routeTitle))
        // (the map shows the whole way over the card, however high that is)
        .onChange(of: showsSteps) { _, _ in store.showWhole() }
        .onChange(of: store.way, initial: true) { _, now in if let now { last = now } }
        // (another way chosen, or another speed: the card may grow or shrink, the map stays)
        .onChange(of: way) { was, now in if now?.leavesMap(after: was) == true { app.map.letGo() } }
    }

    private func head(_ way: SportStore.Way?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: way?.to.title ?? sport.routeTitle).type(17, 600).foregroundStyle(Palette.barText).accessibilityAddTraits(.isHeader)
                if let from = way?.from { Text("from \(from.title)").type(13).foregroundStyle(Palette.barSecondary) }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
            RoundButton(WebIcon.Card.close, ground: Palette.rowBg, ink: Palette.barText, label: "Close") { app.close(.way(sport)) }
        }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text).type(14).foregroundStyle(Palette.barSecondary).fixedSize(horizontal: false, vertical: true).padding(.top, 6).padding(.bottom, 2)
    }

    // MARK: Options

    private func options(_ store: SportStore, _ way: SportStore.Way) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: max(1, min(columns, way.options.count))), spacing: 8) {
            ForEach(Array(way.options.enumerated()), id: \.offset) { i, r in
                Button { if i != way.chosen { Haptics.play(.select) }; store.choose(i) } label: { option(r, isOn: i == way.chosen) }
                    .buttonStyle(PressFade())
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(i == way.chosen ? .isSelected : [])
            }
        }
        .onGeometryChange(for: Int.self) { [narrow] in Int(($0.size.width + 8) / (narrow + 8)) } action: { columns = $0 }
        .padding(.top, 10)
        .opacity(way.isLoading ? 0.6 : 1)
        .animation(still ? nil : .default, value: way.isLoading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Routes")
    }

    private func option(_ r: SportRoute, isOn: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .circular)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                SportDot(sport: sport, grade: r.hardest, kind: r.usesWays ? .way : r.liftCount > 0 ? .lift : .walk)
                Text(verbatim: SportText.minutes(r.seconds)).type(16, 600).foregroundStyle(Palette.barText).lineLimit(1).contentTransition(.numericText())
            }
            Text(verbatim: SportText.label(r, sport)).type(12, line: 15.6).foregroundStyle(Palette.barSecondary).multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 11.5)
        .padding(.vertical, 9.5)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .background(isOn ? Palette.userBlue.opacity(0.1) : .clear, in: shape)
        .overlay { shape.strokeBorder(isOn ? Palette.userBlue : Palette.hair, lineWidth: 1.5) }
        .contentShape(shape)
    }

    // MARK: Pace

    private func pace(_ store: SportStore) -> some View {
        Segments(label: "Your speed", values: store.recorder.paces, chosen: Binding { store.pace } set: { store.pace = $0 },
                 title: { Text(verbatim: $0.shownName) }, spoken: { Text(verbatim: $0.label(sport)) })
            .padding(.top, 8)
    }

    // MARK: Steps

    @ViewBuilder
    private func steps(_ store: SportStore, _ route: SportRoute) -> some View {
        let steps = SportText.steps(route, sport)
        Button { showsSteps.toggle() } label: {
            HStack(spacing: 6) {
                // (the number as text: "%lld steps" are stairs, another word in German, French and Italian)
                Text(steps.count == 1 ? "One step" : "\(String(steps.count)) steps")
                Text(verbatim: "›").rotationEffect(.degrees(showsSteps ? 90 : 0)).animation(still ? nil : .easeInOut(duration: 0.2), value: showsSteps)
            }
            .type(14).foregroundStyle(Palette.accentInk)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
        .accessibilityValue(showsSteps ? Text("Expanded") : Text("Collapsed"))
        if showsSteps {
            ForEach(steps) { s in
                Button { app.map.fit(route.legs[s.id].path.map(\.coordinate), maxZoom: 16) } label: { SportStepRow(step: s, sport: sport) }
                    .buttonStyle(.row(bleed: 0))
                    .accessibilityHint("Shows it on the map")
            }
            busyNote(store).padding(.top, 4)
        }
    }

    @ViewBuilder
    private func busyNote(_ store: SportStore) -> some View { if store.lifts?.isOn == true { note(LiftRadar.note) } }
}

/// One step (`.ski-legs li`): the run's colour, a lift or your feet, its name or what it is, and how long it takes.
struct SportStepRow: View {
    let step: SportText.Step
    let sport: Sport

    var body: some View {
        HStack(spacing: 8) {
            SportDot(sport: sport, grade: step.grade, kind: step.kind)
            Text(verbatim: step.title).type(14).foregroundStyle(Palette.barText).frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: step.detail).type(13).foregroundStyle(Palette.barSecondary)
        }
        .lineLimit(1)
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(line: ([step.title] + (step.title == step.what ? [] : [step.what]) + [step.detail]).joined(separator: " · ")))
    }
}
