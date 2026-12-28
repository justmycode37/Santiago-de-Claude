import SwiftUI

/// A card at the sheet's lowest height: what it is of on one line, and what one does with it most. (With very large text it has two lines.)
struct SmallCard<Lead: View, Buttons: View>: View {
    let title: Text
    /// Closing it ends more than the card.
    var closes: LocalizedStringKey = "Close"
    var onClose: (() -> Void)?
    @ViewBuilder let lead: Lead
    @ViewBuilder let buttons: Buttons
    @Environment(\.dynamicTypeSize) private var size

    init(
        _ title: Text,
        @ViewBuilder lead: () -> Lead = { EmptyView() },
        closes: LocalizedStringKey = "Close",
        onClose: (() -> Void)? = nil,
        @ViewBuilder buttons: () -> Buttons = { EmptyView() }
    ) {
        (self.title, self.closes, self.onClose, self.lead, self.buttons) = (title, closes, onClose, lead(), buttons())
    }

    var body: some View {
        let isLarge = size.isAccessibilitySize
        let words = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) :
            AnyLayout(HStackLayout(spacing: 10))
        HStack(spacing: 14) {
            words {
                lead.lineLimit(1).fixedSize(horizontal: !isLarge, vertical: true)
                title.lineLimit(isLarge && Lead.self == EmptyView.self ? 2 : 1).truncationMode(.tail)
            }
            .font(.headline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            buttons
            if let onClose { CloseButton(label: closes, action: onClose) }
        }
        .padding(.leading, 24)
        .padding(.trailing, 20)
        .modifier(SmallCardPlace())
    }
}

/// Where the line stands: in the middle of the glass, with the grabber over it. The glass is the whole of the sheet, with what is kept free at the
/// foot of the screen (that low the system draws all of it smaller, and lets it float): the middle of the one is the middle of the other.
struct SmallCardPlace: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var size

    static func height(_ size: DynamicTypeSize) -> CGFloat {
        size.isAccessibilitySize ? 124 : 76
    }

    func body(content: Content) -> some View {
        content
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            // (no further down than the lowest sheet can reach: the hint for a tap on the map is there at every height)
            .frame(maxWidth: .infinity, maxHeight: Self.height(size) + app.footInset)
            .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// The small layout of each card that can be in the map's sheet (as `SheetDestination` has the tall ones).
struct SmallSheetCard: View {
    let route: SheetRoute
    @Environment(AppModel.self) private var app

    var body: some View {
        switch route {
        case .place(let place): SmallPlaceCard(place: place)
        case .journeys: SmallJourneysCard()
        case .journeyDetail(let id): SmallJourneyCard(id: id)
        case .departures(let stop): SmallCard(Text(verbatim: stop.name), onClose: close)
        case .vehicle(let key): SmallVehicleCard(key: key)
        case .line: SmallLineCard()
        case .outdoor(let route): SmallOutdoorCard(route: route)
        case .event(let id): SmallEventCard(id: id)
        case .events: SmallCard(Text("Events"), onClose: close)
        case .languageCourses: SmallCard(Text("Language courses"), onClose: close)
        case .addons: SmallCard(Text("Add-ons"), onClose: close)
        case .stations3D: SmallCard(Text("Stations in 3D"), onClose: close)
        case .explore(let list): SmallCard(Text(list.title), onClose: close)
        case .tracking, .station3D, .station3DWalk,
             .suggestion: EmptyView() // (the guide's lowest height is a layout of its own; the others are not in the sheet)
        }
    }

    private func close() {
        app.paths[.map].removeAll { $0 == route }
    }
}

private struct SmallPlaceCard: View {
    let place: AppPlace
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search

    var body: some View {
        let now = search.latest(place)
        SmallCard(Text(verbatim: now.name), onClose: { app.close(place, now) }) {
            RoundButton(AppSymbol.directions, label: "Directions", isMain: true) { search.directions(to: now) }
        }
    }
}

private struct SmallJourneysCard: View {
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store

    var body: some View { SmallCard(
        store.join != nil ? Text("Join this trip") : Text("Journeys"),
        onClose: { app.closeTrip() }
    ) }
}

/// "09:07 – 11:14  La Chaux-de-Fonds"
private struct SmallJourneyCard: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(TripAddons.self) private var tripAddons: TripAddons?

    var body: some View {
        if let j = store.journey(id: id), let t = store.timelines[j.id] {
            let c = context(j), isCancelled = t.isCancelled(c)
            SmallCard(Text(verbatim: t.destination).fontWeight(.regular), lead: {
                Text(line: t.head(c).times).monospacedDigit().strikethrough(isCancelled)
                    .foregroundStyle(isCancelled ? .secondary : .primary)
            }, onClose: { app.closeTrip() })
        } else {
            SmallCard(Text("Journey"), onClose: { app.closeTrip() })
        }
    }

    private func context(_ j: Journey) -> SheetContext {
        var c = SheetContext(app: app, store: store, journey: j, now: AppClock.now)
        c.span = tripAddons?.times(of: j) ?? TripSpan()
        return c
    }
}

