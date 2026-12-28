import Foundation
import Observation

// What add-ons add to the planned trip (the web app's slots `journey.optionRows`, `journey.ends` and `journey.span`): ways to
// go part of it otherwise, offered above the journeys, and their part of the journey once one is taken. The journey screens
// ask `TripAddons` and know nothing of who answers. See docs/outdoors.md.

/// "Ski down to Furi": a way an add-on offers above the journeys.
struct TripOffer: Identifiable {
    var id: String
    var title: String
    /// SF Symbol.
    var symbol: String
    /// Around the lines' badges: "About 12 min on skis, then " … " · arrive 14:05". No lines: "on foot" stands for them.
    var before: String
    var lines: [ShownLine]
    var after: String
    /// Plans the trip that way.
    var take: () -> Void

    var text: String {
        before + (lines.isEmpty ? String(localized: "on foot") : lines.map(\.label).joined(separator: ", ")) + after
    }
}

enum TripSide: Sendable { case start, end }

/// An add-on's part before the journey's first leg or after its last.
struct TripPart: Identifiable {
    var id: String
    var symbol: String
    /// "Ski down to Furi", or "No way on skis right now".
    var title: String
    /// "With red · 2 lifts"
    var detail: String
    /// "12 min"; nil: there is no way.
    var duration: String?
    var note: String?
    var steps: [SportText.Step] = []
    /// The trip's own end: before the part at the start, after it at the end.
    var place: (time: Date, name: String)?
    /// Shows the way on the map.
    var open: () -> Void
}

protocol TripAddon: AnyObject {
    /// What is offered at this moment; asked while drawing, so it only reads what is planned.
    func offers(now: Date) -> [TripOffer]
    func part(_ side: TripSide, of journey: Journey) -> TripPart?
    /// When the trip starts or ends with the add-on's part; nil: as the journey does.
    func time(_ side: TripSide, of journey: Journey) -> Date?
}

/// The add-ons that take part in planning, in the environment.
@Observable
final class TripAddons {
    private(set) var list: [any TripAddon] = []
    #if DEBUG && canImport(UIKit) // (the tests on the Mac are without the scenes)
        init() {
            list = JourneyScenes.addons
        }
    #endif

    func add(_ addon: any TripAddon) {
        if !list.contains(where: { $0 === addon }) { list.append(addon) }
    }
    func remove(_ addon: any TripAddon) {
        list.removeAll { $0 === addon }
    }

    func offers(now: Date = AppClock.now) -> [TripOffer] {
        list.flatMap { $0.offers(now: now) }
    }
    func part(_ side: TripSide,
              of journey: Journey) -> TripPart?
    {
        list.lazy.compactMap { $0.part(side, of: journey) }.first
    }

    /// The times an add-on's part gives the trip.
    func times(of journey: Journey) -> TripSpan {
        func time(_ side: TripSide) -> Double? {
            list.lazy.compactMap { $0.time(side, of: journey) }.first?
                .timeIntervalSince1970
        }
        return TripSpan(start: time(.start), end: time(.end))
    }

    /// The whole trip's times as things are now, the add-on's part included. `timeline`: the journey's steps (`JourneyStore.timelines`).
    func span(of journey: Journey, _ timeline: JourneyTimeline?) -> (start: Date, end: Date) {
        func time(_ side: TripSide) -> Date? {
            list.lazy.compactMap { $0.time(side, of: journey) }.first
        }
        func at(_ t: Double?) -> Date? {
            t.map { Date(timeIntervalSince1970: $0) }
        }
        return (
            time(.start) ?? at(timeline?.start) ?? journey.departure,
            time(.end) ?? at(timeline?.end) ?? journey.arrival
        )
    }
}

/// Another start or end for the plan than the trip's own, while an add-on covers the rest: the journeys go from the valley you
/// ski down to, or to the lift you ski from. The trip keeps its ends in the fields; when they or the time change, it is over.
struct TripDetour: Equatable {
    var from: AppPlace?
    var to: AppPlace?
    /// Leaves then, instead of at the time asked for.
    var leaving: Date?
    /// For "Leave now", how long the add-on's way takes to `from` (s): planned again later, the journeys leave later too.
    var wayS: Double?

    func leaves(now: Date) -> Date? {
        leaving.map { at in wayS.map { max(at, SportTrip.upMinute(now + $0)) } ?? at }
    }

    /// Whether journeys planned between these ends are for this detour.
    func covers(from: AppPlace?,
                to: AppPlace?) -> Bool
    {
        from != nil && to != nil && (self.from == nil || self.from == from) &&
            (self.to == nil || self.to == to)
    }
}
