#if DEBUG
import CoreLocation
import SwiftUI

/// The outdoor add-ons' scenes for `scripts/dev.sh shot` (App/DebugScene.swift). Each turns its add-on on.
enum OutdoorScenes {
    /// The app's stores, once they are in the environment.
    weak static var outdoors: Outdoors?
    weak static var addons: Addons?
    /// Ski day says from the start which lifts are open.
    static var unfoldsLifts = false

    static let all: [String: DebugScene.Run] = [
        // ski-map:46.02,7.75,12
        "ski-map": { app, at in on(.ski); app.homeDetent = .low; go(app, at, or: zermatt, zoom: 12.5) },
        "ski-map-near": { app, at in on(.ski); app.homeDetent = .low; go(app, at, or: SportPoint(7.7700, 45.9900), zoom: 14.6) },
        "ski-signs": { app, at in on(.ski); app.homeDetent = .low; go(app, at, or: SportPoint(8.1, 46.5), zoom: 9) },
        // the piste map's button, while you are on the slopes (--loc 46.0045,7.7900)
        "ski-here": { app, at in on(.ski); app.homeDetent = .low; go(app, at, or: zermatt, zoom: 14) },
        // ski-area:aletsch-arena
        "ski-area": { app, id in on(.ski); await area(app, .ski, id) },
        "ski-area-full": { app, id in on(.ski); await area(app, .ski, id); app.detent = .full },
        "ski-lift": { app, name in on(.ski); await lift(app, .ski, zermattID, name.isEmpty ? "Sunnegga" : name) },
        "ski-place": { app, _ in
            on(.ski)
            guard let at = await load(.ski, zermattID)?.places.first?.point else { return }
            app.map.setCamera(center: at.coordinate, zoom: 15, duration: 0)
            app.open(.outdoor(.place(.ski, zermattID, 0, at: at)))
        },
        // a spot pressed on the slopes
        "ski-pin": { app, _ in
            on(.ski)
            _ = await load(.ski, zermattID)
            let at = SportPoint(7.7826, 46.0106).coordinate
            app.map.setCamera(center: at, zoom: 14, duration: 0)
            app.open(.pinMenu(AppPlace(name: SearchStore.pinName, coordinate: at, kind: .pin)))
        },
        "ski-way": { app, _ in on(.ski); await way(app, .ski, zermattID) },
        "ski-way-full": { app, _ in on(.ski); await way(app, .ski, zermattID); app.detent = .full },
        // Lift busyness on (it asks LiftRadar)
        "ski-busy": { app, id in
            on(.ski)
            outdoors?.ski.setLiftStates(true)
            await area(app, .ski, id)
            app.detent = .full
        },
        // from the top of Sunnegga to Bern ("ski-trip:Gornergrat>Bern" between others): "Ski down", and that way taken
        "ski-trip": { app, ends in on(.ski); await trip(app, ends) },
        "ski-trip-down": { app, ends in
            on(.ski)
            await trip(app, ends)
            guard let planner = outdoors?.skiTrip else { return }
            await until { !planner.offers(now: AppClock.now).isEmpty }
            planner.offers(now: AppClock.now).first?.take()
            await until { app.journeys.selected.map { planner.part(.start, of: $0) != nil } == true }
            if let j = app.journeys.selected { app.open(.journeyDetail(j.id)); app.detent = .full }
        },
        // the settings, with some speeds measured on made-up runs
        "ski-settings": { app, _ in
            on(.ski)
            guard let recorder = outdoors?.ski.recorder, let a = await load(.ski, zermattID) else { return }
            ski(a, recorder)
            app.openSettings(at: .addon(.ski))
            app.detent = .full
        },
        "ski-no-start": { app, _ in
            on(.ski)
            guard let s = outdoors?.ski, let a = await load(.ski, zermattID), let l = a.lifts.first else { return }
            app.openWay(s, to: .init(title: l.name ?? "Lift", point: l.bottom, area: a.id))
        },
        // skiday: the areas ("skiday:zer" those by a name)
        "skiday": { app, name in on(.ski); go(app, "", or: SportPoint(8.041, 46.624), zoom: 11); await skiDay(app); outdoors?.skiDays.query = name },
        // skiday-plan:first-grindelwald, from where you are (--loc 46.624,8.041), else from Bern
        "skiday-plan": { app, id in on(.ski); await skiDay(app, id) },
        "skiday-full": { app, id in on(.ski); await skiDay(app, id); app.detent = .full },
        // its lifts too (it asks LiftRadar)
        "skiday-lifts": { app, id in on(.ski); unfoldsLifts = true; await skiDay(app, id); app.detent = .full; await compared()?.checkLifts() },
        // in a minute: nobody can be there by then
        "skiday-late": { app, id in on(.ski); await skiDay(app, id); await compared()?.be(at: AppClock.now.addingTimeInterval(60)) },
        "skiday-from": { app, id in on(.ski); await skiDay(app, id, from: bern); app.detent = .full },
        "piste-map": { _, id in
            on(.ski)
            let id = id.isEmpty ? "aletsch-arena" : id
            guard let o = outdoors, await load(.ski, id) != nil, let info = o.ski.areas.first(where: { $0.id == id }),
                  let map = o.ski.pisteMaps(id).first(where: \.isPicture) else { return }
            o.show(.init(area: info, map: map))
        },
        "mtb-map": { app, at in on(.mtb); app.homeDetent = .low; go(app, at, or: SportPoint(9.86, 46.5), zoom: 12.5) },
        "mtb-area": { app, id in on(.mtb); await area(app, .mtb, id) },
        "mtb-lift": { app, name in on(.mtb); await lift(app, .mtb, corvigliaID, name.isEmpty ? "Signal" : name) },
        "mtb-way": { app, id in on(.mtb); await way(app, .mtb, id) },
        "hikes": { app, _ in on(.hiking); go(app, "", or: SportPoint(7.35, 46.72), zoom: 11); app.open(.outdoor(.hikes)) },
        "hikes-search": { app, text in
            on(.hiking)
            app.open(.outdoor(.hikes))
            app.detent = .full
            outdoors?.hikes.query = text.isEmpty ? "Gantrisch" : text
        },
        "hikes-none": { app, _ in on(.hiking); app.open(.outdoor(.hikes)); outdoors?.hikes.query = "zzzz" },
        // hike:38.01, swisstopo's id
        "hike": { app, id in on(.hiking); hike(app, id) },
        "hike-full": { app, id in on(.hiking); hike(app, id); await until { app.path.contains(where: \.isHike) }; app.detent = .full },
        // a GPX file opened from another app (on the way with --loc 46.918,7.4014); "hike-opened:parts" has a stretch in the middle that was not walked, "hike-opened:tall" the sheet at its tallest,
        // "hike-opened:walked" its first 2.5 km walked, a fix every 100 m
        "hike-opened": { app, parts in
            on(.hiking)
            guard let hikes = outdoors?.hikes, let documents = try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else { return }
            hikes.mine.forEach { hikes.delete($0) }
            let file = documents.appending(path: "Sunday walk.gpx")
            let points = (0...40).map { i in "<trkpt lat=\"\(46.90 + Double(i) * 0.001)\" lon=\"\(7.40 + sin(Double(i) / 6) * 0.01)\"><ele>\(700 + 18 * Double(i) - 0.3 * Double(i * i))</ele></trkpt>" }
            let track = parts != "parts" ? points.joined() : points[...14].joined() + "</trkseg><trkseg>" + points[24...].joined()
            try? Data("<gpx><trk><name>Gurten round (Wabern - Kehrsatz)</name><trkseg>\(track)</trkseg></trk></gpx>".utf8).write(to: file)
            await hikes.receive(file, isOn: true)
            await until { app.path.contains(where: \.isHike) }
            if parts == "tall" { app.detent = .full }
            guard parts == "walked" else { return }
            await until { hikes.profile != nil }
            guard let line = hikes.shown?.coordinates else { return }
            let km = LiveGeo.cumKm(line), now = Date().timeIntervalSince1970 * 1000
            for i in 0...25 { hikes.position(LiveFix(coordinate: LiveGeo.pointAt(line, km, km: Double(i) / 10), accuracy: 5, time: now + Double(i + 1) * 80_000)) } // (later than the simulator's own fix)
        },
        // half-way along the trail; "hike-underway:arrived" at its end, ":off" 200 m beside it, ":waiting" without GPS for a while
        "hike-underway": { app, how in
            on(.hiking)
            hike(app, "")
            await until { outdoors?.hikes.profile != nil }
            app.detent = .full
            if let hike = outdoors?.hikes.shown { walk(app, hike, how) }
        },
        "hike-touched": { app, id in
            on(.hiking)
            hike(app, id)
            await until { outdoors?.hikes.profile != nil }
            if let p = outdoors?.hikes.profile, let end = p.samples.last?.km { outdoors?.hikes.touched = p.nearest(km: end * 0.4) }
        },
    ]

