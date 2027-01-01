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

    private func made(_ away: Bool) -> MapHost {
        model.isAway = away
        let host = model.hostView()
        host.isActive = { true }
        host.view.frame = screen.bounds
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        return host
    }

    private func until(_ what: () -> Bool) async -> Bool {
        for _ in 0 ..< 1000 { if what() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return what()
    }

    /// The first turn of the main thread has only the view in it. It draws nothing until its turn comes.
    @Test func behindAPageItIsMadeStepByStep() async {
        let host = made(true)
        #expect(host.isReady && host.view.engine.isHidden && !model.isDrawnBehind)
        #expect(await until { !host.view.engine.isHidden } && model.isDrawnBehind)
    }

    /// Opened in the middle of it, it is there in that turn.
    @Test func whoOpensItDoesNotWaitForTheSteps() {
        let host = made(true)
        model.isAway = false
        #expect(!host.view.engine.isHidden && host.view.curtain != nil)
    }

    @Test func theFirstPlaceAskedForIsWhereItOpens() {
        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5403)
        model.setCamera(center: zurich, zoom: 16, duration: 0)
        let host = made(false)
        #expect(abs(host.frame.center.latitude - zurich.latitude) < 1e-4 &&
            abs(host.frame.center.longitude - zurich.longitude) < 1e-4 && abs(host.frame.zoom - 16) < 0.05)
    }

    /// The app goes to the background in the middle of it: nothing is made there, and the rest once it is back.
    @Test func theRestIsMadeOnceTheAppIsBack() async {
        let host = made(true)
        host.wentBehind()
        #expect(!host.isUnderWay && host.view.engine.isHidden)
        // (iOS says so twice)
        host.cameBack()
        host.cameBack()
        #expect(await until { !host.view.engine.isHidden })
        #expect(!host.isUnderWay)
    }
}
