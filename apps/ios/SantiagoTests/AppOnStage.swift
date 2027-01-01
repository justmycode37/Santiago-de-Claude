import SwiftUI
import XCTest
@testable import Santiago

/// The whole app in a window of its own, in the tests' process: read and pressed by the names VoiceOver has for things. What it keeps is its own, the
/// engine is off, and the places of the search come from here.
final class AppOnStage {
    let app: AppModel, search: SearchStore, live: LiveServices, window: UIWindow
    private let defaults: UserDefaults

    /// - Parameter kept: what an earlier start has left; nil: as on the first day
    init(after earlier: AppOnStage? = nil) throws {
        let name = "on-stage"
        defaults = try earlier?.defaults ?? XCTUnwrap(UserDefaults(suiteName: name))
        if earlier == nil { defaults.removePersistentDomain(forName: name) }
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: KanteClient(baseURL: nil))
        app.settings.settings.liveVehicles = false
        search = SearchStore(
            history: SearchHistory(defaults: defaults),
            saved: SavedPlaces(defaults: defaults),
            places: PlaceSearch(engine: FewPlaces(), memory: AnswerMemory())
        )
        live = LiveServices(app: app, defaults: defaults)
        window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }.first))
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        VoiceOverTree.read(true)
        show(OnTop())
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
    }

    /// One view in place of the app, with all the app's stores.
    func show(_ view: some View) {
        window.rootViewController = UIHostingController(rootView: view.environment(app).environment(app.settings)
            .environment(app.location).environment(app.journeys).outdoorStores(app).environment(search)
            .environment(NowHome(app: app, search: search, defaults: defaults)).addonStores(app).liveStores(live)
            .modifier(AppLanguageRoot(settings: app.settings)).environment(\.scenePhase, .active))
    }

    func leave() {
        window.isHidden = true
        window.rootViewController = nil
        VoiceOverTree.read(false)
    }

    var names: [String] { VoiceOverTree.labels(in: window) }

    /// What is called so, or begins so, is there.
    @discardableResult
    func sees(_ name: String, file: StaticString = #filePath, line: UInt = #line) async -> Bool {
        let isThere = await comes { self.names.contains { $0.hasPrefix(name) } }
        XCTAssertTrue(isThere, "no “\(name)” among \(names)", file: file, line: line)
        return isThere
    }

    /// As a double tap with VoiceOver.
    func press(_ name: String, file: StaticString = #filePath, line: UInt = #line) async {
        guard await sees(name, file: file, line: line) else { return }
        XCTAssertTrue(VoiceOverTree.press(name, in: window), "“\(name)” cannot be pressed", file: file, line: line)
    }

    /// One of the actions VoiceOver offers for it.
    func choose(_ action: String, of name: String, file: StaticString = #filePath, line: UInt = #line) async {
        guard await sees(name, file: file, line: line) else { return }
        let isDone = await comes { VoiceOverTree.choose(action, of: name, in: self.window) }
        XCTAssertTrue(isDone, "“\(name)” has no “\(action)”", file: file, line: line)
    }

    func value(of name: String) -> String? {
        VoiceOverTree.values(in: window).first { $0[0].hasPrefix(name) }?[1]
    }

    func says(_ value: String, _ name: String, file: StaticString = #filePath, line: UInt = #line) async {
        _ = await comes { self.value(of: name) == value }
        XCTAssertEqual(self.value(of: name), value, name, file: file, line: line)
    }

    /// Into the field of that name: while a page comes, the field of the one before is still there.
    func type(_ text: String, into name: String, file: StaticString = #filePath, line: UInt = #line) async {
        func fields(_ v: UIView) -> [UITextField] {
            (v as? UITextField).map { [$0] } ?? v.subviews.flatMap(fields)
        }
        func names(_ f: UITextField) -> [String] {
            [f.accessibilityLabel, f.placeholder].compactMap(\.self)
        }
        var found: UITextField?
        _ = await comes {
            found = fields(self.window).first { !$0.isHidden && names($0).contains { $0.hasPrefix(name) } }
            return found != nil
        }
        guard let found else {
            return XCTFail("no field “\(name)” among \(fields(window).map(names))", file: file, line: line)
        }
        found.becomeFirstResponder()
        found.text = ""
        found.insertText(text)
        found.sendActions(for: .editingChanged)
    }

    func comes(within s: Double = 10, _ what: () -> Bool) async -> Bool {
        for _ in 0 ..< Int(s * 20) {
            if what() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return what()
    }

    /// The app, and in its place whatever would come up over it as a sheet or a cover: in a window of the tests a sheet does not get the app's stores on a Mac.
    private struct OnTop: View {
        @Environment(AppModel.self) private var app
        @Environment(SearchStore.self) private var search

        var body: some View {
            @Bindable var search = search
            if app.showOnboarding || app.wantsOnboarding {
                TourScreen().onDisappear { app.tourHasGone() }
            } else if case .end(let end)? = app.tripSheet {
                PlacePicker(end: end) { if search.set(end, to: $0) { app.planTripAgain() } }
            } else if app.tripSheet == .time {
                JourneyTimeSheet(query: app.journeys.query) { app.journeys.query = $0 }
            } else if app.showSettings {
                SettingsScreen()
            } else if app.showMapLayers {
                MapLayersSheet { 600 }
            } else if let page = search.page {
                SearchPageScreen(page: page)
            } else if app.showAR {
                ARScreen()
            } else if app.sheetIsUp(search) {
                // (as high as iOS would have it)
                MapSheet(screen: 874)
                    .frame(height: app.detent == .peek ? SmallCardPlace.height(.large) : app.detent == .half ?
                        874 * PresentationDetent.halfShare : 874)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .onAppear { app.screenHeight = 874 }
            } else {
                RootView()
            }
        }
    }

    /// One station, whatever is asked.
    private nonisolated struct FewPlaces: SearchEngine {
        var isAvailable: Bool { true }
        func search(_ r: Kante_V1_SearchRequest, quiet: Bool) async throws -> Kante_V1_SearchResponse {
            .with {
                $0.results = [.with {
                    ($0.id, $0.name, $0.kind, $0.modes, $0.distM) = (
                        "st:Parentch:1:sloid:3000",
                        "Zürich HB",
                        .station,
                        [.rail],
                        95_900
                    )
                    $0.pos = Kante_V1_Coord(LatLon(lat: 47.3779, lon: 8.5403).coordinate)
                }]
            }
        }
        func reverse(_ r: Kante_V1_ReverseRequest) async throws -> Kante_V1_Place {
            throw KanteError(reason: .off)
        }
    }
}
