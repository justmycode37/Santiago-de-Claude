import CoreLocation
import Observation
import UIKit

/// The last way home of the evening, with a Home saved (docs/live.md "The last way home"): the line for the first page, the one for an open journey,
/// and the warning. It asks by itself while the app runs (`run`).
@Observable
final class LastWayStore {
    /// From where they are; nil while there is nothing to say. A tap on it is `open()`.
    private(set) var line: LastWay.Line?
    /// From where the open journey ends, where it gets there in the evening.
    var back: LastWay.Back? {
        guard let home = home(), let o = ending, let key = key(home, at: o.end), let a = there, a.isFor(o.to, key) else { return nil }
        return a.way.map { LastWay.Back($0, arrives: o.end) }
    }

    @ObservationIgnored private var here: LastWay.Answer?
    private var there: LastWay.Answer?
    @ObservationIgnored private var warning: LastWay.Warning { didSet { if warning != oldValue { defaults.set(try? JSONEncoder().encode(warning), forKey: Self.key) } } }
    @ObservationIgnored private var soughtAt: Double?

    typealias Find = (_ from: CLLocationCoordinate2D, _ to: JourneyEnd, _ date: String) async throws -> LastConnection
    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let tracking: TrackingStore
    @ObservationIgnored private let reminders: ReminderCenter
    @ObservationIgnored private let home: () -> SavedPlace?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Double
    @ObservationIgnored private let find: Find
    private static let key = "santiago.lastway"

