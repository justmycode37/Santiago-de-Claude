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
    private func forgetKnown(_ isGone: (String) -> Bool) {
        let cached: [OutsideStop] = read(Self.knownStopsKey) ?? [], left = cached.filter { !isGone($0.uic) }
        if left.count < cached.count { write(left.isEmpty ? nil : left, Self.knownStopsKey) }
    }
}

nonisolated extension WatchStopPin {
    /// Where the stops are, by the list that comes with the app: the middle of their platforms. One that is abroad, or not in the list, has none.
    static func pins(of stops: [OutsideStop], in pack: PlatformPack) -> [WatchStopPin] {
        stops.compactMap { stop in
            guard let edges = Int(stop.uic).flatMap(pack.stop(uic:))?.edges, !edges.isEmpty else { return nil }
            let n = Double(edges.count), pin = WatchStopPin(
                stop: stop,
                latitude: edges.reduce(0) { $0 + $1.latitude } / n,
                longitude: edges.reduce(0) { $0 + $1.longitude } / n
            )
            return pin.isValid ? pin : nil
        }
    }
}

// MARK: - What the watch app tells the complications

nonisolated extension OutsideStore {
    private static let faceWordsKey = "watch.faces.words.v1", newFacesKey = "watch.faces.new.v1",
                       tripTimesKey = "watch.faces.times.v1"

    /// The words the complications say things with, as the iPhone has written them.
    var faceTexts: WatchTexts {
        let state = state
        return WatchTexts(
            words: state.words,
            watch: read(Self.faceWordsKey) ?? .own,
            isRightToLeft: state.isRightToLeft
        )
    }

    /// What a letter of the iPhone's has for the complications beside the places and the stop opened last (`WatchInbox`): the watch's words and the stops to offer. What
    /// the iPhone names no longer goes: the pins, and with the history the names and the boards of all other stops, those that were looked at on the watch too.
    /// - Parameter isNews: whether the complications have something else to show by it
    func tellFaces(_ new: WatchNews, was old: WatchNews?, isNews: Bool) {
        guard isOpen else { return }
        if (read(Self.faceWordsKey) ?? .own) != new.words { write(new.words, Self.faceWordsKey) }
        let hasOtherStops = tell(stops: new.stops), stops = Set(starredStops)
        tell(stopPins: stopPins.filter { stops.contains($0.stop) })

        let named = Set((new.stops + [new.last].compactMap(\.self)).map(\.uic))
        if new.last == nil {
            forgetKnown { !named.contains($0) }
            forgetBoards(but: named)
        } else {
            let gone = Set((old?.stops ?? []).map(\.uic)).subtracting(named)
            forgetKnown { gone.contains($0) }
        }
        if isNews || hasOtherStops { write(true, Self.newFacesKey) }
    }

    /// Whether the system is to ask the complications anew what they offer and when they matter; once. (Kept until then: the app may be ended before it has said so.)
    func takeNewFaces() -> Bool {
        guard (read(Self.newFacesKey) as Bool?) == true else { return false }
        write(Bool?.none, Self.newFacesKey)
        return true
    }

    /// Whether the card of the trips matters at other times than when this was asked last.
    func hasOtherTripTimes() -> Bool {
        let times = WatchRelevance.tripWindows(of: journeys, watchTrips: watchTrips, now: 0).map { [$0.start, $0.end] }
        let was: [[Double]] = read(Self.tripTimesKey) ?? []
        guard isOpen, was != times else { return false }
        write(times.isEmpty ? nil : times, Self.tripTimesKey)
        return true
    }

    /// The ways the watch app has kept to the saved places (`WaysStore`), told on without where the places are: what it drops is gone here too. As long as the complication
    /// would say the same it is left as it is, for it may be drawn again only so often a day.
    /// - Parameters:
    ///   - found: `WaysStore.kept`; only those from where they are count
    ///   - spots: where the saved places are, by `OutsidePlace.id`
    ///   - now: the timetable's time
    /// - Returns: whether it is to be drawn again
    func tell(found: [WatchPlace.Key: KeptWays], spots: [String: WatchSpot], now: Double) -> Bool {
        guard isOpen else { return false }
        let old = ways
        var new: [String: OutsideWays] = [:], isNews = false
        for id in Set(spots.keys).union(old.keys) {
            let was = old[id], known = spots[id].flatMap { found[WatchPlace.Key(to: $0)] }.flatMap { OutsideWays(
                $0,
                now: now
            ) }
            // (what is kept is what is drawn: written without drawing it, nobody would know how old the picture is)
            if let was, let known, known.looks(like: was, now: now) { new[id] = was; continue }
            new[id] = known
            if known != nil || was?.next(now) != nil { isNews = true }
        }
        tell(ways: new)
        return isNews
    }
}

