import CoreLocation
import SwiftUI

/// The Now page's scenes for `scripts/dev.sh shot`: cards with times counted from now, so that a picture is the same at any hour.
enum NowScenes {
    /// The cards of the scene asked for; nil: the page asks for its own.
    static func stand(_ app: AppModel, _ search: SearchStore) -> NowStore? {
        #if DEBUG
            // (before the simulator's own place is there)
            if let scene = DebugScene.requested?.name,
               let accuracy = ["now-rough": 3000.0, "now-missing": -1][scene]
            { place(
                app,
                accuracy: accuracy,
                isPrecise: scene != "now-rough"
            ) }
            guard let scene = DebugScene.requested?.name, [
                "now",
                "now-first",
                "now-offline",
                "now-late",
                "now-finding",
                "now-old",
                "now-walk",
                "now-reminder",
                "now-last-way",
                "now-last-way-near",
                "now-swipe",
                "now-pinned",
                "now-tomorrow"
            ].contains(scene) || scene.hasPrefix("now-saved") else { return nil }
            if scene.hasPrefix("now-last-way") { evening() } else if scene == "now-tomorrow" { evening("23:30") }
            else if scene.hasPrefix("now-saved") { evening("13:52") }
            let store = NowStore(app: app, search: search, online: { scene != "now-offline" })
            let here = LatLon(lat: 46.9490, lon: 7.4390)
            savedJourneys(scene, store.journeys)
            store
                .show(scene == "now-first" ? [] : cards(scene),
                      here: scene == "now-finding" ? nil : here) // (the simulator may have searched before)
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
            guard let s = DebugScene.requested,
                  ["now-swipe", "now-pinned"].contains(s.name) && id.hasPrefix("route:") || s
                      .name == "now-saved" && id == "journey:1", let x = Double(s.argument) else { return nil }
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
            "now-lost": { app, _ in
                SearchScenes.fill(); app.page = .now; try? await Task.sleep(for: .seconds(6)); place(
                    app,
                    accuracy: 800
                )
            },
            // the usual place's card as a finger has it, so many points to the side: now-swipe:-84 the bin, now-swipe:70 the pin; the same, pinned
            "now-swipe": { app, _ in SearchScenes.fill(); app.page = .now },
            "now-pinned": { app, _ in SearchScenes.fill(); app.page = .now },
            // a reminder set for a trip whose page is closed
            "now-reminder": { app, _ in SearchScenes.fill(); app.page = .now; await LiveScenes.remind() },
            // late in the evening: what leaves next is tomorrow's
            "now-tomorrow": { app, _ in SearchScenes.fill(); app.page = .now },
            // journeys you saved: one that leaves soon and one of another day (now-saved:-84 the bin, now-saved:70 the pin); six, none of them soon; one that is
            // cancelled, one with a change that is missed and one under way; one that is pinned
            "now-saved": { app, _ in SearchScenes.fill(); app.page = .now },
            "now-saved-days": { app, _ in SearchScenes.fill(); app.page = .now },
            "now-saved-off": { app, _ in SearchScenes.fill(); app.page = .now },
            "now-saved-pinned": { app, _ in SearchScenes.fill(); app.page = .now },
            // long names
            "now-saved-long": { app, _ in SearchScenes.fill(); app.page = .now },
            // the last way home, two hours ahead and with a quarter of an hour to go
            "now-last-way": { app, _ in SearchScenes.fill(); app.page = .now; lastWay(in: 7200) },
            "now-last-way-near": { app, _ in SearchScenes.fill(); app.page = .now; lastWay(in: 15 * 60 + 30) },
        ]

        /// The last way home is an evening's: the app runs at 21:20 (Swiss time), and at another time where a scene needs one.
        private static func evening(_ time: String = "21:20") {
            guard !AppClock.shared.isSimulated,
                  let date = AppClock.parse(SwissTime.posix("yyyy-MM-dd").string(from: .now) + " " + time)
            else { return }
            AppClock.shared.start(at: date)
        }

        private static func lastWay(in s: Double) {
            evening()
            let now = AppClock.now.timeIntervalSince1970
            LastWayStore.ofScenes?.stand(LastWay(
                leave: now + s,
                ride: now + s + 480,
                from: LatLon(lat: 46.9490, lon: 7.4390),
                asked: now,
                line: "S3",
                stop: "Bern"
            ))
        }

