import SwiftUI

/// A ski or bike area: its season, its runs or trails by difficulty, its lifts and whether they are open, places to eat, and the lift
/// company's piste maps.
struct SportAreaScreen: View {
    let sport: Sport
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @State private var isFitted = false

    var body: some View {
        let store = outdoors.store(sport), info = store.areas.first { $0.id == id }
        OutdoorCard(
            title: Text(verbatim: info?.shortName ?? sport.areaTitle),
            subtitle: info.map { _ in Text(verbatim: sport.areaTitle) },
            onClose: { app.close(.area(sport, id)) }
        ) {
            SportAreaLoader(store: store, id: id) { SportAreaContent(store: store, area: $0) }
        }
        .onChange(of: info, initial: true) { _, info in
            guard let info, !isFitted else { return }
            isFitted = true
            app.map.fit(info.box.geoBox, maxZoom: 14, padding: Outdoors.mapPadding)
        }
    }
}

private struct SportAreaContent: View {
    let store: SportStore
    let area: SportArea
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var showsAllLifts = false
    @State private var showsAllPlaces = false

    private var sport: Sport { store.sport }

    var body: some View {
        let figures = SportAreaFigures(area, sport), lifts = SportLiftRow.rows(area, sport)
        if sport == .ski {
            Text(verbatim: SportText.season(AppClock.now)).font(.subheadline)
        }
        if sport == .ski { SkiDayRow { app.open(.outdoor(.skiDay(area.id))) } }
        if store.saysItMeasures(app.location) { SportMeasuringRow(store: store) }
        else if store.saysItEnded(app.location) { SportMeasuringEnded(store: store) }
        OutdoorFacts(facts: [
            .init(id: "lifts", label: "Lifts", value: "\(lifts.count)"),
            .init(id: "places", label: "Places", value: "\(area.places.count)"),
        ])
        if !figures.rows.isEmpty { ways(figures) }
        if !lifts.isEmpty { liftList(lifts) }
        maps
        if !area.places.isEmpty { places }
        OutdoorAttribution(text: "© OpenStreetMap contributors")
    }

    // MARK: Runs and trails

    private func ways(_ f: SportAreaFigures) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeading(sport == .ski ? "Runs" : "Trails") {
                Text(verbatim: SportText.kilometres(f.km)).font(.body.weight(.semibold)).monospacedDigit()
            }
            .padding(.top, -12)
            .accessibilityElement(children: .combine)
            SlopesBar(figures: f, sport: sport).padding(.vertical, 6)
            ForEach(f.rows) { r in
                HStack(spacing: 12) {
                    GradeDot(ink: sport.ink(r.grade))
                    Text(verbatim: r.name)
                    Spacer(minLength: 8)
                    Text(verbatim: SportText.kilometres(r.km)).monospacedDigit().foregroundStyle(.secondary)
                }
                .frame(minHeight: 38)
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: Lifts

    private static let few = 6

    private func liftList(_ rows: [SportLiftRow]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeading("Lifts").padding(.top, -12)
            if let lifts = store.lifts {
                Toggle(isOn: Binding(get: { lifts.isOn }, set: { store.setLiftStates($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Lift busyness")
                        Text("Which lifts are open, and about how long the wait is (an estimate).").font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(Palette.accent)
                .padding(.vertical, 6)
                if let s = lifts.summary(area) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: s.text).font(.subheadline.weight(.semibold)).contentTransition(.numericText())
                        Text(verbatim: s.source).font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 6)
                    .accessibilityElement(children: .combine)
                }
            }
            ForEach(showsAllLifts ? rows : Array(rows.prefix(Self.few))) { r in
                Button { app.open(.outdoor(.lift(sport, area.id, r.index))) } label: {
                    OutdoorRow(title: r.name, detail: r.kind) {
                        if let isOpen = store.lifts?.isOpen(area.id, r.index) { LiftStateText(isOpen: isOpen) }
                    }
                }
                .buttonStyle(.row)
            }
            if !showsAllLifts, rows.count > Self.few { ShowAllButton(count: rows.count, isOn: $showsAllLifts) }
        }
        .animation(still ? nil : .default, value: store.lifts?.known[area.id])
        .task(id: store.lifts?.isOn) { await store.lifts?.status(of: area) }
    }

    // MARK: Piste maps and places

    @ViewBuilder private var maps: some View {
        let maps = store.pisteMaps(area.id)
        if !maps.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(maps.enumerated()), id: \.offset) { i, m in
                    Button { outdoors.open(m, of: area.info, openURL) } label: {
                        OutdoorRow(
                            title: maps
                                .count > 1 ? String(localized: "Piste map \(i + 1)") : String(localized: "Piste map"),
                            detail: m.url.host()
                        ) {
                            Image(systemName: m.isPicture ? "chevron.forward" : "arrow.up.right")
                                .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                                .accessibilityLabel(m.isPicture ? Text(verbatim: "") : Text("Opens in the browser"))
                        }
                    }
                    .buttonStyle(.row)
                }
            }
        }
    }

    private var places: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeading(sport == .ski ? "Eat and drink" : "Places").padding(.top, -12)
            ForEach(Array(area.places.enumerated()).prefix(showsAllPlaces ? .max : Self.few), id: \.offset) { i, p in
                Button { app.open(.outdoor(.place(sport, area.id, i))) } label: {
                    OutdoorRow(title: p.name, detail: sport.placeName(p.kind)) { EmptyView() }
                }
                .buttonStyle(.row)
            }
            if !showsAllPlaces, area.places.count > Self.few { ShowAllButton(
                count: area.places.count,
                isOn: $showsAllPlaces
            ) }
        }
    }
}

