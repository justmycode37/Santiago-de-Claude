import Foundation

// Pure logic for the watch's complications, Smart Stack relevance and preconfigured recommendations (docs/watch.md).
// No UI, no WidgetKit, no PlatformPack loading: runs in the 30 MB watch extension and in logic tests on the Mac.

/// A public transit stop with its coordinates, written by the watch app (from `PlatformPack`) so the extension can build
/// location relevance clues without loading the stop pack itself.
nonisolated struct WatchStopPin: Codable, Hashable, Sendable {
    var stop: OutsideStop
    var latitude: Double
    var longitude: Double

    var isValid: Bool {
        latitude.isFinite && longitude.isFinite && abs(latitude) <= 90 && abs(longitude) <= 180
            && (latitude != 0 || longitude != 0) && !stop.stations.isEmpty
    }
}

nonisolated extension OutsideStore {
    private static let stopsKey = "outside.stops.v1"
    private static let stopPinsKey = "outside.stopPins.v1"
    private static let knownStopsKey = "outside.knownStops.v1"
    static let maxStarredStops = 8
    static let maxKnownStops = 16

    /// Starred stops (and last stop) written by the watch app from `WatchNews.stops`, for recommendations.
    var starredStops: [OutsideStop] { read(Self.stopsKey) ?? [] }
    @discardableResult
    func tell(stops: [OutsideStop]) -> Bool {
        let trimmed = Array(stops.prefix(Self.maxStarredStops))
        guard isOpen, starredStops != trimmed else { return false }
        write(trimmed.isEmpty ? nil : trimmed, Self.stopsKey)
        return true
    }

    /// Public coordinates of starred stops, written by the watch app for Smart Stack location relevance.
    var stopPins: [WatchStopPin] { read(Self.stopPinsKey) ?? [] }
    @discardableResult
    func tell(stopPins pins: [WatchStopPin]) -> Bool {
        let valid = Array(pins.filter(\.isValid).prefix(Self.maxStarredStops))
        guard isOpen, stopPins != valid else { return false }
        write(valid.isEmpty ? nil : valid, Self.stopPinsKey)
        return true
    }

    /// A stop already known without unpacking `PlatformPack`: starred stops, the last stop, or a chosen stop cached on first use.
    func knownStop(uic: String) -> OutsideStop? {
        if let s = starredStops.first(where: { $0.uic == uic }) { return s }
        if let last = lastStop, last.uic == uic { return last }
        let cached: [OutsideStop] = read(Self.knownStopsKey) ?? []
        return cached.first { $0.uic == uic }
    }

    /// Remembers a chosen stop's name so later background refreshes never have to load `PlatformPack`.
    func rememberKnown(_ stop: OutsideStop) {
        guard isOpen, !stop.uic.isEmpty, !stop.name.isEmpty else { return }
        var cached: [OutsideStop] = read(Self.knownStopsKey) ?? []
        cached.removeAll { $0.uic == stop.uic }
        cached.insert(stop, at: 0)
        write(Array(cached.prefix(Self.maxKnownStops)), Self.knownStopsKey)
    }
}

// MARK: - Smart Stack relevance

