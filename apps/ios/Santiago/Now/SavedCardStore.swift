import Foundation
import Observation

/// The cards on show ask for news of their whole journey, each in its own rhythm.
@Observable
final class SavedCardStore {
    /// "Show all".
    var showsAll = false

    @Observable fileprivate final class Record {
        var saved: SavedJourney
        var timeline: JourneyTimeline?
        var retry = NowRetry("saved")
        @ObservationIgnored var tried: Double?
        /// It had no answer without the engine, and has not been asked for since that opened.
        @ObservationIgnored var isOwed = false
        /// It is being asked for.
        var isUnderWay: Bool { retry.pending }

        init(_ saved: SavedJourney) {
            self.saved = saved
            timeline = saved.timeline
        }
    }
    @ObservationIgnored private var records: [String: Record] = [:]
    private var pins: JourneyPins
    @ObservationIgnored private let engine: JourneyEngine
    @ObservationIgnored private let options: () -> Kante_V1_PlanOptions
    @ObservationIgnored private let list: (Date) -> [SavedJourney]
    @ObservationIgnored private let keep: (SavedJourney, SavedJourney) -> Void
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let secs: () -> Double

    init(
        list: @escaping (Date) -> [SavedJourney],
        keep: @escaping (SavedJourney, SavedJourney) -> Void,
        engine: JourneyEngine,
        options: @escaping () -> Kante_V1_PlanOptions = { .init() },
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = { AppClock.now },
        secs: @escaping () -> Double = NowRetry.clock
    ) {
        (self.list, self.keep, self.engine, self.options) = (list, keep, engine, options)
        (self.defaults, self.now, self.secs) = (defaults, now, secs)
        pins = .read(defaults)
    }

    /// Rebuild the timeline once, also when the card is shown without a connection.
    private func record(_ s: SavedJourney) -> Record {
        if let r = records[s.id], r.saved == s { return r }
        let r = Record(s)
        records[s.id] = r
        return r
    }

    func cards(now: Double) -> [SavedCard] {
        #if DEBUG
            if let standIn { return standIn }
        #endif
        return list(Date(timeIntervalSince1970: now)).map { s in
            SavedCard(saved: s, says: SavedSays(s, timeline: record(s).timeline, now: now),
                      isPinned: pins.ids.contains(s.id))
        }
    }
    func placed(now: Double) -> SavedCard.Placed {
        SavedCard.placed(cards(now: now), now: now, all: showsAll)
    }

    /// Where those go that are not there yet: the place needs no second card because it was searched for.
    func ends(now: Double) -> [HistoryPlace] {
        cards(now: now).filter { $0.says.stage != .there }
            .compactMap { $0.saved.j.to.place.historyPlace }
    }

    /// When a card says something else by itself, after `now`.
    func goes(after now: Date) -> [Date] {
        cards(now: now.timeIntervalSince1970).flatMap(\.says.goes).map { Date(timeIntervalSince1970: $0) }
            .filter { $0 > now }
    }

    /// As of when its live times are, where that has to be said.
    func note(_ c: SavedCard, now: Double, isOnline: Bool) -> NowShown.Note? {
        guard let r = records[c.saved.id], r.saved == c.saved, r.timeline != nil, let at = c.saved.heard,
              c.says.isOld(asked: at, now: now) else { return nil }
        return .init(why: !isOnline ? .noInternet : r.retry.isSaid() ? .failed : .old, asked: at)
    }

    // MARK: Asking

    var waiting: [NowRetry] { records.values.map(\.retry).filter(\.isFailing) }

    // A replacement timetable supplies new ride IDs. The first live question for them is still due.
    private nonisolated static func renewed(_ saved: SavedJourney, _ timeline: JourneyTimeline) -> Bool {
        saved.checked != nil && saved.heard == nil && !timeline.rides.contains { $0.live.contains { $0.told != nil } }
    }

    private nonisolated enum Update: Sendable {
        case missing
        case save(JourneyTimeline, heard: Double?)
    }

    /// What had no answer without the engine on this device is asked for with the next `refresh`.
    /// - Returns: those that are being asked for: what still waits for the engine is answered by itself
    @discardableResult
    func engineOpened() -> Set<String> {
        for r in records.values where r.retry.isFailing && !r.isUnderWay {
            (r.retry, r.tried, r.isOwed) = (NowRetry("saved"), nil, true)
        }
        return Set(records.filter(\.value.isUnderWay).keys)
    }

