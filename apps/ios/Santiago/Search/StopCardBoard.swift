import SwiftUI

/// What a stop's card has in its middle, as on the web (apps/web/src/app/platforms.ts): the stops beside it and the next departures as a table,
/// asked again every half minute while the card is looked at.
struct StopCardBoard: View {
    let stop: AppPlace
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.scenePhase) private var scene
    @Environment(\.page) private var page
    @Environment(\.route) private var route
    /// Made once the card is on the screen: the card is drawn again at every fix, and a default would be made anew each time.
    @State private var model: DeparturesModel?
    @State private var limit = DepartureBoard.few
    @State private var near: [PlatformStop] = []
    @State private var round = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !near.isEmpty { alsoNear }
            Ticking(every: 5) { board(now: $0) }
        }
        .boardTurns(turn) {
            let model = model ?? DeparturesModel()
            self.model = model
            await model.open(stop, stops: app.stops as? StopStore)
        } ask: { await model?.load(stop) }
        .task(id: stop.id) {
            guard let pack = await (app.stops as? StopStore)?.load() else { return }
            let own = stop.kanteID.flatMap(pack.stop(id:)) ?? pack.stop(id: stop.id)
            near = pack.stops(near: stop.coordinate, within: 1000)
                .filter { $0.stop.uic != own?.uic && $0.stop.name != stop.name }.prefix(3).map(\.stop)
        }
    }

    private var turn: BoardTurn {
        BoardTurn(
            stop: stop.id,
            round: round,
            isOnline: model?.isOnline ?? true,
            isLookedAt: app.isLookedAt(page, route, search),
            isInBackground: scene == .background
        )
    }

    private var alsoNear: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Text("Also near").foregroundStyle(.secondary).padding(.trailing, 2)
                ForEach(near) { s in
                    Button { search.openCard(SearchResult(place: s.place())) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: s.name).fontWeight(.semibold)
                            Text(verbatim: Self.word(s.mode)).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(Palette.quiet, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressFade())
                }
            }
            .padding(.horizontal, 20)
        }
        .knowsItsDrag()
        .padding(.horizontal, -20)
    }

    private static func word(_ m: PlatformStop.Mode) -> String {
        switch m {
        case .train: AppText.string("Train")
        case .tram: AppText.string("Tram")
        case .bus: AppText.string("Bus")
        case .boat: AppText.string("Boat")
        case .cable: AppText.string("Cable car")
        }
    }

    @ViewBuilder private func board(now: Date) -> some View {
        switch model?.phase ?? .loading {
        case .loading:
            HStack(spacing: 10) { ProgressView(); Text("Loading departures…").foregroundStyle(.secondary) }.padding(
                .vertical,
                12
            ).accessibilityElement(children: .combine)
        case .failed(let why):
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: why).foregroundStyle(.secondary)
                Button("Try again") { model?.again(); round += 1 }.buttonStyle(.chip())
            }
        case .loaded:
            let list = DepartureList(model?.board ?? [], edge: nil, now: now, limit: limit)
            VStack(alignment: .leading, spacing: 0) {
                if let note = list.note { Text(verbatim: note).foregroundStyle(.secondary).padding(.vertical, 8) }
                ForEach(list.rows) { row in
                    if row.id != list.rows.first?.id { ThinLine() }
                    if let vehicle = row.vehicle, !row.departure.cancelled {
                        Button { search.openVehicle(vehicle) } label: { StopBoardRow(row: row) }.buttonStyle(.row)
                            .accessibilityHint("Follows it on the map")
                    } else { StopBoardRow(row: row) }
                }
                if let note = model?
                    .staleNote
                { Text(line: note).font(.subheadline).foregroundStyle(.secondary).padding(
                    .vertical,
                    8
                ) } else if model?.isPaused == true {
                    Text("Live updates paused").font(.subheadline).foregroundStyle(.secondary).padding(
                        .vertical,
                        8
                    )
                }
                if list.hasMore {
                    Button("Later departures") { withAnimation(.smooth) { limit += DepartureBoard.few } }
                        .font(.body.weight(.medium)).foregroundStyle(Palette.accentInk)
                        .buttonStyle(.words).frame(minHeight: 48)
                }
            }
        }
    }
}

/// "13:48  S2  Ziegelbrücke  +1′  ⎕32": time, line, where to, how late, and the platform in a thin box.
private struct StopBoardRow: View {
    let row: DepartureList.Row
    @Environment(\.dynamicTypeSize) private var size
    @ScaledMetric(relativeTo: .body) private var timeWidth = 48.0

    var body: some View {
        let d = row.departure, isLarge = size.isAccessibilitySize
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(verbatim: SwissTime.clock(d.api.dep)).font(.body.bold().monospacedDigit())
                    .strikethrough(d.cancelled).fixedSize()
                    .frame(minWidth: isLarge ? nil : timeWidth, alignment: .leading)
                LineBadge(d.line)
                if !isLarge { towards }
                Spacer(minLength: 0)
                if d.cancelled { Text("Cancelled").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.alert) }
                else if d
                    .lateMinutes >
                    0
                {
                    Text(verbatim: SwissTime.shortDelay(d.lateMinutes, mark: "′"))
                        .font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(Palette.alert)
                        .fixedSize()
                }
                if let p = row.platform { platform(p) }
            }
            if isLarge { towards }
        }
        .padding(.vertical, 9)
        .frame(minHeight: 50)
        .opacity(d.cancelled ? 0.6 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
    }

    private var towards: some View {
        Text(verbatim: row.departure.towards).lineLimit(size.isAccessibilitySize ? 3 : size >= .xxLarge ? 2 : 1)
            .multilineTextAlignment(.leading)
    }

    private func platform(_ p: String) -> some View {
        let changed = row.insteadOf != nil
        return HStack(spacing: 4) {
            if changed { Image(systemName: "exclamationmark.triangle").imageScale(.small) }
            Text(verbatim: p).monospacedDigit()
        }
        .font(.subheadline.weight(.semibold)).fixedSize()
        .foregroundStyle(changed ? AnyShapeStyle(Palette.alert) : AnyShapeStyle(.primary))
        .padding(.horizontal, 7)
        .frame(minWidth: 30, minHeight: 28)
        .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(
            changed ? AnyShapeStyle(Palette.alert) : AnyShapeStyle(.separator),
            lineWidth: 1
        ) }
    }

    private var spoken: String {
        let d = row.departure
        return [
            SwissTime.clock(d.api.dep),
            "\(d.line.mode.word) \(d.line.label)",
            d.towards,
            d.cancelled ? String(localized: "Cancelled") : d.lateMinutes > 0 ? SheetTime
                .spoken(late: d.lateMinutes) : nil,
            row.platform.map { "\(d.noun) \($0)" + (row.insteadOf.map { ", \(String(localized: "not \($0)"))" } ?? "") }
        ].compactMap { $0 }.joined(separator: ", ")
    }
}
