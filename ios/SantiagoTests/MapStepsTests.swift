import CoreLocation
import Foundation
import Testing
import UIKit
@testable import Santiago

/// The map as it is made behind the app's first page, in steps (`MapHost`).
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
}
