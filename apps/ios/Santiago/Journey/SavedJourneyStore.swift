import Foundation
import Observation

/// The journeys kept on the device (docs/search-history.md "Saved journeys"): the search lists them, a journey's sheet saves and removes.
@Observable
final class SavedJourneyStore {
    private var log: SavedJourneyLog
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        log = SavedJourneyLog.read(defaults)
        // (what is over goes from the device now, not only with the next change; here it stays as it was read. A day later than from the list: the
        // phone's clock may be wrong, and no answer has corrected it yet)
        let sure = kept(AppClock.now).addingTimeInterval(-24 * 3600)
        let left = SavedJourneyLog(items: log.items.filter { !SavedJourneyLog.isOver(arr: $0.arr, now: sure) })
        if left.items.count < log.items.count { save(left) }
    }

    /// What is written goes by the earlier of the app's clock and the phone's: a simulated later day hides journeys, but drops none.
    private func kept(_ now: Date) -> Date {
        min(now, Date())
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
        if let e = log.find(d.journey, now: now) {
            remove(e.id, now: now)
            return nil
        }
        guard log.add(d.journey, dep: d.dep, arr: d.arr, now: kept(now), plan: d.plan) else {
            return log.list(now: now).count >= SavedJourneyLog.max ? SavedJourneyLog.Message.full : SavedJourneyLog
                .Message.failed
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

    /// A saved journey was found with a ride at another minute.
    func renew(_ j: SharedJourney, _ d: SavedJourneyDraft) {
        log.renew(j, d)
        save()
    }

    /// A reply belongs only to the copy that asked for it.
    func update(_ saved: SavedJourney, with new: SavedJourney) {
        guard let i = log.items.firstIndex(of: saved) else { return }
        log.items[i] = new
        save()
    }

    private func save() {
        save(log)
    }
    private func save(_ log: SavedJourneyLog) {
        if log.items.isEmpty { defaults.removeObject(forKey: SavedJourneyLog.key) }
        else if let data = log.data { defaults.set(
            data,
            forKey: SavedJourneyLog.key
        ) }
    }
}
