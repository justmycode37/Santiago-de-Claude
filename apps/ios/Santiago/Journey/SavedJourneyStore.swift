import Foundation
import Observation

/// The journeys kept on the device (docs/search-history.md "Saved journeys"): the search lists them, a journey's sheet saves and removes.
@Observable
final class SavedJourneyStore {
    private var log: SavedJourneyLog
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var source: Data?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        source = defaults.data(forKey: SavedJourneyLog.key)
        log = SavedJourneyLog.read(defaults)
        if let left = log.cleaned(now: AppClock.now, wall: Date()) { save(left) }
    }

    /// Those still to come or just over, by departure.
    func list(now: Date = AppClock.now) -> [SavedJourney] {
        log.list(now: now)
    }
    func find(_ d: SavedJourneyDraft, now: Date = AppClock.now) -> SavedJourney? {
        log.find(d.journey, now: now)
    }

    /// Saves the journey, or removes it where it is saved; returns what to say, if anything.
    func toggle(_ d: SavedJourneyDraft, now: Date = AppClock.now) -> String? {
        if SavedJourneyLog.isOver(arr: d.arr, now: now) { return SavedJourneyLog.Message.over }
        var next = log
        if let e = log.find(d.journey, now: now) {
            return next.remove(id: e.id, now: now) && save(next) ? nil : SavedJourneyLog.Message.failed
        }
        guard next.add(d.journey, dep: d.dep, arr: d.arr, now: now, plan: d.plan) else {
            return log.list(now: now).count >= SavedJourneyLog.max ? SavedJourneyLog.Message.full : SavedJourneyLog
                .Message.failed
        }
        return save(next) ? SavedJourneyLog.Message.saved : SavedJourneyLog.Message.failed
    }

    func remove(_ id: String, now: Date = AppClock.now) {
        var next = log
        if next.remove(id: id, now: now) { save(next) }
    }

    func restore(_ e: SavedJourney, now: Date = Date()) -> Bool {
        var next = log
        return next.restore(e, now: now) && save(next)
    }

    func extend(_ d: SavedJourneyDraft, now: Date = AppClock.now) {
        var next = log
        if let e = log.find(d.journey, now: now), next.extend(id: e.id, arr: d.arr, now: now) { save(next) }
    }

    func renew(_ j: SharedJourney, _ d: SavedJourneyDraft) {
        var next = log
        if next.renew(j, d) { save(next) }
    }

    func update(_ saved: SavedJourney, with new: SavedJourney) {
        var next = log
        if next.update(saved, with: new) { save(next) }
    }

    @discardableResult
    private func save(_ next: SavedJourneyLog) -> Bool {
        let key = SavedJourneyLog.key
        guard defaults.data(forKey: key) == source,
              source != nil || defaults.object(forKey: key) == nil, let data = next.data
        else {
            source = defaults.data(forKey: key)
            log = SavedJourneyLog.read(defaults)
            return false
        }
        if next.empty { defaults.removeObject(forKey: key) }
        else { defaults.set(data, forKey: key) }
        let written = next.empty ? nil : data
        guard defaults.data(forKey: key) == written else { return false }
        source = written
        log = next
        return true
    }
}
