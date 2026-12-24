import SwiftUI

/// A ski or bike area: its season, its runs or trails by difficulty, its lifts and whether they are open, places to eat, and the lift
/// company's piste maps. (The web has no such card; it is made of what its other cards are.)
struct SportAreaScreen: View {
    let sport: Sport
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @State private var isFitted = false

    var body: some View {
        let store = outdoors.store(sport), info = store.areas.first { $0.id == id }
        ScrollView { SportAreaLoader(store: store, id: id) { SportAreaContent(store: store, area: $0) } }
            .scrollIndicators(.hidden)
            .sheetHead {
                SheetHeader(Text(verbatim: info?.shortName ?? sport.areaTitle), subtitle: info.map { _ in Text(verbatim: sport.areaTitle) }, onClose: { app.close(.area(sport, id)) })
            }
            .accessibilityAction(.escape) { app.close(.area(sport, id)) }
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
        VStack(alignment: .leading, spacing: 0) {
            CardFigures(all: (figures.rows.isEmpty ? [] : [(SportText.kilometres(figures.km), sport == .ski ? "Runs" : "Trails")])
                + [("\(lifts.count)", "Lifts"), ("\(area.places.count)", "Places")])
            if sport == .ski { Text(verbatim: SportText.season(AppClock.now)).type(14, line: 19).foregroundStyle(Palette.ink2).padding(.horizontal, 16).padding(.top, 4) }
            if store.saysItMeasures(app.location) { SportMeasuringRow(store: store).padding(16) } else if store.saysItEnded(app.location) { SportMeasuringEnded(store: store).padding(16) }
            maps
            if !figures.rows.isEmpty { ways(figures) }
            if !lifts.isEmpty { liftList(lifts) }
            if !area.places.isEmpty { places }
            CardCredit(text: Text(verbatim: "© OpenStreetMap contributors"))
        }
    }

    // MARK: Runs and trails

    private func ways(_ f: SportAreaFigures) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeading(sport == .ski ? "Runs" : "Trails")
            SlopesBar(figures: f, sport: sport).padding(.vertical, 8)
            ForEach(f.rows) { r in
                HStack(spacing: 8) {
                    SportDot(sport: sport, grade: r.grade)
                    Text(verbatim: r.name).type(14.5, line: 20).foregroundStyle(Palette.ink).frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: SportText.kilometres(r.km)).type(13.5, line: 18).foregroundStyle(Palette.ink2)
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: Lifts

    private static let few = 6

    private func liftList(_ rows: [SportLiftRow]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeading("Lifts")
            if let lifts = store.lifts {
                Toggle(isOn: Binding(get: { lifts.isOn }, set: { store.setLiftStates($0) })) {
                    said(Text("Lift busyness"), Text("Which lifts are open, and about how long the wait is (an estimate)."))
                }
                .toggleStyle(WebSwitch())
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                if let s = lifts.summary(area) {
                    said(Text(verbatim: s.text), Text(verbatim: s.source)).padding(.horizontal, 16).padding(.bottom, 10).accessibilityElement(children: .combine)
                }
            }
            let shown = showsAllLifts ? rows : Array(rows.prefix(Self.few))
            ForEach(shown) { r in
                CardRow(Text(verbatim: r.name), line: line(r), isFirst: r.id == shown.first?.id) {
                    let path = area.lifts[r.index].path
                    let at = path[path.count / 2]
                    look(.lift(sport, area.id, r.index, at: at), at)
                }
            }
            if !showsAllLifts, rows.count > Self.few { all(rows.count) { showsAllLifts = true } }
        }
        .animation(still ? nil : .default, value: store.lifts?.known[area.id])
        .task(id: store.lifts?.isOn) { await store.lifts?.status(of: area) }
    }

    /// "Gondola", with "Open" or "Closed" where that is known.
    private func line(_ r: SportLiftRow) -> Text? {
        let state = store.lifts?.isOpen(area.id, r.index).map { Text($0 ? "Open" : "Closed").fontWeight(.semibold).foregroundStyle($0 ? Palette.live : Palette.alert) }
        let kind = r.kind.map { Text(verbatim: $0) }
        guard let kind, let state else { return kind ?? state }
        return Text("\(kind)\(Text(verbatim: "\u{A0}· "))\(state)")
    }