private struct SmallVehicleCard: View {
    let key: String
    @Environment(AppModel.self) private var app
    @Environment(LiveVehiclesStore.self) private var vehicles

    var body: some View {
        let vehicle = vehicles.vehicle(key), trip = vehicles.trip.flatMap { $0.key == key ? $0.trip : nil }
        let headsign = vehicle?.headsign ?? trip?.headsign ?? "", isFollowed = vehicles.followedKey == key
        SmallCard(Text(verbatim: headsign), lead: {
            if let line = vehicle?.line ?? trip?.line { LineBadge(ShownLine(line, to: headsign)) }
        }, closes: isFollowed ? "Stop following" : "Close", onClose: { app.leave(vehicle: key, vehicles) }, buttons: {
            RoundButton("dot.viewfinder", label: "Follow",
                        isMain: isFollowed)
            { // (filled while it is on, as the tall card's chip)
                Haptics.play(.toggle(!isFollowed))
                if isFollowed { vehicles.stopFollowing() } else { vehicles.follow(key) }
            }
            .accessibilityAddTraits(isFollowed ? .isSelected : [])
        })
    }
}

private struct SmallLineCard: View {
    @Environment(AppModel.self) private var app
    @Environment(LiveVehiclesStore.self) private var live

    var body: some View { SmallCard(
        Text(verbatim: live.line?.title ?? ""),
        onClose: { app.paths[.map].removeAll { $0 == .line } }
    ) }
}

private struct SmallEventCard: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(EventsStore.self) private var events

    var body: some View {
        SmallCard(
            events.event(id: id).map { Text(verbatim: $0.title) } ?? Text("Events"),
            onClose: { app.paths[.map].removeAll { $0 == .event(id) } }
        )
    }
}

private struct SmallOutdoorCard: View {
    let route: OutdoorRoute
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @Environment(SearchStore.self) private var search

    var body: some View {
        let hikes = outdoors.hikes
        switch route {
        case .area(let sport,
                   let id): card(outdoors.store(sport).areas.first { $0.id == id }?.shortName ?? sport.areaTitle)
        case .lift(let sport, let area, let i):
            let store = outdoors.store(sport), end = store.lift(i, in: area)
            card(
                end?.title ?? "",
                main: end
                    .map { store.wayThere($0, sport == .ski ? "Ski to this lift" : "Ride to this lift", app, search) }
            )
        case .place(let sport, let area, let i):
            let store = outdoors.store(sport), end = store.place(i, in: area)
            card(
                end?.title ?? "",
                main: end.map { store.wayThere($0, sport == .ski ? "Ski here" : "Ride here", app, search) }
            )
        case .way(let sport): card(outdoors.store(sport).way?.to.title ?? sport.routeTitle)
        case .skiDay: SmallCard(Text("Ski day"), onClose: { app.close(route) })
        case .hikes: SmallCard(Text("Hikes"), onClose: { app.close(route) })
        case .hike(let id):
            let hike = hikes.shown?.id == id ? hikes.shown : nil
            card((hike?.row ?? hikes.found.first { $0.id == id })?.name ?? String(localized: "Hike"),
                 main: hike.map { h in OutdoorMain("Directions") { search.plan(to: hikes.start(of: h)) } })
        }
    }

    private func card(_ title: String, main: OutdoorMain? = nil) -> some View {
        SmallCard(Text(verbatim: title), onClose: { app.close(route) }) {
            if let main { RoundButton(AppSymbol.directions, label: main.title, isMain: true, action: main.run) }
        }
    }
}
