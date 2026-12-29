// LOGIC_TEST
import Foundation
import XCTest
@testable import Santiago

nonisolated final class TransitModelsTests: XCTestCase {
    func testGeoPointValidationE7AndHaversineDistance() {
        XCTAssertTrue(GeoPoint.bern.isValid)
        XCTAssertFalse(GeoPoint(lat: 91, lon: 7).isValid)
        XCTAssertFalse(GeoPoint(lat: 46, lon: -181).isValid)
        XCTAssertFalse(GeoPoint(lat: .nan, lon: 7).isValid)

        let coord = GeoPoint.bern.kanteCoord
        let roundTripped = GeoPoint(coord: coord)
        XCTAssertNotNil(roundTripped)
        XCTAssertEqual(roundTripped!.lat, GeoPoint.bern.lat, accuracy: 1e-6)
        XCTAssertEqual(roundTripped!.lon, GeoPoint.bern.lon, accuracy: 1e-6)

        XCTAssertNil(GeoPoint(coord: Kante_V1_Coord()))

        // Bern to Zürich HB is roughly 95 km straight line.
        let distance = GeoPoint.bern.distanceMeters(to: .zurich)
        XCTAssertGreaterThan(distance, 90_000)
        XCTAssertLessThan(distance, 102_000)
        XCTAssertEqual(GeoPoint.bern.distanceMeters(to: .bern), 0, accuracy: 1e-6)
    }

    func testGeoBoundsEnclosingPadsPointsAndIgnoresInvalid() {
        XCTAssertNil(GeoBounds.enclosing([]))
        XCTAssertNil(GeoBounds.enclosing([GeoPoint(lat: 999, lon: 0)]))

        let bounds = GeoBounds.enclosing([.bern, .zurich, GeoPoint(lat: .infinity, lon: 0)])
        XCTAssertNotNil(bounds)
        XCTAssertLessThan(bounds!.southWest.lat, GeoPoint.bern.lat)
        XCTAssertGreaterThan(bounds!.northEast.lat, GeoPoint.zurich.lat)
        XCTAssertLessThan(bounds!.southWest.lon, GeoPoint.bern.lon)
        XCTAssertGreaterThan(bounds!.northEast.lon, GeoPoint.zurich.lon)

        let protoBox = bounds!.kanteBBox
        XCTAssertEqual(Double(protoBox.southWest.latE7) / 1e7, bounds!.southWest.lat, accuracy: 1e-5)
        XCTAssertEqual(Double(protoBox.northEast.lonE7) / 1e7, bounds!.northEast.lon, accuracy: 1e-5)
    }

    func testTransitModeProtoMappingAndFallbackColors() {
        for mode in TransitMode.allCases {
            let roundTrip = TransitMode(proto: mode.protoMode)
            XCTAssertEqual(roundTrip, mode)
            XCTAssertFalse(mode.symbolName.isEmpty)
            XCTAssertFalse(mode.i18nKey.isEmpty)
            XCTAssertGreaterThan(mode.fallbackColorRGB, 0)
        }
        XCTAssertEqual(TransitMode(proto: .unspecified), .other)
    }

    func testAppPlaceMappingPlaceRefAndStationID() {
        var proto = Kante_V1_Place()
        proto.id = "st:8507000"
        proto.kind = .station
        proto.name = "Bern"
        proto.detail = "BE"
        proto.pos = GeoPoint.bern.kanteCoord
        proto.modes = [.rail, .tram, .bus]
        proto.distM = 350

        let place = AppPlace(proto: proto)
        XCTAssertEqual(place.id, "st:8507000")
        XCTAssertTrue(place.isStation)
        XCTAssertEqual(place.stationID, "st:8507000")
        XCTAssertEqual(place.distanceMeters, 350)
        XCTAssertEqual(place.modes, [.rail, .tram, .bus])

        let ref = place.toPlaceRef(exact: true)
        XCTAssertEqual(ref.id, "st:8507000")
        XCTAssertEqual(ref.name, "Bern")
        XCTAssertTrue(ref.exact)

        let coordPlace = AppPlace.coordinate(.bern, name: "Pin")
        XCTAssertFalse(coordPlace.isStation)
        XCTAssertNil(coordPlace.stationID)
        XCTAssertFalse(coordPlace.toPlaceRef().hasID)
    }

    func testQuayPlatformChangeAndStopCallDelays() {
        var quayProto = Kante_V1_Quay()
        quayProto.id = "q1"
        quayProto.stationID = "st:8507000"
        quayProto.stationName = "Bern"
        quayProto.label = "8"
        quayProto.sectors = "A–B"
        quayProto.noun = .track

        let unchanged = QuayInfo(proto: quayProto, plannedLabel: "8")
        XCTAssertFalse(unchanged.isPlatformChanged)

        let changed = QuayInfo(proto: quayProto, plannedLabel: "7")
        XCTAssertTrue(changed.isPlatformChanged)

        var callProto = Kante_V1_StopCall()
        callProto.seq = 4
        callProto.quay = quayProto
        callProto.arr = 1_767_001_120
        callProto.aimedArr = 1_767_001_000
        callProto.dep = 1_767_001_240
        callProto.aimedDep = 1_767_001_060
        callProto.plannedLabel = "7"
        callProto.live = true

        let call = StopCallItem(proto: callProto)
        XCTAssertEqual(call.arrivalDelaySeconds, 120)
        XCTAssertEqual(call.departureDelaySeconds, 180)
        XCTAssertTrue(call.quay.isPlatformChanged)
    }

    func testPlanFilterToPlanOptionsEncodesAccessibilityAndModes() {
        var filter = PlanFilter()
        filter.walkSpeed = .slow
        filter.stepFree = true
        filter.allowedModes = [.rail, .tram]

        let opts = filter.toPlanOptions()
        XCTAssertEqual(opts.walkSpeed, WalkSpeedPreset.slow.metersPerSecond, accuracy: 0.01)
        XCTAssertTrue(opts.wheelchair)
        XCTAssertEqual(opts.stairs, .never)
        XCTAssertFalse(opts.escalators)
        XCTAssertEqual(Set(opts.modes), Set([.rail, .tram]))

        var defaultFilter = PlanFilter()
        defaultFilter.avoidStairs = true
        let defaultOpts = defaultFilter.toPlanOptions()
        XCTAssertEqual(defaultOpts.stairs, .avoid)
        XCTAssertTrue(defaultOpts.modes.isEmpty)
    }

    func testJourneySummaryHeldJourneyAndWalkMapping() {
        var walk = Kante_V1_Walk()
        walk.kind = .access
        walk.from.name = "Home"
        walk.from.pos = GeoPoint.bern.kanteCoord
        walk.to.name = "Bern"
        walk.to.pos = GeoPoint(lat: 46.9495, lon: 7.4395).kanteCoord
        walk.dep = 1_767_000_000
        walk.arr = 1_767_000_240
        walk.durationS = 240
        walk.distanceM = 310
        walk.stepFree = true
        walk.lifts = 1
        var step = Kante_V1_WalkStep()
        step.kind = .lift
        step.text = "Take lift to platform 7"
        step.distM = 20
        step.durS = 30
        walk.steps = [step]

        var leg = Kante_V1_Leg()
        leg.walk = walk

        var journey = Kante_V1_Journey()
        journey.id = "walk-1"
        journey.dep = 1_767_000_000
        journey.arr = 1_767_000_240
        journey.durationS = 240
        journey.walkS = 240
        journey.walkM = 310
        journey.legs = [leg]

        let summary = JourneySummary(proto: journey)
        XCTAssertEqual(summary.legs.count, 1)
        XCTAssertTrue(summary.rideLegs.isEmpty)
        XCTAssertEqual(summary.allPoints.count, 2)

        if case .walk(let walkSummary) = summary.legs[0] {
            XCTAssertEqual(walkSummary.steps.count, 1)
            XCTAssertEqual(walkSummary.steps[0].symbolName, "arrow.up.arrow.down.square")
            XCTAssertEqual(walkSummary.lifts, 1)
        } else {
            XCTFail("Expected walk leg")
        }

        let held = summary.toHeldJourney()
        XCTAssertEqual(held.legs.count, 1)
        if case .walk(let heldWalk)? = held.legs[0].kind {
            XCTAssertEqual(heldWalk.distanceM, 310)
            XCTAssertEqual(heldWalk.durationS, 240)
        } else {
            XCTFail("Expected held walk")
        }
    }

    func testRepositoryLineColorsAndI18nFilesLoadWhenPresent() throws {
        // Locate repository root relative to this test file (works in both Xcode and SwiftPM symlink layout).
        let thisFile = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        let repoRoot = thisFile
            .deletingLastPathComponent() // SantiagoTests
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // apps
            .deletingLastPathComponent() // repo root

        let colorsURL = repoRoot.appendingPathComponent("engine/rust/crates/server/src/line-colors.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: colorsURL.path), "Missing \(colorsURL.path)")
        let colorsData = try Data(contentsOf: colorsURL)
        let colors = LineColors(jsonData: colorsData)
        XCTAssertGreaterThan(colors.operatorCount, 50)
        let ic8 = colors.resolve(operatorName: "Schweizerische Bundesbahnen SBB", lineName: "IC8", mode: .rail)
        XCTAssertEqual(ic8.backgroundHex, "#1A8FCE")
        let post = colors.resolve(operatorName: "PostAuto AG", lineName: "999", mode: .bus)
        XCTAssertEqual(post.backgroundHex, "#FFCC00")

        let deURL = repoRoot.appendingPathComponent("shared/i18n/de.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: deURL.path), "Missing \(deURL.path)")
        let deData = try Data(contentsOf: deURL)
        let dict = try JSONDecoder().decode([String: String].self, from: deData)
        let i18n = I18n(language: .de, catalogs: [.de: dict])
        XCTAssertEqual(i18n.t("Platform"), "Gleis")
        XCTAssertEqual(i18n.t("Nearby departures"), "Abfahrten in der Nähe")
    }
}
