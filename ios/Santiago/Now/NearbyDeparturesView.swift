import CoreLocation
import SwiftUI

/// The departures in the home sheet (`.home-list`, src/app/home.ts).
struct NearbyDeparturesView: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    let model: NearbyDepartures
    let isOnShow: Bool

    private var middle: CLLocationCoordinate2D { search.mapReturn?.middle ?? app.map.center }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            NearbyHeading(anchor: model.anchor)
            switch model.phase {
            case .loading: NearbyNote("Loading departures…")
            case .noStops: NearbyNote("No stops nearby. Move the map or search for a stop.")
            case .shown:
                MinuteView(isOn: isOnShow, goes: model.stops.flatMap { model.board($0)?.leaves(after: AppClock.now) ?? [] }, isCounted: true) { now in
                    let shown = model.stops.map { ($0, NearbyBoard.shown(model.board($0), failed: $0.failed, every: NearbyDepartures.every, now: now)) }
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(shown, id: \.0.id) { NearbyStopSection(stop: $0.0.stop, shown: $0.1, now: now, isOnline: app.journeys.isOnline) }
                        if shown.contains(where: \.1.isLacking) {
                            Button("Try again") { Task { await model.again(near: middle, directory: app.stops) } }.buttonStyle(.pill)
                        }
                    }
                }
            }
        }
        // (the connection lost or back: at once, so that the note is right and the departures are live again)
        .task(id: [isOnShow, app.journeys.isOnline]) {
            guard isOnShow else { return }
            var after = model.backAfter
            while !Task.isCancelled {
                await model.refresh(near: middle, directory: app.stops, after: after)
                after = NearbyDepartures.every
                try? await Task.sleep(for: .seconds(model.isStarted ? after : 1))
            }
        }
        .task(id: MapRest(middle, isOnShow)) {
            // (as the web waits: the map may be moved on)
            guard isOnShow, (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            await model.refresh(near: middle, directory: app.stops, after: NearbyDepartures.every)
        }
    }

    /// Where the map has come to rest.
    private struct MapRest: Equatable {
        let latitude, longitude: Double, isOnShow: Bool
        init(_ c: CLLocationCoordinate2D, _ isOnShow: Bool) { (latitude, longitude, self.isOnShow) = (c.latitude, c.longitude, isOnShow) }
    }
}

extension NearbyBoard.Shown {
    /// There is something to ask for again.
    var isLacking: Bool { switch self { case .unavailable: true; case .departures(_, let asOf): asOf != nil; case .loading, .none: false } }
}

private struct NearbyHeading: View {
    @Environment(AppModel.self) private var app
    let anchor: CLLocationCoordinate2D?

    var body: some View {
        let you = app.location.goodFix?.coordinate
        let isHere = anchor.map { a in you.map { CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) < 100 } ?? false } ?? true
        SheetHeading(isHere ? "Nearby departures" : "Departures near map centre")
    }
}

private struct NearbyNote: View {
    let text: Text
    init(_ text: LocalizedStringKey) { self.text = Text(text) }
    init(_ text: Text) { self.text = text }

    var body: some View { text.type(16, line: 20).foregroundStyle(Palette.ink2).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 14) }
}

private struct NearbyStopSection: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    let stop: NearbyStop
    let shown: NearbyBoard.Shown
    let now: Date
    let isOnline: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: openBoard) {
                HStack(spacing: 10) {
                    Text(verbatim: stop.name).type(15, 700).frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: Distance.shown(stop.shownDistance)).type(14).fixedSize()
                    Icon(WebIcon.K.right, size: 15)
                }
                .multilineTextAlignment(.leading)
                .foregroundStyle(Palette.ink2)
                .frame(minHeight: 44)
            }
            .buttonStyle(.row(bleed: 0, pressed: Palette.tonal))
            switch shown {
            case .loading: Skeleton().accessibilityHidden(false).accessibilityLabel("Loading departures…")
            case .unavailable: NearbyNote("Departures unavailable")
            case .none: NearbyNote("No departures in the next hours.")
            case .departures(let services, let asOf):
                ForEach(services) { d in
                    NearbyDepartureRow(departure: d, now: now, stale: asOf != nil) {
                        if d.cancelled || d.api.tripID.isEmpty { openBoard() } else { search.openVehicle("\(d.api.tripID)|\(d.api.serviceDate)") }
                    }
                }
                if let asOf { NearbyNote(Text(line: DeparturesModel.staleNote(since: asOf, isOnline: isOnline))) }
            }
        }
    }

    private func openBoard() { app.open(.departures(stop.place)) }
}

/// Line, where it goes and from which bay, and how soon.
struct NearbyDepartureRow: View {
    let departure: BoardDeparture
    let now: Date
    var stale = false
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // (very large text: the minutes stand beside the badge, where it goes below them)
        let isLarge = typeSize.isAccessibilitySize
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    LineBadge(departure.line, size: .board, hasIcon: departure.line.needsIcon)
                    if isLarge { Spacer(minLength: 0) } else { boarding }
                    HStack(spacing: 6) {
                        if departure.api.live, !departure.cancelled, !stale { LiveDot() }
                        time
                    }
                }
                if isLarge { boarding }
            }
            .padding(EdgeInsets(top: 10, leading: 0, bottom: 9, trailing: 0)) // (the line over it takes room)
            .frame(minHeight: 62)
        }
        .buttonStyle(.row(bleed: 0, pressed: Palette.tonal))
        .overlay(alignment: .top) { Palette.line.frame(height: 1) }
        .accessibilityElement(children: .combine)
        .accessibilityInputLabels([departure.towards])
    }

    private var boarding: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: departure.towards).type(16, 600, line: 20).foregroundStyle(Palette.ink)
            if let p = departure.platform {
                if let planned = departure.plannedPlatform {
                    Text(line: "\(departure.noun) \(planned) → \(p)").type(13, 700, line: 17.3).foregroundStyle(Palette.warn)
                        .accessibilityLabel(Text(verbatim: "\(departure.noun) \(p), \(String(localized: "not \(planned)"))"))
                } else {
                    Text(verbatim: "\(departure.noun) \(p)").type(13, line: 17.3).foregroundStyle(Palette.ink2)
                }
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var time: some View {
        let minutes = NearbyBoard.minutes(departure.date.timeIntervalSince1970, now: now.timeIntervalSince1970)
        return Group {
            if departure.cancelled { Text("Cancelled").type(15, 700, tracking: -0.55).foregroundStyle(Palette.alarm) } else {
                Group {
                    if let minutes { if minutes == 0 { Text("Now") } else { Text(verbatim: SwissTime.minutes(minutes)) } } else { Text(verbatim: SwissTime.clock(departure.date)) }
                }
                .type(21, 700, tracking: -0.55).foregroundStyle(Palette.ink)
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }
}