    /// - Parameter home: the place saved as Home
    init(app: AppModel, tracking: TrackingStore, reminders: ReminderCenter, home: @escaping () -> SavedPlace?, defaults: UserDefaults = .standard,
         now: @escaping () -> Double = { AppClock.now.timeIntervalSince1970 }, find: Find? = nil) {
        (self.app, self.tracking, self.reminders, self.home, self.defaults, self.now) = (app, tracking, reminders, home, defaults, now)
        self.find = find ?? { try await app.journeys.lastConnection(from: $0, to: $1, on: $2) }
        warning = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(LastWay.Warning.self, from: $0) } ?? .init()
    }

    /// Looks every ten seconds.
    func run() async {
        while !Task.isCancelled {
            tick()
            try? await Task.sleep(for: .seconds(10))
        }
    }
    /// The app is back in front.
    func returned() { soughtAt = nil; tick() }
    /// The app goes on at another time: nothing of before holds.
    func reset() { (here, there, soughtAt) = (nil, nil, nil); tick() }

    /// What is looked at anew as soon as it changes: the Home, and where an open journey ends.
    struct Wanted: Equatable { var home: String?, to: LatLon?, evening: String? }
    var wanted: Wanted { ending.map { Wanted(home: home()?.id, to: LatLon($0.to), evening: evening($0.end)) } ?? Wanted(home: home()?.id) }

    func tick() {
        let now = now(), look = fromHere(now)
        let new: LastWay.Line? = if case .way(let w) = look { LastWay.Line(w, now: now) } else { nil }
        if line != new { line = new }
        let (orders, said) = warning.look(look, now: now)
        reminders.run(orders)
        if let said, !reminders.isAllowed, UIApplication.shared.applicationState == .active { app.journeys.say(said) }
        if let home = home(), let o = ending, let key = key(home, at: o.end), !isNear(o.to, home) { ask(\.there, from: o.to, key, home) }
    }

    /// To the way home, at the last time for it, or from now on where that is past.
    func open() {
        guard let home = home() else { return }
        let moved = here.flatMap { a in position.map { LiveGeo.distM(a.from, $0) } } ?? 0
        let at = LastWay.start(here?.way, movedM: moved, now: now())
        var place = home.p.searchResult.appPlace
        place.name = home.label
        app.uncover()
        (app.from, app.to, app.journeys.vias) = (nil, place, [])
        app.journeys.query = JourneyTimeQuery(date: at.map { Date(timeIntervalSince1970: $0) })
        app.open(.journeys)
        app.journeys.plan()
        // (the warning is of use to them)
        Task { [reminders] in await reminders.allow() }
    }

    // MARK: From where

    private func evening(_ t: Double) -> String? { LastConnection.evening(of: Date(timeIntervalSince1970: t)) }
    private func key(_ home: SavedPlace, at t: Double) -> LastWay.Key? {
        let settings = app.settings.settings
        return evening(t).map { .init(evening: $0, home: home.id, options: settings.planOptions, lessOutside: settings.lessOutside) }
    }
    private func isNear(_ p: CLLocationCoordinate2D, _ home: SavedPlace) -> Bool { LiveGeo.distM(p, home.p.position.coordinate) < LastWay.nearM }
    /// Where they are, or were not long ago; not where that is only the area.
    private var position: CLLocationCoordinate2D? {
        guard let l = app.location.location, l.horizontalAccuracy <= StartPosition.roughM, let age = app.location.fixAge, age < LastWay.hereS else { return nil }
        return l.coordinate
    }

    private func fromHere(_ now: Double) -> LastWay.Look {
        guard let home = home(), let key = key(home, at: now) else { return .none }
        guard let at = position else {
            // (a still phone may send none by itself)
            if app.location.isKnown, now - (soughtAt ?? 0) > LastWay.againS { soughtAt = now; app.location.renew() }
            return .unknown
        }
        if isNear(at, home) || LastWay.isRiding(app.location.recentFixes.compactMap(LiveFix.init), now: now) { return .none }
        // (on the way: home, or to where it is asked from)
        if let to = app.to, isNear(to.coordinate, home) { return .none }
        if let t = tracking.trip, !tracking.isArrived, now <= t.end { return .none }
        let a = ask(\.here, from: at, key, home)
        return a.way.map { .way($0) } ?? (a.isIn ? .none : .unknown)
    }

    /// Where the open journey goes, and when it gets there.
    private var ending: (to: CLLocationCoordinate2D, end: Double)? {
        let trip: JourneyTimeline?, to: CLLocationCoordinate2D?
        switch app.path.last {
        case .tracking?: (trip, to) = (tracking.trip, tracking.own?.to.coordinate)
        case .journeyDetail(let id)?: (trip, to) = (app.journeys.journey(id: id).flatMap { app.journeys.timelines[$0.id] }, app.journeys.followed(id)?.to.coordinate)
        default: return nil
        }
        return trip.flatMap { t in to.map { ($0, t.end) } }
    }

    /// What is known by now; it is asked for beside that where it is time to.
    @discardableResult
    private func ask(_ slot: ReferenceWritableKeyPath<LastWayStore, LastWay.Answer?>, from: CLLocationCoordinate2D, _ key: LastWay.Key, _ home: SavedPlace) -> LastWay.Answer {
        let now = now(), known = self[keyPath: slot].flatMap { $0.isFor(from, key) ? $0 : nil }
        if let known, !known.isDue(now: now) { return known }
        let asked = LastWay.Answer(from: from, key: key, at: now, isIn: known?.isIn ?? false, way: known?.way)
        self[keyPath: slot] = asked
        let to = JourneyEnd(title: home.label, at: home.p.position.coordinate, kanteID: home.p.kanteID), find = find, maxWalkMin = app.settings.settings.maxWalkMin
        Task { [weak self] in
            var new = asked
            do { (new.way, new.isIn) = (LastWay.Way(try await find(from, to, key.evening), maxWalkMin: maxWalkMin), true) } catch { new.isDown = (error as? KanteError)?.reason == .down }
            guard let self, let current = self[keyPath: slot], current.at == asked.at, current.key == key else { return }
            self[keyPath: slot] = new
            if new.way != asked.way || new.isIn != asked.isIn { tick() }
        }
        return asked
    }
}