        private static func place(_ app: AppModel, accuracy: Double, isPrecise: Bool = true) {
            app.location.pretend(CLLocation(
                coordinate: .init(latitude: 46.9490, longitude: 7.4390),
                altitude: 0,
                horizontalAccuracy: accuracy,
                verticalAccuracy: -1,
                timestamp: .now
            ))
            app.location.changed(.authorizedWhenInUse, isPrecise: isPrecise)
        }

        private static func cards(_ scene: String) -> [NowStore.Card] {
            let now = AppClock.now.timeIntervalSince1970,
                asked = ["now-offline", "now-old"].contains(scene) ? now - 18 * 60 : now, isWalk = scene == "now-walk",
                isLate = scene == "now-late"
            func card(
                _ kind: NowTarget.Kind,
                _ name: String,
                _ lat: Double,
                _ lon: Double,
                _ leave: Double,
                _ minutes: Double,
                _ line: (String, String, String),
                _ quay: NowOption.Quay,
                late: Int = 0,
                changes: Int = 0,
                onFoot: Bool = false
            ) -> NowStore.Card {
                let target = NowTarget(
                    kind: kind,
                    source: .history(name),
                    to: SearchScenes.place(name, "", .station, lat, lon)
                )
                if scene == "now-finding" { return NowStore.Card(target: target) }
                let l = NowOption.Line(category: line.0, number: line.1, operator: line.2, to: "")
                let leave = scene == "now-tomorrow" && kind != .route ? leave + 342 : leave
                let o = onFoot ? NowOption(leave: now, arrive: now + minutes * 60)
                    : NowOption(
                        leave: now + leave * 60 + 20,
                        arrive: now + (leave + minutes) * 60,
                        line: l,
                        quay: quay,
                        late: late,
                        changes: changes
                    )
                return NowStore.Card(target: target, options: [o], asked: asked)
            }
            let all = [
                card(
                    .work,
                    "Bundesplatz 3",
                    46.9466,
                    7.4441,
                    6,
                    14,
                    ("B", "107", "PostAuto"),
                    .init(kind: .bay, label: isLate ? "U" : "T", planned: isLate ? "T" : nil),
                    onFoot: isWalk
                ),
                card(
                    .home,
                    "Länggassstrasse 12",
                    46.9527,
                    7.4325,
                    isLate ? 11 : 8,
                    12,
                    ("B", "101", "PostAuto"),
                    .init(kind: .bay, label: "S"),
                    late: isLate ? 3 : 0,
                    changes: isWalk ? 1 : 0
                ),
                card(
                    .route,
                    "Zürich HB",
                    47.3779,
                    8.5403,
                    4,
                    60,
                    ("IC", "1", "SBB"),
                    .init(kind: .platform, label: "7")
                )
            ]
            // (a saved journey goes there: no second card)
            if scene.hasPrefix("now-saved") { return all.dropLast() }
            guard scene == "now-pinned", var top = all.last else { return all }
            top.target.isPinned = true
            return [top] + all.dropLast()
        }

        /// A ride of a scene's saved journey; the times are minutes from now.
        private struct SceneRide {
            let from: String, dep: Double, to: String, arr: Double, line: String
            init(_ from: String, _ dep: Double, _ to: String, _ arr: Double, _ line: String) {
                (
                    self.from,
                    self.dep,
                    self.to,
                    self.arr,
                    self.line
                ) = (from, dep, to, arr, line)
            }

            /// As its vehicle's trip would have it.
            func heard(
                _ now: Double,
                _ category: String,
                _ platform: String,
                planned: String? = nil,
                late: Int = 0
            ) -> SavedRide {
                let delay = Double(late), left: Double = now + (dep + delay) * 60,
                    there: Double = now + (arr + delay) * 60
                var r = SavedRide(label: line, from: from, to: to, dep: left, arr: there)
                r.late = late
                r.category = category
                if !platform.isEmpty { r.quay = NowOption.Quay(kind: .platform, label: platform, planned: planned) }
                return r
            }
        }

        private static func sceneEnd(_ name: String) -> JourneyEnd {
            let lon: [String: Double] = [
                "Bern": 7.4391,
                "Olten": 7.9077,
                "Zürich HB": 8.5403,
                "Spiez": 7.6803,
                "Interlaken Ost": 7.8690,
                "Luzern": 8.3102,
                "Oberdiessbach": 7.6187
            ]
            return JourneyEnd(SearchScenes.place(name, "", .station, 46.95, lon[name] ?? 7.4).searchResult.appPlace)
        }