/// Pure relevance windows and scores for watchOS Smart Stack (`RelevanceKit` `RelevantContext` + `TimelineEntryRelevance`).
nonisolated enum WatchRelevance {
    /// A time window (Unix seconds, in the watch's system clock) during which a widget should surface in the Smart Stack.
    struct Window: Equatable, Sendable {
        var start: Double
        var end: Double
        /// Scheduled events (a trip) get higher priority than informational hints (cached ways to a place).
        var isScheduled: Bool
    }

    /// Relative score and duration for `TimelineEntryRelevance`.
    struct EntryScore: Equatable, Sendable {
        var score: Float
        var duration: Double
    }

    /// How long before `leave` a saved journey becomes relevant in the Smart Stack (45 min).
    static let tripLeadS = 45 * 60.0
    /// Radius around a starred stop for location-based departures relevance (m).
    static let stopRadiusM = 250.0
    /// Maximum starred stops registered as location clues so Smart Stack stays within system limits.
    static let maxStopPins = 4

    /// True when the iPhone is already showing this trip in the Smart Stack via its Live Activity, so our own
    /// Next trip card must not push itself up beside it.
    static func isPhoneLiveActivity(
        _ journey: OutsideJourney,
        watchTrips: WatchTrips,
        now: Double
    ) -> Bool {
        // A trip started on the watch has no iPhone Live Activity.
        guard watchTrips.own == nil else { return false }
        if journey.isFollowed { return true }
        if let phoneJourney = watchTrips.followed(now: now), WatchTripRules.isSame(phoneJourney, journey) {
            return true
        }
        if let phones = watchTrips.phones, phones.journey == nil,
           phones.destination == journey.destination,
           watchTrips.shown(WatchTexts(), now: now) != nil
        {
            return true
        }
        return false
    }

    /// Relevance windows for `NextTripWidget`, ordered by priority: a watch-started trip first, then upcoming saved
    /// journeys. Trips already followed on the iPhone (shown by its Live Activity) are omitted so they never double up.
    /// - Parameter clockError: `OutsideStore.clockError` (timetable minus watch clock), subtracted so system dates align.
    static func tripWindows(
        of journeys: [OutsideJourney],
        watchTrips: WatchTrips = WatchTrips(),
        now: Double,
        clockError: Double = 0
    ) -> [Window] {
        let active = journeys
            .filter { !$0.isOver(now) && !isPhoneLiveActivity($0, watchTrips: watchTrips, now: now) }
            .sorted { a, b in
                if a.isFollowed != b.isFollowed { return a.isFollowed }
                return (a.leave, a.arrive, a.id) < (b.leave, b.arrive, b.id)
            }
        return active.compactMap { j in
            let leadStart = j.leave - tripLeadS
            let start = j.isFollowed ? min(now, leadStart) : leadStart
            let end = j.arrive
            guard end > now, end > start else { return nil }
            return Window(start: start - clockError, end: end - clockError, isScheduled: true)
        }
    }

    /// Entry relevance for `NextTripEntry` at `now` (timetable time). Omitted while the iPhone Live Activity owns the trip.
    static func tripScore(
        of journeys: [OutsideJourney],
        watchTrips: WatchTrips = WatchTrips(),
        now: Double,
        isLast: Bool = false,
        isLocked: Bool = false
    ) -> EntryScore? {
        guard !isLocked, !isLast, let j = OutsideJourney.next(of: journeys, now: now),
              !isPhoneLiveActivity(j, watchTrips: watchTrips, now: now) else { return nil }
        let untilEnd = max(0, j.arrive - now)
        guard untilEnd > 0 else { return nil }
        if j.isFollowed || j.off(now) != nil {
            return EntryScore(score: 100, duration: untilEnd)
        }
        let toLeave = j.leave - now
        if toLeave <= tripLeadS {
            return EntryScore(score: 80, duration: untilEnd)
        }
        if toLeave <= 2 * 3600 {
            return EntryScore(score: 20, duration: max(60, toLeave - tripLeadS))
        }
        return nil
    }

    /// Entry relevance for `DeparturesEntry`: relevant while an upcoming departure runs within 20 minutes.
    static func boardScore(of board: KeptBoard?, now: Date, isLocked: Bool = false) -> EntryScore? {
        guard !isLocked, let board, let first = board.upcoming(now).first(where: { !$0.cancelled }) else { return nil }
        let ahead = first.date.timeIntervalSince(now)
        if ahead <= 20 * 60 {
            return EntryScore(score: 60, duration: max(60, ahead + KeptBoard.staysS))
        }
        return EntryScore(score: 15, duration: max(60, min(ahead - 20 * 60, 3600)))
    }

    /// Valid, deduplicated starred stop pins for location-based departures relevance.
    static func departuresPins(pins: [WatchStopPin], limit: Int = maxStopPins) -> [WatchStopPin] {
        var seen = Set<String>()
        var out: [WatchStopPin] = []
        for pin in pins where pin.isValid && seen.insert(pin.stop.uic).inserted {
            out.append(pin)
            if out.count == limit { break }
        }
        return out
    }

    /// Inferred-location pairings for `PlacesWidget`: suggest Home while at work, and Work while at home.
    struct InferredPlace: Equatable, Sendable {
        var place: OutsidePlace
        /// true: relevant at inferred `.work` (going home); false: relevant at inferred `.home` (going to work).
        var atWork: Bool
    }

    static func inferredPlaces(in places: [OutsidePlace]) -> [InferredPlace] {
        var out: [InferredPlace] = []
        if let home = places.first(where: { $0.id == OutsidePlace.home }) {
            out.append(InferredPlace(place: home, atWork: true))
        }
        if let work = places.first(where: { $0.id == OutsidePlace.work }) {
            out.append(InferredPlace(place: work, atWork: false))
        }
        return out
    }

    /// Time windows while cached `OutsideWays` for saved places are still valid.
    struct PlaceWindow: Equatable, Sendable {
        var place: OutsidePlace
        var window: Window
    }

    static func placeWayWindows(
        of ways: [String: OutsideWays],
        places: [OutsidePlace],
        now: Double,
        clockError: Double = 0
    ) -> [PlaceWindow] {
        places.compactMap { place in
            guard let known = ways[place.id], known.next(now) != nil else { return nil }
            let lastLeave = known.ways.filter { $0.ride != nil }.map(\.leave).max()
            let end = min(known.asked + OutsideWays.maxS, lastLeave ?? (known.asked + OutsideWays.maxS))
            let start = max(known.asked, now)
            guard end > start else { return nil }
            return PlaceWindow(
                place: place,
                window: Window(start: start - clockError, end: end - clockError, isScheduled: false)
            )
        }
    }

    /// Entry relevance for `PlacesEntry`: elevated only while a cached way to leave is active.
    static func placeScore(hasWay: Bool, leave: Double?, now: Double, isLocked: Bool = false) -> EntryScore? {
        guard !isLocked, hasWay else { return nil }
        let ahead = leave.map { $0 - now } ?? 1800
        if ahead <= 30 * 60 {
            return EntryScore(score: 40, duration: max(60, ahead + OutsideJourney.grace))
        }
        return EntryScore(score: 15, duration: max(60, min(ahead - 30 * 60, 3600)))
    }
}

