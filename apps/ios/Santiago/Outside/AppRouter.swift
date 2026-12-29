import SwiftUI

/// The one place that carries out what opens the app from outside (`AppLink`): once the first screen is up, with whatever lay over it (Settings,
/// the camera, the tour) closed, and what starts at your position only after the app's question about it is answered and with a position of now.
@Observable
final class AppRouter {
    static let shared = AppRouter()

    struct Waiting: Equatable { var link: AppLink; var number: Int }
    /// The latest one; an earlier one that has not begun is not wanted any more.
    private(set) var waiting: Waiting?
    /// A link whose add-on is off: carried out once it is switched on, as long as the add-ons are open.
    private(set) var forAddon: AppLink?
    /// A GPX file opened before the unlock (`BeforeUnlockScreen`): Outdoors takes it as it appears.
    @ObservationIgnored var file: URL?
    /// The app was started for something: a link, a widget, a shortcut, a file, a place that was shared. (Known before the first screen is there.)
    @ObservationIgnored var wasOpenedFor = false
    /// To the trip that is followed (`LiveServices.openTracking`).
    @ObservationIgnored var openFollowed: () -> Void = {}
    @ObservationIgnored private var count = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    init() {}

    func open(_ link: AppLink) {
        count += 1
        forAddon = nil
        waiting = Waiting(link: link, number: count)
    }

    /// Whether what waits can be carried out now. (Without anything waiting it reads nothing, so nobody is drawn again for it.)
    func isReady(_ app: AppModel, _ search: SearchStore) -> Bool {
        guard let link = waiting?.link, app.isUp, !app.wantsOnboarding else { return false }
        return !(app.askingLocation && needsPosition(link, search))
    }

    private func needsPosition(_ link: AppLink, _ search: SearchStore) -> Bool {
        if case .go(.recent(let id)) = link { return search.startsHere(recent: id) }
        return link.needsPosition(hasHome: search.saved.get(.home) != nil, hasWork: search.saved.get(.work) != nil)
    }

    /// The add-on was switched on, or the add-ons were left without it.
    func addonsChanged(_ app: AppModel, _ addons: Addons) {
        guard let link = forAddon, let addon = link.addon else { return }
        if addons.isEnabled(addon) { open(link) } else if !app.path.contains(.addons) { forAddon = nil }
    }

    func go(_ app: AppModel, _ search: SearchStore, _ addons: Addons, _ outdoors: Outdoors) {
        task?.cancel()
        search.sharedTask?.cancel()
        task = Task {
            await app.uncovered()
            // (closing the tour may bring the question about the position: then it waits on)
            guard !Task.isCancelled, isReady(app, search), let link = waiting?.link else { return }
            waiting = nil
            if let addon = link.addon { await openPage(link, of: addon, app, search, addons, outdoors) }
            else { await carryOut(
                link,
                app,
                search
            ) }
        }
    }

    /// A page of an add-on; while that is off, the add-ons with a word about which it takes.
    private func openPage(
        _ link: AppLink,
        of addon: Addon,
        _ app: AppModel,
        _ search: SearchStore,
        _ addons: Addons,
        _ outdoors: Outdoors
    ) async {
        makeRoom(app, search)
        app.popToRoot()
        guard addons.isEnabled(addon) else {
            app.open(.addons)
            forAddon = link
            search.flash(String(localized: "This link opens with the “\(addon.name)” add-on."))
            return
        }
        switch link {
        case .event(let id): app.open(.event(id))
        case .hikes: app.open(.outdoor(.hikes))
        case .hike(let id):
            // (one of somebody else's own hikes is not here: the list, as on the web. A hike opens on the map: no list is left behind on this page)
            let isHere = id.hasPrefix("s:") || outdoors.hikes.mine.contains { $0.id == id }
            app.open(.outdoor(isHere ? .hike(id) : .hikes))
        case .skiDay(let id, let day):
            // (the areas are being read as the app starts. One nobody knows: the list, as on the web)
            let areas = outdoors.ski
            _ = await StartPosition.wait(3) { !areas.areas.isEmpty }
            guard !Task.isCancelled else { return }
            guard areas.areas.isEmpty || areas.areas.contains(where: { $0.id == id })
            else { return app.open(.explore(.skiDay)) }
            if let day, day >= SwissTime.date(AppClock.now),
               let noon = SwissTime.moment(date: day, time: "12:00") { outdoors.skiDay(id)?.be(on: noon) }
            app.open(.outdoor(.skiDay(id)))
        case .go, .share, .journey, .settings: break
        }
    }

