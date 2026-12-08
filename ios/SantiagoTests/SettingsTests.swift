import XCTest
@testable import Santiago

final class SettingsTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "santiago.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testChangesAreSavedAndReloaded() {
        let d = defaults()
        let store = SettingsStore(defaults: d)
        store.settings.walkKmh = 5.5
        store.settings.wheelchair = true
        store.settings.modes = [.train, .bus]
        store.settings.language = "de"
        let again = SettingsStore(defaults: d)
        XCTAssertEqual(again.settings.walkKmh, 5.5)
        XCTAssertTrue(again.settings.wheelchair)
        XCTAssertEqual(again.settings.modes, [.train, .bus])
        XCTAssertEqual(again.settings.language, "de")
    }

    func testUnknownAndMissingFieldsKeepTheirDefaults() throws {
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"walkKmh":4.9,"extraChangeMin":99,"somethingNew":1}"#.utf8))
        XCTAssertEqual(s.walkKmh, 4.7) // snaps to the nearest of the five speeds
        XCTAssertEqual(s.extraChangeMin, 15) // clamped
        XCTAssertTrue(s.flatterChanges)
        XCTAssertEqual(s.mapHidden, MapGroup.defaultHidden)
    }

    func testFirstLayersAreEventsToiletsAndWater() {
        let hidden = Set(Settings().mapHidden)
        XCTAssertFalse(hidden.contains("events"))
        XCTAssertFalse(hidden.contains("toilets"))
        XCTAssertFalse(hidden.contains("water"))
        XCTAssertTrue(hidden.contains("food"))
        XCTAssertEqual(hidden.count, MapGroup.allCases.count - 3)
    }

    func testAStricterAccessNeedIncludesTheMilderOnes() {
        var s = Settings()
        s.wheelchair = true
        XCTAssertTrue(s.effective.stepFree)
        XCTAssertTrue(s.effective.fewerStairs)
        XCTAssertTrue(s.effective.noEscalators)
        XCTAssertEqual(s.planOptions.stairs, .never)
        XCTAssertFalse(s.planOptions.escalators)
        XCTAssertTrue(s.planOptions.wheelchair)
    }

    func testHillsChoiceDecidesFlatterChanges() {
        var s = Settings()
        s.ignoreHills = true
        XCTAssertFalse(s.effective.flatterChanges)
        s.ignoreHills = false
        s.avoidHills = true
        s.flatterChanges = false
        XCTAssertTrue(s.effective.flatterChanges)
    }

    func testEventTagsFollowTheInterests() {
        var s = Settings()
        XCTAssertEqual(s.eventTags, [])
        s.newcomer = true
        s.freeFood = true
        s.adaptiveSport = true
        XCTAssertEqual(s.eventTags, ["newcomers", "language", "free-food", "adaptive-sport"])
    }

    func testNearestSpeedPreset() {
        XCTAssertEqual(Settings.nearestPreset(4.5).kmh, 4.7)
        XCTAssertEqual(Settings.nearestPreset(10).kmh, 6.5)
        XCTAssertEqual(Settings.nearestPreset(0.5).kmh, 3)
    }
}

final class AddonsTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "santiago.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testANewDeviceGetsNoAddOns() {
        let a = Addons(defaults: defaults(), existingDevice: false)
        XCTAssertEqual(a.installed, [])
        XCTAssertEqual(a.available.count, Addon.allCases.count)
        XCTAssertFalse(a.isEnabled(.ar))
    }

    func testANewDeviceKeepsNoAddOnsAfterTheIntroduction() {
        let d = defaults()
        _ = Addons(defaults: d, existingDevice: false)
        // the next start, once the introduction is done, must not take it for a device used before the add-ons
        XCTAssertEqual(Addons(defaults: d, existingDevice: true).installed, [])
    }

    func testADeviceUsedBeforeKeepsEveryFeature() {
        let d = defaults()
        let a = Addons(defaults: d, existingDevice: true)
        XCTAssertEqual(a.enabledCount, Addon.allCases.count)
        XCTAssertTrue(Addons(defaults: d, existingDevice: false).isEnabled(.fares)) // saved: the flag is not asked again
    }

    func testGetSwitchRemove() {
        let d = defaults()
        let a = Addons(defaults: d, existingDevice: false)
        a.install(.events)
        XCTAssertTrue(a.isInstalled(.events) && a.isEnabled(.events))
        a.setEnabled(.events, false)
        XCTAssertTrue(a.isInstalled(.events))
        XCTAssertFalse(a.isEnabled(.events))
        a.setEnabled(.ar, true) // not installed: nothing
        XCTAssertFalse(a.isInstalled(.ar))
        XCTAssertEqual(Addons(defaults: d).installed, [.events])
        a.remove(.events)
        XCTAssertEqual(Addons(defaults: d).installed, [])
    }

    func testTheSavedShapeIsTheWebApps() {
        let data = Data(#"{"v":1,"on":{"places":true,"ar":false,"from-the-future":true}}"#.utf8)
        let on = Addons.parse(data)
        XCTAssertEqual(on, ["places": true, "ar": false])
        XCTAssertNil(Addons.parse(Data("nonsense".utf8)))
    }
}