    /// `but`: not for these.
    func refresh(all: Bool = false, but others: Set<String> = [], online: Bool = true) async {
        #if DEBUG
            if standIn != nil { return }
        #endif
        let at = now(), t = at.timeIntervalSince1970, options = options()
        var tasks: [String: (Record, UInt32)] = [:]
        let saved = list(at)
        records = records.filter { saved.contains($0.value.saved) }
        var wasOwed: Set<String> = []
        await withTaskGroup(of: NowAnswer<Update>.self) { group in
            for c in placed(now: t).all where c.says.stage != .there && !others.contains(c.saved.id) {
                let s = c.saved, r = record(s)
                guard let timeline = r.timeline, !timeline.rides.isEmpty, !s.j.rides.isEmpty else { continue }
                let due = c.says.isDue(asked: Self.renewed(s, timeline) ? nil : s.checked, tried: r.tried, now: t)
                guard let ticket = r.retry.begin(at: secs(), due: due, force: all || r.isOwed, online: online)
                else { continue }
                tasks[s.id] = (r, ticket)
                if r.isOwed { wasOwed.insert(s.id) }
                (r.tried, r.isOwed) = (t, false)
                group.addTask { [engine] in
                    do {
                        let updated = try await Self.update(timeline, s, engine, options, at)
                        return NowAnswer(id: s.id, result: .success(updated))
                    } catch { return NowAnswer(id: s.id, result: .failure(error)) }
                }
            }
            for await a in group {
                guard let (r, ticket) = tasks[a.id], r === records[a.id], r.retry.owns(ticket) else { continue }
                guard list(now()).contains(r.saved) else { records[a.id] = nil; continue }
                if Task.isCancelled {
                    r.retry.finish(ticket, at: secs(), cancelled: true)
                    (r.tried, r.isOwed) = (nil, wasOwed.contains(a.id))
                    continue
                }
                switch a.result {
                case .success(let update):
                    guard r.retry.finish(ticket, at: secs(), allowStore: true)?.store == true else { continue }
                    if case .missing = update { r.timeline = nil }
                    guard case .save(let timeline, let heard) = update,
                          let plan = KeptJourney(timeline, at: at, withLive: true) else { continue }
                    var new = r.saved
                    new.plan = plan
                    new.arr = max(new.arr, Int(timeline.journey.api.said.arrive))
                    new.checked = t
                    new.heard = heard
                    keep(r.saved, new)
                    r.saved = new
                    r.timeline = timeline
                case .failure(let error):
                    r.retry.finish(ticket, at: secs(), error: error)
                    if error is CancellationError { r.tried = nil }
                }
            }
        }
    }

    private nonisolated static func update(
        _ timeline: JourneyTimeline, _ bookmark: SavedJourney, _ engine: JourneyEngine,
        _ options: Kante_V1_PlanOptions, _ at: Date
    ) async throws -> Update {
        var q = timeline.wholeQuestion
        do {
            let answer = try await engine.refresh([q.journey])
            guard answer.realtime, answer.said.count == 1, answer.said[0].leave > 0,
                  answer.said[0].rides.count == timeline.rides.count
            else {
                throw KanteError(reason: .down)
            }
            // A missing trip is no observation, even after its scheduled arrival.
            q.asks = q.asks.filter { ask in
                answer.trips.contains { $0.tripID == ask.trip && $0.serviceDate == ask.date }
            }
            guard !q.asks.isEmpty else { throw KanteError(reason: .down) }
            var updated = timeline
            updated.take(answer, to: q, at: at)
            let oldest = updated.rides.flatMap(\.live).map(\.at).min() ?? .distantPast
            return .save(updated, heard: oldest > .distantPast ? oldest.timeIntervalSince1970 : bookmark.heard)
        } catch let e as KanteError where e.code == KanteError.notFound {
            // A first partial answer and a renewed timetable both have no whole-journey timestamp.
            guard !renewed(bookmark, timeline) else { return .missing }
            let saved = bookmark.j
            // The timetable may have renumbered a train.
            try Task.checkCancellation()
            var request = JourneyPlanning.request(
                from: saved.from.coordinate, to: saved.to.coordinate, toKanteID: saved.to.kanteID,
                at: saved.query.date, arriveBy: saved.arriveBy, options: options, via: saved.via
            )
            // (from the stop itself, without a way to it)
            request.from = saved.from.ref
            request.choose = JourneyPlanning.choose(lessOutside: false, wanted: saved.rides)
            let answer: Kante_V1_PlanResponse
            do {
                answer = try await engine.plan(request)
            } catch let e as KanteError where e.reason == .refused { return .missing }
            guard let match = JourneyPlanning.chosen(answer, request: request)?.shared,
                  !match.rides.isEmpty, match.api.said.leave > 0 else { return .missing }
            return .save(JourneyTimeline(match, destination: saved.to.title, via: saved.via), heard: nil)
        }
    }

    // MARK: Changed by hand

    func isPinned(_ id: String) -> Bool {
        pins.ids.contains(id)
    }
    func pin(_ id: String, _ isPinned: Bool) {
        pins.set(id, pinned: isPinned, among: list(now()).map(\.id))
        pins.write(defaults)
    }

    #if DEBUG
        var standIn: [SavedCard]?
    #endif
}
