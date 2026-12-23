import SwiftUI

/// The first page: when to leave for work, for home and for the usual places, and below what leaves from here. Nothing has to be typed
/// (docs/layout.md, "Now").
struct NowPage: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(LiveVehiclesStore.self) private var vehicles
    @Environment(\.scenePhase) private var scene
    @State private var store: NowStore?
    @State private var nearby = NearbyDepartures()

    /// It is looked at: only then it asks for anything.
    private var isOnShow: Bool { app.page == .now && app.path.isEmpty && scene == .active }

    var body: some View {
        PageFrame("Now") {
            if let store {
                TimelineView(.periodic(from: .now, by: 5)) { _ in cards(store, now: AppClock.now.timeIntervalSince1970) }
            }
            PaceNotice()
            if !needsLocation { NearbyDeparturesView(model: nearby).padding(.top, 10) }
        }
        .refreshable {
            await store?.refresh(all: true)
            await nearby.refresh(near: app.here, me: app.location.location, directory: app.stops, force: true)
        }
        .task(id: isOnShow) {
            let store = store ?? NowScenes.stand(app, search) ?? NowStore(app: app, search: search)
            self.store = store
            if isOnShow { await store.run() }
        }
        // (this page is always there: back from a departure's vehicle the map is as it was)
        .onChange(of: app.mapPath) { old, path in search.mapReturn?.moved(from: old, to: path, willReturn: vehicles.stopFollowing) }
    }

    /// Nobody knows where you are, and it can be asked for.
    private var needsLocation: Bool { NowScenes.hidesLocation || (app.location.location == nil && !app.location.isAuthorized) }

    @ViewBuilder private func cards(_ store: NowStore, now: Double) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if needsLocation {
                QuietRow(symbol: "location", title: Text("Show what leaves near you"), detail: Text("Your location shows the stops around you and starts journeys there.")) {
                    askForLocation()
                }
            } else {
                ForEach(store.cards) { c in LeaveCard(card: c, now: now, isOnline: store.isOnline, store: store) }
            }
            if store.missing.count == 2 {
                QuietRow(symbol: AppSymbol.house, title: Text("Add Home and Work")) { search.startAssigning(.home) }
            } else if let role = store.missing.first {
                QuietRow(symbol: role.icon.symbol, title: role == .home ? Text("Set home") : Text("Set work")) { search.startAssigning(role) }
            }
        }
        .padding(.top, needsLocation || store.cards.isEmpty ? 8 : 0) // (a row without a card's edge, right under the heading)
        .animation(.smooth, value: store.cards.map(\.id))
    }

    /// The question of the system; once it was answered with no, only the iPhone's Settings can change that.
    private func askForLocation() {
        if app.location.authorization == .notDetermined { app.location.start() }
        else if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}

