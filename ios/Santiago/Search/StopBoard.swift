import SwiftUI

/// The next departures of a stop, or of one of its platforms, on a card at its place on the map (`openPlatform` in src/app/platforms.ts):
/// asked again every half minute while it is looked at. A departure's vehicle is followed from it.
struct StopBoard: View {
    let stop: AppPlace
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.scenePhase) private var scene
    @Environment(\.route) private var route
    /// Made once the card is there: a default would be made anew each time it is drawn.
    @State private var model: DeparturesModel?
    @State private var limit = DepartureBoard.few
    @State private var near: [PlatformStop] = []
    @State private var round = 0

    init(stop: AppPlace, model: DeparturesModel? = nil) {
        self.stop = stop
        _model = State(initialValue: model)
    }

    /// The platform it is of; nil: the whole stop.
    private var ref: String? { stop.info?["platform"].flatMap { $0.isEmpty ? nil : $0 } }
    private var mode: PlatformStop.Mode { model?.stop?.mode ?? .bus }
    private var name: String { model?.stop?.name ?? stop.name }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head
            if !near.isEmpty { alsoNear }
            Ticking(every: 5) { board(now: $0) }
            if let note = model?.staleNote { words(Text(line: note)) }
            WrapLayout(spacing: 8, lineSpacing: 8) {
                Button { search.directions(to: model?.stop?.place() ?? stop) } label: { Label { Text("Directions") } icon: { Icon(WebIcon.Bar.plan, size: 16) } }
                    .buttonStyle(.mapCard)
                StationCardAction(stationID: model?.stop.map { String($0.uic) } ?? stop.kanteID ?? stop.id, name: name, platform: ref ?? "", coordinate: stop.coordinate)
            }
            .padding(.top, 10)
        }
        .mapCardLook()
        .boardTurns(turn) {
            let model = model ?? DeparturesModel()
            self.model = model
            await model.open(stop, stops: app.stops as? StopStore)
        } ask: { await model?.load(stop) }
        .task(id: stop.id) {
            guard ref == nil else { return }
            async let others: Void = findNear()
            // (the search bar has come by then and the home sheet gone: another part of the map is free)
            if (try? await Task.sleep(for: .milliseconds(60))) != nil, search.mapReturn?.isNew(board: .departures(stop)) != false { fly() }
            await others
        }
    }

    private var turn: BoardTurn {
        BoardTurn(stop: stop.id, round: round, isOnline: model?.isOnline ?? true, isLookedAt: app.isLookedAt(route, search), isInBackground: scene == .background)
    }

    /// A whole stop is shown with room for its card under it (`openStopBoard`); a platform was tapped, it is in sight.
    private func fly() {
        let map = app.map, zoom = max(map.zoom, 17), high = app.screen.size.height, middle = (map.insets.top + high - map.insets.bottom) / 2
        let south = (middle - high * 0.28) * MapZoom.metresPerPoint(zoom: zoom, latitude: stop.latitude)
        map.show(.init(latitude: stop.latitude - south * 360 / MapZoom.equatorM, longitude: stop.longitude), zoom: zoom, most: 2.5)
    }

    private func findNear() async {
        guard let pack = await (app.stops as? StopStore)?.load()?.pack else { return }
        let own = pack.stop(of: stop)
        near = pack.stops(near: stop.coordinate, within: 1000).filter { $0.stop.uic != own?.uic }.prefix(3).map(\.stop)
    }

    // MARK: Its parts

    private var head: some View {
        HStack(spacing: 10) {
            Group {
                if let ref { Text(verbatim: ref).type(15, 700).monospacedDigit().lineLimit(1) } else { Icon(mode.icon, size: 18, line: 2.2) }
            }
            .padding(.horizontal, 6)
            .frame(minWidth: 30, minHeight: 30)
            .foregroundStyle(Color(hex: 0x3A3A3C))
            .background { Capsule(style: .circular).fill(.white).stroke(Color.black.opacity(0.18), lineWidth: 1) }
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: name).type(15, 600).lineLimit(1)
                Text(verbatim: kind).type(13).foregroundStyle(Palette.barSecondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .contentShape(Rectangle())
        .contextMenu { PlaceActions(place: stop) }
    }

    /// "Platform 7 · Level −1", "Station", "Stop".
    private var kind: String {
        guard let ref else { return mode == .train || mode == .cable ? String(localized: "Station") : String(localized: "Stop") }
        let level = model?.edge?.points.first.flatMap { model?.stop?.edges[$0].level }
        return "\(mode.noun) \(ref)" + (level.map { $0 == 0 ? "" : " · \(String(localized: "Level \(QuayText.level(Float($0)))"))" } ?? "")
    }

    private var alsoNear: some View {
        FadingRow(spacing: 6, insets: EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14)) {
            Text("Also near:").type(13).foregroundStyle(Palette.barSecondary)
            ForEach(near) { s in
                Button { app.open(.departures(s.place())) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(verbatim: s.name).type(13, 600)
                        Text(verbatim: s.mode.line.word).type(10.83).foregroundStyle(Palette.barSecondary.mix(with: Palette.barText, by: 0.2))
                    }
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(Palette.barText.opacity(0.09), in: Capsule(style: .circular))
                }
                .buttonStyle(PressFade())
            }
        }
        .padding(.horizontal, -14)
        .padding(.top, 8)
    }

    private func words(_ text: Text) -> some View { text.type(13).foregroundStyle(Palette.barSecondary).padding(.top, 8) }

    @ViewBuilder private func board(now: Date) -> some View {
        switch model?.phase ?? .loading {
        case .loading: words(Text("Loading departures…"))
        case .failed(let why):
            words(Text(verbatim: why))
            Button("Try again") { model?.again(); round += 1 }.buttonStyle(.mapCard).padding(.top, 10)
        case .loaded:
            let list = DepartureList(model?.board ?? [], edge: model?.edge, now: now, limit: limit)
            if let note = list.note { words(Text(verbatim: note)) }
            if !list.rows.isEmpty {
                FittedScroll(most: min(app.screen.size.height * 0.56, 520)) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(list.rows) { row in
                            Palette.hair.frame(height: 1)
                            if let vehicle = row.vehicle {
                                Button { search.openVehicle(vehicle) } label: { StopBoardRow(row: row) }.buttonStyle(PressFade()).accessibilityHint("Follows it on the map")
                            } else { StopBoardRow(row: row) }
                        }
                        if list.hasMore {
                            Palette.hair.frame(height: 1)
                            Button { limit += DepartureBoard.few } label: {
                                Text("Later departures").type(14, 600).foregroundStyle(Palette.accentInk).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                            }
                            .buttonStyle(.words)
                        }
                    }
                }
                .padding(.top, 8)
            }
        }
    }
}

