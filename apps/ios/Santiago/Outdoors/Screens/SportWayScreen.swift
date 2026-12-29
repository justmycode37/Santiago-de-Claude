import SwiftUI

/// The way on skis or by bike: the quickest at each difficulty to choose from, its steps, and your pace (apps/web/src/extensions/sport-area.ts
/// `render`).
struct SportWayScreen: View {
    let sport: Sport
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @Environment(\.accessibilityReduceMotion) private var still
    @ScaledMetric(relativeTo: .body) private var dot = 22.0

    var body: some View {
        let store = outdoors.store(sport), way = store.way
        OutdoorCard(
            title: Text(verbatim: way?.to.title ?? sport.routeTitle),
            subtitle: way?.from.map { Text("from \($0.title)") },
            onClose: { app.close(.way(sport)) }
        ) {
            if let way {
                if let route = way.route {
                    options(store, way)
                    notes(store, route)
                    pace(store)
                    steps(store, route)
                } else {
                    if way.isLoading {
                        HStack(spacing: 10) { ProgressView(); Text("Looking for a way…").foregroundStyle(.secondary) }
                            .frame(maxWidth: .infinity).padding(.vertical, 40)
                    } else if let message = way.message {
                        SheetNote(
                            way.from == nil ? "Where do you start?" : "No way there",
                            detail: Text(verbatim: message),
                            symbol: way.from == nil ? "mappin.and.ellipse" : sport.symbol
                        )
                    }
                    if way.from != nil, !way.isLoading { busyNote(store) }
                    pace(store)
                }
            }
        }
    }

    // MARK: Options

    private func options(_ store: SportStore, _ way: SportStore.Way) -> some View {
        // (one way alone is not a choice)
        let isChoice = way.options.count > 1
        return VStack(spacing: 4) {
            ForEach(Array(way.options.enumerated()), id: \.offset) { i, r in
                if isChoice {
                    Button { if i != way.chosen { Haptics.play(.select) }; store.choose(i) } label: { option(
                        r,
                        isOn: i == way.chosen
                    ) }
                    .buttonStyle(PressFade())
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(i == way.chosen ? .isSelected : [])
                } else {
                    option(r, isOn: nil).accessibilityElement(children: .combine)
                }
            }
        }
        .opacity(way.isLoading ? 0.6 : 1)
        .animation(still ? nil : .default, value: way.isLoading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Routes")
    }

    /// `isOn` nil: the only one.
    private func option(_ r: SportRoute, isOn: Bool?) -> some View {
        HStack(spacing: 12) {
            // (where the dots of the steps are)
            GradeDot(ink: r.usesWays ? sport.ink(r.hardest) : r.liftCount > 0 ? .lift : .walk).frame(width: dot)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: SportText.minutes(r.seconds)).font(isOn == nil ? .title2.bold() : .headline)
                    .monospacedDigit().contentTransition(.numericText())
                PartsText(SportText.label(r, sport)).font(.subheadline).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            if isOn ==
                true
            {
                Image(systemName: "checkmark").font(.body.weight(.medium)).foregroundStyle(Palette.accentInk)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, isOn == nil ? 0 : 14).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(
            isOn == true ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private func notes(_ store: SportStore, _ route: SportRoute) -> some View {
        if let closed = store.closedNote { Text(verbatim: closed).font(.subheadline).foregroundStyle(Palette.warn) }
        if sport == .mtb { Text(verbatim: SportText.summary(route)).font(.subheadline).foregroundStyle(.secondary) }
    }

    // MARK: Steps

    private func steps(_ store: SportStore, _ route: SportRoute) -> some View {
        let steps = SportText.steps(route, sport)
        return VStack(alignment: .leading, spacing: 0) {
            // (the number as text: "%lld steps" are stairs, another word in German, French and Italian)
            SheetHeading(steps.count == 1 ? "One step" : "\(String(steps.count)) steps").padding(.top, -12)
            ForEach(steps) { s in
                Button {
                    app.map.fit(route.legs[s.id].path.map(\.coordinate), maxZoom: 16, padding: Outdoors.mapPadding)
                } label: { SportStepRow(
                    step: s,
                    sport: sport
                ) }
                .buttonStyle(.row)
                .accessibilityHint("Shows it on the map")
            }
            busyNote(store).padding(.top, 10)
        }
    }

    @ViewBuilder
    private func busyNote(_ store: SportStore) -> some View {
        if store.lifts?.isOn == true { Text(verbatim: LiftRadar.note).font(.footnote).foregroundStyle(.secondary) }
    }

    // MARK: Pace

    private func pace(_ store: SportStore) -> some View {
        let picked = store.pace.name
        return VStack(alignment: .leading, spacing: 8) {
            Text("Your speed").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(store.recorder.paces) { p in
                        Button { if p.name != picked { Haptics.play(.select) }; store.pace = p } label: {
                            Text(verbatim: p.shownName)
                        }
                        .buttonStyle(.chip(on: p.name == picked))
                        .accessibilityLabel(Text(verbatim: p.label(sport)))
                        .accessibilityAddTraits(p.name == picked ? .isSelected : [])
                    }
                }
            }
            .scrollClipDisabled()
            .knowsItsDrag()
            Text(verbatim: store.pace.label(sport)).font(.footnote).foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }
}

/// One step: the run's colour, the lift or your feet, its name, what it is and how long it takes.
struct SportStepRow: View {
    let step: SportText.Step
    let sport: Sport
    @ScaledMetric(relativeTo: .body) private var size = 22.0

    var body: some View {
        HStack(spacing: 12) {
            Group {
                switch step.kind {
                case .way: GradeDot(ink: sport.ink(step.grade))
                case .lift: Image(systemName: "cablecar")
                case .walk: Image(systemName: "figure.walk")
                }
            }
            .foregroundStyle(.secondary)
            .frame(width: size)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: step.title)
                PartsText(step.title == step.what ? step.detail : "\(step.what) · \(step.detail)").font(.subheadline)
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