    private func makeRoom(_ app: AppModel, _ search: SearchStore) {
        search.cancelAssigning()
        search.setQuery("")
        app.searching = false
        if app.detent == .peek { app.detent = .half }
    }

    private func carryOut(_ link: AppLink, _ app: AppModel, _ search: SearchStore) async {
        makeRoom(app, search)
        if case .journey(let url) = link { await app.journeys.open(link: url); return }
        if case .settings(let page) = link {
            return app.openSettings(at: page == .language ? .language : page == .addons ? .addons : nil)
        }
        app.popToRoot()
        if needsPosition(link, search), await !findPosition(app, search) { return }
        switch link {
        case .journey, .event, .hikes, .hike, .skiDay, .settings: break
        case .share(let s): search.openShared(s)
        case .go(.home): goTo(.home, app, search)
        case .go(.work): goTo(.work, app, search)
        case .go(.saved(let id)):
            if let s = search.saved.list.first(where: { $0.id == id }) { leave(to: s, app, search) }
            else { search.flash(String(localized: "That place is no longer saved.")) }
        case .go(.journey(let id)):
            if id == OutsideJourney.followed { return openFollowed() }
            if let s = app.journeys.saved.list(now: AppClock.now)
                .first(where: { $0.id == id }) { app.journeys.open(saved: s) }
            else { search.flash(String(localized: "That journey is no longer saved.")) }
        case .go(.recent(let id)):
            if !search
                .openRecent(id) { search.flash(String(localized: "That trip is no longer in your search history.")) }
        case .go(.search(let q)):
            app.searching = true
            search.setQuery(q)
            if q.isEmpty { search.wantsField += 1 }
        case .go(.board(let uic)):
            let pack = await (app.stops as? StopStore)?.load()?.pack
            guard !Task.isCancelled else { return }
            if let stop = Int(uic).flatMap({ pack?.stop(uic: $0) }) { app.open(.departures(stop.place())) }
            else { search.flash(String(localized: "Santiago does not know this stop.")) }
        case .go(.departures): await openNearest(app, search)
        }
    }

    /// Home or Work; one that is not set yet is asked for, as on the web.
    private func goTo(_ role: SavedRole, _ app: AppModel, _ search: SearchStore) {
        if let s = search.saved.get(role) { leave(to: s, app, search) } else { search.startAssigning(role) }
    }

    /// The trip there from where you are, now, whatever was planned before.
    private func leave(to s: SavedPlace, _ app: AppModel, _ search: SearchStore) {
        search.planFromHere(to: s.p.searchResult.appPlace)
    }

    /// Waits a moment for a position of now: the last one may be from before the iPhone was locked. Without one it goes on with what is
    /// known, and a trip is planned again once there is one (`JourneyStore.positionCame`). False when the link is not wanted any more.
    private func findPosition(_ app: AppModel, _ search: SearchStore) async -> Bool {
        let location = app.location
        guard location.isAuthorized, !location.isCurrent else { return true }
        location.renew()
        // (most often it is there before anybody could read that it is looked for)
        if await !StartPosition.wait(0.6, until: { location.isCurrent }) {
            if Task.isCancelled { return false }
            search.flash(String(localized: "Finding where you are…"))
            _ = await StartPosition.wait(StartPosition.waitS - 0.6) { location.isCurrent }
        }
        // (they have gone on to something else meanwhile)
        return !Task.isCancelled && app.path.isEmpty && !app.searching && !app.showSettings
    }

    private func openNearest(_ app: AppModel, _ search: SearchStore) async {
        let isHere = app.location.location != nil
        let stop = await app.stops?.nearestStops(to: app.here, count: 1).first
        guard !Task.isCancelled else { return }
        if let stop {
            app.open(.departures(stop.place.asNearest()))
            if isHere,
               app.location
                   .isRough
            {
                search.flash(String(localized: "Precise location is off: the nearest stop may be another one."))
            } else if isHere,
                      !app.location
                          .isCurrent
            {
                search
                    .flash(
                        String(localized: "Where you are now is not known yet: the nearest stop may be another one.")
                    )
            }
        } else {
            search
                .flash(isHere ? String(localized: "No stop within 1 km of you.") :
                    String(localized: "No stop within 1 km of the map’s centre."))
        }
    }
}