/// "13:48  S2  Ziegelbrücke  +1′  32" (`.pf-row`): time, line, where to, how late, and the platform in a thin box.
private struct StopBoardRow: View {
    let row: DepartureList.Row
    @Environment(\.dynamicTypeSize) private var size
    @ScaledMetric private var unit = 1.0

    var body: some View {
        let d = row.departure, isLarge = size.isAccessibilitySize
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                struck(Text(verbatim: SwissTime.clock(d.api.dep))).type(14, 600).monospacedDigit().fixedSize().frame(minWidth: 42 * unit, alignment: .leading)
                LineBadge(d.line, size: .small)
                if isLarge { Spacer(minLength: 0) } else { towards }
                if d.cancelled { Text("Cancelled").type(13, 600).foregroundStyle(Palette.alert).fixedSize() }
                else if d.lateMinutes > 0 { Text(verbatim: SwissTime.shortDelay(d.lateMinutes, mark: "′")).type(13, 600).monospacedDigit().foregroundStyle(Palette.alert).fixedSize() }
                if let p = row.platform { platform(p) }
            }
            if isLarge { towards }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
    }

    private var towards: some View {
        struck(Text(verbatim: row.departure.towards)).type(14).lineLimit(size.isAccessibilitySize ? 3 : 1).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func struck(_ text: Text) -> Text {
        row.departure.cancelled ? text.strikethrough().foregroundStyle(Palette.barSecondary) : text
    }

    /// A changed one is in the colour of a warning.
    private func platform(_ p: String) -> some View {
        let isChanged = row.insteadOf != nil, box = RoundedRectangle(cornerRadius: 5, style: .circular)
        return HStack(spacing: 3) {
            if isChanged { Icon(WebIcon.K.alert, size: 12, line: 2.2) }
            Text(verbatim: p).type(13, 600).monospacedDigit()
        }
        .fixedSize()
        .foregroundStyle(isChanged ? Palette.warnOnTint : Palette.barText)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .frame(minWidth: 26)
        .background(isChanged ? Palette.warn.opacity(0.15) : .clear, in: box)
        .overlay { box.strokeBorder(isChanged ? Palette.warn.opacity(0.45) : Palette.barText.opacity(0.22), lineWidth: 1) }
    }

    private var spoken: String {
        let d = row.departure
        return [SwissTime.clock(d.api.dep), "\(d.line.mode.word) \(d.line.label)", d.towards,
                d.cancelled ? String(localized: "Cancelled") : d.lateMinutes > 0 ? SheetTime.spoken(late: d.lateMinutes) : nil,
                d.cancelled ? nil : d.headwayMin.map { String(localized: "every \($0) min") },
                row.platform.map { "\(d.noun) \($0)" + (row.insteadOf.map { ", \(String(localized: "not \($0)"))" } ?? "") }].compactMap { $0 }.joined(separator: ", ")
    }
}

extension PlatformStop.Mode {
    /// (`icon` in src/app/journey-steps.ts)
    var icon: WebIcon {
        switch self {
        case .train: WebIcon.Step.train
        case .tram: WebIcon.Step.tram
        case .bus: WebIcon.Step.bus
        case .boat: WebIcon.Step.boat
        case .cable: WebIcon.Step.cable
        }
    }
}