    private static let zermattID = "zermatt-breuil-cervinia", corvigliaID = "corviglia"
    private static let zermatt = SportPoint(7.7600, 46.0050)
    private static let bern = AppPlace(name: "Bern", coordinate: .init(latitude: 46.94883, longitude: 7.43913), kind: .pin)

    /// This one alone: what another scene turned on is kept.
    private static func on(_ addon: Addon) {
        for a in [Addon.ski, .mtb, .hiking] where a != addon { addons?.remove(a) }
        addons?.install(addon)
        outdoors?.ski.lifts?.isOn = false
    }

    private static func go(_ app: AppModel, _ at: String, or c: SportPoint, zoom: Double) {
        let n = at.split(separator: ",").compactMap { Double($0) }
        app.map.setCamera(center: n.count >= 2 ? CLLocationCoordinate2D(latitude: n[0], longitude: n[1]) : c.coordinate, zoom: n.count > 2 ? n[2] : zoom, duration: 0)
    }

    private static func until(_ done: () -> Bool) async {
        for _ in 0..<80 where !done() { try? await Task.sleep(for: .milliseconds(250)) }
    }

    private static func load(_ sport: Sport, _ id: String) async -> SportArea? {
        await until { outdoors?.store(sport).isOn == true }
        guard let s = outdoors?.store(sport) else { return nil }
        await s.ready()
        return await s.load(id)
    }