// MARK: - Watch complication recommendations

/// Ready-made widget configurations for watchOS `recommendations()`, so the wearer does not have to search on the wrist.
nonisolated enum WatchRecommendations {
    struct DepartureChoice: Equatable, Sendable {
        /// nil: dynamic ("last opened stop").
        var stop: OutsideStop?
        var title: String
    }

    struct PlaceChoice: Equatable, Sendable {
        var place: OutsidePlace
        var title: String
    }

    /// Default "Departures" (last stop) first, then starred stops in order, then `lastStop` pinned if not already starred.
    static func departures(
        stops: [OutsideStop],
        lastStop: OutsideStop?,
        words: OutsideWords,
        limit: Int = 6
    ) -> [DepartureChoice] {
        var out = [DepartureChoice(stop: nil, title: words.departures)]
        var seen = Set<String>()
        for stop in stops + [lastStop].compactMap(\.self) {
            guard !stop.uic.isEmpty, !stop.name.isEmpty, seen.insert(stop.uic).inserted else { continue }
            out.append(DepartureChoice(stop: stop, title: stop.name))
            if out.count > limit { break }
        }
        return out
    }

    /// Set Home and Work first, then starred places, then unset Home/Work so both are always one tap away.
    static func places(state: OutsideState, maxStars: Int = 4) -> [PlaceChoice] {
        let roles = [OutsidePlace.home, OutsidePlace.work]
        let setRoles = roles.compactMap { id in state.places.first { $0.id == id } }
        let stars = Array(state.places.filter { $0.role == .star }.prefix(maxStars))
        let unsetRoles = roles.filter { id in !setRoles.contains { $0.id == id } }
            .map { missingRole($0, words: state.words) }
        return (setRoles + stars + unsetRoles).map { PlaceChoice(place: $0, title: $0.title) }
    }

    private static func missingRole(_ id: String, words: OutsideWords) -> OutsidePlace {
        if id == OutsidePlace.home {
            return OutsidePlace(id: id, role: .home, title: words.home, detail: words.set, symbol: AppSymbol.house)
        }
        return OutsidePlace(id: id, role: .work, title: words.work, detail: words.set, symbol: "briefcase")
    }
}

// MARK: - Concise labels for watch face slots