nonisolated extension OutsideWays {
    /// What the watch app has found, as the complication says it: only what works, and first the one that the app has first. nil: nothing that still holds.
    /// - Parameter now: the timetable's time
    init?(_ kept: KeptWays, now: Double) {
        // (as they are from where it was asked: where they go meanwhile the complication does not know, and it says how old it is)
        let left = kept.left(now, kept.from.map { WatchWhere.at($0) } ?? .missing).filter { $0.off(now) == nil }
        guard let at = kept.at, let best = left.first else { return nil }
        let first = OutsideWay(best, now: now)
        // (`next` takes the one that is there first. One that would push before the app's choice, and leaves no later than that, is left out.)
        let others = best.isOnFoot ? [] : left.dropFirst().map { OutsideWay($0, now: now) }.filter { w in
            (w.arrive, -w.leave) >= (first.arrive, -first.leave) || (w.ride != nil && w.leave > first.leave)
        }
        self.init(ways: [first] + others, asked: at)
        if next(now) == nil { return nil }
    }

    /// The complication would say the same with the other ones, and not begin to call them old while these are not.
    func looks(like other: OutsideWays, now: Double) -> Bool {
        let mine = ahead(now), others = other.ahead(now)
        return abs(asked - other.asked) < Self.freshS && !mine.isEmpty && mine.count == others.count
            && zip(mine, others).allSatisfy { $0.looks(like: $1) }
    }
    /// The one to take now and the one after it, which is drawn ahead.
    private func ahead(_ now: Double) -> [OutsideWay] {
        guard let first = next(now) else { return [] }
        return [first, next(first.leave + OutsideJourney.grace + 1)].compactMap(\.self)
    }
}

nonisolated extension OutsideWay {
    init(_ way: OutsideJourney, now: Double) {
        guard let r = way.rides.first else {
            self.init(leave: now, arrive: way.end(now))
            return
        }
        let line = r.line
        self.init(
            leave: way.leave,
            arrive: way.arrive,
            ride: Ride(
                dep: r.dep,
                category: line.category,
                number: line.number,
                operator: line.operator,
                toward: line.to,
                stop: r.from,
                late: r.late
            )
        )
    }

    /// Both are drawn the same: times are shown to the minute.
    func looks(like other: OutsideWay) -> Bool {
        func minute(_ t: Double) -> Int {
            Int((t / 60).rounded(.down))
        }
        guard let a = ride, let b = other.ride else {
            return ride == nil && other.ride == nil
                && ((arrive - leave) / 60).rounded(.up) == ((other.arrive - other.leave) / 60).rounded(.up)
        }
        return minute(leave) == minute(other.leave) && minute(arrive) == minute(other.arrive)
            && minute(a.dep) == minute(b.dep) && a.late == b.late && a.line == b.line && a.stop == b.stop
    }
}

// MARK: - The next trip

nonisolated extension OutsideJourney {
    /// The ride of it that was known not to run before it should have left, whoever knew it: as it was remembered, else as this journey itself said it. Asked again later nobody
    /// could tell it from one they are on (`WatchTripRules.lost`).
    func lost(before heard: OutsideHeard?, now: Double) -> Int? {
        heard?.lost.flatMap { ask in rides.firstIndex { $0.ask == ask } }
            ?? WatchTripRules.lost(self, at: asOf ?? now)
    }
}

