import CoreLocation
import Foundation
import Testing
import UIKit
@testable import Santiago

/// The map as it is made behind the app's first page, in steps, and what is made for it before (`MapHost`, `MapWarmUp`).
@Suite(.serialized) struct MapStepsTests {
    private let model: MapModel
    private let screen = UIView(frame: CGRect(x: 0, y: 0, width: 393, height: 852))

    init() {
        model = MapModel(defaults: UserDefaults(suiteName: "santiago.map.steps.\(UUID().uuidString)")!)
        model.isMadeInSteps = true
        model.in3D = true
    }

    private func made(_ away: Bool) -> (host: MapHost, worlds: Count) {
        model.isAway = away
        let host = model.hostView(), worlds = Count()
        host.makes = { _ in worlds.n += 1; return MapHostTests.World("w\(worlds.n)") }
        host.isActive = { true }
        host.view.frame = screen.bounds
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        return (host, worlds)
    }
    private final class Count { var n = 0 }

    private func until(_ what: () -> Bool) async -> Bool {
        for _ in 0..<1000 { if what() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return what()
    }

    /// The first turn of the main thread has only the view in it. It draws nothing until its turn comes, and 3D is the last.
    @Test func behindAPageItIsMadeStepByStep() async {
        let (host, worlds) = made(true)
        #expect(host.isReady && host.view.map.isHidden && !model.isDrawnBehind && worlds.n == 0)
        #expect(await until { !host.view.map.isHidden } && model.isDrawnBehind)
        #expect(await until { worlds.n == 1 })
        #expect(!host.view.map.isHidden)
    }

    /// Opened in the middle of it, it is there in that turn, and 3D in the next.
    @Test func whoOpensItDoesNotWaitForTheSteps() async {
        let (host, worlds) = made(true)
        model.isAway = false
        #expect(!host.view.map.isHidden && host.view.curtain != nil)
        #expect(await until { worlds.n == 1 })
    }

    @Test func theFirstPlaceAskedForIsWhereItOpens() {
        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5403)
        model.setCamera(center: zurich, zoom: 16, duration: 0)
        let (host, _) = made(false)
        #expect(abs(host.frame.center.latitude - zurich.latitude) < 1e-4 && abs(host.frame.center.longitude - zurich.longitude) < 1e-4 && abs(host.frame.zoom - 16) < 0.05)
    }

    /// The app goes to the background in the middle of it, or right after the map was opened: nothing is made there, and the rest once it is back.
    @Test(arguments: [true, false]) func theRestIsMadeOnceTheAppIsBack(isBehindAPage: Bool) async {
        let (host, worlds) = made(true)
        if !isBehindAPage { model.isAway = false }
        host.wentBehind()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(worlds.n == 0)
        // (iOS says so twice)
        host.cameBack()
        host.cameBack()
        #expect(await until { worlds.n == 1 } && !host.view.map.isHidden)
        try? await Task.sleep(for: .milliseconds(600))
        #expect(worlds.n == 1)
    }

    // MARK: The programs it needs

    /// All of the ground's own areas, lines and names are in it, what they look like goes by the same properties, and nothing would be fetched.
    @Test(arguments: [MapStyle.light, .dark, .satellite]) func whatIsPreparedIsTheGroundWithNothingToFetch(style: MapStyle) throws {
        func read(_ d: Data) throws -> [String: Any] { try #require(JSONSerialization.jsonObject(with: d) as? [String: Any]) }
        let ground = try #require(style.url), json = try Data(contentsOf: ground), land = try #require(MapStyle.toPrepare(json))
        #expect(!String(decoding: land, as: UTF8.self).contains(":\\/\\/") && !String(decoding: land, as: UTF8.self).contains("://"))
        let made = try read(land), all = try #require(try read(json)["layers"] as? [[String: Any]]), layers = try #require(made["layers"] as? [[String: Any]])
        #expect(made["sprite"] == nil && made["glyphs"] == nil && (made["sources"] as? [String: Any])?.keys.sorted() == ["land"])
        for l in all where l["type"] as? String == "line" {
            let same = try #require(layers.first { $0["id"] as? String == l["id"] as? String })
            #expect(same["source"] as? String == "land" && same["filter"] == nil && same["minzoom"] == nil)
            #expect((same["paint"] as? NSDictionary) == (l["paint"] as? NSDictionary))
        }
    }

    /// MapLibre comes to an end with it, without a network. (It is not cancelled, and the map behind Now waits for it.)
    @Test func thePreparedPictureIsDrawn() async throws {
        let ground = try #require(MapStyle.light.url), file = await MapWarmUp.written(ground), land = try #require(file)
        let isDrawn = await MapWarmUp.draws(land, zoom: 15, pitch: 50)
        #expect(isDrawn)
    }
}