/// "Work · Bus 107 · Bay T · there 08:15 · Leave in 6 min".
struct LeaveCard: View {
    let card: NowStore.Card
    let now: Double
    let isOnline: Bool
    let store: NowStore
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.dynamicTypeSize) private var typeSize

    private var place: AppPlace { card.target.to.searchResult.appPlace }
    private var next: NowOption? { NowOption.next(card.options, now: now) }

    var body: some View {
        let next = next, isLarge = typeSize.isAccessibilitySize
        Button { search.plan(to: place) } label: {
            // (very large text: how soon stands under the name)
            let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 14))
            layout {
                Image(symbol: symbol).font(.system(size: 21)).frame(width: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    name.font(.title3.weight(.semibold)).lineLimit(isLarge ? 4 : 2)
                    detail(next)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let next { LeaveIn(option: next, now: now) } else if card.asked == nil, !card.failed, isOnline { ProgressView() }
            }
            .padding(18)
            .frame(minHeight: 84)
            .background(Palette.tile, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(PressFade())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken(next)))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Shows the connections")
        .accessibilityActions { actions }
        .contextMenu { actions }
        .contentShape(.contextMenuPreview, shape)
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 24, style: .continuous) }

    private var symbol: String {
        switch card.target.kind {
        case .home: AppSymbol.house
        case .work: "briefcase"
        case .route: "point.topleft.down.to.point.bottomright.curvepath"
        }
    }

    private var title: String {
        switch card.target.kind {
        case .home: String(localized: "Home")
        case .work: String(localized: "Work")
        case .route: card.target.to.title
        }
    }
    private var name: Text { Text(verbatim: title) }

    /// The first ride and its platform; without a connection from when it is; else why there is nothing.
    @ViewBuilder private func detail(_ next: NowOption?) -> some View {
        Group {
            if let next {
                if let line = next.lineText {
                    Text(verbatim: [line, next.insteadOf == nil ? next.platform : nil].compactMap(\.self).joined(separator: "\u{A0}· "))
                    if next.insteadOf != nil, let quay = next.quayText {
                        Label { Text(verbatim: quay) } icon: { Image(systemName: "exclamationmark.triangle") }.foregroundStyle(Palette.alert)
                    }
                } else { Text("On foot") }
                Text("there \(SwissTime.clock(UInt32(next.arrive)))").monospacedDigit()
                if isStale { Text("No connection · as of \(asOf)") }
            } else if !isOnline || card.failed {
                Text(isOnline ? "Connections unavailable right now" : "No connection")
            } else if card.hasNoWay {
                Text("No connection found right now")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private var isStale: Bool { !isOnline || card.failed }
    private var asOf: String { SwissTime.clock(card.asked.map { UInt32($0) } ?? 0) }

    private func spoken(_ next: NowOption?) -> String {
        guard let next else {
            return [title, card.asked == nil && !card.failed && isOnline ? String(localized: "Searching…")
                : !isOnline ? String(localized: "No connection") : card.failed ? String(localized: "Connections unavailable right now") : String(localized: "No connection found right now")]
                .joined(separator: ". ")
        }
        let m = NowOption.minutes(next.leave, now: now)
        let when = m.map { $0 == 0 ? String(localized: "Leave now") : String(localized: "Leave in \(SwissTime.shortDuration($0 * 60))") }
            ?? String(localized: "Leave at \(SwissTime.clock(UInt32(next.leave)))")
        return [title, when, [next.lineText ?? String(localized: "On foot"), next.quayText].compactMap(\.self).joined(separator: ", "),
                String(localized: "arrive \(SwissTime.clock(UInt32(next.arrive)))"), isStale ? String(localized: "No connection · as of \(asOf)") : nil]
            .compactMap(\.self).joined(separator: ". ")
    }

    @ViewBuilder private var actions: some View {
        Button("Show on map", systemImage: "map") {
            app.page = .map
            search.select(card.target.to.searchResult)
        }
        switch card.target.kind {
        case .home, .work:
            let role: SavedRole = card.target.kind == .home ? .home : .work
            Button("Change", systemImage: "pencil") { search.startAssigning(role) }
        case .route:
            Button("Save", systemImage: "star") { if search.role(of: place) == nil { search.toggleStar(place) } }
        }
        Button("Remove", systemImage: "trash", role: .destructive) { withAnimation(.smooth) { remove() } }
    }

    private func remove() {
        switch card.target.source {
        case .savedPlace(let id): if let s = search.saved.list.first(where: { $0.id == id }) { search.removeSaved(s) }
        case .savedJourney(let id): if let t = search.savedTrips?.list().first(where: { $0.id == id }) { search.removeTrip(t) }
        case .history(let id): search.history.remove(id)
        }
        store.forget(card.id)
    }
}

/// "Leave in" and, large, how soon: the one thing the page is opened for.
struct LeaveIn: View {
    let option: NowOption
    let now: Double
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let m = NowOption.minutes(option.leave, now: now)
        VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 0) {
            (m == nil ? Text("Leave at") : m == 0 ? Text("Leave") : Text("Leave in")).font(.subheadline).foregroundStyle(.secondary)
            Group {
                if let m { m == 0 ? Text("Now") : Text("\(m) min") } else { Text(verbatim: SwissTime.clock(UInt32(option.leave))) }
            }
            .font(.title.bold().monospacedDigit())
            .contentTransition(.numericText(countsDown: true))
            .animation(.snappy, value: m)
        }
        .fixedSize()
    }
}

/// One line that offers something, without a card's weight.
struct QuietRow: View {
    let symbol: String
    let title: Text
    var detail: Text?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(symbol: symbol).font(.system(size: 20)).frame(width: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    title.font(.body.weight(.medium))
                    if let detail { detail.font(.subheadline).foregroundStyle(.secondary) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.footnote.weight(.medium)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

private extension NowOption {
    /// "Bay T"; where it is another one today, "Bay U, not T".
    var quayText: String? { platform.map { p in insteadOf.map { "\(p), \(String(localized: "not \($0)"))" } ?? p } }

    /// "Bus 107", "IC 1".
    var lineText: String? {
        guard let line else { return nil }
        let shown = ShownLine(line)
        // (a number alone says too little: "Bus 107"; "IC 1" says it all)
        return shown.label.first?.isNumber == true ? "\(shown.mode.word) \(shown.label)" : shown.label
    }
}

extension ShownLine {
    nonisolated init(_ l: NowOption.Line) { self.init(category: l.category, number: l.number, operator: l.operator, to: l.to) }
}