/// The journeys as the complication says them: of the one that is followed the same as the watch app says by its times (`WatchTrips.shown`).
nonisolated struct WatchFaceTrips: Equatable, Sendable {
    /// With the newest times that either of the two has heard.
    private(set) var all: [OutsideJourney] = []
    /// The ride of a journey that does not run, known before it should have left (`WatchTripRules.lost`): nobody is on it, also once its time is past.
    private(set) var lost: [String: Int] = [:]
    /// Of the followed one: they were seen to be as far as this.
    private var step = 0, isGetOff = false

    /// - Parameters:
    ///   - trips: what the watch app knows of the followed one
    ///   - heard: what the complication has heard itself
    init(_ journeys: [OutsideJourney], trips: WatchTrips = WatchTrips(), heard: [String: OutsideHeard] = [:],
         now: Double)
    {
        var trips = trips
        if let h = heard[OutsideJourney.followed] { trips.took(h) }
        for told in journeys {
            let h = heard[told.id]
            var j = told.with(h), was = told.lost(before: h, now: now)
            if told.isFollowed, let mine = trips.followed(now: now), WatchTripRules.isSame(mine, told) {
                j = mine
                if let own = trips.own { was = own.lost ?? was } else if let p = trips.phones {
                    was = p.lost ?? was
                    if let n = p.word?.now { (step, isGetOff) = (WatchTripRules.step(of: n, in: j), n.tone == .getOff) }
                }
            }
            lost[j.id] = WatchTripRules.lost(j, was: was, at: j.asOf ?? now)
            all.append(j)
        }
    }

    /// The one to show.
    func next(_ now: Double) -> OutsideJourney? {
        OutsideJourney.next(of: all, now: now)
    }

    /// What it says of one of them, and the stop that is about.
    func said(_ j: OutsideJourney, _ t: WatchTexts, now: Double) -> (now: TripNow, stop: OutsideJourney.Stop) {
        let lost = lost[j.id]
        // (of a saved one nobody knows whether they are on it: no "Get off now")
        var n = if j.isFollowed {
            WatchTripRules.said(j, lost: lost, step: step, isGetOff: isGetOff, t, now: now)
        } else if WatchTripRules.trouble(j, lost: lost, now: now) != nil {
            WatchTripRules.said(j, lost: lost, t, now: now)
        } else {
            j.said(t.words, isRightToLeft: t.isRightToLeft, now: now)
        }
        if n.tone == .trouble { n.day = Self.day(of: j, now: now, t.words) }
        return (n, Self.stop(n, in: j, now: now))
    }

    /// As `OutsideJourney.stop`, but of what is said: they may be further than the times are.
    private static func stop(_ n: TripNow, in j: OutsideJourney, now: Double) -> OutsideJourney.Stop {
        typealias Stop = OutsideJourney.Stop
        if n.tone == .arrived { return Stop(name: j.destination) }
        guard n.tone != .trouble, let until = n.until?.timeIntervalSince1970 else { return j.stop(now: now) }
        func stop(_ name: String, _ r: OutsideJourney.Ride?, isThen: Bool) -> Stop {
            Stop(name: name, sign: r?.platform, isChanged: r?.planned != nil && r?.platform != nil, isThen: isThen)
        }
        if n.clock == .arrival {
            guard let i = j.rides.firstIndex(where: { abs($0.arr - until) < 1 && $0.to == n.place })
            else { return Stop(name: j.destination) }
            return stop(j.rides[i].to, j.rides.indices.contains(i + 1) ? j.rides[i + 1] : nil, isThen: true)
        }
        let ride = n.clock == .leave ? j.rides.first : j.rides.first(where: { abs($0.dep - until) < 1 })
        return ride.map { stop($0.from, $0, isThen: false) } ?? j.stop(now: now)
    }

    /// "Tomorrow", "Thu 31 Dec"; nil on the day itself, and once they have set out. (What is said of a trip that does not work names none.)
    private static func day(of j: OutsideJourney, now: Double, _ w: OutsideWords) -> String? {
        guard now < j.leave else { return nil }
        switch SwissMidnight.days(j.leave, from: now) {
        case ...0: return nil
        case 1: return w.tomorrow
        default: return j.day.isEmpty ? nil : j.day
        }
    }

    /// From this age on (s) the times are grey and say as of when they are. watchOS lets a complication ask every quarter of an hour: younger ones are as new as they can be, and one that
    /// was nearly always grey would say nothing by it.
    static let oldS = 1200.0
    /// Its live times are of a while ago, and matter by now.
    static func isOld(_ j: OutsideJourney, now: Double) -> Bool {
        let known = j.asOf ?? 0
        return j.leave - now < 3600 && now - known >= oldS && j.rides.contains {
            $0.ask != nil && ($0.arr > now || known < $0.arr - WatchTripRules.againS)
        }
    }

    /// When the picture changes, from `now` on: as on the iPhone, and where its times get old and it is time to get off. The last one is drawn without a journey.
    func dates(from now: Double) -> [Double] {
        let every = OutsideJourney.dates(of: all, from: now)
        guard let last = every.last else { return [now] }
        let near = all.filter(\.isFollowed).flatMap(\.rides).map { $0.arr - WatchTripRules.soonS }
        // (where there is one within the minute after it that one says it: the turns themselves are not put off)
        let old = all.map { ($0.asOf ?? 0) + Self.oldS }
            .filter { t in !every.contains { $0 >= t && $0 < t + OutsideJourney.apartS } }
        let more = (near + old).filter { $0 > now && $0 < last }
        let out = Set(every + more).sorted().reduce(into: [now]) { out, t in
            let before = out[out.count - 1]
            if t > before { out.append(max(t, before + OutsideJourney.apartS)) }
        }
        return Array(out.prefix(OutsideJourney.maxEntries))
    }
}