    private func said(_ title: Text, _ line: Text) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            title.type(14.5, 700, line: 20).foregroundStyle(Palette.ink)
            line.type(12, line: 16).foregroundStyle(Palette.ink2)
        }
        .multilineTextAlignment(.leading)
    }

    private func all(_ count: Int, _ show: @escaping () -> Void) -> some View {
        CardActions { Button { withAnimation(still ? nil : .snappy, show) } label: { Text("Show all \(count)") }.buttonStyle(.cardAction) }
    }

    /// Its card on the map, over the area's.
    private func look(_ route: OutdoorRoute, _ p: SportPoint) {
        app.detent = .mid
        app.map.setCamera(center: p.coordinate)
        app.open(.outdoor(route))
    }

    // MARK: Piste maps and places

    @ViewBuilder private var maps: some View {
        let maps = store.pisteMaps(area.id)
        if !maps.isEmpty {
            CardActions {
                ForEach(Array(maps.enumerated()), id: \.offset) { i, m in
                    Button { outdoors.open(m, of: area.info, openURL) } label: { CardActionTitle(maps.count > 1 ? "Piste map \(i + 1)" : "Piste map", icon: WebIcon.Sport.map) }
                        .buttonStyle(.cardAction)
                        .accessibilityHint(m.isPicture ? Text(verbatim: "") : Text("Opens in the browser"))
                }
            }
        }
    }

    private var places: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeading(sport == .ski ? "Eat and drink" : "Places")
            ForEach(Array(area.places.enumerated()).prefix(showsAllPlaces ? .max : Self.few), id: \.offset) { i, p in
                CardRow(Text(verbatim: p.name), line: Text(verbatim: sport.placeName(p.kind)), isFirst: i == 0) { look(.place(sport, area.id, i, at: p.point), p.point) }
            }
            if !showsAllPlaces, area.places.count > Self.few { all(area.places.count) { showsAllPlaces = true } }
        }
    }
}

extension SportStore {
    /// Your speed is measured right now, or would be had you not stopped it.
    func saysItMeasures(_ location: LocationService) -> Bool { location.isPrecise && (watching != .off || isStoppedToday) }
    /// It ended by itself.
    func saysItEnded(_ location: LocationService) -> Bool { location.isPrecise && hasEnded }
}

/// That your speed is measured, also with the phone locked, and how to stop it: what the blue sign in the status bar is there for.
/// On an area's card, and in Settings › Privacy.
struct SportMeasuringRow: View {
    let store: SportStore

    var body: some View {
        let isStopped = store.isStoppedToday, isSki = store.sport == .ski
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isStopped ? "Your speed is not measured today" : isSki ? "Measuring your skiing speed" : "Measuring your riding speed")
                    .type(14.5, 700, line: 20).foregroundStyle(Palette.barText)
                Text(isStopped ? (isSki ? "You stopped it. It starts again tomorrow in a ski area." : "You stopped it. It starts again tomorrow in a bike area.")
                    : "Also with your iPhone locked, until you leave the area or nothing is measured for a while. Kept only on this device.")
                    .type(13, line: 17.5).foregroundStyle(Palette.barSecondary).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Button(isStopped ? "Measure again" : "Stop measuring") { if isStopped { store.measureAgain() } else { store.stopMeasuring() } }.buttonStyle(.chip())
        }
    }
}

/// That measuring ended by itself, on an area's card.
struct SportMeasuringEnded: View {
    let store: SportStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Measuring your speed has ended: nothing was measured for a while.")
                .type(13, line: 17.5).foregroundStyle(Palette.barSecondary).fixedSize(horizontal: false, vertical: true)
            Button("Measure again") { store.measureAgain() }.buttonStyle(.chip())
        }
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
            let widths = figures.rows.map { max(least, room * $0.km / max(figures.km, 0.001)) }, sum = widths.reduce(0, +)
            HStack(spacing: 2) {
                ForEach(Array(figures.rows.enumerated()), id: \.offset) { i, r in
                    Rectangle().fill(Color(sport.ink(r.grade))).frame(width: max(0, widths[i] * room / sum))
                }
            }
        }
        .frame(height: 10)
        .clipShape(Capsule())
        .padding(.horizontal, 16)
        .accessibilityHidden(true)
    }
}
