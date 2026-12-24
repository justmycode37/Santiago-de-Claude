import CoreLocation
import SwiftUI

extension View {
    /// Where a scene looks further down a screen (`-santiago.scene-scroll 0.5`).
    @ViewBuilder func sceneScroll() -> some View {
        #if DEBUG
        if let anchor = JourneyScenes.anchor { defaultScrollAnchor(anchor) } else { self }
        #else
        self
        #endif
    }
}

#if DEBUG
/// The journeys' scenes for `scripts/dev.sh shot` (App/DebugScene.swift). A trip is "from>to" as in `journeys`, nothing: Bern to
/// Zürich HB. `-- -santiago.scene-scroll 0.5` starts the scrolled screens half way down, 1 at their end.
enum JourneyScenes {
    static var anchor: UnitPoint? {
        let d = UserDefaults.standard
        return d.object(forKey: "santiago.scene-scroll") == nil ? nil : UnitPoint(x: 0.5, y: d.double(forKey: "santiago.scene-scroll"))
    }
    /// What the timeline has unfolded from the start, the sheet over the trip, and the step the map looks at.
    static var unfolded: Set<String> = []
    static var sheet: Sheet?
    static var step: StepFocus?
    /// An add-on that offers a way and covers the start, for the scenes "journeys-offer" and "journey-offer".
    static var addons: [any TripAddon] { ProcessInfo.processInfo.environment["SANTIAGO_SCENE"]?.contains("-offer") == true ? [SceneAddon()] : [] }
    enum Sheet: Equatable { case time, options, pick(TripEnd, String) }

    static let all: [String: DebugScene.Run] = [
        // the list
        "journeys-full": { app, trip in await list(app, trip); app.detent = .large },
        "journeys-via": { app, trip in
            let olten = await DebugScene.place("Olten", app)
            app.journeys.via = olten.map { JourneyVia(place: JourneyEnd($0), stayS: 900) }
            await list(app, trip)
            app.detent = .large
        },
        "journeys-arrive": { app, trip in
            app.journeys.query = .picked(arriveBy: true, SwissTime.calendar.date(bySettingHour: 9, minute: 0, second: 0, of: AppClock.now.addingTimeInterval(86400))!)
            await list(app, trip)
            app.detent = .large
        },
        "journeys-walk": { app, trip in
            await list(app, trip.isEmpty ? "46.9466,7.4440>46.9480,7.4590" : trip)
            if let w = app.journeys.walkOnly { app.journeys.select(w) }
        },
        "journeys-start": { app, _ in (app.from, app.to) = (nil, nil); app.open(.journeys); app.detent = .large },
        "journeys-loading": { app, trip in await pretend(app, trip, .loading) },
        "journeys-none": { app, trip in await pretend(app, trip, .noRoute) },
        "journeys-busy": { app, trip in await pretend(app, trip, .failed("The journey engine can't be reached right now.")) },
        "journeys-time": { app, trip in sheet = .time; await list(app, trip) },
        "journeys-options": { app, trip in sheet = .options; await all["journeys-via"]!(app, trip) },
        "journeys-pick": { app, text in sheet = .pick(.to, text); await list(app, "") },
        "journeys-pick-from": { app, text in sheet = .pick(.from, text); await list(app, "") },
        "journeys-saved": { app, trip in
            await list(app, trip)
            if !app.journeys.isSaved { app.journeys.toggleSaved() }
            try? await Task.sleep(for: .seconds(1))
            app.journeys.end()
            (app.from, app.to) = (nil, nil)
            app.detent = .large
        },
        "journeys-back": { app, stop in // the list, asked for on a stop's board
            await all["board"]!(app, stop)
            app.from = await DebugScene.place("Bern", app)
            app.to = await DebugScene.place("Luzern", app)
            app.open(.journeys)
            app.detent = .large
        },
        "journeys-notice": { app, trip in
            await list(app, trip)
            for _ in 0..<2 where app.journeys.notice == nil { app.journeys.toggleSaved() }
        },
        "journeys-offer": { app, trip in await list(app, trip); app.detent = .large },
        "journey-offer": { app, trip in await one(app, trip) },
        "journeys-link": { app, trip in await shared(app, trip) },
        "journeys-gone": { app, trip in await shared(app, trip) { ($0.rides, $0.core) = ("gone", nil) } },
        "journeys-join": { app, trip in
            await shared(app, trip)
            await ready(app)
            app.journeys.joinTrip()
            if let start = await DebugScene.place("Thun", app) { app.from = start; app.journeys.startPicked(); app.journeys.plan() }
            await ready(app)
            app.detent = .large
        },
        // the timetable's page (App/Shell/ShellScenes.swift has "timetable", "timetable-start" and "timetable-journey")
        "timetable-stand-in": { app, _ in SearchScenes.fill(); app.page = .now }, // (for SantiagoUITests)
        "timetable-none": { app, trip in app.page = .now; await pretend(app, trip, .noRoute) },
        "timetable-busy": { app, trip in app.page = .now; await pretend(app, trip, .failed("The journey engine can't be reached right now.")) },
        "timetable-first": { app, _ in SearchScenes.empty(); app.page = .now; app.open(.journeys) },
        "timetable-via": { app, trip in app.page = .now; await all["journeys-via"]!(app, trip) },
        "timetable-pick-on-map": { app, trip in app.page = .now; await all["journeys-via"]!(app, trip); SearchScenes.pickOnMap(.trip(.via)) },
        "timetable-map": { app, trip in // "Show on map" on the page: the sheet comes up with the journeys in it
            app.page = .now
            await list(app, trip)
            app.showOnMap()
        },
        "timetable-step": { app, trip in // a step tapped on the page: over the map
            app.page = .now
            await one(app, trip)
            app.journeys.stepWanted = StepFocus(step: 1)
            app.showOnMap()
        },
        // a journey
        "journey-full": { app, trip in await one(app, trip) },
        "journey-open": { app, trip in
            for i in 0..<12 { for k in ["stops-\(i)-0", "stops-\(i)-1", "board-\(i)", "ways-\(i)", "walk-\(i)", "change-\(i)"] { unfolded.insert(k) } }
            await one(app, trip)
        },
        "journey-step": { app, trip in step = StepFocus(step: 1); await one(app, trip); app.detent = .half },
        "journey-half": { app, trip in await one(app, trip); app.detent = .half },
        "journey-shared": { app, trip in
            await shared(app, trip)
            await ready(app)
            if let j = app.journeys.selected { app.open(.journeyDetail(j.id)); app.detent = .large }
        },
        "journey-track": { app, trip in
            await list(app, trip)
            // (one that arrives late, if there is one: the bar says so)
            let late = app.journeys.journeys.first { app.journeys.timelines[$0.id]?.rides.last.map { ($0.to.live(arrival: true) ?? 0) - ($0.to.timetabledArr.map(Double.init) ?? .infinity) >= 60 } == true }
            if let j = late ?? app.journeys.selected {
                app.journeys.select(j)
                app.open(.journeyDetail(j.id))
                app.open(.tracking(j.id))
                app.detent = .half
            }
        },
        "journey-gone": { app, _ in app.open(.journeyDetail("nothing")) },
        // departures: a stop's number, and a platform after a slash
        "board": { app, stop in
            let parts = stop.split(separator: "/").map(String.init), uic = Int(parts.first ?? "") ?? 8_507_000
            guard let s = await (app.stops as? StopStore)?.load()?.pack.stop(uic: uic) else { return }
            app.open(.departures(s.place(edge: parts.count > 1 ? s.edges.first { $0.key == parts[1] } : nil)))
        },
        "board-full": { app, stop in await all["board"]!(app, stop); app.detent = .large },
    ]

