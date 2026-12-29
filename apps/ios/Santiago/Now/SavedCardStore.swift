import Foundation
import Observation

/// The cards on show ask for news of their whole journey, each in its own rhythm.
@Observable
final class SavedCardStore {
    /// "Show all".
    var showsAll = false

    @Observable private final class Record {
        let saved: SavedJourney
        var timeline: JourneyTimeline?
        var asked: Double?
        var retry = NowRetry()
        @ObservationIgnored var tried: Double?
        @ObservationIgnored var turn = 0

        init(_ saved: SavedJourney) {
            self.saved = saved
            timeline = saved.timeline
        }
    }
    @ObservationIgnored private var records: [String: Record] = [:]
    private var pins: JourneyPins
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private let engine: JourneyEngine
    @ObservationIgnored private let options: () -> Kante_V1_PlanOptions
    @ObservationIgnored private let list: (Date) -> [SavedJourney]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let secs: () -> Double

    init(
        list: @escaping (Date) -> [SavedJourney],
        engine: JourneyEngine,
        options: @escaping () -> Kante_V1_PlanOptions = { .init() },
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = { AppClock.now },
        secs: @escaping () -> Double = NowRetry.clock
    ) {
        (self.list, self.engine, self.options) = (list, engine, options)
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
        guard let r = records[c.saved.id], r.saved == c.saved, let at = r.asked,
              c.says.isOld(asked: at, now: now) else { return nil }
        return .init(why: !isOnline ? .noInternet : r.retry.isSaid() ? .failed : .old, asked: at)
    }

    // MARK: Asking

    var waiting: [NowRetry] { records.values.map(\.retry).filter(\.isFailing) }

    func refresh(all: Bool = false) async {
        #if DEBUG
            if standIn != nil { return }
        #endif
        let at = now(), t = at.timeIntervalSince1970, options = options()
        turn += 1
        let current = turn
        let saved = list(at)
        records = records.filter { saved.contains($0.value.saved) }
        await withTaskGroup(of: NowAnswer<JourneyTimeline?>.self) { group in
            for c in placed(now: t).all where c.says.stage != .there {
                let s = c.saved, r = record(s)
                guard let timeline = r.timeline, !timeline.rides.isEmpty, !s.j.rides.isEmpty,
                      all || r.retry.isDue(secs()) || c.says.isDue(asked: r.asked, tried: r.tried, now: t)
                else { continue }
                (r.tried, r.turn) = (t, current)
                group.addTask { [engine] in
                    do {
                        let updated = try await Self.update(timeline, s.j, engine, options, at)
                        return NowAnswer(id: s.id, result: .success(updated))
                    } catch { return NowAnswer(id: s.id, result: .failure(error)) }
                }
            }
            for await a in group {
                guard let r = records[a.id], r.turn == current else { continue }
                guard list(now()).contains(r.saved) else { records[a.id] = nil; continue }
                if Task.isCancelled { r.tried = nil; continue }
                switch a.result {
                case .success(let timeline):
                    r.timeline = timeline
                    r.asked = timeline == nil ? nil : t
                    r.retry = NowRetry()
                case .failure(let error): r.retry.miss(error, at: secs())
                }
            }
        }
    }

    private nonisolated static func update(
        _ timeline: JourneyTimeline, _ saved: SharedJourney, _ engine: JourneyEngine,
        _ options: Kante_V1_PlanOptions, _ at: Date
    ) async throws -> JourneyTimeline? {
        let q = timeline.wholeQuestion
        do {
            let answer = try await engine.refresh([q.journey])
            var updated = timeline
            updated.take(answer, to: q, at: at)
            return updated
        } catch let e as KanteError where e.code == KanteError.notFound {
            // The timetable may have renumbered a train. With the position this can only go to CachedPlan.
            try Task.checkCancellation()
            var request = JourneyPlanning.request(
                from: saved.from.coordinate, to: saved.to.coordinate, toKanteID: saved.to.kanteID,
                at: saved.query.date, arriveBy: saved.arriveBy, options: options, via: saved.via
            )
            request.from = saved.from.ref
            request.choose = JourneyPlanning.choose(lessOutside: false, wanted: saved.rides)
            guard let answer = try? await engine.plan(request),
                  let match = JourneyPlanning.chosen(answer, request: request)?.shared else { return nil }
            return JourneyTimeline(match, destination: saved.to.title, via: saved.via)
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
