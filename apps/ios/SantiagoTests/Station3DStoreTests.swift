import XCTest
@testable import Santiago

/// A station's view that is closed while it opens.
final class Station3DStoreTests: XCTestCase {
    private var dir: URL!
    private var defaults: UserDefaults!
    private let suite = "Station3DStoreTests"

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // (the made-up station as one of the catalogue's; its floors are all the 3D companion needs)
        let file = Data(Station3DFixture.script.replacingOccurrences(of: #""key":"_fixture""#, with: #""key":"bern""#)
            .utf8)
        for name in ["bern.js", "bern.solid.js"] { try file.write(to: dir.appendingPathComponent(name)) }
        defaults = UserDefaults(suiteName: suite)
    }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
        defaults.removePersistentDomain(forName: suite)
    }

    /// (with a bus: nothing is asked of the network for it)
    private func store() -> Station3DStore {
        let bus = StationTrain(
            id: "bus",
            mode: .bus,
            role: .board,
            board: .init(uic: "8507000", ref: "1"),
            alight: .init(uic: "8590001", ref: "")
        )
        return Station3DStore(
            Station3DRequest(stationID: "bern", board: bus),
            settings: SettingsStore(defaults: defaults),
            loader: Station3DLoader(directory: dir)
        )
    }
    /// Opens it on a screen, as its page does: the engine makes a station once there is a layer to draw it on.
    private func open(_ s: Station3DStore) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        defer { window.isHidden = true }
        let opening = Task { await s.open(isDark: false, textScale: 1) }
        while s.scene == nil, s.phase == .loading { await Task.yield() }
        if let view = s.scene?.view { view.frame = window.bounds; window.addSubview(view) }
        await opening.value
    }

    func testItOpens() async throws {
        let s = store()
        try await open(s)
        XCTAssertEqual(s.phase, .ready)
        XCTAssertEqual(s.rides.count, 1)
        XCTAssertNil(s.route)
        s.close()
    }

    /// Closed once the scene is there and the station is still being made: no train is started, and no sensor.
    func testClosedWhileItOpensNothingGoesOn() async {
        let s = store(), location = LocationService(), before = IndoorNavigator.shared.session
        let opening = Task {
            await s.open(isDark: false, textScale: 1)
            await s.trackUser(location)
        }
        while s.scene == nil { await Task.yield() }
        XCTAssertEqual(s.phase, .loading)
        opening.cancel()
        s.close()
        await opening.value
        XCTAssertEqual(s.phase, .loading)
        XCTAssertTrue(s.rides.isEmpty)
        XCTAssertTrue(IndoorNavigator.shared.session === before)
    }
}