    private static func ready(_ app: AppModel) async {
        for _ in 0..<80 where app.journeys.selected == nil || app.journeys.phase != .loaded { try? await Task.sleep(for: .milliseconds(250)) }
    }
    private static func list(_ app: AppModel, _ trip: String) async {
        await DebugScene.plan(app, trip)
        app.open(.journeys)
        await ready(app)
    }
    private static func one(_ app: AppModel, _ trip: String) async {
        await list(app, trip)
        if let j = app.journeys.selected { app.open(.journeyDetail(j.id)); app.detent = .large }
    }
    private static func pretend(_ app: AppModel, _ trip: String, _ phase: JourneyStore.Phase) async {
        await list(app, trip)
        app.journeys.pretend(phase)
        app.detent = .large
    }
    /// Opens the trip's best journey from its own (long) link, as a friend would.
    private static func shared(_ app: AppModel, _ trip: String, change: (inout SharedJourney) -> Void = { _ in }) async {
        await list(app, trip)
        guard let t = app.journeys.timeline, let from = app.from, let to = app.to else { return }
        var s = t.forAll(t.shown(from: JourneyEnd(from), to: JourneyEnd(to), arriveBy: false, options: app.settings.settings.planOptions))
        change(&s)
        if let link = await s.shareLink(save: { _ in throw KanteError(reason: .off) }, engine: KanteClient.defaultURL) { await app.journeys.open(link: link.url) }
    }
}

/// Skis down before every journey: 18 minutes.
private final class SceneAddon: TripAddon {
    func offers(now: Date) -> [TripOffer] {
        let line = ShownLine(category: "IC", number: "8", operator: "SBB")
        return [TripOffer(id: "ski-down", title: "Ski down to Furi", symbol: "figure.skiing.downhill", before: "About 18 min on skis, then ", lines: [line], after: " · arrive 14:05") {}]
    }
    func time(_ side: TripSide, of journey: Journey) -> Date? { side == .start ? journey.departure - 1080 : nil }
    func part(_ side: TripSide, of journey: Journey) -> TripPart? {
        side == .end ? nil : TripPart(id: "ski", symbol: "figure.skiing.downhill", title: "Ski down to Furi", detail: "With red · 1 lift", duration: "18 min", steps: [
            .init(id: 0, kind: .lift, title: "Rothorn", what: "Gondola", detail: "6 min"),
            .init(id: 1, kind: .way, grade: 2, title: "Riffelalp", what: "Red run", detail: "12 min"),
        ], place: (journey.departure - 1080, "Gornergrat")) {}
    }
}
#endif
