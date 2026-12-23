import Foundation
import Observation

/// The journeys kept on the device (docs/search-history.md "Saved journeys"): the search lists them, a journey's sheet saves and removes.
@Observable
final class SavedJourneyStore {
    @ObservationIgnored private var _log: SavedJourneyLog?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if PerfFlags.useOld {
            _log = SavedJourneyLog(data: defaults.data(forKey: SavedJourneyLog.key))
        }
    }

    private func loadLog() -> SavedJourneyLog {
        if let _log { return _log }
        let loaded = SavedJourneyLog(data: defaults.data(forKey: SavedJourneyLog.key))
        _log = loaded
        return loaded
    }

    private var log: SavedJourneyLog {
        get {
            access(keyPath: \.log)
            return loadLog()
        }
        set {
            withMutation(keyPath: \.log) { _log = newValue }
        }
    }

    /// What is written goes by the earlier of the app's clock and the phone's: a simulated later day hides journeys, but drops none.
    private func kept(_ now: Date) -> Date { min(now, Date()) }

    /// Those still to come or just over, by departure.
    func list(now: Date = AppClock.now) -> [SavedJourney] { log.list(now: now) }
    func find(_ d: SavedJourneyDraft, now: Date = AppClock.now) -> SavedJourney? { log.find(d.journey, now: now) }

    /// Saves the journey, or removes it where it is saved; returns what to say, if anything.
    func toggle(_ d: SavedJourneyDraft, now: Date = AppClock.now) -> String? {
        if SavedJourneyLog.isOver(arr: d.arr, now: now) { return SavedJourneyLog.Message.over }
        if let e = log.find(d.journey, now: now) {
            remove(e.id, now: now)
            return nil
        }
        guard log.add(d.journey, dep: d.dep, arr: d.arr, now: kept(now)) else {
            return log.list(now: now).count >= SavedJourneyLog.max ? SavedJourneyLog.Message.full : SavedJourneyLog.Message.failed
        }
        save()
        return SavedJourneyLog.Message.saved
    }

    func remove(_ id: String, now: Date = AppClock.now) {
        log.remove(id: id, now: kept(now))
        save()
    }

    /// Brings a removed journey back as it was ("Undo").
    func restore(_ e: SavedJourney, now: Date = Date()) -> Bool {
        guard log.restore(e, now: now) else { return false }
        save()
        return true
    }

    /// A saved journey on show that arrives later than when it was saved is kept as much longer.
    func extend(_ d: SavedJourneyDraft, now: Date = AppClock.now) {
        guard let e = log.find(d.journey, now: now), d.arr > e.arr else { return }
        log.extend(id: e.id, arr: d.arr, now: kept(now))
        save()
    }

    private func save() {
        if log.items.isEmpty { defaults.removeObject(forKey: SavedJourneyLog.key) } else if let data = log.data { defaults.set(data, forKey: SavedJourneyLog.key) }
    }
}