/// Short, localized labels for corner (`widgetLabel`), inline and circular complications; never uses bare English literals.
nonisolated enum WatchFaceLabels {
    /// Drops the town before a comma on tight faces ("Bern, Weissenbühl" → "Weissenbühl").
    static func shortStop(_ name: String) -> String {
        guard let comma = name.firstIndex(of: ",") else { return name }
        let rest = name[name.index(after: comma)...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? name : rest
    }

    /// One-line label under the minutes in a 42–50 pt circle for Next trip.
    static func tripCircle(badge: String?, stop: String) -> String {
        if let badge, !badge.isEmpty { return badge }
        return shortStop(stop)
    }

    /// Curved `widgetLabel` for Next trip (`accessoryCorner`).
    static func tripCorner(
        now: TripNow?,
        stop: OutsideJourney.Stop,
        says: String,
        isRightToLeft: Bool
    ) -> String {
        guard let n = now else { return says }
        if n.tone == .trouble { return n.title }
        let badge = n.badge?.label
        let place = shortStop(stop.name)
        var parts: [String] = []
        if let day = n.day {
            if let badge { parts.append(badge) }
            parts.append(day)
        } else if !stop.isThen, let sign = n.sign, let placeWord = n.place {
            // Changing at a platform: line + "Platform 7".
            if let badge { parts.append(badge) }
            parts.append("\(placeWord) \(sign)")
        } else if stop.isThen {
            // On board: where to get off, and the connecting line when there is a change after.
            parts.append(place)
            if n.isThen == true, let badge { parts.append(badge) }
        } else {
            if let badge { parts.append(badge) }
            if !place.isEmpty { parts.append(place) }
        }
        return LineOrder.line(parts.joined(separator: " · "), isRightToLeft: isRightToLeft)
    }

    /// Single line for Next trip (`accessoryInline`). Includes the platform sign when `place` is "Platform".
    static func tripInline(now: TripNow?, says: String, isRightToLeft: Bool) -> String {
        guard let n = now else { return says }
        if n.tone == .trouble { return n.title }
        let whereText: String = if let place = n.place, let sign = n.sign {
            "\(place) \(sign)"
        } else {
            n.place ?? ""
        }
        let head = [n.untilText, n.untilLate, whereText].compactMap(\.self).filter { !$0.isEmpty }
            .joined(separator: " ")
        return LineOrder.line(head, isRightToLeft: isRightToLeft)
    }

    /// Curved `widgetLabel` for Departures (`accessoryCorner`).
    static func boardCorner(
        first: OutsideDeparture?,
        fallback: OutsideDeparture?,
        stopName: String,
        words: OutsideWords,
        isRightToLeft: Bool
    ) -> String {
        if let d = first {
            let late = d.late > 0 ? SignedNumber.text(d.late, isRightToLeft: isRightToLeft) : nil
            let text = [d.line.label, late, shortStop(d.to)].compactMap(\.self).filter { !$0.isEmpty }
                .joined(separator: " ")
            return LineOrder.line(text, isRightToLeft: isRightToLeft)
        }
        if let d = fallback {
            return LineOrder.line("\(d.line.label) \(words.cancelled)", isRightToLeft: isRightToLeft)
        }
        return shortStop(stopName)
    }

    /// Single line for Departures (`accessoryInline`).
    static func boardInline(
        first: OutsideDeparture?,
        fallback: OutsideDeparture?,
        stopName: String,
        words: OutsideWords,
        isRightToLeft: Bool
    ) -> String {
        if let d = first {
            let late = d.late > 0 ? SignedNumber.text(d.late, isRightToLeft: isRightToLeft) : nil
            let text = [d.line.label, d.time, late, shortStop(d.to)].compactMap(\.self).filter { !$0.isEmpty }
                .joined(separator: " ")
            return LineOrder.line(text, isRightToLeft: isRightToLeft)
        }
        if let d = fallback {
            return LineOrder.line("\(d.line.label) \(words.cancelled)", isRightToLeft: isRightToLeft)
        }
        return stopName
    }

    /// Curved `widgetLabel` for Saved places (`accessoryCorner`).
    static func placeCorner(
        title: String,
        way: OutsideWay?,
        words: OutsideWords,
        isRightToLeft: Bool
    ) -> String {
        guard let way else { return title }
        let suffix = way.ride?.line.label ?? words.walk
        return LineOrder.line("\(title) · \(suffix)", isRightToLeft: isRightToLeft)
    }

    /// Single line for Saved places (`accessoryInline`).
    static func placeInline(
        title: String,
        way: OutsideWay?,
        words: OutsideWords,
        isRightToLeft: Bool
    ) -> String {
        guard let way else { return title }
        if let ride = way.ride {
            let hm = OutsideClock.hm(Date(timeIntervalSince1970: way.leave))
            return LineOrder.line("\(title) \(hm) · \(ride.line.label)", isRightToLeft: isRightToLeft)
        }
        let mins = Int(((way.arrive - way.leave) / 60).rounded(.up))
        return LineOrder.line("\(title) · \(mins) \(words.minutes)", isRightToLeft: isRightToLeft)
    }
}