        /// Written down as the app does it when a journey is saved. `walk`: minutes to the first stop.
        private static func sceneJourney(
            _ id: String,
            _ rides: [SceneRide],
            _ now: Double,
            walk: Double = 0,
            via: String? = nil
        ) -> SavedCard {
            func time(_ m: Double) -> Double {
                now + m * 60
            }
            func at(_ m: Double) -> String {
                SwissTime.clock(UInt32(time(m)))
            }
            let first = rides[0], last = rides[rides.count - 1], start: Double = first.dep - walk
            let lines: String = rides.map(\.line).joined(separator: " → ")
            var text: [String] = ["\(at(start)) – \(at(last.arr)) · \(lines)"]
            for r in rides { text.append("\(at(r.dep)) \(r.from) → \(at(r.arr)) \(r.to) · \(r.line)") }
            let dep = Int(time(start)), arr = Int(time(last.arr))
            var j = SharedJourney(
                from: sceneEnd(first.from),
                to: sceneEnd(last.to),
                arriveBy: false,
                at: dep,
                rides: rides.map { "st:\($0.from)|\(Int($0.dep))|st:\($0.to)|\($0.line)".filter { $0 != " " } }
                    .joined(separator: " "),
                description: text.joined(separator: "\n")
            )
            if let via { j.via = JourneyVia(place: sceneEnd(via), stayS: 0) }
            let saved = SavedJourney(id: id, j: j, dep: dep, arr: arr, t: 1)
            var says = SavedSays(saved, timeline: nil, now: now)
            says.written = nil
            says.rides = rides.map { $0.heard(now, "", "") }
            says.isWalk = walk > 0
            return SavedCard(saved: saved, says: says)
        }

        /// (the app runs at 13:52: the times are those a journey was saved with)
        private static func savedJourneys(_ scene: String, _ store: SavedCardStore) {
            let now = AppClock.now.timeIntervalSince1970, day: Double = 24 * 60
            let ic = SceneRide("Bern", 12, "Olten", 39, "IC 8"), on = SceneRide("Olten", 47, "Zürich HB", 77, "IR 17")
            let soon = sceneJourney("1", [ic, on], now, via: "Olten")
            let later = sceneJourney(
                "2",
                [SceneRide("Bern", day + 68, "Interlaken Ost", day + 122, "IC 61")],
                now,
                walk: 9
            )
            var list: [SavedCard] = []
            switch scene {
            case "now-saved", "now-saved-pinned":
                list = [soon, later]
                list[0].says.rides = [ic.heard(now, "IC", "7", late: 3), on.heard(now, "IR", "8")]
                list[0].says.leave += 180
                list[1].isPinned = scene == "now-saved-pinned"
            case "now-saved-days":
                list = [later]
                for d in 2 ... 6 {
                    let from = day * Double(d)
                    let ride = d % 2 == 0 ? SceneRide("Bern", from + 8, "Luzern", from + 70, "IR 15") : SceneRide(
                        "Bern",
                        from + 8,
                        "Spiez",
                        from + 38,
                        "IC 6"
                    )
                    list.append(sceneJourney("\(d + 1)", [ride], now))
                }
            case "now-saved-off":
                let left = SceneRide("Oberdiessbach", -22, "Bern", 9, "S 4"), gone = SceneRide(
                    "Bern",
                    95,
                    "Luzern",
                    160,
                    "IR 15"
                )
                list = [sceneJourney("3", [left], now), soon, sceneJourney("4", [gone], now, walk: 8)]
                list[0].says.rides = [left.heard(now, "S", "1", late: 2)]
                list[1].says.rides = [ic.heard(now, "IC", "9", planned: "7", late: 14), on.heard(now, "IR", "8")]
                list[1].says.leave += 840
                list[1].says.off = .missed(list[1].says.rides[1])
                list[2].says.rides = [gone.heard(now, "IR", "3")]
                list[2].says.off = .ride(.cancelled, list[2].says.rides[0])
            case "now-saved-long":
                list = [
                    sceneJourney("5", [SceneRide("Bern", 12, "Herzogenbuchsee", 39, "IR 17")], now),
                    sceneJourney("6", [SceneRide("Rapperswil", 24, "Interlaken Ost", 122, "IC 61")], now),
                    sceneJourney("7", [SceneRide("Niederweningen", 31, "Oberdiessbach", 160, "S 4")], now)
                ]
            default: break
            }
            store.standIn = list
        }
    #endif
}