nonisolated extension OutsideStore {
    /// The journeys as the complication has them now. It remembers a ride that does not run: once its time is past nobody could tell it from one they are on, and the watch app
    /// may not have been open in between.
    func faceTrips(now: Double) -> WatchFaceTrips {
        let known = heard, out = WatchFaceTrips(journeys, trips: watchTrips, heard: known, now: now)
        for j in out.all {
            guard var h = known[j.id] else { continue }
            let lost = out.lost[j.id].flatMap { j.rides[$0].ask }
            guard h.lost != lost else { continue }
            h.lost = lost
            keep(h, of: j.id)
        }
        return out
    }
}

// MARK: - Asking

/// A complication's line to the engine: one connection for all that a picture needs, and one time for all of it together. The server can take 10 to 15 s to greet a new
/// connection (#736), so it waits longer than the iPhone's widgets. watchOS gives an extension no promise of how long it may run, and one that is stopped draws nothing: so it
/// gives up in time to say what was known.
nonisolated enum WatchFaceLine {
    static let timeoutS = 25.0

    static func open<T: Sendable>(_ ask: (OutsideBoard.Send) async -> T) async -> T {
        let session = OutsideBoard.session(timeoutS: timeoutS), start = PhoneClock.steady
        defer { session.invalidateAndCancel() }
        return await ask { request in
            guard let request = limited(request, after: PhoneClock.steady - start) else { throw URLError(.timedOut) }
            let (bytes, response) = try await session.bytes(for: request)
            return (try await OutsideBoard.whole(bytes, expected: response.expectedContentLength), response)
        }
    }

    /// It with the time that is left after so many seconds; nil: there is none.
    static func limited(_ request: URLRequest, after s: Double) -> URLRequest? {
        guard timeoutS - s >= 1 else { return nil }
        var request = request
        request.timeoutInterval = timeoutS - s
        return request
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
        // A trip started on the watch has no iPhone Live Activity, and that of an iPhone that stayed behind is out of reach.
        guard !watchTrips.isTelling else { return false }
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

    /// "Thu 31" of "Thu 31 Dec", where there is no room for all of it. ("Tomorrow" stays.)
    static func shortDay(_ day: String) -> String {
        let parts = day.split(separator: " ")
        guard parts.count > 2 else { return day }
        return parts.prefix(2).map { $0.trimmingCharacters(in: .punctuationCharacters) }.joined(separator: " ")
    }

    private static func words(_ parts: [String?], _ between: String = " ") -> String {
        parts.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: between)
    }

    /// What VoiceOver reads of a trip, in every family.
    /// - Parameters:
    ///   - isOld: as of when it is is said too
    ///   - isLocked: the picture hides the stops: they are not read out either
    static func tripSpoken(_ n: TripNow, _ w: OutsideWords, isOld: Bool, isLocked: Bool = false) -> String {
        let age = isOld ? n.asOfText : nil, line = n.badge.map { "\($0.word) \($0.label)" }
        if n.tone == .trouble {
            // (that a line is cancelled names no stop; the others do)
            let isNameless = n.badge.map { n.title == OutsideWords.fill(w.isOff, $0.label) } ?? false
            guard isLocked else { return words([n.day, n.title, n.detail, age], ", ") }
            return words(
                [n.day, isNameless ? n.title : line, n.detail?.components(separatedBy: " · ").first, age],
                ", "
            )
        }
        let when = n.clock == .leave ? words([n.day, w.leaveAt, n.untilText]) : words([
            n.day,
            n.untilLabel,
            n.untilLate
        ])
        return words([
            isLocked ? n.verb : n.title,
            when,
            words([n.isThen == true ? w.then : nil, line]),
            n.warning ?? (isLocked ? nil : n.detail),
            "\(w.arrival) \(n.arrival)",
            age
        ], ", ")
    }

    /// What VoiceOver reads of a saved place while the picture hides the name of a starred one, and the stop they walk to.
    /// - Parameter title: nil: it is hidden
    static func placeLocked(title: String?, way: OutsideWay?, words w: OutsideWords, age: String?) -> String {
        guard let way else { return title ?? w.plans }
        func hm(_ t: Double) -> String {
            OutsideClock.hm(Date(timeIntervalSince1970: t))
        }
        return words([
            title,
            way.ride == nil ? w.walk : "\(w.leaveAt) \(hm(way.leave))",
            way.ride.map { "\(w.mode($0.line.mode)) \($0.line.label), \(hm($0.dep))" },
            "\(w.arrival) \(hm(way.arrive))",
            age
        ], ", ")
    }

    /// The line under the minutes in a 42–50 pt circle for Next trip, and under the triangle: the day, where that is another one. On the way the minutes are until they get
    /// off, so it is that stop, and not the line they change to after it. Else the line that leaves then.
    static func tripCircle(_ n: TripNow, stop: OutsideJourney.Stop) -> (text: String, isStop: Bool) {
        if let day = n.day { return (shortDay(day), false) }
        if n.clock != .arrival, let badge = n.badge?.label, !badge.isEmpty { return (badge, false) }
        return (shortStop(stop.name), true)
    }

    /// Curved `widgetLabel` for Next trip (`accessoryCorner`). There is room for one word beside the first: with old times that is as of when they are, but for a platform to
    /// change to.
    static func tripCorner(
        now: TripNow?,
        stop: OutsideJourney.Stop,
        says: String,
        isRightToLeft: Bool,
        isOld: Bool = false
    ) -> String {
        guard let n = now else { return says }
        let badge = n.badge?.label, place = shortStop(stop.name), age = isOld ? n.asOfText : nil
        let parts: [String?] = if n.tone == .trouble {
            [n.day.map(shortDay), n.title]
        } else if let day = n.day {
            [badge, day]
        } else if !stop.isThen, let sign = n.sign, let placeWord = n.place {
            // Changing at a platform: line + "Platform 7".
            [badge, "\(placeWord) \(sign)"]
        } else if stop.isThen {
            // On board: where to get off, and the connecting line when there is a change after.
            [place, age ?? (n.isThen == true ? badge : nil)]
        } else if badge == nil {
            [place, age]
        } else {
            [badge, age ?? place]
        }
        return LineOrder.line(words(parts, " · "), isRightToLeft: isRightToLeft)
    }

    /// Single line for Next trip (`accessoryInline`), the best first and then what is shorter: the first that has room is shown. Includes the platform sign when `place` is
    /// "Platform", the day where that is another one, and as of when old times are.
    static func tripInline(now: TripNow?, says: String, isRightToLeft: Bool, isOld: Bool = false) -> [String] {
        guard let n = now else { return [says] }
        let short = n.day.map(shortDay)
        var out: [String]
        if n.tone == .trouble {
            out = [words([short, n.title], " · ")]
            if short != nil { out.append(words([short, n.badge?.label], " · ")) }
        } else {
            let place = words([n.place, n.sign]), full = words([n.day, n.untilText, n.untilLate, place])
            let brief = words([short, n.untilText, n.untilLate])
            if isOld, let age = n.asOfText {
                // (where to change to counts more than that)
                out = [words([full, age], " · "), n.sign == nil ? words([brief, age], " · ") : full]
            } else {
                out = [full]
                if short != nil { out += [words([short, n.untilText, n.untilLate, place]), brief] }
            }
        }
        return lines(out, isRightToLeft)
    }

    /// Each once: two that are the same are no choice.
    private static func lines(_ all: [String], _ isRightToLeft: Bool) -> [String] {
        var seen: Set<String> = []
        return all.filter { seen.insert($0).inserted }.map { LineOrder.line($0, isRightToLeft: isRightToLeft) }
    }

    /// Curved `widgetLabel` for Departures (`accessoryCorner`).
    /// - Parameter age: "As of 14:05", where the times are old: in place of the delay and of where it goes
    static func boardCorner(
        first: OutsideDeparture?,
        fallback: OutsideDeparture?,
        stopName: String,
        words: OutsideWords,
        isRightToLeft: Bool,
        age: String? = nil
    ) -> String {
        if let d = first {
            let late = d.late > 0 ? SignedNumber.text(d.late, isRightToLeft: isRightToLeft) : nil
            let text = age.map { "\(d.line.label) · \($0)" } ?? self.words([d.line.label, late, shortStop(d.to)])
            return LineOrder.line(text, isRightToLeft: isRightToLeft)
        }
        if let d = fallback {
            return LineOrder.line("\(d.line.label) \(words.cancelled)", isRightToLeft: isRightToLeft)
        }
        return shortStop(stopName)
    }

    /// Single line for Departures (`accessoryInline`), the best first and then what is shorter.
    static func boardInline(
        first: OutsideDeparture?,
        fallback: OutsideDeparture?,
        stopName: String,
        words: OutsideWords,
        isRightToLeft: Bool,
        age: String? = nil
    ) -> [String] {
        if let d = first {
            let late = d.late > 0 ? SignedNumber.text(d.late, isRightToLeft: isRightToLeft) : nil
            let full = self.words([d.line.label, d.time, late, shortStop(d.to)])
            guard let age else { return lines([full], isRightToLeft) }
            return lines(["\(full) · \(age)", "\(d.line.label) \(d.time) · \(age)"], isRightToLeft)
        }
        if let d = fallback {
            let off = "\(d.line.label) \(words.cancelled)"
            return lines([age.map { "\(off) · \($0)" }, off].compactMap(\.self), isRightToLeft)
        }
        return [stopName]
    }

    /// Curved `widgetLabel` for Saved places (`accessoryCorner`).
    static func placeCorner(
        title: String,
        way: OutsideWay?,
        words: OutsideWords,
        isRightToLeft: Bool,
        age: String? = nil
    ) -> String {
        guard let way else { return title }
        let suffix = age ?? way.ride?.line.label ?? words.walk
        return LineOrder.line("\(title) · \(suffix)", isRightToLeft: isRightToLeft)
    }

    /// Single line for Saved places (`accessoryInline`), the best first and then what is shorter.
    static func placeInline(
        title: String,
        way: OutsideWay?,
        words: OutsideWords,
        isRightToLeft: Bool,
        age: String? = nil
    ) -> [String] {
        guard let way else { return [title] }
        var full: String, brief: String
        if let ride = way.ride {
            brief = "\(title) \(OutsideClock.hm(Date(timeIntervalSince1970: way.leave)))"
            full = "\(brief) · \(ride.line.label)"
        } else {
            brief = "\(title) · \(Int(((way.arrive - way.leave) / 60).rounded(.up))) \(words.minutes)"
            full = brief
        }
        if let age { (full, brief) = ("\(full) · \(age)", "\(brief) · \(age)") }
        return lines(age == nil ? [full] : [full, brief], isRightToLeft)
    }
}