    private static func area(_ app: AppModel, _ sport: Sport, _ id: String) async {
        let id = id.isEmpty ? (sport == .ski ? zermattID : corvigliaID) : id
        _ = await load(sport, id)
        app.open(.outdoor(.area(sport, id)))
    }

    private static func lift(_ app: AppModel, _ sport: Sport, _ id: String, _ name: String) async {
        guard let a = await load(sport, id), let i = a.lifts.firstIndex(where: { $0.name?.contains(name) == true }) ?? a.lifts.indices.first else { return }
        app.map.fit(a.lifts[i].path.map(\.coordinate), maxZoom: 14, animated: false)
        let path = a.lifts[i].path
        app.open(.outdoor(.lift(sport, id, i, at: path[path.count / 2])))
    }

    private static func trip(_ app: AppModel, _ ends: String) async {
        guard ends.isEmpty else {
            await DebugScene.plan(app, ends)
            app.open(.journeys)
            app.detent = .full
            return
        }
        guard let a = await load(.ski, zermattID), let lift = a.lifts.first(where: { $0.name?.contains("Sunnegga") == true }) else { return }
        // (tomorrow morning: the lifts run)
        app.journeys.query = .picked(arriveBy: false, SwissTime.calendar.date(bySettingHour: 10, minute: 30, second: 0, of: AppClock.now.addingTimeInterval(86400))!)
        app.from = AppPlace(name: "Sunnegga", coordinate: lift.top.coordinate, kind: .pin)
        app.to = await DebugScene.place("Bern", app)
        app.open(.journeys)
        app.detent = .full
    }

    /// Down one long run of each difficulty, a fix a second.
    private static func ski(_ area: SportArea, _ recorder: SportRecorder) {
        recorder.delete()
        recorder.isOn = true
        var time = Date().timeIntervalSince1970 * 1000 - 6 * 3600_000
        for (grade, runs) in Dictionary(grouping: area.ways, by: \.grade).sorted(by: { ($0.key ?? 0) < ($1.key ?? 0) }) where grade != nil {
            guard let run = runs.max(by: { SportGeo.lengthM($0.path) < SportGeo.lengthM($1.path) }) else { continue }
            let speed = 6 + 2 * Double(grade ?? 0), line = run.path.map(\.coordinate), km = LiveGeo.cumKm(line)
            for s in 0..<Int((km.last ?? 0) * 1000 / speed) {
                recorder.record(LiveFix(coordinate: LiveGeo.pointAt(line, km, km: Double(s) * speed / 1000), accuracy: 5, time: time), in: area, simulated: false)
                time += 1000
            }
            recorder.reset()
        }
    }

    /// From the top of the area's highest-placed lift to the bottom of another, far away.
    private static func way(_ app: AppModel, _ sport: Sport, _ id: String) async {
        let id = id.isEmpty ? corvigliaID : id
        guard let s = outdoors?.store(sport), let a = await load(sport, id), let from = a.lifts.first(where: { $0.name != nil }),
              let to = a.lifts.filter({ $0.name != nil }).max(by: { SportGeo.distM($0.bottom, from.top) < SportGeo.distM($1.bottom, from.top) }) else { return }
        s.start(at: SportText.liftTop(from, sport), from.top)
        app.openWay(s, to: .init(title: to.name ?? "", point: to.bottom, area: id))
        await until { s.way?.isLoading == false }
    }

    /// The last two minutes along the hike shown, a fix a second.
    private static func walk(_ app: AppModel, _ hike: Hike, _ how: String) {
        let line = hike.points.map(\.at.coordinate), km = LiveGeo.cumKm(line), total = km.last ?? 0
        let end = how == "arrived" ? total : total * 0.4, now = Date().addingTimeInterval(how == "waiting" ? -100 : 0)
        for s in 0...120 {
            var c = LiveGeo.pointAt(line, km, km: end - Double(120 - s) * 1.3 / 1000)
            if how == "off", s > 60 { c.latitude += 0.0018 * Double(s - 60) / 60 }
            app.location.pretend(CLLocation(coordinate: c, altitude: 0, horizontalAccuracy: 6, verticalAccuracy: -1, timestamp: now.addingTimeInterval(Double(s - 120))))
        }
    }

    private static func hike(_ app: AppModel, _ id: String) {
        app.open(.outdoor(.hikes))
        outdoors?.hikes.open("s:" + (id.isEmpty ? "38.01" : id))
    }

    private static func skiDay(_ app: AppModel, _ id: String? = nil, from: AppPlace? = nil) async {
        await until { outdoors?.ski.isOn == true }
        await outdoors?.ski.ready()
        outdoors?.openSkiDay(from: from ?? (app.location.isKnown ? nil : bern))
        if let id { app.open(.outdoor(.skiDay(id.isEmpty ? "first-grindelwald" : id))) }
    }
    private static func compared() async -> SkiDayStore? {
        await until { outdoors?.skiDays.day.map { $0.phase != .comparing } == true }
        return outdoors?.skiDays.day
    }
}
#endif
