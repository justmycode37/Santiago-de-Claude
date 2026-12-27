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
            let board = KeptBoard(tried: now).after(await OutsideBoard.load(stop, engine: OutsideState.engine), now: now)
            show { WidgetWall(mode: .fullColor, board: BoardShown(stop: stop, board: board, words: .own, now: now)) }
        },
        // the followed journey in all its states, five at a time: outside-trip:0 … 3; as a real Live Activity: outside-activity:ride
        "outside-trip": { _, page in show { TripWall(page: Int(page) ?? 0) } },
        "outside-activity": { _, name in await TripSample.start(name.isEmpty ? "ride" : name) },
        "outside-lock": { _, _ in show { LockWall() } },
        "outside-empty": { _, _ in show { EmptyWall() } },
        "outside-siri": { _, _ in show { BoardSnippet(shown: .sample(now: .now, words: .own)).background(Palette.card, in: .rect(cornerRadius: 28)).padding(16).frame(maxHeight: .infinity).background(Palette.page) } },
        // outside-share:Kunsthaus Zürich, Heimplatz 1, 8001 Zürich   (";" is a new line); outside-shared: after the button
        "outside-share": { _, text in show { ShareScreen(model: model(text)) } },
        "outside-shared": { _, text in
            let m = model(text)
            m.plan()
            show { ShareScreen(model: m) }
        },
        // every address of docs/outside.md: "outside-open:santiago://open#go=home"
        "outside-open": { _, address in if let link = URL(string: address).flatMap(AppLink.init) { AppRouter.shared.open(link) } },
        // … while Settings or the tour is open, or the question about the position
        "outside-over-settings": { app, address in app.openSettings(); try? await Task.sleep(for: .seconds(2)); await all["outside-open"]!(app, address) },
        "outside-over-tour": { app, address in app.wantsOnboarding = true; try? await Task.sleep(for: .seconds(3)); await all["outside-open"]!(app, address) },
        "outside-over-question": { app, address in app.askingLocation = true; await all["outside-open"]!(app, address) },
        // a long press on the icon, as iOS tells the scene of it: outside-icon:0 the first shortcut
        "outside-icon": { app, n in
            try? await Task.sleep(for: .seconds(1))
            guard let items = UIApplication.shared.shortcutItems, let i = Int(n.isEmpty ? "0" : n), items.indices.contains(i),
                  let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene, let delegate = scene.delegate as? any UIWindowSceneDelegate else { return }
            print("icon:", items.map(\.localizedTitle), type(of: delegate))
            press(items[i], scene, delegate)
        },
    ]

    private static func press(_ item: UIApplicationShortcutItem, _ scene: UIWindowScene, _ delegate: any UIWindowSceneDelegate) {
        delegate.windowScene?(scene, performActionFor: item) { _ in }
    }

    private static func model(_ text: String) -> ShareModel {
        let m = ShareModel(store: OutsideStore(defaults: UserDefaults(suiteName: "santiago.scene")!)) {}
        m.found(.init(text: (text.isEmpty ? "Kunsthaus Zürich;Heimplatz 1;8001 Zürich;https://maps.apple.com/place?coordinate=47.370216,8.548619&name=Kunsthaus%20Z%C3%BCrich" : text).replacingOccurrences(of: ";", with: "\n")))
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
            .background { if isClear { RoundedRectangle(cornerRadius: 27, style: .continuous).fill(.ultraThinMaterial) } else { RoundedRectangle(cornerRadius: 27, style: .continuous).fill(Palette.sheet) } }
    }
}

private struct WidgetWall: View {
    let mode: WidgetRenderingMode
    var board = BoardShown.sample(now: .now, words: .own)

    var body: some View {
        let words = OutsideWords.own, isClear = mode != .fullColor
        let places = [("Home", "Kramgasse 49, Bern", AppSymbol.house, OutsidePlace.Role.home), ("Work", "Technoparkstrasse 1, Zürich", "briefcase", .work), ("Climbing", "", "dumbbell.fill", .star), ("Zytglogge", "", "star.fill", .star)]
            .enumerated().map { PlaceShown(OutsidePlace(id: "\($0.offset)", role: $0.element.3, title: AppText.string($0.element.0), detail: $0.element.1, symbol: $0.element.2)) }
        ScrollView {
            VStack(spacing: 18) {
                HStack(spacing: 18) {
                    Tile(isClear: isClear) { BoardHomeView(shown: board, isSmall: true, most: 3) }
                    Tile(isClear: isClear) { PlaceSmall(place: places[0], words: words) }
                }
                Tile(width: 358, isClear: isClear) { BoardHomeView(shown: board, isSmall: false, most: 4) }
                Tile(width: 358, isClear: isClear) { PlacesMedium(places: places, words: words) }
                Tile(width: 358, height: 376, isClear: isClear) { BoardHomeView(shown: board, isSmall: false, most: 11) }
            }
            .padding(.vertical, 60)
            .frame(maxWidth: .infinity)
        }
        .grayscale(isClear ? 1 : 0)
        .environment(\.widgetRenderingMode, mode)
        .background { if isClear { LinearGradient(colors: [.indigo, .teal], startPoint: .top, endPoint: .bottom).ignoresSafeArea() } else { Color(light: 0xD8D8D8, dark: 0x000000).ignoresSafeArea() } }
    }
}

private struct LockWall: View {
    var body: some View {
        let board = BoardShown.sample(now: .now, words: .own)
        VStack(spacing: 24) {
            BoardLine(shown: board).font(.headline)
            HStack(spacing: 24) {
                BoardRectangle(shown: board).frame(width: 172, height: 76)
                BoardCircle(shown: board).frame(width: 76, height: 76).background(.white.opacity(0.15), in: Circle())
            }
        }
        .foregroundStyle(.white)
        .grayscale(1)
        .environment(\.widgetRenderingMode, .vibrant)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: [.indigo, .black], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }
}

/// Without a stop, without an answer, with an old one, and with nothing saved.
private struct EmptyWall: View {
    var body: some View {
        let words = OutsideWords.own, now = Date.now, stop = OutsideStop(uic: "8507000", name: "Bern"), failed = KeptBoard(tried: now, fails: 1, isOffline: true)
        VStack(spacing: 18) {
            HStack(spacing: 18) {
                Tile { BoardHomeView(shown: BoardShown(stop: nil, board: nil, words: words, now: now), isSmall: true, most: 3) }
                Tile { BoardHomeView(shown: BoardShown(stop: stop, board: failed, words: words, now: now), isSmall: true, most: 3) }
            }
            Tile(width: 358) { BoardHomeView(shown: .sample(now: now, words: words, isOffline: true), isSmall: false, most: 4) }
            Tile(width: 358) { PlacesMedium(places: PlaceShown.list(.none, chosen: [], limit: 4), words: words) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(light: 0xD8D8D8, dark: 0x000000).ignoresSafeArea())
    }
}
#endif