extension SportStore {
    /// Your speed is measured right now, or would be had you not stopped it.
    func saysItMeasures(_ location: LocationService) -> Bool {
        location
            .isPrecise && (watching != .off || isStoppedToday)
    }
    /// It ended by itself.
    func saysItEnded(_ location: LocationService) -> Bool {
        location.isPrecise && hasEnded
    }
}

/// That your speed is measured, also with the phone locked, and how to stop it: what the blue sign in the status bar is there for.
/// On an area's card, and in Settings › Privacy.
struct SportMeasuringRow: View {
    let store: SportStore

    var body: some View {
        let isStopped = store.isStoppedToday, isSki = store.sport == .ski
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isStopped ? "Your speed is not measured today" : isSki ? "Measuring your skiing speed" :
                    "Measuring your riding speed")
                    .font(.subheadline.weight(.semibold))
                Text(isStopped ?
                    (isSki ? "You stopped it. It starts again tomorrow in a ski area." :
                        "You stopped it. It starts again tomorrow in a bike area.")
                    :
                    "Also with your iPhone locked, until you leave the area or nothing is measured for a while. Kept only on this device.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Button(isStopped ? "Measure again" : "Stop measuring") {
                if isStopped { store.measureAgain() } else { store.stopMeasuring() }
            }.buttonStyle(.chip())
        }
    }
}

/// That measuring ended by itself, on an area's card.
struct SportMeasuringEnded: View {
    let store: SportStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Measuring your speed has ended: nothing was measured for a while.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Measure again") { store.measureAgain() }.buttonStyle(.chip())
        }
    }
}

/// "Open" or "Closed", in words and in colour.
struct LiftStateText: View {
    let isOpen: Bool

    var body: some View {
        Text(isOpen ? "Open" : "Closed").font(.subheadline.weight(.medium))
            .foregroundStyle(isOpen ? Palette.live : Palette.alert)
    }
}

/// How many kilometres of each difficulty there are, side by side. The rows under it say the same in words.
private struct SlopesBar: View {
    let figures: SportAreaFigures
    let sport: Sport

    var body: some View {
        GeometryReader { g in
            let room = g.size.width - 2 * CGFloat(figures.rows.count - 1), least: CGFloat = 4
            // (a short one still shows, and takes that from the others)
            let widths = figures.rows.map { max(least, room * $0.km / max(figures.km, 0.001)) }, sum = widths.reduce(
                0,
                +
            )
            HStack(spacing: 2) {
                ForEach(Array(figures.rows.enumerated()), id: \.offset) { i, r in
                    Rectangle().fill(Color(sport.ink(r.grade))).frame(width: max(0, widths[i] * room / sum))
                }
            }
        }
        .frame(height: 10)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }
}
