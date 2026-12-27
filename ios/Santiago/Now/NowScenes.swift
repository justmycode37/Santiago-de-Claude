import CoreLocation
import SwiftUI

/// The Now page's scenes for `scripts/dev.sh shot`: cards with times counted from now, so that a picture is the same at any hour.
enum NowScenes {
    /// The cards of the scene asked for; nil: the page asks for its own.
    static func stand(_ app: AppModel, _ search: SearchStore) -> NowStore? {
        #if DEBUG
        // (before the simulator's own place is there)
        if let scene = DebugScene.requested?.name, let accuracy = ["now-rough": 3000.0, "now-missing": -1][scene] { place(app, accuracy: accuracy, isPrecise: scene != "now-rough") }
        guard let scene = DebugScene.requested?.name, ["now", "now-first", "now-offline", "now-late", "now-finding", "now-old", "now-walk", "now-reminder", "now-last-way", "now-last-way-near", "now-swipe", "now-pinned", "now-tomorrow"].contains(scene) else { return nil }
        if scene.hasPrefix("now-last-way") { evening() } else if scene == "now-tomorrow" { evening("23:30") }
        let store = NowStore(app: app, search: search, online: { scene != "now-offline" })
        let here = LatLon(lat: 46.9490, lon: 7.4390)
        store.show(scene == "now-first" ? [] : cards(scene), here: scene == "now-finding" ? nil : here) // (the simulator may have searched before)
        return store
        #else
        return nil
        #endif
    }

    /// The scene without a position (the simulator always has one).
    static var hidesLocation: Bool {
        #if DEBUG
        DebugScene.requested?.name == "now-no-location"
        #else
        false
        #endif
    }

    #if DEBUG
    /// How far a card is to the side in the scene.
    static func swiped(_ id: String) -> CGFloat? {
        guard let s = DebugScene.requested, ["now-swipe", "now-pinned"].contains(s.name), id.hasPrefix("route:"), let x = Double(s.argument) else { return nil }
        return x
    }

    /// ("now" and "now-first" are the shell's: App/Shell/ShellScenes.swift)
    static let all: [String: DebugScene.Run] = [
        "now-offline": { app, _ in SearchScenes.fill(); app.page = .now },
        "now-no-location": { app, _ in SearchScenes.empty(); app.page = .now },
        // before the first fix; answers of a while ago; one place near enough to walk, and a change on the way to another
        "now-finding": { app, _ in SearchScenes.fill(); app.page = .now },
        "now-old": { app, _ in SearchScenes.fill(); app.page = .now },
        "now-walk": { app, _ in SearchScenes.fill(); app.page = .now },
        "now-late": { app, _ in SearchScenes.fill(); app.page = .now },
        // "Precise Location" is off; and no place at all, which is said after half a minute
        "now-rough": { app, _ in SearchScenes.fill(); app.page = .now },
        "now-missing": { app, _ in SearchScenes.fill(); app.page = .now },
        // the exact place is lost, as in a station's hall (what that changes is there after 45 s)
        "now-lost": { app, _ in SearchScenes.fill(); app.page = .now; try? await Task.sleep(for: .seconds(6)); place(app, accuracy: 800) },
        // the usual place's card as a finger has it, so many points to the side: now-swipe:-84 the bin, now-swipe:70 the pin; the same, pinned
        "now-swipe": { app, _ in SearchScenes.fill(); app.page = .now },
        "now-pinned": { app, _ in SearchScenes.fill(); app.page = .now },
        // a reminder set for a trip whose page is closed
        "now-reminder": { app, _ in SearchScenes.fill(); app.page = .now; await LiveScenes.remind() },
        // late in the evening: what leaves next is tomorrow's
        "now-tomorrow": { app, _ in SearchScenes.fill(); app.page = .now },
        // the last way home, two hours ahead and with a quarter of an hour to go
        "now-last-way": { app, _ in SearchScenes.fill(); app.page = .now; lastWay(in: 7200) },
        "now-last-way-near": { app, _ in SearchScenes.fill(); app.page = .now; lastWay(in: 15 * 60 + 30) },
    ]

    /// The last way home is an evening's: the app runs at 21:20 (Swiss time).
    private static func evening(_ time: String = "21:20") {
        guard !AppClock.shared.isSimulated, let date = AppClock.parse(SwissTime.posix("yyyy-MM-dd").string(from: .now) + " " + time) else { return }
        AppClock.shared.start(at: date)
    }

    private static func lastWay(in s: Double) {
        evening()
        let now = AppClock.now.timeIntervalSince1970
        LastWayStore.ofScenes?.stand(LastWay(leave: now + s, ride: now + s + 480, from: LatLon(lat: 46.9490, lon: 7.4390), asked: now, line: "S3", stop: "Bern"))
    }

    private static func place(_ app: AppModel, accuracy: Double, isPrecise: Bool = true) {
        app.location.pretend(CLLocation(coordinate: .init(latitude: 46.9490, longitude: 7.4390), altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: -1, timestamp: .now))
        app.location.changed(.authorizedWhenInUse, isPrecise: isPrecise)
    }

    private static func cards(_ scene: String) -> [NowStore.Card] {
        let now = AppClock.now.timeIntervalSince1970, asked = ["now-offline", "now-old"].contains(scene) ? now - 18 * 60 : now, isWalk = scene == "now-walk", isLate = scene == "now-late"
        func card(_ kind: NowTarget.Kind, _ name: String, _ lat: Double, _ lon: Double, _ leave: Double, _ minutes: Double, _ line: (String, String, String), _ quay: NowOption.Quay,
                  late: Int = 0, changes: Int = 0, onFoot: Bool = false) -> NowStore.Card {
            let target = NowTarget(kind: kind, source: .history(name), to: SearchScenes.place(name, "", .station, lat, lon))
            if scene == "now-finding" { return NowStore.Card(target: target) }
            let l = NowOption.Line(category: line.0, number: line.1, operator: line.2, to: "")
            let leave = scene == "now-tomorrow" && kind != .route ? leave + 342 : leave
            let o = onFoot ? NowOption(leave: now, arrive: now + minutes * 60)
                : NowOption(leave: now + leave * 60 + 20, arrive: now + (leave + minutes) * 60, line: l, quay: quay, late: late, changes: changes)
            return NowStore.Card(target: target, options: [o], asked: asked)
        }
        let all = [card(.work, "Bundesplatz 3", 46.9466, 7.4441, 6, 14, ("B", "107", "PostAuto"), .init(kind: .bay, label: isLate ? "U" : "T", planned: isLate ? "T" : nil), onFoot: isWalk),
                card(.home, "Länggassstrasse 12", 46.9527, 7.4325, isLate ? 11 : 8, 12, ("B", "101", "PostAuto"), .init(kind: .bay, label: "S"), late: isLate ? 3 : 0, changes: isWalk ? 1 : 0),
                card(.route, "Zürich HB", 47.3779, 8.5403, 4, 60, ("IC", "1", "SBB"), .init(kind: .platform, label: "7"))]
        guard scene == "now-pinned", var top = all.last else { return all }
        top.target.isPinned = true
        return [top] + all.dropLast()
    }
    #endif
}
