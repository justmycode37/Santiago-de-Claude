#if DEBUG
    import SwiftUI
    import UIKit
    import WidgetKit

    /// The widgets, the share sheet and the ways into the app for `scripts/dev.sh shot` (App/DebugScene.swift): the widgets' own views, drawn
    /// in the app at the sizes of an iPhone 17 Pro, so that no Home Screen has to be arranged for a picture.
    enum OutsideScenes {
        private static var window: UIWindow?

        static let all: [String: DebugScene.Run] = [
            "outside-widgets": { _, how in show { WidgetWall(mode: how == "tinted" ? .accented : .fullColor) } },
            // the engine's departures of a stop, as the widget asks them: outside-live:8507000
            "outside-live": { _, uic in
                let stop = OutsideStop(uic: uic.isEmpty ? "8507000" : uic, name: "Bern"), now = Date.now
                let board = KeptBoard(tried: now).after(
                    await OutsideBoard.load(stop, engine: OwnServer.address),
                    now: now
                )
                show { WidgetWall(mode: .fullColor, board: BoardShown(stop: stop, board: board, words: .own, now: now))
                }
            },
            // the followed journey in all its states, five at a time: outside-trip:0 … 3; as a real Live Activity: outside-activity:ride
            "outside-trip": { _, page in show { TripWall(page: Int(page) ?? 0) } },
            "outside-activity": { _, name in await TripSample.start(name.isEmpty ? "ride" : name) },
            "outside-lock": { _, _ in show { LockWall() } },
            "outside-empty": { _, _ in show { EmptyWall() } },
            // what the real widgets on the simulator's own Home Screen need (SantiagoUITests/WidgetLookTests): places, a journey that leaves in so many minutes, a stop; outside-fill:none takes it away
            "outside-fill": { app, minutes in await fill(app, minutes) },
            "outside-siri": { _, _ in show { BoardSnippet(shown: .sample(now: .now, words: .own)).background(
                Palette.card,
                in: .rect(cornerRadius: 28)
            ).padding(16).frame(maxHeight: .infinity).background(Palette.page) } },
            // outside-share:Kunsthaus Zürich, Heimplatz 1, 8001 Zürich   (";" is a new line); outside-shared: after the button
            "outside-share": { _, text in show { ShareScreen(model: model(text)) } },
            "outside-shared": { _, text in
                let m = model(text)
                m.plan()
                show { ShareScreen(model: m) }
            },
            // every address of docs/outside.md: "outside-open:santiago://open#go=home"
            "outside-open": { _, address in
                if let link = URL(string: address).flatMap(AppLink.init) { AppRouter.shared.open(link) }
            },
            // … while Settings or the tour is open, or the question about the position
            "outside-over-settings": { app, address in
                app.openSettings(); try? await Task.sleep(for: .seconds(2)); await all["outside-open"]!(
                    app,
                    address
                )
            },
            "outside-over-tour": { app, address in
                app.wantsOnboarding = true; try? await Task.sleep(for: .seconds(3)); await all["outside-open"]!(
                    app,
                    address
                )
            },
            "outside-over-question": { app, address in app.askingLocation = true; await all["outside-open"]!(
                app,
                address
            ) },
            // a long press on the icon, as iOS tells the scene of it: outside-icon:0 the first shortcut
            "outside-icon": { app, n in
                try? await Task.sleep(for: .seconds(1))
                guard let items = UIApplication.shared.shortcutItems, let i = Int(n.isEmpty ? "0" : n),
                      items.indices.contains(i),
                      let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                      let delegate = scene.delegate as? any UIWindowSceneDelegate else { return }
                print("icon:", items.map(\.localizedTitle), type(of: delegate))
                press(items[i], scene, delegate)
            },
        ]

        private static func fill(_ app: AppModel, _ minutes: String) async {
            let store = OutsideStore.shared, saved = app.journeys.saved
            for old in saved.list() { saved.remove(old.id) }
            if minutes == "none" { SearchScenes.empty(); store.forgetStops() } else {
                SearchScenes.fill()
                let j = OutsideJourney.sample(now: Date.now.timeIntervalSince1970, ahead: (Double(minutes) ?? 24) * 60)
                func end(_ name: String, _ lat: Double, _ lon: Double) -> JourneyEnd {
                    JourneyEnd(
                        title: name,
                        latitude: lat,
                        longitude: lon
                    )
                }
                func hm(_ t: Double) -> String {
                    SwissTime.clock(UInt32(t))
                }
                let lines = ["\(hm(j.leave)) – \(hm(j.arrive)) · " + j.rides.map(\.label).joined(separator: " → ")] + j
                    .rides.map { "\(hm($0.dep)) \($0.from) → \(hm($0.arr)) \($0.to) · \($0.label)" }
                _ = saved.toggle(SavedJourneyDraft(
                    journey: SharedJourney(
                        from: end("Münchenbuchsee", 47.0226, 7.4497),
                        to: end("Uster", 47.3505, 8.7185),
                        arriveBy: false,
                        at: Int(j.leave),
                        rides: "st:made|0|st:up|1",
                        description: lines.joined(separator: "\n")
                    ),
                    dep: Int(j.leave),
                    arr: Int(j.arrive)
                ))
                // (the app tells the places and the journey itself)
                try? await Task.sleep(for: .seconds(5))
                if let id = saved.list().first?.id {
                    var sample = j
                    sample.id = id
                    for i in sample.rides.indices { sample.rides[i].ask = nil }
                    _ = store.tell([sample])
                    store.keep(OutsideHeard(rides: sample.rides, at: Date.now.timeIntervalSince1970 + 1,
                                            tried: Date.now.timeIntervalSince1970), of: id)
                }
                let now = Date.now, ways = PlaceShown.sample(.own, now: now).compactMap(\.way)
                store.tell(ways: [
                    OutsidePlace.home: .init(ways: [ways[0]], asked: now.timeIntervalSince1970),
                    OutsidePlace.work: .init(ways: [ways[1]], asked: now.timeIntervalSince1970)
                ])
                store.remember(OutsideStop(uic: "8503125", name: "Uster"))
                WidgetCenter.shared.reloadAllTimelines()
            }
            show {
                Text(verbatim: "filled \(store.journeys.count) \(store.state.places.count) \(store.isShared)").padding(
                    .top,
                    200
                ).frame(maxHeight: .infinity, alignment: .top)
            }
        }

        private static func press(
            _ item: UIApplicationShortcutItem,
            _ scene: UIWindowScene,
            _ delegate: any UIWindowSceneDelegate
        ) {
            delegate.windowScene?(scene, performActionFor: item) { _ in }
        }

        private static func model(_ text: String) -> ShareModel {
            let m = ShareModel(store: OutsideStore(defaults: UserDefaults(suiteName: "santiago.scene")!)) {}
            m
                .found(.init(text: (text
                        .isEmpty ?
                        "Kunsthaus Zürich;Heimplatz 1;8001 Zürich;https://maps.apple.com/place?coordinate=47.370216,8.548619&name=Kunsthaus%20Z%C3%BCrich" :
                        text).replacingOccurrences(
                    of: ";",
                    with: "\n"
                )))
            return m
        }

        private static func show(@ViewBuilder _ view: () -> some View) {
            guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
            let w = UIWindow(windowScene: scene)
            w.rootViewController = UIHostingController(rootView: view().tint(Palette.accent))
            w.windowLevel = .alert
            w.makeKeyAndVisible()
            window = w
        }
    }

    private struct Tile<Content: View>: View {
        var width = 170.0, height = 170.0, isClear = false
        @ViewBuilder let content: Content
        var body: some View {
            content.padding(16).frame(width: width, height: height)
                .background {
                    if isClear { RoundedRectangle(cornerRadius: 27, style: .continuous).fill(.ultraThinMaterial) }
                    else { RoundedRectangle(
                        cornerRadius: 27,
                        style: .continuous
                    ).fill(Palette.card) }
                }
        }
    }

    private extension TripShown {
        /// `ahead` seconds before the walk to it begins; under 0 it is under way.
        static func sample(_ ahead: Double, _ now: Date) -> TripShown {
            TripShown(
                [.sample(now: now.timeIntervalSince1970, ahead: ahead)],
                words: .own,
                now: now.timeIntervalSince1970
            )
        }
    }

    private struct WidgetWall: View {
        let mode: WidgetRenderingMode
        var board = BoardShown.sample(now: .now, words: .own)

        var body: some View {
            let words = OutsideWords.own, isClear = mode != .fullColor, now = Date.now, places = PlaceShown.sample(
                words,
                now: now
            )
            ScrollView {
                VStack(spacing: 18) {
                    HStack(spacing: 18) {
                        Tile(isClear: isClear) { BoardSmall(shown: board) }
                        Tile(isClear: isClear) { NextTripSmall(shown: .sample(1440, now)) }
                    }
                    Tile(width: 358, isClear: isClear) { NextTripWide(shown: .sample(1440, now)) }
                    Tile(width: 358, isClear: isClear) { PlacesWide(places: places, words: words) }
                    Tile(width: 358, isClear: isClear) { BoardWide(shown: board, most: BoardShown.mostRows) }
                    HStack(spacing: 18) {
                        Tile(isClear: isClear) { PlaceSmall(place: places[0], words: words) }
                        Tile(isClear: isClear) { NextTripSmall(shown: .sample(-2700, now)) }
                    }
                    Tile(width: 358, isClear: isClear) { NextTripWide(shown: .sample(-1620, now)) }
                    Tile(width: 358, height: 376, isClear: isClear) {
                        BoardWide(shown: board, most: BoardShown.mostRows)
                    }
                }
                .padding(.vertical, 60)
                .frame(maxWidth: .infinity)
            }
            .widgetInk(at: now)
            .grayscale(isClear ? 1 : 0)
            .environment(\.widgetRenderingMode, mode)
            .background {
                if isClear {
                    LinearGradient(colors: [.indigo, .teal], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
                } else { Color(
                    light: 0xD8D8D8,
                    dark: 0x000000
                ).ignoresSafeArea() }
            }
        }
    }

    private struct LockWall: View {
        var body: some View {
            let now = Date.now, board = BoardShown.sample(now: now, words: .own), trip = TripShown.sample(1440, now),
                place = PlaceShown.sample(
                    .own,
                    now: now
                )[0]
            VStack(spacing: 24) {
                BoardLine(shown: board).font(.headline)
                row { BoardRectangle(shown: board) } _: { BoardCircle(shown: board) }
                rare(now)
                NextTripLine(shown: trip).font(.headline)
                row { NextTripRectangle(shown: trip) } _: { NextTripCircle(shown: trip) }
                PlaceLine(place: place, words: .own).font(.headline)
                row { PlaceRectangle(place: place, words: .own) } _: { PlaceCircle(place: place, words: .own) }
            }
            .widgetInk(at: now)
            .foregroundStyle(.white)
            .grayscale(1)
            .environment(\.widgetRenderingMode, .vibrant)
            .environment(\.colorScheme, .dark)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LinearGradient(colors: [.indigo, .black], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea())
        }
        /// Old departures, a trip of tomorrow, and one on board with a change to come.
        @ViewBuilder private func rare(_ now: Date) -> some View {
            let old = BoardShown.sample(now: now, words: .own, isOffline: true),
                later = TripShown.sample(86_400, now), aboard = TripShown.sample(-2700, now)
            BoardLine(shown: old).font(.headline)
            row { BoardRectangle(shown: old) } _: { BoardCircle(shown: old) }
            NextTripLine(shown: later).font(.headline)
            HStack(spacing: 24) {
                circle { NextTripCircle(shown: later) }
                circle { NextTripCircle(shown: aboard) }
            }
        }
        private func circle(@ViewBuilder _ round: () -> some View) -> some View {
            round().frame(width: 76, height: 76).background(.white.opacity(0.15), in: Circle())
        }
        private func row(@ViewBuilder _ wide: () -> some View, @ViewBuilder _ round: () -> some View) -> some View {
            HStack(spacing: 24) {
                wide().frame(width: 172, height: 76)
                circle(round)
            }
        }
    }

    /// Without a stop, without an answer, with an old one, with nothing saved, and what is off.
    private struct EmptyWall: View {
        var body: some View {
            let words = OutsideWords.own, now = Date.now, t = now.timeIntervalSince1970, stop = OutsideStop(
                uic: "8507000",
                name: "Bern"
            ), failed = KeptBoard(tried: now, fails: 1, isOffline: true)
            let off = { () -> OutsideJourney in
                var j = OutsideJourney.sample(now: t); j.rides[1].trouble = .cancelled; return j
            }()
            ScrollView {
                VStack(spacing: 18) {
                    HStack(spacing: 18) {
                        Tile { BoardSmall(shown: BoardShown(stop: nil, board: nil, words: words, now: now)) }
                        Tile { BoardSmall(shown: BoardShown(stop: stop, board: failed, words: words, now: now)) }
                    }
                    HStack(spacing: 18) {
                        Tile { NextTripSmall(shown: TripShown([], words: words, now: t)) }
                        Tile { NextTripSmall(shown: TripShown([off], words: words, now: t)) }
                    }
                    Tile(width: 358) { BoardWide(
                        shown: .sample(now: now, words: words, isOffline: true),
                        most: BoardShown.mostRows
                    ) }
                    Tile(width: 358) { NextTripWide(shown: TripShown([], words: words, now: t)) }
                    Tile(width: 358) { NextTripWide(shown: TripShown([off], words: words, now: t)) }
                    Tile(width: 358) { PlacesWide(places: PlaceShown.list(.none, chosen: [], limit: 4), words: words) }
                }
                .padding(.vertical, 60)
                .frame(maxWidth: .infinity)
            }
            .widgetInk(at: now)
            .background(Color(light: 0xD8D8D8, dark: 0x000000).ignoresSafeArea())
        }
    }
#endif
